import Foundation
import AVFoundation
import CoreAudio
import Accelerate
import OkWhisprCore

/// Records the default microphone as 16 kHz mono Float32, the format the speech
/// models use.
///
/// It uses AVCaptureSession, not AVAudioEngine. With AirPods, an engine stops
/// itself when the headset switches to its microphone profile, and starting the
/// next one shortly afterwards takes seconds or fails. A capture session starts
/// in well under 100 ms, survives the switch, and delivers a constant format.
///
/// All session work runs on a private serial queue, because opening a microphone
/// can block and the caller is the event tap callback on the main thread.
/// Results are reported through `onEvent`.
final class AudioRecorder: @unchecked Sendable {

    struct Capture: Sendable {
        let samples: [Float]
        let sampleRate: Double
        /// RMS of the loudest 100 ms, linear. Used to skip silent captures.
        let peakRms: Float

        var durationSeconds: Double { Double(samples.count) / sampleRate }
    }

    enum Event: Sendable {
        /// The microphone is really on: the first audible signal arrived.
        case live(session: Int)
        case failed(session: Int, message: String)
        /// Audio stopped and could not be restored. The audio so far is kept
        /// and delivered by `finish`.
        case interrupted(session: Int)
        case finished(session: Int, capture: Capture)
    }

    enum RecorderError: Error, CustomStringConvertible {
        case noInput
        case cannotOpen(String)

        var description: String {
            switch self {
            case .noInput: return "No microphone input available"
            case .cannotOpen(let name): return "Cannot open the microphone \"\(name)\""
            }
        }
    }

    static let sampleRate = 16_000.0

    // MARK: Tuning

    /// Attempts to get audio (again) before a capture is given up.
    private static let maximumRestarts = 3
    private static let restartDelay: TimeInterval = 0.2
    /// A session that delivered audio for this long counts as working.
    private static let stableSessionTime: TimeInterval = 2.0
    /// No buffer for this long means that the session stopped silently.
    private static let stallTimeout: TimeInterval = 1.0
    private static let watchdogInterval: TimeInterval = 0.25
    /// How long to wait after the release for the audio up to the release.
    private static let postRollTimeout: TimeInterval = 0.25
    /// Bluetooth headsets report a latency of about 10 ms, but the audio arrives
    /// much later. Their timestamps cannot tell when the last word is complete,
    /// so the recording continues for this long after the release.
    private static let bluetoothPostRoll: TimeInterval = 0.25
    private static let postRollPollInterval: TimeInterval = 0.01

    // MARK: State

    /// Everything here is only touched on `queue`.
    private final class ActiveCapture {
        let session: Int
        let sink: CaptureSink
        var captureSession: AVCaptureSession?
        var observers: [NSObjectProtocol] = []
        var watchdog: DispatchSourceTimer?
        /// Identifies the current capture session, so late events are ignored.
        var generation = 0
        var startedAt: TimeInterval = 0
        var deviceUID: String?
        var isBluetooth = false
        /// Restarts since a session last ran for `stableSessionTime`.
        var restarts = 0
        var isFinishing = false
        var isInterrupted = false

        init(session: Int, sink: CaptureSink) {
            self.session = session
            self.sink = sink
        }
    }

    private let queue = DispatchQueue(label: "com.inceedo.okwhispr.recorder", qos: .userInitiated)
    private let onEvent: @Sendable (Event) -> Void
    private var active: ActiveCapture?

    private let abandonLock = NSLock()
    private var abandoned = false

    /// `onEvent` is called on a background queue.
    init(onEvent: @escaping @Sendable (Event) -> Void) {
        self.onEvent = onEvent
    }

    // MARK: Control

    /// Starts a capture. `onLevel` receives the RMS of every buffer.
    func start(session: Int, onLevel: (@Sendable (Float) -> Void)?) {
        let requestedAt = AudioClock.now
        queue.async { self.startCapture(session: session, requestedAt: requestedAt, onLevel: onLevel) }
    }

    /// Ends the capture and delivers it with `.finished`.
    func finish(session: Int) {
        let releasedAt = AudioClock.now
        queue.async { self.finishCapture(session: session, releasedAt: releasedAt) }
    }

