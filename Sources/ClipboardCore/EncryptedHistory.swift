import Foundation
import CryptoKit

public enum VaultFailure: Error {
    case keyMissing, invalidKey, schema, size, malformedEnvelope, io, writerBusy
}

public final class EncryptedHistoryStore {
    public static let maxBlobSize = 33 * 1024 * 1024
    private static let associatedData = Data("AlphaCopy history format 1".utf8)
    private let loadBlob: () throws -> Data?
    private let saveBlob: (Data) throws -> Void
    private let loadKey: () throws -> Data?
    private let saveKey: (Data) throws -> Void
    private let withExclusiveAccess: (() throws -> Void) throws -> Void
    private var authenticatedRevision: SHA256.Digest?
    private struct Envelope: Codable { let version: Int; let records: [Payload]; let pinnedIndices: [Int]? }
    private(set) var restoredPins: [Int] = []

    public init(loadBlob: @escaping () throws -> Data?, saveBlob: @escaping (Data) throws -> Void,
                loadKey: @escaping () throws -> Data?, saveKey: @escaping (Data) throws -> Void,
                withExclusiveAccess: @escaping (() throws -> Void) throws -> Void) {
        self.loadBlob = loadBlob; self.saveBlob = saveBlob
        self.loadKey = loadKey; self.saveKey = saveKey
        self.withExclusiveAccess = withExclusiveAccess
    }

    // Local upgrade diagnostic only: authenticate an already existing file.
    // Does not return records, modify the vault or generate a missing key.
    public func verifyExistingCiphertext() throws -> Bool {
        guard let blob = try loadBlob() else { return false }
        let expected = SHA256.hash(data: blob)
        _ = try read()
        return authenticatedRevision == expected
    }

    public func initializeEmptyIfMissing() throws {
        if try verifyExistingCiphertext() { return }
        guard try loadBlob() == nil else { throw VaultFailure.io }
        try write([])
    }

    func read(requireExisting: Bool = false) throws -> [Payload] {
        guard let blob = try loadBlob() else {
            authenticatedRevision = nil
            restoredPins = []
            if requireExisting { throw VaultFailure.io }
            return []
        }
        guard blob.count <= Self.maxBlobSize else { throw VaultFailure.size }
        guard let rawKey = try loadKey() else { throw VaultFailure.keyMissing }
        guard rawKey.count == 32 else { throw VaultFailure.invalidKey }
        let clear = try AES.GCM.open(AES.GCM.SealedBox(combined: blob),
                                     using: SymmetricKey(data: rawKey), authenticating: Self.associatedData)
        let envelope = try PropertyListDecoder().decode(Envelope.self, from: clear)
        guard envelope.version == 1, Self.valid(envelope.records) else { throw VaultFailure.schema }
        let pins = envelope.pinnedIndices ?? []
        guard pins.count <= 5, Set(pins).count == pins.count, pins.allSatisfy(envelope.records.indices.contains)
        else { throw VaultFailure.schema }
        restoredPins = pins
        authenticatedRevision = SHA256.hash(data: blob)
        return envelope.records
    }

    func write(_ records: [Payload], pins: [Int] = []) throws {
        try withExclusiveAccess { try self.writeLocked(records, pins: pins) }
    }

    private func writeLocked(_ records: [Payload], pins: [Int]) throws {
        guard Self.valid(records), pins.count <= 5, Set(pins).count == pins.count, pins.allSatisfy(records.indices.contains) else { throw VaultFailure.schema }
        let current = try loadBlob()
        guard current.map({ SHA256.hash(data: $0) }) == authenticatedRevision else { throw VaultFailure.malformedEnvelope }
        let rawKey: Data
        if let existing = try loadKey() {
            rawKey = existing
        } else {
            // A missing key must never replace unreadable history.
            guard current == nil else { throw VaultFailure.keyMissing }
            let generated = SymmetricKey(size: .bits256)
            rawKey = generated.withUnsafeBytes { Data($0) }
            try saveKey(rawKey)
        }
        guard rawKey.count == 32 else { throw VaultFailure.invalidKey }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let clear = try encoder.encode(Envelope(version: 1, records: records, pinnedIndices: pins))
        guard clear.count <= Self.maxBlobSize - 28,
              let blob = try AES.GCM.seal(clear, using: SymmetricKey(data: rawKey),
                                          authenticating: Self.associatedData).combined else { throw VaultFailure.size }
        try saveBlob(blob)
        authenticatedRevision = SHA256.hash(data: blob)
    }

    private static func valid(_ records: [Payload]) -> Bool {
        guard records.count <= 30, records.reduce(0, { $0 + $1.bytes }) <= 32 * 1024 * 1024 else { return false }
        return records.allSatisfy {
            switch $0 {
            case .text(let s): return !s.isEmpty && s.utf8.count <= 64 * 1024
            case .file: return false // file references are RAM-only
            case .image(let image):
                return !image.data.isEmpty && image.data.count <= 8 * 1024 * 1024
                    && (1...8192).contains(image.width) && (1...8192).contains(image.height)
                    && image.width * image.height <= 25_000_000
            }
        }
    }
}
