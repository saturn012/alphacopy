import Foundation
import Security

public enum RasterType: String, CaseIterable, Codable {
    case png = "public.png"
    case jpeg = "public.jpeg"
    case tiff = "public.tiff"
    case heic = "public.heic"
    case webp = "org.webmproject.webp"
}
public struct RasterClip: Equatable, Codable {
    public let type: RasterType
    public let data: Data
    public let width: Int
    public let height: Int
    public init(type: RasterType, data: Data, width: Int, height: Int) {
        self.type = type; self.data = data; self.width = width; self.height = height
    }
}
public struct LocalFileClip: Equatable, Codable {
    public let url: URL
    public let version: String
    public let preview: RasterClip
    public init(url: URL, version: String, preview: RasterClip) { self.url=url; self.version=version; self.preview=preview }
}
enum Payload: Equatable, Codable {
    case text(String), image(RasterClip), file(LocalFileClip)
    var bytes: Int {
        switch self {
        case .text(let s): return s.utf8.count
        case .file(let file): return file.preview.data.count + file.url.absoluteString.utf8.count
        case .image(let image): return image.data.count
        }
    }
}

public enum ImageSkip { case bytes, formatOrDimensions, pinnedBudget, fileUnavailable, oneFileOnly }
public enum BoardRead {
    case text(String), image(RasterClip), file(LocalFileClip), skip, imageSkipped(ImageSkip), unavailable
}

public protocol ClipboardBoard: AnyObject {
    func restoreFile(_ file: LocalFileClip) -> Bool
    var changeCount: Int { get }
    func read(maxBytes: Int) -> BoardRead
    @discardableResult func write(_ text: String) -> Bool
    @discardableResult func writeImage(_ image: RasterClip) -> Bool
}

public extension ClipboardBoard { func restoreFile(_ file: LocalFileClip) -> Bool { false } }

public struct Clip: Equatable {
    public let id = UUID()
    let payload: Payload
    public var text: String? { if case let .text(value) = payload { return value }; return nil }
    public var file: LocalFileClip? { if case let .file(x) = payload { return x }; return nil }
    public var image: RasterClip? { if case let .image(value) = payload { return value }; return nil }
    public let capturedAt: Double
}

public final class History {
    public enum State: Equatable { case recording, paused, suspended, unavailable, storageUnavailable }

    public private(set) var state: State = .recording
    public private(set) var storageAccessDenied = false
    private let board: ClipboardBoard
    private let persistence: EncryptedHistoryStore?
    private let limit: Int
    private let maxBytes: Int
    public static let storedImageLimit = 8 * 1024 * 1024
    public static let historyBudget = 32 * 1024 * 1024
    public private(set) var imageSkip: ImageSkip?
    private let maxImageBytes: Int
    private let maxTotalBytes: Int
    private var lastChange: Int
    private var recent: [Clip] = []
    private var pinIDs: [UUID] = []
    public static let maxPins = 5
    public func pins(now: Double) -> [Clip] {
        let accessible = items(now: now)
        return pinIDs.compactMap { id in accessible.first { $0.id == id } }
    }
    @discardableResult public func togglePin(_ id: UUID, now: Double) -> Bool {
        guard items(now: now).contains(where: { $0.id == id }) else { return false }
        var updated = pinIDs
        if let i = updated.firstIndex(of: id) { updated.remove(at: i) }
        else { guard updated.count < Self.maxPins else { return false }; updated.append(id) }
        return commit(recent, pins: updated)
    }

    public init(board: ClipboardBoard, limit: Int = 30, maxBytes: Int = 65536, maxImageBytes: Int = 8 * 1024 * 1024,
                maxTotalBytes: Int = 32 * 1024 * 1024, persistence: EncryptedHistoryStore? = nil,
                startPaused: Bool = false) {
        self.board = board
        self.persistence = persistence
        self.limit = limit
        self.maxBytes = maxBytes
        self.maxImageBytes = maxImageBytes
        self.maxTotalBytes = maxTotalBytes
        lastChange = board.changeCount
        if startPaused { state = .paused }
        _ = reloadHistory()
    }

