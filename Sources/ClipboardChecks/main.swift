import Foundation
import ClipboardCore

final class Fake: ClipboardBoard {
    var changeCount = 0
    var next: BoardRead = .text("stale")
    var reads = 0
    var writes: [String] = []
    var imageWrites: [RasterClip] = []
    func writeImage(_ image: RasterClip) -> Bool { imageWrites.append(image); receive(.image(image)); return true }
    var changeWhenRead = false
    func receive(_ value: BoardRead) { next = value; changeCount += 1 }
    func read(maxBytes: Int) -> BoardRead {
        reads += 1
        if changeWhenRead { changeCount += 1 }
        return next
    }
    func write(_ text: String) -> Bool { writes.append(text); receive(.text(text)); return true }
}

let board = Fake()
let history = History(board: board, limit: 3, maxBytes: 16)
var passes = 0
func expect(_ predicate: @autoclosure () -> Bool, _ label: String) {
    guard predicate() else { fatalError("FAIL: \(label)") }
    passes += 1
}
func contents(_ now: Double) -> [String] { history.items(now: now).compactMap(\.text) }

history.poll(now: 0)
expect(board.reads == 0, "no read without a new copy")
board.receive(.text("alpha")); history.poll(now: 1)
expect(contents(1) == ["alpha"], "new text is captured")
board.receive(.text("beta")); history.poll(now: 2)
board.receive(.text("alpha")); history.poll(now: 3)
expect(contents(3) == ["alpha", "beta"], "duplicates updated and moved first")
board.receive(.skip); history.poll(now: 4)
board.receive(.text(" \n\t")); history.poll(now: 5)
board.receive(.text(String(repeating: "я", count: 9))); history.poll(now: 6)
expect(contents(6) == ["alpha", "beta"], "skips protected, blank, and oversized text")
board.receive(.text("gamma")); history.poll(now: 7)
board.receive(.text("delta")); history.poll(now: 8)
expect(contents(8) == ["delta", "gamma", "alpha"], "bounded unique recents")
let saved = history.items(now: 8)[2]
expect(history.restore(saved, now: 8), "restoring a current item succeeds")
history.poll(now: 9)
expect(board.writes == ["alpha"] && contents(9) == ["delta", "gamma", "alpha"], "writes are not re-captured")
expect(contents(90_000) == ["delta", "gamma", "alpha"], "unchanged history after more than 24h")
history.pause()
board.receive(.text("paused")); history.poll(now: 37)
expect(contents(37) == ["delta", "gamma", "alpha"] && history.state == .paused, "manual pause does not record")
history.resume(); history.poll(now: 37)
expect(contents(37) == ["delta", "gamma", "alpha"], "resume baselines without harvesting")
board.receive(.text("fresh")); history.poll(now: 37)
expect(contents(37) == ["fresh", "delta", "gamma"], "normal operation resumes after new copy")
board.receive(.unavailable); history.poll(now: 38)
expect(history.state == .unavailable && contents(38).isEmpty, "access failure clears and pauses")
board.receive(.text("unsafe")); history.poll(now: 38)
expect(contents(38).isEmpty, "failure never auto-resumes")
history.resume()
board.receive(.text("after")); history.poll(now: 39)
let retained = contents(39)
let activeClip = history.items(now: 39)[0]
history.suspend()
expect(history.state == .suspended && contents(39).isEmpty, "inactive session hides history")
let readsBeforeSuspend = board.reads
board.receive(.text("synthetic-off-session"))
history.poll(now: 100_000)
expect(board.reads == readsBeforeSuspend, "suspension reads no data")
expect(!history.restore(activeClip, now: 100_000), "suspension blocks stale menu selections")
history.resume()
history.poll(now: 100_000)
expect(board.reads == readsBeforeSuspend && contents(100_000) == retained, "resume baselines without reading and recovers retained history")
history.invalidate()
history.resume()
expect(contents(100_000).isEmpty, "quit invalidation permanently clears RAM history")
board.receive(.text("unfinished")); history.clear(); history.poll(now: 40)
expect(contents(40).isEmpty, "manual clear baselines a pending change")
board.changeWhenRead = true
board.receive(.text("snapshot race")); history.poll(now: 41)
expect(contents(41).isEmpty, "changing board cannot save a stale snapshot")
let images = Fake()
let imageHistory = History(board: images, maxImageBytes: 8, maxTotalBytes: 12)
let firstImage = RasterClip(type: .png, data: Data(repeating: 1, count: 6), width: 1, height: 1)
let secondImage = RasterClip(type: .tiff, data: Data(repeating: 2, count: 6), width: 2, height: 3)
images.receive(.image(firstImage)); imageHistory.poll(now: 1)
images.receive(.image(secondImage)); imageHistory.poll(now: 2)
expect(imageHistory.items(now: 2).compactMap(\.image) == [secondImage, firstImage], "mixed declared raster types")
images.receive(.image(secondImage)); imageHistory.poll(now: 3)
expect(imageHistory.items(now: 3).count == 2, "image dedupe")
images.receive(.image(.init(type: .jpeg, data: Data(repeating: 3, count: 9), width: 3, height: 1))); imageHistory.poll(now: 4)
expect(imageHistory.items(now: 4).count == 2, "oversized image rejected")
guard let imageItem = imageHistory.items(now: 4).first else { fatalError("Missing image") }
expect(imageHistory.restore(imageItem, now: 4) && images.imageWrites == [secondImage], "restores exactly the PNG/JPEG/TIFF bytes and type")
images.receive(.text("test")); imageHistory.poll(now: 5)
expect(imageHistory.items(now: 5).count == 2 && imageHistory.items(now: 5).last?.image == secondImage, "combined byte budget evicts oldest")
expect(imageHistory.items(now: 90_000).count == 2, "text and images survive more than 24h")
imageHistory.clear()
expect(imageHistory.items(now: 90_001).isEmpty && images.imageWrites == [secondImage], "manual clear purges all entries without changing clipboard")
let deletionBoard = Fake()
let deletionHistory = History(board: deletionBoard)
for index in 1...8 {
    deletionBoard.receive(.text("fake-record-\(index)"))
    deletionHistory.poll(now: Double(index))
}
expect(deletionHistory.visibleItems(count: 5, now: 10).count == 5 && deletionHistory.items(now: 10).count == 8,
       "visible row limit does not trim RAM history")
