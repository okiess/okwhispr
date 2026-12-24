import Testing
@testable import OkWhisprCore

@Suite struct DictationFlowTests {

    private let gate = CaptureGate(minimumHoldSeconds: 0.35, speechThresholdDb: -40)

    private func captured(_ session: Int, seconds: Double = 2, peak: Float = 0.1) -> DictationFlow.Event {
        .captureFinished(session, capturedSeconds: seconds, peakRms: peak, gate: gate)
    }

    /// A flow whose first session is listening since time 0.
    private func listeningFlow() -> DictationFlow {
        var flow = DictationFlow()
        _ = flow.handle(.press(at: 0))
        _ = flow.handle(.recorderLive(1))
        return flow
    }

    @Test func completeDictation() {
        var flow = DictationFlow()
        #expect(flow.handle(.press(at: 0)) == [.startRecorder(1)])
        #expect(flow.state == .starting(1))
        #expect(flow.handle(.recorderLive(1)) == [])
        #expect(flow.state == .listening(1))
        #expect(flow.handle(.release(at: 2)) == [.finishRecorder(1)])
        #expect(flow.handle(captured(1)) == [.transcribe(1)])
        #expect(flow.state == .transcribing(1))
        #expect(flow.handle(.transcriptionFinished(1, error: nil)) == [])
        #expect(flow.state == .idle)
        #expect(flow.handle(.press(at: 5)) == [.startRecorder(2)])
    }

    @Test func releaseWhileStartingStillFinishes() {
        var flow = DictationFlow()
        _ = flow.handle(.press(at: 0))
        #expect(flow.handle(.release(at: 1)) == [.finishRecorder(1)])
        #expect(flow.handle(.recorderLive(1)) == [])
        #expect(flow.state == .finishing(1))
        #expect(flow.handle(captured(1, seconds: 0.5)) == [.transcribe(1)])
    }

    @Test func startTimeoutAbandonsRecorderAndTellsTheUser() {
        var flow = DictationFlow()
        _ = flow.handle(.press(at: 0))
        #expect(flow.handle(.startDeadline(1)) == [.abandonRecorder, .notify(.microphoneTimeout)])
        #expect(flow.state == .idle)
    }

    @Test func finishTimeoutAbandonsRecorder() {
        var flow = listeningFlow()
        _ = flow.handle(.release(at: 2))
        #expect(flow.handle(.finishDeadline(1)) == [.abandonRecorder, .notify(.microphoneTimeout)])
        #expect(flow.state == .idle)
    }

    @Test func deadlinesAreIgnoredOnceTheStepIsDone() {
        var flow = listeningFlow()
        #expect(flow.handle(.startDeadline(1)) == [])
        #expect(flow.handle(.finishDeadline(1)) == [])
        #expect(flow.state == .listening(1))
    }

    @Test func lateAnswersOfAnOldSessionAreIgnored() {
        var flow = DictationFlow()
        _ = flow.handle(.press(at: 0))
        _ = flow.handle(.startDeadline(1))
        _ = flow.handle(.press(at: 6))
        #expect(flow.handle(.recorderLive(1)) == [])
        #expect(flow.handle(.recorderFailed(1, "late")) == [])
        #expect(flow.handle(.recorderInterrupted(1, at: 7)) == [])
        #expect(flow.handle(captured(1)) == [])
        #expect(flow.handle(.maximumDurationReached(1, at: 300)) == [])
        #expect(flow.state == .starting(2))
    }

    @Test func startFailureIsReported() {
        var flow = DictationFlow()
        _ = flow.handle(.press(at: 0))
        #expect(flow.handle(.recorderFailed(1, "no input")) == [.notify(.startFailed("no input"))])
        #expect(flow.state == .idle)
    }

    @Test func startFailureAfterReleaseIsReported() {
        var flow = DictationFlow()
        _ = flow.handle(.press(at: 0))
        _ = flow.handle(.release(at: 1))
        #expect(flow.handle(.recorderFailed(1, "no input")) == [.notify(.startFailed("no input"))])
        #expect(flow.state == .idle)
    }

    @Test func shortcutCancelsCapture() {
        var flow = listeningFlow()
        #expect(flow.handle(.cancel) == [.cancelRecorder(1)])
        #expect(flow.state == .idle)
        #expect(flow.handle(.cancel) == [])
    }

    @Test func maximumDurationFinishesAndLaterReleaseIsIgnored() {
        var flow = listeningFlow()
        #expect(flow.handle(.maximumDurationReached(1, at: 300)) == [.finishRecorder(1)])
        #expect(flow.handle(.release(at: 301)) == [])
        #expect(flow.handle(captured(1, seconds: 300)) == [.transcribe(1)])
    }

    @Test func pressWhileBusyIsIgnored() {
        var flow = listeningFlow()
        #expect(flow.handle(.press(at: 1)) == [])
        _ = flow.handle(.release(at: 2))
        #expect(flow.handle(.press(at: 2.1)) == [])
        _ = flow.handle(captured(1))
        #expect(flow.handle(.press(at: 2.2)) == [])
        #expect(flow.state == .transcribing(1))
    }

    @Test func accidentalTapIsSilent() {
        var flow = listeningFlow()
        _ = flow.handle(.release(at: 0.1))
        let effects = flow.handle(captured(1, seconds: 0.1))
        #expect(effects.count == 1)
        guard case .discard(.accidentalTap, _) = effects.first else {
            Issue.record("expected a silent discard, got \(effects)")
            return
        }
    }

    @Test func lostAudioIsReported() {
        var flow = listeningFlow()
        _ = flow.handle(.release(at: 3))
        #expect(flow.handle(captured(1, seconds: 0.1)).last == .notify(.noAudio))
        #expect(flow.state == .idle)
    }

    @Test func interruptedCaptureIsTranscribedAndReportedAtTheEnd() {
        var flow = listeningFlow()
        #expect(flow.handle(.recorderInterrupted(1, at: 3)) == [.finishRecorder(1)])
        #expect(flow.handle(captured(1)) == [.transcribe(1)])
        #expect(flow.handle(.transcriptionFinished(1, error: nil)) == [.notify(.interrupted)])
    }

    @Test func interruptionDoesNotLeakIntoTheNextSession() {
        var flow = listeningFlow()
        _ = flow.handle(.recorderInterrupted(1, at: 3))
        _ = flow.handle(captured(1))
        _ = flow.handle(.transcriptionFinished(1, error: nil))
        _ = flow.handle(.press(at: 10))
        _ = flow.handle(.release(at: 12))
        _ = flow.handle(captured(2))
        #expect(flow.handle(.transcriptionFinished(2, error: nil)) == [])
    }

    @Test func transcriptionErrorIsReported() {
        var flow = listeningFlow()
        _ = flow.handle(.release(at: 2))
        _ = flow.handle(captured(1))
        #expect(flow.handle(.transcriptionFinished(1, error: "boom")) == [.notify(.transcriptionFailed("boom"))])
        #expect(flow.state == .idle)
    }
}
