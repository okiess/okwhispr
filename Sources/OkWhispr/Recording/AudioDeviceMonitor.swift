import Foundation
import CoreAudio

/// Watches the default input device and the list of audio devices.
///
/// Core Audio reports many events for one real change, and it also reports the
/// private helper device that AVAudioEngine creates for every recording. The
/// callback therefore only fires when the visible devices really differ.
final class AudioDeviceMonitor: @unchecked Sendable {

    struct Snapshot: Equatable, Sendable {
        var defaultInputUID: String?
        var deviceUIDs: Set<String>
    }

    private static let systemObject = AudioObjectID(kAudioObjectSystemObject)
    private static let watchedSelectors = [
        kAudioHardwarePropertyDevices,
        kAudioHardwarePropertyDefaultInputDevice,
    ]
    /// Prefix of the private device behind an AVAudioEngine input node.
    private static let engineDevicePrefix = "CADefaultDeviceAggregate"

    private let queue = DispatchQueue(label: "com.inceedo.okwhispr.audio-devices")
    private let onChange: @Sendable (Snapshot) -> Void
    private var listener: AudioObjectPropertyListenerBlock?
    private var lastSnapshot: Snapshot?

    /// `onChange` is called on a background queue.
    init(onChange: @escaping @Sendable (Snapshot) -> Void) {
        self.onChange = onChange
    }

    deinit {
        guard let listener else { return }
        for selector in Self.watchedSelectors {
            var address = Self.globalAddress(selector)
            AudioObjectRemovePropertyListenerBlock(Self.systemObject, &address, queue, listener)
        }
    }

    /// Starts listening. Call once.
    func start() {
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.devicesMayHaveChanged()
        }
        self.listener = listener
        for selector in Self.watchedSelectors {
            var address = Self.globalAddress(selector)
            let status = AudioObjectAddPropertyListenerBlock(Self.systemObject, &address, queue, listener)
            if status != noErr {
                AppLogger.error("audio device listener failed: \(status)")
            }
        }
        queue.async {
            self.lastSnapshot = Self.currentSnapshot()
            AppLogger.log("audio device monitor active (\(Self.currentDefaultInputName() ?? "unknown"))")
        }
    }

    private func devicesMayHaveChanged() {
        let snapshot = Self.currentSnapshot()
        guard snapshot != lastSnapshot else { return }
        lastSnapshot = snapshot
        AppLogger.log("audio devices changed; input is \(Self.currentDefaultInputName() ?? "unknown") (\(snapshot.defaultInputUID ?? "none"))")
        onChange(snapshot)
    }

    // MARK: - Core Audio lookups

    /// UID of the current default input device, or nil if there is none.
    static func currentDefaultInputUID() -> String? {
        currentDefaultInputDeviceID().flatMap { stringProperty(kAudioDevicePropertyDeviceUID, of: $0) }
    }

    /// Name of the current default input device, for logs.
    static func currentDefaultInputName() -> String? {
        currentDefaultInputDeviceID().flatMap { stringProperty(kAudioObjectPropertyName, of: $0) }
    }

    private static func currentSnapshot() -> Snapshot {
        let uids = allDeviceIDs()
            .compactMap { stringProperty(kAudioDevicePropertyDeviceUID, of: $0) }
            .filter { !$0.hasPrefix(engineDevicePrefix) }
        return Snapshot(defaultInputUID: currentDefaultInputUID(), deviceUIDs: Set(uids))
    }

    private static func currentDefaultInputDeviceID() -> AudioObjectID? {
        var address = globalAddress(kAudioHardwarePropertyDefaultInputDevice)
        var deviceID = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(systemObject, &address, 0, nil, &size, &deviceID)
        guard status == noErr, deviceID != 0 else { return nil }
        return deviceID
    }

    private static func allDeviceIDs() -> [AudioObjectID] {
        var address = globalAddress(kAudioHardwarePropertyDevices)
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(systemObject, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(systemObject, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private static func stringProperty(_ selector: AudioObjectPropertySelector, of deviceID: AudioObjectID) -> String? {
        var address = globalAddress(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value)
        // The caller owns the returned string.
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    private static func globalAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
    }
}