    /// Ends the capture and drops the audio.
    func cancel(session: Int) {
        queue.async {
            guard let capture = self.active, capture.session == session else { return }
            self.tearDown(capture)
        }
    }

    /// Gives up a recorder whose queue is stuck in a system call. As soon as that
    /// call returns, the microphone is switched off and nothing is reported.
    func abandon() {
        abandonLock.withLock { abandoned = true }
        queue.async {
            if let capture = self.active { self.tearDown(capture) }
        }
    }

    /// Continues a running capture with the new default microphone.
    func inputDeviceChanged(defaultInputUID: String?) {
        queue.async {
            guard let capture = self.active, capture.captureSession != nil,
                  let defaultInputUID, defaultInputUID != capture.deviceUID else { return }
            // Not a failure: while AirPods connect, the default input can switch
            // back and forth several times.
            capture.restarts = 0
            self.restart(capture, reason: "default input changed")
        }
    }

    private var isAbandoned: Bool { abandonLock.withLock { abandoned } }

    private func report(_ event: Event) {
        guard !isAbandoned else { return }
        onEvent(event)
    }

    // MARK: Capture lifecycle (on `queue`)

    private func startCapture(session: Int, requestedAt: TimeInterval, onLevel: (@Sendable (Float) -> Void)?) {
        guard !isAbandoned else { return }
        if let previous = active { tearDown(previous) }

        let sink = CaptureSink(onLevel: onLevel) { [weak self] in
            let milliseconds = Int((AudioClock.now - requestedAt) * 1000)
            AppLogger.log("microphone live after \(milliseconds) ms")
            self?.report(.live(session: session))
        }
        let capture = ActiveCapture(session: session, sink: sink)
        active = capture

        do {
            try startSession(for: capture)
        } catch {
            AppLogger.error("microphone start failed: \(error)")
            restart(capture, reason: "start failed", failure: error)
        }
        if active === capture { startWatchdog(for: capture) }
    }

    private func finishCapture(session: Int, releasedAt: TimeInterval) {
        guard let capture = active, capture.session == session else { return }
        capture.isFinishing = true
        let recordUntil = releasedAt + (capture.isBluetooth ? Self.bluetoothPostRoll : 0)
        waitForLastBuffer(of: capture, recordUntil: recordUntil)
    }

    /// Audio arrives with a delay, above all over Bluetooth. Stopping at once
    /// would cut off the last syllable.
    private func waitForLastBuffer(of capture: ActiveCapture, recordUntil: TimeInterval) {
        guard active === capture else { return }
        let isCovered = capture.sink.lastBufferEnd >= recordUntil
        let timedOut = AudioClock.now >= recordUntil + Self.postRollTimeout
        guard capture.captureSession != nil, !isCovered, !timedOut else {
            deliver(capture)
            return
        }
        queue.asyncAfter(deadline: .now() + Self.postRollPollInterval) {
            self.waitForLastBuffer(of: capture, recordUntil: recordUntil)
        }
    }

    private func deliver(_ capture: ActiveCapture) {
        tearDown(capture)
        let result = capture.sink.close()
        AppLogger.log("recording finished: \(Int(result.durationSeconds * 1000)) ms")
        report(.finished(session: capture.session, capture: result))
    }

    // MARK: Capture session (on `queue`)

    private func startSession(for capture: ActiveCapture) throws {
        guard let device = Self.defaultMicrophone() else { throw RecorderError.noInput }
        capture.generation += 1
        capture.deviceUID = device.uniqueID
        capture.isBluetooth = Self.isBluetooth(device)

        let session = AVCaptureSession()
        let input = try AVCaptureDeviceInput(device: device)
        let output = AVCaptureAudioDataOutput()
        guard session.canAddInput(input), session.canAddOutput(output) else {
            throw RecorderError.cannotOpen(device.localizedName)
        }
        session.addInput(input)
        // The system converts sample rate, channels, and sample type.
        output.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: Self.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        session.addOutput(output)

        capture.captureSession = session
        observe(session, of: capture)
        capture.sink.attach(to: output, of: session)
        session.startRunning()
        capture.startedAt = AudioClock.now
        guard session.isRunning else { throw RecorderError.cannotOpen(device.localizedName) }
        AppLogger.log("recording started (device \(device.localizedName))")
    }

