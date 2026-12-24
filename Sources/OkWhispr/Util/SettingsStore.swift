import Foundation
import Combine
import OkWhisprCore

/// Persistent user settings, backed by UserDefaults.
/// A single shared instance is read and written by the app and the Settings UI.
final class SettingsStore: ObservableObject {
    static let shared = SettingsStore()

    private let defaults = UserDefaults.standard

    private enum Keys {
        static let language = "sw.language"
        static let engine = "sw.engine"
        static let variant = "sw.cohereVariant"
        static let hotkey = "sw.hotkey"
        static let pasteAfter = "sw.pasteAfter"
        static let silenceGuardMs = "sw.silenceGuardMs"
        static let showOverlay = "sw.showOverlay"
        static let speechThresholdDb = "sw.speechThresholdDb"
        static let unloadMinutes = "sw.unloadMinutes"
        static let vocabulary = "sw.vocabulary"
    }

    /// Languages of the Cohere model, in the order of the Settings menu.
    static let languages = ["de", "en", "fr", "es", "it", "pt", "nl", "pl", "el", "vi", "zh", "ar", "ja", "ko"]

    /// The first language of the user that can be dictated, otherwise English.
    private static let systemLanguage: String = {
        let codes = Locale.preferredLanguages.compactMap { Locale(identifier: $0).language.languageCode?.identifier }
        return codes.first(where: languages.contains) ?? "en"
    }()

    // Defaults are applied lazily so the store stays usable before first launch.
    var language: String {
        get { defaults.string(forKey: Keys.language) ?? Self.systemLanguage }
        set { defaults.set(newValue, forKey: Keys.language); objectWillChange.send() }
    }

    var engine: TranscriptionEngine {
        get { TranscriptionEngine(rawValue: defaults.string(forKey: Keys.engine) ?? "cohere") ?? .cohere }
        set { defaults.set(newValue.rawValue, forKey: Keys.engine); objectWillChange.send() }
    }

    var variant: CohereVariant {
        get { CohereVariant(rawValue: defaults.string(forKey: Keys.variant) ?? "int5") ?? .int5 }
        set { defaults.set(newValue.rawValue, forKey: Keys.variant); objectWillChange.send() }
    }

    var hotkey: HotkeyOption {
        get { HotkeyOption(rawValue: defaults.string(forKey: Keys.hotkey) ?? "rightCommand") ?? .rightCommand }
        set { defaults.set(newValue.rawValue, forKey: Keys.hotkey); objectWillChange.send() }
    }

    /// Read from the system, because the user can also change it in System
    /// Settings.
    var launchAtLogin: Bool {
        get { LoginItem.isEnabled }
        set {
            LoginItem.setEnabled(newValue)
            objectWillChange.send()
        }
    }

    /// When true, the transcript is pasted (⌘V) into the active field.
    /// When false, it is only placed on the pasteboard so the user can paste it.
    var pasteAfter: Bool {
        get { defaults.object(forKey: Keys.pasteAfter) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.pasteAfter); objectWillChange.send() }
    }

    /// Minimum recording length before we transcribe. Below this, the clip is
    /// treated as an accidental tap and discarded. In milliseconds.
    var silenceGuardMs: Int {
        get { defaults.object(forKey: Keys.silenceGuardMs) as? Int ?? 350 }
        set { defaults.set(newValue, forKey: Keys.silenceGuardMs); objectWillChange.send() }
    }

    /// Speech-energy threshold in dBFS. A capture whose peak RMS stays below
    /// this is treated as silence and discarded without transcribing. Lower is
    /// more sensitive (allows quieter speech); higher is more selective.
    var speechThresholdDb: Double {
        get { defaults.object(forKey: Keys.speechThresholdDb) as? Double ?? -40.0 }
        set { defaults.set(newValue, forKey: Keys.speechThresholdDb); objectWillChange.send() }
    }

    /// Replacements that are applied to every transcript.
    var vocabulary: [Vocabulary.Entry] {
        get {
            defaults.data(forKey: Keys.vocabulary)
                .flatMap { try? JSONDecoder().decode([Vocabulary.Entry].self, from: $0) }
                ?? Vocabulary.defaultEntries
        }
        set {
            defaults.set(try? JSONEncoder().encode(newValue), forKey: Keys.vocabulary)
            objectWillChange.send()
        }
    }

    /// Minutes without a dictation after which the model leaves the memory.
    /// 0 keeps it loaded.
    var unloadMinutes: Int {
        get { defaults.object(forKey: Keys.unloadMinutes) as? Int ?? 15 }
        set { defaults.set(newValue, forKey: Keys.unloadMinutes); objectWillChange.send() }
    }

    /// When true, a floating animated pill is shown at the bottom center of the
    /// screen while listening and transcribing.
    var showOverlay: Bool {
        get { defaults.object(forKey: Keys.showOverlay) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.showOverlay); objectWillChange.send() }
    }
}
