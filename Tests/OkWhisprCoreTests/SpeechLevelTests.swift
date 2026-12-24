import Testing
@testable import OkWhisprCore

@Suite struct SpeechLevelTests {

    private func peak(of samples: [Float], chunk: Int) -> Float {
        var level = SpeechLevel(sampleRate: 16_000)
        for start in stride(from: 0, to: samples.count, by: chunk) {
            Array(samples[start..<min(start + chunk, samples.count)]).withUnsafeBufferPointer { level.append($0) }
        }
        return level.peakRms
    }

    @Test func nothingIsSilent() {
        #expect(SpeechLevel(sampleRate: 16_000).peakRms == 0)
    }

    @Test func constantSignalHasItsOwnLevel() {
        #expect(abs(peak(of: [Float](repeating: 0.5, count: 4800), chunk: 320) - 0.5) < 0.001)
    }

    @Test func loudPartSurvivesSilence() {
        let samples = [Float](repeating: 0, count: 3200) + [Float](repeating: 0.2, count: 3200)
            + [Float](repeating: 0, count: 3200)
        #expect(abs(peak(of: samples, chunk: 320) - 0.2) < 0.001)
    }

    @Test func resultDoesNotDependOnTheBufferSize() {
        let samples = (0..<8000).map { Float(($0 * 37) % 200) / 1000 }
        #expect(peak(of: samples, chunk: 320) == peak(of: samples, chunk: 1601))
    }

    @Test func shortClickIsAveragedOverTheWindow() {
        var samples = [Float](repeating: 0, count: 1600)
        for index in 0..<16 { samples[index] = 0.05 }
        #expect(peak(of: samples, chunk: 320) < 0.01)
    }

    @Test func captureShorterThanOneWindowIsMeasured() {
        #expect(abs(peak(of: [Float](repeating: 0.3, count: 160), chunk: 160) - 0.3) < 0.001)
    }
}
