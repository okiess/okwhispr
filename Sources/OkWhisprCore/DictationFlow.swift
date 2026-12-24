import Foundation

/// Why a dictation produced no (or only a partial) transcript.
public enum DictationNotice: Equatable, Sendable {
    case noAudio
    case noSignal
    case tooQuiet
    case microphoneTimeout
    case interrupted
    case startFailed(String)
    case transcriptionFailed(String)
}

/// The dictation sequence from key press to transcript, without side effects.
///
/// Every recording has a session number. Events that belong to an older session
/// are ignored, so a recorder that answers late cannot disturb a new dictation.
public struct DictationFlow: Sendable {

    public typealias Session = Int

    public enum State: Equatable, Sendable {
        case idle
        /// The recorder was asked to start; no audio has arrived yet.
        case starting(Session)
        case listening(Session)
        /// The key was released; the recorder is delivering the last audio.
        case finishing(Session)
        case transcribing(Session)
    }

    public enum Event: Equatable, Sendable {
        case press(at: Double)
        case release(at: Double)
        /// The hold turned out to be a shortcut.
        case cancel
        /// The first audio buffer arrived.
        case recorderLive(Session)
        case recorderFailed(Session, String)
        /// The microphone was lost during the capture and could not be restored.
        case recorderInterrupted(Session, at: Double)
        case captureFinished(Session, capturedSeconds: Double, peakRms: Float, gate: CaptureGate)
        case transcriptionFinished(Session, error: String?)
        case startDeadline(Session)
        case finishDeadline(Session)
        case maximumDurationReached(Session, at: Double)
    }

    public enum Effect: Equatable, Sendable {
        case startRecorder(Session)
        case finishRecorder(Session)
        case cancelRecorder(Session)
        /// The recorder does not answer: replace it with a new one.
        case abandonRecorder
        case transcribe(Session)
        case discard(CaptureGate.Verdict, CaptureGate.Metrics)
        case notify(DictationNotice)
    }

    /// The microphone must deliver audio within this time.
    public static let startTimeout = 5.0
    /// The recorder must hand over the capture within this time.
    public static let finishTimeout = 5.0
    /// Safety net so the microphone never stays on unnoticed.
    public static let maximumDuration = 300.0

    public private(set) var state: State = .idle
    private var lastSession: Session = 0
    private var pressedAt = 0.0
    private var releasedAt = 0.0
    private var wasInterrupted = false

    public init() {}

    public mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case .press(let time):
            return press(at: time)

        case .release(let time):
            guard let session = capturingSession else { return [] }
            return finish(session, at: time)

        case .maximumDurationReached(let session, let time):
            guard capturingSession == session else { return [] }
            return finish(session, at: time)

        case .cancel:
            guard let session = capturingSession else { return [] }
            state = .idle
            return [.cancelRecorder(session)]

        case .recorderLive(let session):
            if state == .starting(session) { state = .listening(session) }
            return []

        case .recorderFailed(let session, let message):
            guard capturingSession == session || state == .finishing(session) else { return [] }
            state = .idle
            return [.notify(.startFailed(message))]

        case .recorderInterrupted(let session, let time):
            guard capturingSession == session else { return [] }
            wasInterrupted = true
            return finish(session, at: time)

        case .captureFinished(let session, let captured, let peak, let gate):
            guard state == .finishing(session) else { return [] }
            let metrics = CaptureGate.Metrics(
                heldSeconds: releasedAt - pressedAt, capturedSeconds: captured, peakRms: peak)
            return evaluate(metrics, gate: gate, session: session)

        case .transcriptionFinished(let session, let error):
            guard state == .transcribing(session) else { return [] }
            state = .idle
            if let error { return [.notify(.transcriptionFailed(error))] }
            return wasInterrupted ? [.notify(.interrupted)] : []

        case .startDeadline(let session):
            guard state == .starting(session) else { return [] }
            return abandon()

        case .finishDeadline(let session):
            guard state == .finishing(session) else { return [] }
            return abandon()
        }
    }

    /// The session whose key is still held, if any.
    private var capturingSession: Session? {
        switch state {
        case .starting(let session), .listening(let session): return session
        case .idle, .finishing, .transcribing: return nil
        }
    }

    private mutating func press(at time: Double) -> [Effect] {
        guard state == .idle else { return [] }
        lastSession += 1
        pressedAt = time
        wasInterrupted = false
        state = .starting(lastSession)
        return [.startRecorder(lastSession)]
    }

    private mutating func finish(_ session: Session, at time: Double) -> [Effect] {
        releasedAt = time
        state = .finishing(session)
        return [.finishRecorder(session)]
    }

    private mutating func abandon() -> [Effect] {
        state = .idle
        return [.abandonRecorder, .notify(.microphoneTimeout)]
    }

    private mutating func evaluate(
        _ metrics: CaptureGate.Metrics, gate: CaptureGate, session: Session
    ) -> [Effect] {
        let verdict = gate.evaluate(metrics)
        if verdict == .transcribe {
            state = .transcribing(session)
            return [.transcribe(session)]
        }
        state = .idle
        var effects: [Effect] = [.discard(verdict, metrics)]
        if wasInterrupted {
            effects.append(.notify(.interrupted))
        } else if let notice = Self.notice(for: verdict) {
            effects.append(.notify(notice))
        }
        return effects
    }

    private static func notice(for verdict: CaptureGate.Verdict) -> DictationNotice? {
        switch verdict {
        case .transcribe, .accidentalTap: return nil
        case .noAudio: return .noAudio
        case .noSignal: return .noSignal
        case .tooQuiet: return .tooQuiet
        }
    }
}
