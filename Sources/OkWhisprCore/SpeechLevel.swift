import Foundation

/// Tracks the loudest 100 ms of a capture.
///
/// The window is fixed, so the speech threshold does not depend on the buffer
/// size of the audio API. A window that is much shorter would let a single key
/// click count as speech.
public struct SpeechLevel: Sendable {

    private let windowSamples: Int
    private var squareSum: Float = 0
    private var count = 0
    private var fullWindowPeak: Float = 0

    public init(sampleRate: Double) {
        windowSamples = max(1, Int(sampleRate / 10))
    }

    /// Highest RMS of any window so far, linear. A capture shorter than one
    /// window is measured as a whole.
    public var peakRms: Float {
        if fullWindowPeak > 0 || count == 0 { return fullWindowPeak }
        return (squareSum / Float(count)).squareRoot()
    }

    public mutating func append(_ samples: UnsafeBufferPointer<Float>) {
        for sample in samples {
            squareSum += sample * sample
            count += 1
            if count == windowSamples {
                fullWindowPeak = max(fullWindowPeak, (squareSum / Float(count)).squareRoot())
                squareSum = 0
                count = 0
            }
        }
    }
}
