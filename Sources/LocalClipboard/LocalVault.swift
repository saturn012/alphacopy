import CryptoKit
import Foundation
import Security
import ClipboardCore

// Keychain UI is a process-wide flag: scope it to just one synchronous
// operation and restore the previous policy even on authorization failure.
struct KeychainInteraction {
    var get: (UnsafeMutablePointer<DarwinBoolean>) -> OSStatus
    var set: (DarwinBoolean) -> OSStatus

    static var system: Self {
        Self(get: SecKeychainGetUserInteractionAllowed, set: { SecKeychainSetUserInteractionAllowed($0.boolValue) })
    }

    func perform(allowPrompt: Bool, _ operation: () -> OSStatus) -> OSStatus {
        var previous = DarwinBoolean(false)
        let before = get(&previous)
        guard before == errSecSuccess else { return before }
        let changed = set(DarwinBoolean(allowPrompt))
        guard changed == errSecSuccess else { return changed }
        defer {
            // If cleanup fails in an interactive one-shot, exit without ever
            // entering normal recording mode under a permissive policy.
            if set(previous) != errSecSuccess && allowPrompt { exit(78) }
        }
        return operation()
    }
}

/// The login keychain is OS managed. Do not silently use a duplicate key or a
/// user defaults / filesystem fallback if the item's access has changed.
struct KeychainVault {
    let service: String
    var account = "aes-gcm-v1"
    var allowPromptForRead = false
    var interaction = KeychainInteraction.system
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account,
         kSecUseDataProtectionKeychain as String: false]
    }
    func load() throws -> Data? {
        var request = query
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        request[kSecReturnData as String] = true

        var item: CFTypeRef?
        let status = interaction.perform(allowPrompt: allowPromptForRead) { SecItemCopyMatching(request as CFDictionary, &item) }
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        guard let bytes = item as? Data, bytes.count == 32 else { throw VaultFailure.invalidKey }
        return bytes
    }
    #if DEBUG
    func removeTestItem() {
        guard service.contains(".vault-check.") else { return }
        _ = interaction.perform(allowPrompt: false) { SecItemDelete(query as CFDictionary) }
    }
    #endif

    func save(_ bytes: Data) throws {
        guard bytes.count == 32 else { throw VaultFailure.invalidKey }
        var attributes = query
        attributes[kSecValueData as String] = bytes
        let status = interaction.perform(allowPrompt: false) { SecItemAdd(attributes as CFDictionary, nil) }
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
}

struct HistoryFile {
    let url: URL
    func load() throws -> Data? {
        do {
            let resource = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard resource.isRegularFile == true, resource.isSymbolicLink == false,
                  let size = resource.fileSize, size > 0, size <= EncryptedHistoryStore.maxBlobSize else {
                throw VaultFailure.size
            }
            let stream = try FileHandle(forReadingFrom: url)
            defer { try? stream.close() }
            guard let data = try stream.read(upToCount: EncryptedHistoryStore.maxBlobSize + 1),
                  data.count == size else { throw VaultFailure.size }
            return data
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError) {
            return nil
        }
    }

    func save(_ ciphertext: Data) throws {
        guard ciphertext.count <= EncryptedHistoryStore.maxBlobSize else { throw VaultFailure.size }
        let files = FileManager.default
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        try ciphertext.write(to: url, options: .atomic)
    }

    static func make(allowPromptForRead: Bool = false) -> EncryptedHistoryStore? {
        guard let id = Bundle.main.bundleIdentifier,
              let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let file = Self(url: appSupport.appendingPathComponent("AlphaKopia-Local061", isDirectory: true)
            .appendingPathComponent("history.local-061.v1.aesgcm"))
        let vault = KeychainVault(service: id + ".encrypted-clipboard-history.local-061", account: "aes-gcm-local-061-v1", allowPromptForRead: allowPromptForRead)
        let lock = ExclusiveVaultLock(directory: file.url.deletingLastPathComponent())
        return EncryptedHistoryStore(loadBlob: file.load,
                                     saveBlob: allowPromptForRead ? { _ in throw VaultFailure.io } : file.save, loadKey: vault.load, saveKey: allowPromptForRead ? { _ in
                                         throw VaultFailure.io
                                     } : vault.save,
                                     withExclusiveAccess: lock.withLock)
    }
}
