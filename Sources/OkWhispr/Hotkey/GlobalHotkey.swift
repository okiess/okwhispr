import Foundation
import CoreGraphics
import OkWhisprCore

/// A global hold-to-talk hotkey.
///
/// The preferred shortcut is "hold the right Command key", which maps cleanly
/// onto a key-down / key-up pair:
///   - modifier down -> start recording
///   - modifier up   -> stop and transcribe
///
/// IMPORTANT: Carbon's RegisterEventHotKey / kEventHotKeyPressed does NOT deliver
/// a bare modifier-key press. A lone modifier produces no character key event for
/// the hotkey manager to match, so the callback never fires even though
/// RegisterEventHotKey returns noErr. We therefore use a session-level
/// CGEventTap on the flags-changed stream, which is the correct mechanism for
/// "hold a modifier to talk".
///
/// The tap only observes (it never swallows the modifier, so ⌘ keeps working
/// everywhere else) and re-enables itself when the system disables it during a
/// busy main thread (e.g. while transcribing).
final class GlobalHotkey {
    static let shared = GlobalHotkey()

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var healthTimer: Timer?

    /// Emits the "Input Monitoring not granted" log once, not every tick.
    private var warnedMissingPermission = false
    /// Throttles the re-enable log to at most once per 15s during busy periods.
    private var lastReenableLog = Date.distantPast

    /// The modifier key to react to (right Command or fn).
    private var activeOption: HotkeyOption = .rightCommand
    /// Knows whether the key is held. Survives a re-creation of the tap.
    private var machine = HotkeyStateMachine(key: .rightCommand)

    /// Compares the held state with the physical key while the key is held.
    private var holdTimer: Timer?
    private static let holdCheckInterval: TimeInterval = 0.5
    /// A tap re-creation was requested during a hold and waits for the release.
    private var reactivationPending = false

    /// How long to wait before logging a repeated tap re-enable, so a busy main
    /// thread (e.g. during transcription) does not flood the log.
    private static let reenableLogInterval: TimeInterval = 15

    /// Called on the main thread when the key goes down.
    var onStart: (() -> Void)?
    /// Called on the main thread when the key goes up.
    var onStop: (() -> Void)?
    /// Called on the main thread when another key is pressed while the hotkey
    /// is held (a shortcut such as fn+Left or right-Cmd+C, not a dictation).
    /// The matching key-up then does not fire `onStop`.
    var onCancel: (() -> Void)?
    /// Called on the main thread when the user presses any key other than the
    /// hotkey. It does not say which key.
    var onOtherKey: (() -> Void)?

    /// Counts tap re-creations so a device-change recovery is diagnosable in the log.
    private var reactivationCount = 0

    private init() {}

    /// Registers the tap for the given hold-to-talk modifier key. Calling it
    /// again (e.g. after the user picks another key) re-creates the tap.
    func register(option: HotkeyOption) {
        stopHoldCheck()
        activeOption = option
        machine = HotkeyStateMachine(key: option.key)
        createTap()
    }

    private func createTap() {
        unregister()
        reactivationPending = false
        warnedMissingPermission = false
        lastReenableLog = .distantPast

        // flagsChanged drives hold / release; keyDown detects a shortcut typed
        // while the modifier is held, so it can cancel the capture.
        let mask = CGEventMask(1 << CGEventType.flagsChanged.rawValue)
            | CGEventMask(1 << CGEventType.keyDown.rawValue)
        // userInfo points at this singleton so the C callback can reach it.
        let userInfo = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: eventTapCallback,
            userInfo: userInfo
        ) else {
            AppLogger.error("CGEvent.tapCreate failed — Accessibility permission may be missing")
            return
        }

        eventTap = tap
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        startHealthCheck()