    public func poll(now: Double) {
        guard state == .recording else { return }
        let change = board.changeCount
        guard change != lastChange else { return }
        lastChange = change
        let result = board.read(maxBytes: maxBytes)
        if case .unavailable = result { failClosed(); return }
        guard board.changeCount == change else { return }
        let payload: Payload
        switch result {
        case .text(let text):
            guard text.utf8.count <= maxBytes,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            payload = .text(text)
        case .image(let image):
            guard !image.data.isEmpty, image.data.count <= maxImageBytes else { imageSkip = .bytes; return }
            payload = .image(image)
        case .file(let file):
            guard persistence == nil else { return }; payload = .file(file)
        case .imageSkipped(let reason): imageSkip = reason; return
        case .skip, .unavailable: return
        }
        guard payload.bytes <= maxTotalBytes else { if case .image = payload { imageSkip = .bytes }; return }
        var next = recent.filter { $0.payload != payload }
        let existingPin = recent.first { $0.payload == payload && pinIDs.contains($0.id) }
        next.insert(existingPin ?? Clip(payload: payload, capturedAt: now), at: 0)
        // Reserve count and bytes for pins; retain the newest fitting unpinned records.
        var used = next.filter { pinIDs.contains($0.id) }.reduce(0) { $0 + $1.payload.bytes }
        var retained = pinIDs.count
        next = next.filter { clip in
            if pinIDs.contains(clip.id) { return true }
            guard retained < limit, clip.payload.bytes <= maxTotalBytes - used else { return false }
            used += clip.payload.bytes; retained += 1; return true
        }
        if !next.contains(where: { $0.payload == payload }) {
            if case .text = payload { return }
            imageSkip = .pinnedBudget
            return
        }
        if commit(next) { imageSkip = nil }
    }

    public var hasStoredItems: Bool { !recent.isEmpty }

    public func items(now _: Double) -> [Clip] {
        switch state {
        case .suspended, .unavailable, .storageUnavailable: return []
        case .paused, .recording: return recent
        }
    }

    public static let rowOptions = [5, 10, 15, 20, 30]

    public static func displayCount(_ input: Int) -> Int { rowOptions.contains(input) ? input : 30 }

    public func visibleItems(count: Int, now: Double) -> [Clip] {
        Array(items(now: now).prefix(Self.displayCount(count)))
    }

    @discardableResult
    public func delete(targetID: UUID) -> Bool {
        guard state == .recording || state == .paused,
              let index = recent.firstIndex(where: { $0.id == targetID }) else { return false }
        var next = recent
        next.remove(at: index)
        return commit(next)
    }

    public func pause() { state = .paused }
    public func resume() {
        if storageFailed && !reloadHistory() { return }
        lastChange = board.changeCount
        state = .recording
    }
    @discardableResult
    public func reconnectStorage(stayPaused: Bool) -> Bool {
        guard state == .storageUnavailable, reloadHistory(requireExisting: true) else { return false }
        lastChange = board.changeCount
        state = stayPaused ? .paused : .recording
        return true
    }

    // Hide old previews and stop reading without discarding the history.
    public func suspend() {
        if state == .recording || state == .paused { state = .suspended }
    }
    public func clear() {
        imageSkip = nil
        guard !storageFailed, recent.isEmpty || commit([]) else { return }
        if state == .recording { lastChange = board.changeCount }
    }
    public func invalidate() { pause(); recent.removeAll(); pinIDs.removeAll() }

    @discardableResult
    public func restore(_ clip: Clip, now: Double) -> Bool {
        guard items(now: now).contains(where: { $0.id == clip.id }) else { return false }
        let written: Bool
        switch clip.payload {
        case .text(let text): written = board.write(text)
        case .file(let file):
            guard board.restoreFile(file) else { imageSkip = .fileUnavailable; return false }; written = true
        case .image(let image): written = board.writeImage(image)
        }
        guard written else { failClosed(); return false }
        lastChange = board.changeCount
        return true
    }

    private var storageFailed: Bool { state == .storageUnavailable }

    private func reloadHistory(requireExisting: Bool = false) -> Bool {
        guard let persistence else { return true }
        do {
            recent = try persistence.read(requireExisting: requireExisting).map { Clip(payload: $0, capturedAt: 0) }
            pinIDs = persistence.restoredPins.map { recent[$0].id }
            storageAccessDenied = false
            return true
        } catch let error as NSError {
            storageAccessDenied = error.domain == NSOSStatusErrorDomain
                && [errSecAuthFailed, errSecInteractionNotAllowed].contains(OSStatus(exactly: error.code) ?? 0)
            state = .storageUnavailable
            return false
        }
    }

    private func commit(_ candidate: [Clip], pins: [UUID]? = nil) -> Bool {
        do {
            let indices = (pins ?? pinIDs).compactMap { id in candidate.firstIndex { $0.id == id } }
            try persistence?.write(candidate.map(\.payload), pins: indices)
            pinIDs = indices.map { candidate[$0].id }
            recent = candidate
            storageAccessDenied = false
            return true
        } catch let error as NSError {
            storageAccessDenied = error.domain == NSOSStatusErrorDomain
                && [errSecAuthFailed, errSecInteractionNotAllowed].contains(OSStatus(exactly: error.code) ?? 0)
            state = .storageUnavailable
            return false
        }
    }

    private func failClosed() {
        state = .unavailable
    }
}
