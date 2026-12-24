import Testing
@testable import OkWhisprCore

@Suite struct CaptureGateTests {

    private let gate = CaptureGate(minimumHoldSeconds: 0.35, speechThresholdDb: -40)

    private func verdict(held: Double, captured: Double, peak: Float) -> CaptureGate.Verdict {
        gate.evaluate(.init(heldSeconds: held, capturedSeconds: captured, peakRms: peak))
    }

    @Test func speechIsTranscribed() {
        #expect(verdict(held: 3, captured: 3, peak: 0.1) == .transcribe)
    }

    @Test func shortHoldIsAccidentalEvenWithoutAudio() {
        #expect(verdict(held: 0.34, captured: 0.3, peak: 0.1) == .accidentalTap)
        #expect(verdict(held: 0.1, captured: 0, peak: 0) == .accidentalTap)
    }

    @Test func minimumHoldIsInclusive() {
        #expect(verdict(held: 0.35, captured: 0.3, peak: 0.1) == .transcribe)
    }

    @Test func longHoldWithAlmostNoAudioIsReported() {
        #expect(verdict(held: 3, captured: 0, peak: 0) == .noAudio)
        #expect(verdict(held: 12, captured: 0.1, peak: 0.1) == .noAudio)
        #expect(verdict(held: 1, captured: 0.2, peak: 0.1) == .transcribe)
    }

    @Test func digitalZerosAreNoSignal() {
        #expect(verdict(held: 4, captured: 4, peak: 0) == .noSignal)
    }

    @Test func quietCaptureIsBelowThreshold() {
        #expect(verdict(held: 2, captured: 2, peak: 0.0099) == .tooQuiet)
        #expect(verdict(held: 2, captured: 2, peak: 0.0101) == .transcribe)
    }
}
