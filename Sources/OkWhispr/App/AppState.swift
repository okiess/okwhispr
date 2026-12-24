import Foundation
import AVFoundation
import AppKit
import Combine
import OkWhisprCore

/// The app's orchestration layer. Owns the recorder, the current transcriber,
/// the hotkey, and the permission state. Everything is main-actor because the
/// hotkey callbacks arrive on the main run loop.
@MainActor
final class AppState: ObservableObject {

    enum Phase {
        case idle
        /// The key is held, but the microphone does not deliver audio yet.
        case starting
        case listening
        case transcribing
    }

    @Published var phase: Phase = .idle
    @Published var lastTranscript = ""
    @Published var errorMessage: String?
    @Published var isModelLoading = false
    @Published var modelProgress = 0.0
    @Published var micGranted = false
    @Published var accessibilityGranted = false
    @Published var inputMonitoringGranted = false
    @Published var currentEngine = TranscriptionEngine.cohere
    @Published var modelReady = false

    /// Short messages for the overlay when a dictation did not work.
    let overlayNotices = PassthroughSubject<String, Never>()

    /// Decides what happens next; `perform` carries it out.
    private var flow = DictationFlow()
    /// Replaced when it gets stuck in a system call.
    private lazy var recorder = makeRecorder()
    private var deviceMonitor: AudioDeviceMonitor?
    /// The finished recording that waits for its transcription.
    private var pendingCapture: AudioRecorder.Capture?
    /// Puts a space between dictations that directly follow each other.
    private var joiner = TranscriptJoiner()
    private var pressedAt: TimeInterval = 0
    private var transcriber: Transcriber?
    private var settings = SettingsStore.shared

    /// Watches Input Monitoring and re-creates the hotkey tap the moment the
    /// permission is granted, so the hotkey works without a relaunch.
    private var permissionWatcher: Timer?
    private var lastInputMonitoring = false

    /// Debounces hotkey recovery after an input device change. A Bluetooth
    /// reconnect (e.g. AirPods) can leave the CGEventTap as a "dead tap" that a
    /// plain re-enable cannot recover; only a re-creation does. The generation
    /// cancels a superseded flurry of device-change events so it does not spawn
    /// many timers.
    private var hotkeyRecoveryGeneration = 0

    /// How many times, and at what delays, the hotkey tap is re-created after a
    /// device change, to survive the Bluetooth stack's "delayed device
    /// availability". The later attempts catch a slow-settling connection.
    private static let hotkeyRecoveryDelays: [Double] = [0.5, 1.5, 3.0]

    /// Feeds the overlay's level meter from the audio thread.
    private static let levelHandler: @Sendable (Float) -> Void = { rms in
        DispatchQueue.main.async {
            MainActor.assumeIsolated { AudioLevelMeter.shared.push(rms: rms) }
        }
    }

    init() {
        refreshPermissions()
        lastInputMonitoring = Permissions.inputMonitoringGranted
        startPermissionWatcher()
        observeInputDeviceChanges()
        // Preload the chosen engine in the background so the first dictation
        // does not have to wait for a model download or warm-up.
        prepareEngine()
    }

    /// Tells the recorder about a new microphone and re-creates the hotkey tap,
    /// which can become a "dead tap" after a Bluetooth reconnect.
    private func observeInputDeviceChanges() {
        let monitor = AudioDeviceMonitor { [weak self] snapshot in
            Task { @MainActor [weak self] in
                self?.recorder.inputDeviceChanged(defaultInputUID: snapshot.defaultInputUID)
                self?.scheduleHotkeyRecovery()
            }
        }
        monitor.start()
        deviceMonitor = monitor
    }

