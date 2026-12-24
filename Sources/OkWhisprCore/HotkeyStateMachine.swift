import Foundation

/// The modifier keys that can be held to talk.
public enum HotkeyKey: Sendable {
    case rightCommand
    case fn
}

/// Turns raw keyboard events into hold-to-talk actions.
///
/// It holds no reference to the event tap, so re-creating the tap does not lose
/// the information that the key is held.
public struct HotkeyStateMachine: Sendable {

    public enum Action: Equatable, Sendable {
        case start
        case stop
        case cancel
    }

    /// Bits of `CGEventFlags.rawValue`. The device-specific Command bits are
    /// NX_DEVICELCMDKEYMASK and NX_DEVICERCMDKEYMASK from IOLLEvent.h.
    enum FlagBit {
        static let command: UInt64 = 0x0010_0000
        static let secondaryFn: UInt64 = 0x0080_0000
        static let deviceLeftCommand: UInt64 = 0x0000_0008
        static let deviceRightCommand: UInt64 = 0x0000_0010
    }

    private static let rightCommandKeyCode: Int64 = 54

    /// Consecutive "key is up" readings needed before a release counts as lost.
    private static let mismatchesBeforeRelease = 2

    public let key: HotkeyKey

    /// Whether the key is currently held.
    public private(set) var isHeld = false

    /// Set when the current hold turned out to be part of a shortcut.
    private var isCancelled = false

    /// The physical key state is only trusted after it reported "down" once in
    /// the current hold. On hardware where it never does, `reconcile` is inert
    /// instead of ending every recording early.
    private var sawPhysicalDown = false
    private var physicalMismatches = 0

    public init(key: HotkeyKey) {
        self.key = key
    }

    /// Handles a flags-changed event.
    public mutating func flagsChanged(keyCode: Int64, flags: UInt64) -> Action? {
        switch key {
        case .rightCommand:
            guard keyCode == Self.rightCommandKeyCode else { return nil }
            let isDown = Self.isRightCommandDown(flags)
            // This key code only appears on a transition. A second "down" after
            // a cancelled hold means the release was lost: it is a new hold.
            if isDown, isHeld, isCancelled { return press() }
            return transition(isDown: isDown)
        case .fn:
            // The flag is used instead of a key code because the Globe key of
            // some keyboards reports a different one.
            return transition(isDown: flags & FlagBit.secondaryFn != 0)
        }
    }

    /// Handles any other key going down. While the hotkey is held this means a
    /// shortcut such as fn+Left or right-Cmd+C, not a dictation.
    public mutating func otherKeyDown() -> Action? {
        guard isHeld, !isCancelled else { return nil }
        isCancelled = true
        return .cancel
    }

    /// Compares the believed state with the physical key and recovers a release
    /// that never arrived as an event.
    public mutating func reconcile(physicallyDown: Bool) -> Action? {
        guard isHeld else { return nil }
        if physicallyDown {
            sawPhysicalDown = true
            physicalMismatches = 0
            return nil
        }
        guard sawPhysicalDown else { return nil }
        physicalMismatches += 1
        guard physicalMismatches >= Self.mismatchesBeforeRelease else { return nil }
        return release()
    }

    private mutating func transition(isDown: Bool) -> Action? {
        guard isDown != isHeld else { return nil }
        return isDown ? press() : release()
    }

    private mutating func press() -> Action {
        isHeld = true
        isCancelled = false
        sawPhysicalDown = false
        physicalMismatches = 0
        return .start
    }

    private mutating func release() -> Action? {
        let wasCancelled = isCancelled
        isHeld = false
        isCancelled = false
        return wasCancelled ? nil : .stop
    }

    /// The generic Command flag is also set by the left key, so the
    /// device-specific bit decides. Synthetic events and some remappers set no
    /// device bit at all; only then the generic flag is used.
    private static func isRightCommandDown(_ flags: UInt64) -> Bool {
        let deviceBits = FlagBit.deviceLeftCommand | FlagBit.deviceRightCommand
        if flags & deviceBits == 0 {
            return flags & FlagBit.command != 0
        }
        return flags & FlagBit.deviceRightCommand != 0
    }
}
