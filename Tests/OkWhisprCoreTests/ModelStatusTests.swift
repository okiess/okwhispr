import Testing
@testable import OkWhisprCore

@Suite struct ModelStatusTests {

    @Test func successfulDownload() {
        var tracker = ModelStatusTracker()
        let load = tracker.begin()
        #expect(tracker.status == .loading(progress: nil))
        tracker.progress(0.4, of: load)
        #expect(tracker.status == .loading(progress: 0.4))
        tracker.finish(load)
        #expect(tracker.status == .ready)
    }

    @Test func lateProgressDoesNotReturnToLoading() {
        var tracker = ModelStatusTracker()
        let load = tracker.begin()
        tracker.finish(load)
        tracker.progress(0.9, of: load)
        #expect(tracker.status == .ready)
    }

    @Test func failureAndRetry() {
        var tracker = ModelStatusTracker()
        tracker.fail(tracker.begin(), message: "offline")
        #expect(tracker.status == .failed("offline"))
        tracker.finish(tracker.begin())
        #expect(tracker.status == .ready)
    }

    @Test func outdatedLoadIsIgnored() {
        var tracker = ModelStatusTracker()
        let old = tracker.begin()
        let new = tracker.begin()
        tracker.finish(old)
        #expect(tracker.status == .loading(progress: nil))
        tracker.fail(old, message: "old")
        tracker.progress(0.5, of: old)
        #expect(tracker.status == .loading(progress: nil))
        tracker.finish(new)
        #expect(tracker.status == .ready)
    }

    @Test func deletionEndsALoad() {
        var tracker = ModelStatusTracker()
        let load = tracker.begin()
        tracker.modelDeleted()
        #expect(tracker.status == .notDownloaded)
        tracker.finish(load)
        #expect(tracker.status == .notDownloaded)
    }

    @Test func onlyAReadyModelCanBeUnloaded() {
        var tracker = ModelStatusTracker()
        let load = tracker.begin()
        tracker.unload()
        #expect(tracker.status == .loading(progress: nil))
        tracker.finish(load)
        tracker.unload()
        #expect(tracker.status == .unloaded)
        tracker.finish(tracker.begin())
        #expect(tracker.status == .ready)
    }

    @Test func progressIsClamped() {
        var tracker = ModelStatusTracker()
        let load = tracker.begin()
        tracker.progress(1.7, of: load)
        #expect(tracker.status == .loading(progress: 1))
    }
}