    /// Debounced: each call supersedes the in-flight recovery sequence, then
    /// re-creates the tap at `hotkeyRecoveryDelays`. Only the latest flurry's
    /// attempts run.
    func scheduleHotkeyRecovery() {
        hotkeyRecoveryGeneration &+= 1
        let generation = hotkeyRecoveryGeneration
        for delay in Self.hotkeyRecoveryDelays {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, generation == self.hotkeyRecoveryGeneration else { return }
                AppLogger.log("input device changed; re-creating hotkey tap (attempt @\(delay)s)")
                GlobalHotkey.shared.reactivate()
            }
        }
    }

    // MARK: - Permissions

    func refreshPermissions() {
        micGranted = Permissions.microphoneStatus() == .authorized
        accessibilityGranted = Permissions.accessibilityGranted
        inputMonitoringGranted = Permissions.inputMonitoringGranted
    }

    func requestInputMonitoring() {
        Permissions.requestInputMonitoring()
        // Poll briefly so the menu reflects the change without a rebuild.
        for _ in 0..<40 {
            Task {
                try? await Task.sleep(nanoseconds: 500_000_000)
                refreshPermissions()
            }
        }
    }

    /// Self-heal after a signing change: clear the app's own TCC entries, then
    /// re-request Input Monitoring + Accessibility so the user can re-grant.
    /// The permission watcher re-creates the hotkey tap once Input Monitoring
    /// flips on, so no relaunch is needed.
    func resetPermissions() {
        Task {
            await Permissions.resetAll()
            requestInputMonitoring()
            Permissions.requestAccessibility()
            Permissions.openAccessibilitySettings()
        }
    }

    /// Polls Input Monitoring every second. When it flips to granted while we
    /// are running, the hotkey tap is re-created: it was created before the
    /// grant and never starts receiving events on its own, so the permission
    /// would otherwise only take effect after a relaunch.
    private func startPermissionWatcher() {
        permissionWatcher = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.pollPermissions() }
        }
    }

    private func pollPermissions() {
        let granted = Permissions.inputMonitoringGranted
        if granted && !lastInputMonitoring {
            AppLogger.log("Input Monitoring granted; re-creating hotkey tap")
            GlobalHotkey.shared.reactivate()
        }
        lastInputMonitoring = granted
        if granted != inputMonitoringGranted {
            inputMonitoringGranted = granted
        }
    }

    func requestMicPermission() {
        Task {
            let granted = await Permissions.requestMicrophone()
            refreshPermissions()
            errorMessage = granted ? nil : L.errMicNotGranted
            if !granted { overlayNotices.send(L.errMicRequired) }
        }
    }

    func openAccessibility() {
        Permissions.openAccessibilitySettings()
        // Poll briefly so the menu bar reflects the change without a rebuild.
        for _ in 0..<40 {
            Task {
                try? await Task.sleep(nanoseconds: 500_000_000)
                refreshPermissions()
            }
        }
    }

    // MARK: - Engine lifecycle

    /// Loads the selected engine (downloads the model on first use).
    func prepareEngine() {
        currentEngine = settings.engine
        let t = TranscriberRegistry.make(
            engine: settings.engine,
            variant: settings.variant,
            language: settings.language)
        // Wire the first-time download progress into the UI.
        // Only update the progress while a load is running: a late tick that
        // arrives after the load finished must not flip the UI back to loading.
        let progressHandler: (Double) -> Void = { [weak self] p in
            Task { @MainActor in
                guard let self, self.isModelLoading else { return }
                self.modelProgress = p
            }
        }
        if let cohere = t as? CohereTranscriber {
            cohere.onProgress = progressHandler
        } else if let apple = t as? AppleOnDeviceTranscriber {
            apple.onProgress = progressHandler
        }
        transcriber = t
        Task {
            isModelLoading = true
            modelProgress = 0
            do {
                try await t.ensureLoaded(language: settings.language)
                modelReady = true
            } catch {
                AppLogger.error("engine prepare failed: \(error)")
                errorMessage = L.errModelLoad("\(error)")
                modelReady = false
            }
            isModelLoading = false
            modelProgress = t.isLoaded ? 1.0 : 0
        }
    }

    /// Switches engine / variant / language and reloads the engine.
    func applySettings() {
        settings = SettingsStore.shared
        prepareEngine()
    }

    // MARK: - Model cache management

    /// Re-reads the downloaded model list from disk for the Settings UI.
    func refreshModels() {
        Task { await ModelStorage.shared.refresh() }
    }

    /// Moves the given model directories to the Trash. When the currently loaded
    /// model is among them, the in-memory reference is dropped so the next
    /// dictation re-downloads a fresh copy instead of using a deleted file.
    func deleteModels(_ infos: [ModelInfo]) {
        guard !infos.isEmpty else { return }
        let activeVariant = settings.variant
        Task { @MainActor [weak self] in
            guard let self else { return }
            let activeWasDeleted = infos.contains { $0.variant == activeVariant }
            do {
                try await ModelStorage.shared.trash(infos)
            } catch {
                AppLogger.error("model delete failed: \(error)")
                self.errorMessage = L.errModelDelete("\(error)")
            }
            if activeWasDeleted {
                self.dropLoadedModel()
            }
            await ModelStorage.shared.refresh()
        }
    }

    /// Discards the loaded model and rebuilds a fresh (unloaded) transcriber, so
    /// the next dictation loads from disk again. Does not re-download on its own.
    func dropLoadedModel() {
        transcriber = TranscriberRegistry.make(
            engine: settings.engine, variant: settings.variant, language: settings.language)
        modelReady = false
        isModelLoading = false
        modelProgress = 0
        errorMessage = nil
    }

    // MARK: - Recording pipeline

    /// Called on hotkey key-down. Returns at once; the recorder works on its own
    /// queue.
    func beginRecording() {
        guard flow.state == .idle else {
            AppLogger.log("key press ignored: still busy with the previous dictation")
            return
        }
        refreshPermissions()
        guard micGranted else {
            errorMessage = L.errMicRequired
            requestMicPermission()
            return
        }
        errorMessage = nil
        lastTranscript = ""
        pressedAt = AudioClock.now
        send(.press(at: pressedAt))
    }

    /// Called on hotkey key-up. Stops capture, transcribes, and injects text.
    func endRecording() {
        send(.release(at: AudioClock.now))
    }

    /// Stops an in-progress capture without transcribing.
    func cancelRecording() {
        send(.cancel)
    }

    /// The user pressed a key other than the hotkey.
    func userTyped() {
        joiner.userTyped()
    }

    /// Manual record toggle (used by the menu bar button) for users who prefer
    /// to click. Press once to start, again to stop.
    func toggleRecording() {
        switch phase {
        case .idle:
            beginRecording()
        case .starting, .listening:
            endRecording()
        case .transcribing:
            break
        }
    }

    /// Recorder events arrive on a background queue.
    private func makeRecorder() -> AudioRecorder {
        AudioRecorder { [weak self] event in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.handleRecorderEvent(event) }
            }
        }
    }

    private func handleRecorderEvent(_ event: AudioRecorder.Event) {
        switch event {
        case .live(let session):
            send(.recorderLive(session))
        case .failed(let session, let message):
            send(.recorderFailed(session, message))
        case .interrupted(let session):
            send(.recorderInterrupted(session, at: AudioClock.now))
        case .finished(let session, let capture):
            guard flow.state == .finishing(session) else { return }
            pendingCapture = capture
            send(.captureFinished(
                session, capturedSeconds: capture.durationSeconds, peakRms: capture.peakRms,
                gate: CaptureGate(
                    minimumHoldSeconds: Double(settings.silenceGuardMs) / 1000,
                    speechThresholdDb: settings.speechThresholdDb)))
        }
    }

    private func send(_ event: DictationFlow.Event) {
        let effects = flow.handle(event)
        updatePhase()
        effects.forEach(perform)
    }

    private func updatePhase() {
        let newPhase: Phase
        switch flow.state {
        case .idle: newPhase = .idle
        case .starting: newPhase = .starting
        case .listening: newPhase = .listening
        case .finishing, .transcribing: newPhase = .transcribing
        }
        if phase != newPhase { phase = newPhase }
    }

    private func perform(_ effect: DictationFlow.Effect) {
        switch effect {
        case .startRecorder(let session):
            // Only meter the level when the overlay shows it.
            recorder.start(session: session, onLevel: settings.showOverlay ? Self.levelHandler : nil)
            send(.startDeadline(session), after: DictationFlow.startTimeout)
            DispatchQueue.main.asyncAfter(deadline: .now() + DictationFlow.maximumDuration) { [weak self] in
                self?.send(.maximumDurationReached(session, at: AudioClock.now))
            }

        case .finishRecorder(let session):
            recorder.finish(session: session)
            send(.finishDeadline(session), after: DictationFlow.finishTimeout)

        case .cancelRecorder(let session):
            recorder.cancel(session: session)

        case .abandonRecorder:
            AppLogger.error("the microphone does not respond; replacing the recorder")
            recorder.abandon()
            recorder = makeRecorder()

        case .transcribe(let session):
            transcribe(session: session)

        case .discard(let verdict, let metrics):
            pendingCapture = nil
            AppLogger.log(String(
                format: "discarded capture: %@ (held %.2f s, captured %.2f s, peak %.1f dBFS)",
                "\(verdict)", metrics.heldSeconds, metrics.capturedSeconds, metrics.peakDb))

        case .notify(let notice):
            show(notice)
        }
    }

    private func send(_ event: DictationFlow.Event, after seconds: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            self?.send(event)
        }
    }

    private func show(_ notice: DictationNotice) {
        AppLogger.log("notice: \(notice)")
        errorMessage = L.notice(notice)
        overlayNotices.send(L.shortNotice(notice))
    }

    private func transcribe(session: DictationFlow.Session) {
        guard let capture = pendingCapture else { return }
        pendingCapture = nil
        let language = settings.language
        let autoPaste = settings.pasteAfter
        let transcriber = self.transcriber

        Task {
            do {
                guard let transcriber else {
                    throw TranscriberError.unavailable("No transcription engine is configured.")
                }
                // If the background preload has not finished, wait for it here.
                if !transcriber.isLoaded {
                    try await transcriber.ensureLoaded(language: language)
                }
                let text = try await transcriber.transcribe(
                    capture.samples, sampleRate: Int(capture.sampleRate.rounded()), language: language)
                lastTranscript = text
                modelReady = true
                if text.isEmpty {
                    AppLogger.log("empty transcript; nothing to inject")
                } else {
                    insert(text, language: language, autoPaste: autoPaste)
                }
                send(.transcriptionFinished(session, error: nil))
            } catch {
                AppLogger.error("transcription failed: \(error)")
                send(.transcriptionFinished(session, error: "\(error)"))
            }
        }
    }

    private func insert(_ text: String, language: String, autoPaste: Bool) {
        // Without auto-paste the user decides where the text goes.
        guard autoPaste, Permissions.accessibilityGranted else {
            TextInjector.inject(text, autoPaste: autoPaste)
            return
        }
        let app = NSWorkspace.shared.frontmostApplication?.processIdentifier
        TextInjector.inject(
            joiner.textToInsert(text, app: app, language: language, pressedAt: pressedAt), autoPaste: true)
        joiner.didInsert(into: app, at: AudioClock.now)
    }
}
