import Foundation
import CoreGraphics
import OkWhisprCore

/// The transcription engines OkWhispr can run.
enum TranscriptionEngine: String, CaseIterable, Codable {
    /// Local, fully offline 2B-parameter model (Cohere Transcribe 2B) via MLX.
    case cohere
    /// Apple's on-device speech recognition. Fast, zero download, always present.
    case apple
}

/// MLX precision variants for the Cohere model.
enum CohereVariant: String, CaseIterable, Codable {
    case fp16
    case int5
    case int8
}

/// The global hold-to-talk key. Each option is a lone modifier key, observed
/// on the flags-changed event stream.
enum HotkeyOption: String, CaseIterable, Codable {
    case rightCommand
    case fn

    /// The modifier's virtual keycode (kVK_RightCommand = 54, kVK_Function = 63).
    var keyCode: UInt32 {
        switch self {
        case .rightCommand: return 54
        case .fn: return 63
        }
    }

    /// The key as the hotkey state machine knows it.
    var key: HotkeyKey {
        switch self {
        case .rightCommand: return .rightCommand
        case .fn: return .fn
        }
    }

    /// Whether the key is down right now, read from the hardware state.
    var isPhysicallyDown: Bool {
        switch self {
        case .rightCommand:
            return CGEventSource.keyState(.hidSystemState, key: CGKeyCode(keyCode))
        case .fn:
            return CGEventSource.flagsState(.hidSystemState).contains(.maskSecondaryFn)
        }
    }

    /// Flags of a synthetic key press in the hotkey self-test.
    var syntheticFlags: CGEventFlags {
        switch self {
        case .rightCommand:
            // NX_DEVICERCMDKEYMASK: tells the right Command key from the left.
            return CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | 0x10)
        case .fn:
            return .maskSecondaryFn
        }
    }
}
