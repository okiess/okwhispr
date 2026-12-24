import Foundation

/// Hidden self-test for the recorder. It records several short captures and
/// prints how long the microphone needed and how much audio arrived. The audio
/// is neither saved nor transcribed.
///
///   OkWhispr --record-selftest [--count 5] [--seconds 1.0] [--gap 0]
///
/// The microphone permission is that of the launching app (the terminal).
enum RecordSelftest {

    /// Audio may be missing for this long: a Studio Display microphone alone needs
    /// about 500 ms to start.
    private static let allowedGapSeconds = 0.75

    static func launchIfRequested(_ arguments: [String]) -> Bool {
        guard arguments.contains("--record-selftest") else { return false }
        let count = Int(value(arguments, after: "--count") ?? "") ?? 5
        let seconds = Double(value(arguments, after: "--seconds") ?? "") ?? 1.0
        let gap = Double(value(arguments, after: "--gap") ?? "") ?? 0
        Task {
            guard await Permissions.requestMicrophone() else {
                print("Record self-test FAILED: no microphone permission.")
                exit(1)
            }
            exit(await run(count: count, seconds: seconds, gap: gap) ? 0 : 1)
        }
        return true
    }

    private static func run(count: Int, seconds: Double, gap: Double) async -> Bool {
        let (events, continuation) = AsyncStream<AudioRecorder.Event>.makeStream()
        let recorder = AudioRecorder { continuation.yield($0) }
        var iterator = events.makeAsyncIterator()
        var passed = 0

        print("input: \(AudioDeviceMonitor.currentDefaultInputName() ?? "none")")
        for session in 1...max(count, 1) {
            if session > 1 { try? await Task.sleep(nanoseconds: UInt64(gap * 1_000_000_000)) }
            let pressedAt = AudioClock.now
            var liveAfter: Double?
            recorder.start(session: session, onLevel: nil)
            Task {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                recorder.finish(session: session)
            }

            waiting: while let event = await iterator.next() {
                switch event {
                case .live(session):
                    liveAfter = AudioClock.now - pressedAt
                case .interrupted(session):
                    print("#\(session) interrupted")
                case .failed(session, let message):
                    print("#\(session) FAILED: \(message)")
                    break waiting
                case .finished(session, let capture):
                    let releasedAt = pressedAt + seconds
                    let isComplete = capture.durationSeconds >= seconds - allowedGapSeconds
                    if isComplete { passed += 1 }
                    print(String(
                        format: "#%d %@ live after %.0f ms, captured %.2f of %.2f s, peak %.1f dBFS, delivered %.0f ms after release",
                        session, isComplete ? "ok" : "INCOMPLETE", (liveAfter ?? -1) * 1000,
                        capture.durationSeconds, seconds,
                        20 * log10(max(Double(capture.peakRms), 1e-10)), (AudioClock.now - releasedAt) * 1000))
                    break waiting
                default:
                    break
                }
            }
        }
        print("Record self-test \(passed == count ? "PASSED" : "FAILED"): \(passed) of \(count) complete.")
        return passed == count
    }

    private static func value(_ arguments: [String], after flag: String) -> String? {
        guard let index = arguments.firstIndex(of: flag), arguments.count > index + 1 else { return nil }
        return arguments[index + 1]
    }
}
