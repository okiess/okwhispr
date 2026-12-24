import AppKit
import Combine

/// A robust menu-bar status item built with AppKit (not SwiftUI MenuBarExtra).
/// A manual NSStatusItem keeps the process alive reliably in every login session
/// and gives predictable, battle-tested behavior for a menu-bar utility.
///
/// The menu is rebuilt every time it opens (NSMenuDelegate) so its status line
/// reflects the current phase.
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {

    private let statusItem: NSStatusItem
    private let appState: AppState
    private let settings = SettingsStore.shared
    private var cancellable: AnyCancellable?
    private var shownSymbol: String?

    init(appState: AppState) {
        self.appState = appState
        // A variable-length item so it never overflows the menu bar.
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        configureButton()
        buildMenu()

        // Rebuild the icon whenever the phase or model state changes.
        cancellable = appState.objectWillChange.sink { [weak self] in
            Task { @MainActor [weak self] in self?.updateIcon() }
        }
    }

    // MARK: - Button / icon

    private func configureButton() {
        guard let button = statusItem.button else { return }
        button.imagePosition = .imageLeading
        updateIcon()
    }

    /// Only touches the button when something changed. Every assignment redraws
    /// the item on all displays.
    private func updateIcon() {
        guard let button = statusItem.button else { return }
        if symbol != shownSymbol,
           let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "OkWhispr") {
            image.isTemplate = true
            button.image = image
            shownSymbol = symbol
        }
        if button.toolTip != tooltip { button.toolTip = tooltip }
    }

    private var symbol: String {
        switch appState.phase {
        case .idle: return isModelReady ? "mic" : "arrow.down.circle"
        case .starting, .listening: return "mic.fill"
        case .transcribing: return "waveform"
        }
    }

    private var isModelReady: Bool {
        appState.modelStatus == .ready || appState.modelStatus == .unloaded
    }

    private var tooltip: String {
        switch appState.phase {
        case .idle:
            switch appState.modelStatus {
            case .ready, .unloaded: return L.tooltipReady
            case .loading: return L.tooltipPreparing
            case .notDownloaded, .failed: return L.modelStatus(appState.modelStatus)
            }
        case .starting:
            return L.statusStarting
        case .listening:
            return L.tooltipListening
        case .transcribing:
            return L.tooltipTranscribing
        }
    }

    // MARK: - Menu (rebuilt on open)

    private func buildMenu() {
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        updateIcon()

        // Status line.
        let statusItem = NSMenuItem(title: statusLine, action: nil, keyEquivalent: "")
        statusItem.isEnabled = false
        menu.addItem(statusItem)

        // Toggle recording.
        let toggle = NSMenuItem(title: toggleTitle, action: #selector(toggleRecording),
                                keyEquivalent: "")
        toggle.target = self
        toggle.isEnabled = appState.phase != .transcribing
        menu.addItem(toggle)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: L.menuSettings, action: #selector(openSettings),
                                  keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let login = NSMenuItem(title: L.menuLaunchAtLogin,
                               action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        login.target = self
        login.state = settings.launchAtLogin ? .on : .off
        menu.addItem(login)

        // Self-heal after a signing change: clear a stale TCC entry and
        // re-request the permissions. Shown when a permission is missing, which
        // includes the stale-signature case (the check returns false then too).
        if !appState.inputMonitoringGranted || !appState.accessibilityGranted || !appState.micGranted {
            let reset = NSMenuItem(title: L.menuResetPermissions,
                                   action: #selector(resetPermissionsAction), keyEquivalent: "")
            reset.target = self
            menu.addItem(reset)
        }

        menu.addItem(.separator())

        let quit = NSMenuItem(title: L.menuQuit, action: #selector(quit),
                              keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    private var statusLine: String {
        if let error = appState.errorMessage {
            return L.statusError(error)
        }
        if !appState.inputMonitoringGranted {
            return L.statusInputMonitoring
        }
        switch appState.phase {
        case .idle:
            return isModelReady
                ? L.statusReady(languageCode: settings.language)
                : L.modelStatus(appState.modelStatus)
        case .starting:
            return L.statusStarting
        case .listening:
            return L.statusListening
        case .transcribing:
            return L.statusTranscribing
        }
    }

    private var toggleTitle: String {
        switch appState.phase {
        case .idle: return L.toggleStart
        case .starting, .listening: return L.toggleStop
        case .transcribing: return L.toggleWorking
        }
    }

    // MARK: - Actions

    @objc private func toggleRecording() {
        appState.toggleRecording()
    }

    @objc private func openSettings() {
        SettingsWindow.open()
    }

    @objc private func toggleLaunchAtLogin() {
        settings.launchAtLogin.toggle()
    }

    @objc private func resetPermissionsAction() {
        appState.resetPermissions()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