let target = deletionHistory.items(now: 10)[2]
deletionHistory.suspend()
expect(!deletionHistory.delete(targetID: target.id), "stale delete rejected while hidden")
deletionHistory.resume()
expect(deletionHistory.delete(targetID: target.id), "one selected clip deleted")
expect(!deletionHistory.delete(targetID: target.id) && !deletionHistory.restore(target, now: 10),
       "removed item cannot be selected again")
expect(deletionHistory.items(now: 10).count == 7 && deletionBoard.writes.isEmpty,
       "other records and system board remain unchanged")
var encryptedBytes: Data?
var fakeKey: Data?
var writesToDisk = 0
let cipher = EncryptedHistoryStore(
    loadBlob: { encryptedBytes },
    saveBlob: { encryptedBytes = $0; writesToDisk += 1 },
    loadKey: { fakeKey },
    saveKey: { fakeKey = $0 },
    withExclusiveAccess: { try $0() }
)
let canary = "FAKE-RESTART-CANARY-518988"
let persistedBoard = Fake()
let firstRun = History(board: persistedBoard, persistence: cipher)
persistedBoard.receive(.text(canary)); firstRun.poll(now: 1)
expect(fakeKey?.count == 32 && encryptedBytes?.range(of: Data(canary.utf8)) == nil && writesToDisk == 1, "persisted blob encrypted and key separate")
firstRun.invalidate()
let secondRun = History(board: persistedBoard, persistence: cipher)
expect(secondRun.items(now: 2).first?.text == canary, "history survives fresh history instance")
guard let firstID = secondRun.items(now: 2).first?.id else { fatalError("Missing persisted item") }
expect(secondRun.delete(targetID: firstID), "persist per-item deletion")
expect(History(board: persistedBoard, persistence: cipher).items(now: 2).isEmpty, "deleted item absent after restart")
persistedBoard.receive(.text(canary)); secondRun.poll(now: 3)
secondRun.clear()
expect(History(board: persistedBoard, persistence: cipher).items(now: 4).isEmpty, "manual clear committed before restart")
persistedBoard.receive(.text(canary)); secondRun.poll(now: 5)
guard let original = encryptedBytes, let existingKey = fakeKey else { fatalError("Missing mock cryptographic material") }
let committed = writesToDisk
fakeKey = nil
let keyMissing = History(board: persistedBoard, persistence: cipher)
expect(keyMissing.state == .storageUnavailable && fakeKey == nil && encryptedBytes == original, "missing key does not replace key or ciphertext")
keyMissing.clear()
expect(writesToDisk == committed, "clear cannot overwrite unreadable ciphertext")
fakeKey = existingKey
var altered = original
altered[altered.startIndex] ^= 0x80
encryptedBytes = altered
let tampered = encryptedBytes
let authFailed = History(board: persistedBoard, persistence: cipher)
expect(authFailed.state == .storageUnavailable && authFailed.items(now: 6).isEmpty && encryptedBytes == tampered, "authentication failure fails closed")
encryptedBytes = Data(count: 34 * 1024 * 1024)
expect(History(board: persistedBoard, persistence: cipher).state == .storageUnavailable, "oversized envelope rejected")
let pausedOnLaunch = Fake()
let pausedHistory = History(board: pausedOnLaunch, startPaused: true)
pausedOnLaunch.receive(.text("synthetic-copied-while-paused"))
pausedHistory.poll(now: 1)
expect(pausedHistory.state == .paused && pausedOnLaunch.reads == 0, "remembered manual pause prevents reading after restart")
pausedHistory.resume()
pausedHistory.poll(now: 2)
expect(pausedOnLaunch.reads == 0, "resuming re-baselines without reading current clipboard")

let lockDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("alpha-lock-check-" + UUID().uuidString)
do {
    defer { try? FileManager.default.removeItem(at: lockDirectory) }
    let lockA = ExclusiveVaultLock(directory: lockDirectory)
    let lockB = ExclusiveVaultLock(directory: lockDirectory)
    var denied = false
    var unexpected = false
    try lockA.withLock {
        do { try lockB.withLock { unexpected = true } }
        catch VaultFailure.writerBusy { denied = true }
    }
    expect(denied && !unexpected, "independent competing writer cannot enter critical section")
    try lockB.withLock { denied = false }
    expect(!denied, "later writer can enter after lock is released")
    var written: Data?
    var sharedKey: Data?
    func writer(_ lock: ExclusiveVaultLock) -> EncryptedHistoryStore {
        EncryptedHistoryStore(loadBlob: { written }, saveBlob: { written = $0 },
                              loadKey: { sharedKey }, saveKey: { sharedKey = $0 }, withExclusiveAccess: lock.withLock)
    }
    let fakeA = Fake(), fakeB = Fake()
    let main = History(board: fakeA, persistence: writer(lockA))
    let rival = History(board: fakeB, persistence: writer(lockB))
    fakeA.receive(.text("synthetic-A")); main.poll(now: 1)
    let winningBytes = written
    fakeB.receive(.text("synthetic-B")); rival.poll(now: 2)
    expect(rival.state == .storageUnavailable && winningBytes == written, "stale second instance cannot overwrite first writer's commit")
    rival.resume()
    fakeB.receive(.text("synthetic-B")); rival.poll(now: 3)
    expect(rival.items(now: 3).compactMap(\.text) == ["synthetic-B", "synthetic-A"], "after reload a later writer preserves first commit")
} catch {
    fatalError("FAIL: benign competing writer fixture")
}
do {
    var blob: Data?, key: Data?
    func store() -> EncryptedHistoryStore {
        .init(loadBlob: { blob }, saveBlob: { blob = $0 }, loadKey: { key }, saveKey: { key = $0 }, withExclusiveAccess: { try $0() })
    }
    let b = Fake(), h = History(board: b, limit: 6, persistence: store())
    for i in 1...6 { b.receive(.text("pin-\(i)")); h.poll(now: 0) }
    let entries = h.items(now: 0)
    for clip in entries.prefix(5) { expect(h.togglePin(clip.id, now: 0), "pin slot") }
    expect(!h.togglePin(entries[5].id, now: 0), "cannot evict a pin to make room for a sixth")
    for i in 7...29 { b.receive(.text("new-\(i)")); h.poll(now: 0) }
    b.receive(.text("pin-4")); h.poll(now: 0)
    let labels = ["pin-6","pin-5","pin-4","pin-3","pin-2"]
    expect(h.pins(now: 0).compactMap(\.text) == labels, "order survives ordinary churn and recopy")
    h.suspend()
    expect(h.pins(now: 0).isEmpty && !h.togglePin(entries[0].id, now: 0), "locked pins inaccessible")
    let reopened = History(board: b, persistence: store())
    expect(reopened.pins(now: 0).compactMap(\.text) == labels, "encrypted reopen restores pins")
    let chosen = reopened.pins(now: 0)[2]
    expect(reopened.restore(chosen, now: 0) && b.writes.last == "pin-4", "slot 3 restores its clip")
    expect(reopened.togglePin(chosen.id, now: 0), "unpin")
    expect(reopened.pins(now: 0).count == 4 && reopened.items(now: 0).contains(chosen), "unpin does not delete history")
    expect(reopened.delete(targetID: reopened.pins(now: 0)[0].id) && reopened.pins(now: 0).count == 3, "delete compacts pins")
    reopened.clear()
    expect(History(board: b, persistence: store()).pins(now: 0).isEmpty, "clear also removes stored pins")
    let ram = History(board: b)
    b.receive(.image(firstImage)); ram.poll(now: 0)
    expect(ram.togglePin(ram.items(now: 0)[0].id, now: 0), "RAM image can be pinned")
    ram.invalidate()
    expect(ram.pins(now: 0).isEmpty && History(board: b).items(now: 0).isEmpty, "RAM pins cleared on quit")
}
do {
    let board = Fake()
    let h = History(board: board, maxImageBytes: 8, maxTotalBytes: 10)
    board.receive(.image(firstImage)); h.poll(now: 0)
    expect(h.togglePin(h.items(now:0)[0].id,now:0),"reserve image pin bytes")
    board.receive(.image(secondImage)); h.poll(now: 0)
    expect(h.imageSkip == .pinnedBudget && h.items(now:0).count == 1, "skip due to pins explained")
    board.receive(.imageSkipped(.formatOrDimensions)); h.poll(now: 0)
    expect(h.imageSkip == .formatOrDimensions, "format error available without content")
    board.receive(.skip); h.poll(now:0)
    expect(h.imageSkip == .formatOrDimensions, "protected item never discloses a reason or contents")
    board.receive(.text("ok")); h.poll(now:0)
    expect(h.imageSkip == nil, "successful capture clears warning")
    board.receive(.imageSkipped(.bytes)); h.poll(now:0)
    h.clear()
    expect(h.imageSkip == nil, "explicit clear also clears warning")
}
print("ClipboardChecks: \(passes) checks passed (fake board).")