        AppLogger.log("global hotkey tap registered (key=\(activeOption.rawValue), inputMonitoring=\(Permissions.inputMonitoringGranted))")
    }

    // A health check that keeps the tap alive. macOS disables a tap when the
    // main run loop is busy (e.g. transcribing) or after a code-sign change
    // (the "silent disable race"), and a re-enable done inside the callback can
    // be swallowed. Polling every couple of seconds and re-enabling a disabled
    // tap is the robust backstop so hold-to-talk survives long transcriptions.
    private func startHealthCheck() {
        healthTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.checkTapEnabled()
        }
        healthTimer?.tolerance = 0.5
    }

    private func checkTapEnabled() {
        guard let tap = eventTap else { return }
        // Without Input Monitoring the tap can never receive events, so do not
        // spin re-enabling it. The AppState watcher re-creates the tap the moment
        // the permission is granted; just report the cause once.
        if !Permissions.inputMonitoringGranted {
            if !warnedMissingPermission {
                AppLogger.log("hotkey tap disabled: Input Monitoring not granted yet; it will activate when granted")
                warnedMissingPermission = true
            }
            return
        }
        warnedMissingPermission = false
        guard !CGEvent.tapIsEnabled(tap: tap) else { return }
        if lastReenableLog.timeIntervalSinceNow < -Self.reenableLogInterval {
            AppLogger.log("tap was disabled, re-enabling (health check)")
            lastReenableLog = Date()
        }
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    /// Re-enables the tap after the system disabled it (called from the C
    /// callback on tap-disabled events, when the main thread was busy).
    private func reenableTap() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: true)
        }
    }

    /// Re-creates the tap using the last-registered key. Called when Input
    /// Monitoring is granted while the app is already running, because a tap
    /// created before the grant never starts receiving events, and after an
    /// input device change (e.g. AirPods), when a Bluetooth reconnect can leave
    /// the tap as a "dead tap" that only a re-creation recovers. createTap() runs
    /// unregister() first, so this is a clean, idempotent re-creation.
    ///
    /// While the key is held it waits for the release, because an event that
    /// falls into the gap between the old and the new tap would be lost.
    func reactivate() {
        guard !machine.isHeld else {
            reactivationPending = true
            return
        }
        reactivationCount &+= 1
        createTap()
        let enabled = eventTap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false
        AppLogger.log("hotkey tap re-created (#\(reactivationCount)), enabled=\(enabled)")
    }

    func unregister() {
        healthTimer?.invalidate()
        healthTimer = nil
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        runLoopSource = nil
        eventTap = nil
    }

    // MARK: - Events

    /// Handles one event from the tap. Runs on the main thread and must return
    /// quickly, or macOS disables the tap.
    fileprivate func handle(type: CGEventType, event: CGEvent) {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            AppLogger.log("tap DISABLED by \(type == .tapDisabledByTimeout ? "timeout" : "userInput"), re-enabling")
            reenableTap()
        case .flagsChanged:
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            perform(machine.flagsChanged(keyCode: keyCode, flags: event.flags.rawValue))
        case .keyDown:
            // The app's own Cmd-V is not something the user typed.
            guard event.getIntegerValueField(.eventSourceUnixProcessID) != Int64(getpid()) else { return }
            onOtherKey?()
            perform(machine.otherKeyDown())
        default:
            break
        }
    }

    private func perform(_ action: HotkeyStateMachine.Action?) {
        if let action {
            AppLogger.log("hotkey \(activeOption.rawValue): \(action)")
            switch action {
            case .start: onStart?()
            case .stop: onStop?()
            case .cancel: onCancel?()
            }
        }
        // The release of a cancelled hold yields no action, so this depends on
        // the state and not on the action.
        if machine.isHeld {
            startHoldCheck()
        } else {
            stopHoldCheck()
            if reactivationPending { scheduleReactivation() }
        }
    }

    /// Not done at once: this can run inside the callback of the tap itself.
    private func scheduleReactivation() {
        reactivationPending = false
        DispatchQueue.main.async { self.reactivate() }
    }

    private func startHoldCheck() {
        guard holdTimer == nil else { return }
        checkPhysicalKey()
        let timer = Timer(timeInterval: Self.holdCheckInterval, repeats: true) { [weak self] _ in
            self?.checkPhysicalKey()
        }
        // Common modes, so it also runs while a menu is open.
        RunLoop.main.add(timer, forMode: .common)
        holdTimer = timer
    }

    private func stopHoldCheck() {
        holdTimer?.invalidate()
        holdTimer = nil
    }

    private func checkPhysicalKey() {
        guard let action = machine.reconcile(physicallyDown: activeOption.isPhysicallyDown) else {
            if !machine.isHeld { perform(nil) }
            return
        }
        AppLogger.log("the release of the hotkey was missed; recovered")
        perform(action)
    }
}

// The C-compatible callback. It is a global value (no captures) so it can be
// handed to CGEvent.tapCreate. The event is passed on untouched, so the modifier
// keeps working system-wide.
private let eventTapCallback: CGEventTapCallBack = { _, type, event, userInfo in
    if let userInfo {
        Unmanaged<GlobalHotkey>.fromOpaque(userInfo).takeUnretainedValue().handle(type: type, event: event)
    }
    return Unmanaged.passUnretained(event)
}
