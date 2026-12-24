import Testing
@testable import OkWhisprCore

@Suite struct ClipboardRestoreTests {

    @Test func previousContentIsRestored() {
        var restore = ClipboardRestore<String>()
        let snapshot = restore.snapshot(currentChangeCount: 1) { "image" }
        let token = restore.didWrite(replacing: snapshot, changeCount: 2)
        #expect(restore.finish(token, currentChangeCount: 2) == "image")
        #expect(restore.finish(token, currentChangeCount: 2) == nil)
    }

    @Test func newContentOfTheUserIsKept() {
        var restore = ClipboardRestore<String>()
        let token = restore.didWrite(replacing: "old", changeCount: 2)
        #expect(restore.finish(token, currentChangeCount: 3) == nil)
    }

    @Test func secondPasteKeepsTheFirstSnapshot() {
        var restore = ClipboardRestore<String>()
        let first = restore.didWrite(replacing: "image", changeCount: 2)
        let snapshot = restore.snapshot(currentChangeCount: 2) { "first transcript" }
        #expect(snapshot == "image")
        let second = restore.didWrite(replacing: snapshot, changeCount: 3)
        #expect(restore.finish(first, currentChangeCount: 3) == nil)
        #expect(restore.finish(second, currentChangeCount: 3) == "image")
    }

    @Test func contentCopiedBetweenTwoPastesIsTheNewSnapshot() {
        var restore = ClipboardRestore<String>()
        _ = restore.didWrite(replacing: "image", changeCount: 2)
        #expect(restore.snapshot(currentChangeCount: 3) { "copied by user" } == "copied by user")
    }
}