    /// Asks Core Audio for the default input, so the device is always the one
    /// that `AudioDeviceMonitor` reports.
    private static func defaultMicrophone() -> AVCaptureDevice? {
        AudioDeviceMonitor.currentDefaultInputUID().flatMap(AVCaptureDevice.init(uniqueID:))
            ?? AVCaptureDevice.default(for: .audio)
    }

    private static func isBluetooth(_ device: AVCaptureDevice) -> Bool {
        let transport = UInt32(bitPattern: device.transportType)
        return transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    private func observe(_ session: AVCaptureSession, of capture: ActiveCapture) {
        let captureNumber = capture.session
        let generation = capture.generation
        let center = NotificationCenter.default
        capture.observers = [
            center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) { [weak self] note in
                let error = note.userInfo?[AVCaptureSessionErrorKey] as? Error
                self?.sessionStopped(captureNumber, generation, reason: "runtime error: \(error?.localizedDescription ?? "unknown")")
            },
            center.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: nil, queue: nil) { [weak self] note in
                guard let uid = (note.object as? AVCaptureDevice)?.uniqueID else { return }
                self?.sessionStopped(captureNumber, generation, reason: "device disconnected", deviceUID: uid)
            },
        ]
    }

    /// Called on arbitrary threads. With `deviceUID`, only that device counts.
    private func sessionStopped(_ session: Int, _ generation: Int, reason: String, deviceUID: String? = nil) {
        queue.async {
            guard let capture = self.active, capture.session == session,
                  capture.generation == generation, capture.captureSession != nil,
                  deviceUID == nil || deviceUID == capture.deviceUID else { return }
            self.restart(capture, reason: reason)
        }
    }

    /// Replaces the capture session and continues the same capture.
    private func restart(_ capture: ActiveCapture, reason: String, failure: Error? = nil) {
        guard !capture.isInterrupted else { return }
        // Only a session that really worked earns new attempts. Otherwise a
        // device that stops after every start would be restarted forever.
        if capture.sink.hasAudioSinceAttach, AudioClock.now - capture.startedAt > Self.stableSessionTime {
            capture.restarts = 0
        }
        stopSession(of: capture)
        // The key is already released: deliver what there is.
        guard !capture.isFinishing else { return }

        var lastError = failure
        while capture.restarts < Self.maximumRestarts, !isAbandoned {
            capture.restarts += 1
            AppLogger.log("restarting the microphone (\(reason), attempt \(capture.restarts))")
            do {
                try startSession(for: capture)
                return
            } catch {
                AppLogger.error("microphone restart failed: \(error)")
                lastError = error
                stopSession(of: capture)
                Thread.sleep(forTimeInterval: Self.restartDelay)
            }
        }
        giveUp(capture, error: lastError)
    }

    private func giveUp(_ capture: ActiveCapture, error: Error?) {
        capture.isInterrupted = true
        if capture.sink.hasAudio {
            AppLogger.error("microphone lost during the recording")
            report(.interrupted(session: capture.session))
        } else {
            tearDown(capture)
            report(.failed(session: capture.session, message: "\(error ?? RecorderError.noInput)"))
        }
    }

    /// Detects a session that claims to run but delivers no buffers.
    private func startWatchdog(for capture: ActiveCapture) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.watchdogInterval, repeating: Self.watchdogInterval)
        timer.setEventHandler { [weak self, weak capture] in
            guard let self, let capture, self.active === capture,
                  capture.captureSession != nil, !capture.isFinishing else { return }
            let lastSign = max(capture.startedAt, capture.sink.lastBufferArrival)
            if AudioClock.now - lastSign > Self.stallTimeout {
                self.restart(capture, reason: "no audio for \(Self.stallTimeout) s")
            }
        }
        capture.watchdog = timer
        timer.resume()
    }

    private func stopSession(of capture: ActiveCapture) {
        capture.observers.forEach(NotificationCenter.default.removeObserver)
        capture.observers = []
        capture.sink.detach()
        capture.captureSession?.stopRunning()
        capture.captureSession = nil
    }

    private func tearDown(_ capture: ActiveCapture) {
        capture.watchdog?.cancel()
        capture.watchdog = nil
        stopSession(of: capture)
        if active === capture { active = nil }
    }
}

