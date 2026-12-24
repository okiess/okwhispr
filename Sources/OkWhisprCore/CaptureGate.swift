import Foundation

/// Decides whether a finished capture is worth transcribing.
public struct CaptureGate: Equatable, Sendable {

    public struct Metrics: Equatable, Sendable {
        /// How long the key was held.
        public var heldSeconds: Double
        /// How much audio was captured.
        public var capturedSeconds: Double
        /// Highest RMS level of the capture, linear.
        public var peakRms: Float

        public init(heldSeconds: Double, capturedSeconds: Double, peakRms: Float) {
            self.heldSeconds = heldSeconds
            self.capturedSeconds = capturedSeconds
            self.peakRms = peakRms
        }

        public var peakDb: Double { 20 * log10(max(Double(peakRms), 1e-10)) }
    }

    public enum Verdict: Equatable, Sendable {
        case transcribe
        /// The key was only tapped. Not an error, so the user is not told.
        case accidentalTap
        /// The key was held, but the microphone delivered almost nothing.
        case noAudio
        /// The microphone delivered only digital zeros.
        case noSignal
        /// Nothing was louder than the speech threshold.
        case tooQuiet
    }

    /// Below this there is not enough audio for a word.
    public static let minimumAudioSeconds = 0.2
    /// Real microphones have a noise floor far above this level.
    static let digitalSilenceRms: Float = 1e-7

    public var minimumHoldSeconds: Double
    public var speechThresholdDb: Double

    public init(minimumHoldSeconds: Double, speechThresholdDb: Double) {
        self.minimumHoldSeconds = minimumHoldSeconds
        self.speechThresholdDb = speechThresholdDb
    }

    /// The minimum talk time is compared with the hold, not with the audio, so a
    /// slow microphone start is not mistaken for an accidental tap.
    public func evaluate(_ metrics: Metrics) -> Verdict {
        if metrics.heldSeconds < minimumHoldSeconds { return .accidentalTap }
        if metrics.capturedSeconds < Self.minimumAudioSeconds { return .noAudio }
        if metrics.peakRms < Self.digitalSilenceRms { return .noSignal }
        if metrics.peakDb < speechThresholdDb { return .tooQuiet }
        return .transcribe
    }
}