/// The host clock that audio timestamps are converted to, in seconds.
enum AudioClock {
    static var now: TimeInterval { CMClockGetTime(CMClockGetHostTimeClock()).seconds }
}

/// Collects the buffers of one capture. Buffers arrive on `deliveryQueue`; the
/// recorder reads the state from its own queue, so a lock protects it.
private final class CaptureSink: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {

    /// A muted microphone delivers only zeros. After this long it counts as on,
    /// and the capture gate explains the problem when the key is released.
    private static let maximumLeadingSilence: TimeInterval = 2.5

    private let deliveryQueue = DispatchQueue(label: "com.inceedo.okwhispr.audio-buffers", qos: .userInteractive)
    private let onLevel: (@Sendable (Float) -> Void)?
    private let onLive: @Sendable () -> Void

    private let lock = NSLock()
    private var samples: [Float] = []
    private var level = SpeechLevel(sampleRate: AudioRecorder.sampleRate)
    private var output: AVCaptureAudioDataOutput?
    private var clock: CMClock?
    private var isLive = false
    private var firstArrival: TimeInterval?
    private var arrival: TimeInterval = 0
    private var end: TimeInterval = 0
    private var receivedSinceAttach = false

    init(onLevel: (@Sendable (Float) -> Void)?, onLive: @escaping @Sendable () -> Void) {
        self.onLevel = onLevel
        self.onLive = onLive
    }

    var hasAudio: Bool { lock.withLock { !samples.isEmpty } }
    var hasAudioSinceAttach: Bool { lock.withLock { receivedSinceAttach } }
    /// When the newest captured audio was spoken.
    var lastBufferEnd: TimeInterval { lock.withLock { end } }
    /// When the newest buffer was delivered.
    var lastBufferArrival: TimeInterval { lock.withLock { arrival } }

    func attach(to output: AVCaptureAudioDataOutput, of session: AVCaptureSession) {
        lock.withLock {
            self.output = output
            clock = session.synchronizationClock
            receivedSinceAttach = false
        }
        output.setSampleBufferDelegate(self, queue: deliveryQueue)
    }

    /// Buffers that are still under way are ignored from now on.
    func detach() {
        let previous = lock.withLock {
            defer { output = nil }
            return output
        }
        previous?.setSampleBufferDelegate(nil, queue: nil)
    }

    func close() -> AudioRecorder.Capture {
        lock.withLock {
            AudioRecorder.Capture(samples: samples, sampleRate: AudioRecorder.sampleRate, peakRms: level.peakRms)
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        try? sampleBuffer.withAudioBufferList { list, _ in
            guard let buffer = list.first, let data = buffer.mData else { return }
            let count = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
            let chunk = UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: count)
            append(chunk, from: output, endTime: CMTimeAdd(sampleBuffer.presentationTimeStamp, sampleBuffer.duration))
        }
    }

    private func append(_ chunk: UnsafeBufferPointer<Float>, from source: AVCaptureOutput, endTime: CMTime) {
        guard let base = chunk.baseAddress, !chunk.isEmpty else { return }
        var rms: Float = 0
        vDSP_rmsqv(base, 1, &rms, vDSP_Length(chunk.count))

        let now = AudioClock.now
        var becameLive = false
        let isAccepted = lock.withLock {
            guard source === output else { return false }
            samples.append(contentsOf: chunk)
            level.append(chunk)
            receivedSinceAttach = true
            arrival = now
            end = hostSeconds(endTime) ?? now
            let first = firstArrival ?? now
            firstArrival = first
            if !isLive, rms > 0 || now - first > Self.maximumLeadingSilence {
                isLive = true
                becameLive = true
            }
            return true
        }
        guard isAccepted else { return }
        if becameLive { onLive() }
        onLevel?(rms)
    }

    /// Buffer times use the clock of the capture session.
    private func hostSeconds(_ time: CMTime) -> TimeInterval? {
        guard time.isNumeric else { return nil }
        let hostClock = CMClockGetHostTimeClock()
        let converted = clock.map { CMSyncConvertTime(time, from: $0, to: hostClock) } ?? time
        return converted.isNumeric ? converted.seconds : nil
    }
}
