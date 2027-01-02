import AppKit
import AVFoundation
import CoreAudio
import Foundation

/// First-class input sources supported by VoxChord on Mac.
enum VoiceInputSource: String, CaseIterable, Codable, Equatable {
    case voxchordKey
    case iphone
    case macMic

    var techTag: String {
        switch self {
        case .voxchordKey: return "KEY"
        case .iphone: return "IPHONE"
        case .macMic: return "MAC"
        }
    }

    var displayName: String {
        switch self {
        case .voxchordKey: return "VoxChord Key"
        case .iphone: return "iPhone"
        case .macMic: return L10n.text("Mac Mic")
        }
    }
}

enum MacDirectHotkey: String, CaseIterable, Codable, Equatable {
    case rightOption
    case leftOption
    case fn
    case rightCommand
    case rightControl

    var title: String {
        switch self {
        case .rightOption: return L10n.text("Right Option (⌥)")
        case .leftOption: return L10n.text("Left Option (⌥)")
        case .fn: return L10n.text("Fn / Globe")
        case .rightCommand: return L10n.text("Right Command (⌘)")
        case .rightControl: return L10n.text("Right Control (⌃)")
        }
    }

    var shortTag: String {
        switch self {
        case .rightOption: return "⌥R"
        case .leftOption: return "⌥L"
        case .fn: return "FN"
        case .rightCommand: return "⌘R"
        case .rightControl: return "⌃R"
        }
    }

    var shortName: String {
        switch self {
        case .rightOption: return L10n.text("Right Option")
        case .leftOption: return L10n.text("Left Option")
        case .fn: return "Fn"
        case .rightCommand: return L10n.text("Right Command")
        case .rightControl: return L10n.text("Right Control")
        }
    }

    var hotkeyBinding: HotkeyBinding {
        switch self {
        case .rightOption: return .defaultRightOption
        case .leftOption: return .leftOption
        case .fn: return .fnKey
        case .rightCommand: return .rightCommand
        case .rightControl: return .rightControl
        }
    }

    init?(binding: HotkeyBinding) {
        guard binding.isModifierOnly else { return nil }
        switch Int(binding.keyCode) {
        case 61: self = .rightOption
        case 58: self = .leftOption
        case 63: self = .fn
        case 54: self = .rightCommand
        case 62: self = .rightControl
        default: return nil
        }
    }
}

enum MacDirectTriggerMode: String, CaseIterable, Codable, Equatable {
    case hold
    case toggle

    var title: String {
        switch self {
        case .hold: return L10n.text("Hold to speak")
        case .toggle: return L10n.text("Tap to toggle")
        }
    }

    var engineMode: HotkeyTriggerMode {
        switch self {
        case .hold: return .holdToTalk
        case .toggle: return .toggle
        }
    }
}

/// Shared preferences and CoreAudio/AVFoundation helpers for Mac direct recording.
/// Synchronizes with `LocalMicPreferences` and `GlobalHotkeyConfig` so Settings, Status Bar,
/// and the live 3-source engine always share one source of truth.
enum MacDirectMicConfig {
    static let enabledKey = "macDirectRecordingEnabled"
    static let microphoneUIDKey = "macDirectMicrophoneUID"
    static let hotkeyKey = "macDirectHotkey"
    static let triggerModeKey = "macDirectTriggerMode"
    static let didChangeNotification = Notification.Name("VoxChordMacDirectConfigDidChange")

    static func isEnabled(defaults: UserDefaults = MacPreferences.defaults) -> Bool {
        if let value = defaults.object(forKey: enabledKey) as? Bool { return value }
        return LocalMicPreferences.isEnabled(in: defaults)
    }

    static func setEnabled(_ value: Bool, defaults: UserDefaults = MacPreferences.defaults) {
        defaults.set(value, forKey: enabledKey)
        LocalMicPreferences.setEnabled(value, in: defaults)
        var hotkeyConfig = GlobalHotkeyConfig.load(from: defaults)
        hotkeyConfig.enabled = value
        hotkeyConfig.save(to: defaults)
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    static func microphoneUID(defaults: UserDefaults = MacPreferences.defaults) -> String? {
        if let value = defaults.string(forKey: microphoneUIDKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !value.isEmpty {
            return value
        }
        return LocalMicPreferences.selectedDeviceUID(in: defaults)
    }

    static func setMicrophoneUID(_ uid: String?, defaults: UserDefaults = MacPreferences.defaults) {
        if let uid, !uid.isEmpty {
            defaults.set(uid, forKey: microphoneUIDKey)
        } else {
            defaults.removeObject(forKey: microphoneUIDKey)
        }
        LocalMicPreferences.setSelectedDeviceUID(uid, in: defaults)
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    static func hotkey(defaults: UserDefaults = MacPreferences.defaults) -> MacDirectHotkey {
        if let stored = defaults.string(forKey: hotkeyKey).flatMap(MacDirectHotkey.init(rawValue:)) {
            return stored
        }
        let cfg = GlobalHotkeyConfig.load(from: defaults)
        return MacDirectHotkey(binding: cfg.binding) ?? .rightOption
    }

    static func setHotkey(_ hotkey: MacDirectHotkey, defaults: UserDefaults = MacPreferences.defaults) {
        defaults.set(hotkey.rawValue, forKey: hotkeyKey)
        var cfg = GlobalHotkeyConfig.load(from: defaults)
        cfg.binding = hotkey.hotkeyBinding
        cfg.save(to: defaults)
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    static func triggerMode(defaults: UserDefaults = MacPreferences.defaults) -> MacDirectTriggerMode {
        if let stored = defaults.string(forKey: triggerModeKey).flatMap(MacDirectTriggerMode.init(rawValue:)) {
            return stored
        }
        let cfg = GlobalHotkeyConfig.load(from: defaults)
        return cfg.mode == .toggle ? .toggle : .hold
    }

    static func setTriggerMode(_ mode: MacDirectTriggerMode, defaults: UserDefaults = MacPreferences.defaults) {
        defaults.set(mode.rawValue, forKey: triggerModeKey)
        var cfg = GlobalHotkeyConfig.load(from: defaults)
        cfg.mode = mode.engineMode
        cfg.save(to: defaults)
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    static func makeHotkeyConfig(defaults: UserDefaults = MacPreferences.defaults) -> GlobalHotkeyConfig {
        GlobalHotkeyConfig(
            enabled: isEnabled(defaults: defaults),
            mode: triggerMode(defaults: defaults).engineMode,
            binding: hotkey(defaults: defaults).hotkeyBinding
        )
    }

    static func microphoneAuthorizationStatus() -> AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .audio)
    }

    static func requestMicrophoneAccess(completion: @escaping (Bool) -> Void) {
        LocalMicCapture.requestPermission(completion)
    }

    static func selectedMicrophoneName(in devices: [MacAudioInputDevice], defaults: UserDefaults = MacPreferences.defaults) -> String {
        guard let uid = microphoneUID(defaults: defaults) else {
            return L10n.text("System Default")
        }
        return devices.first(where: { $0.uid == uid })?.name ?? L10n.text("System Default")
    }

    private static func hasInputChannels(deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr,
              size >= MemoryLayout<AudioBufferList>.size else {
            return false
        }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, raw) == noErr else {
            return false
        }
        let list = raw.assumingMemoryBound(to: AudioBufferList.self)
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        return buffers.reduce(0) { $0 + Int($1.mNumberChannels) } > 0
    }

    private static func stringProperty(deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var unmanaged: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &unmanaged) == noErr,
              let value = unmanaged?.takeRetainedValue() else {
            return nil
        }
        return value as String
    }
}

/// Persistent metadata for one of the 3 host slots on a VoxChord Key.
struct VoxChordKeySlot: Codable, Equatable {
    var index: Int
    var macID: String?
    var macName: String?
    var pairedAt: Date?

    var isOccupied: Bool { macID != nil }
}

enum VoxChordKeyLinkState: String, Codable, Equatable {
    case unpaired
    case standby
    case hotLinked
    case recording
    case usbConnected
}

struct VoxChordKeySnapshot: Codable, Equatable {
    var linkState: VoxChordKeyLinkState
    var serialNumber: String?
    var firmwareVersion: String?
    var batteryPercent: Int?
    var batteryMV: Int? = nil
    var usbPowered: Bool? = nil
    var chargingState: String? = nil
    var isCharging: Bool
    var activeSlot: Int
    var slots: [VoxChordKeySlot]
    var lastSeenAt: Date?
    /// True ONLY when this Mac's IOKit USB stack currently sees the physical VoxChord Key
    /// (CDC serial or VOXKEYBOOT) attached over USB-C. Never persisted to disk and completely
    /// independent from Bluetooth link state or remote BLE `usbPowered` telemetry.
    var isUSBAttachedToThisMac: Bool = false

    private enum CodingKeys: String, CodingKey {
        case linkState, serialNumber, firmwareVersion, batteryPercent, batteryMV
        case usbPowered, chargingState, isCharging, activeSlot, slots, lastSeenAt
    }

    var isReady: Bool {
        switch linkState {
        case .hotLinked, .standby, .recording:
            return true
        case .unpaired, .usbConnected:
            return false
        }
    }

    static func empty() -> VoxChordKeySnapshot {
        VoxChordKeySnapshot(
            linkState: .unpaired,
            serialNumber: nil,
            firmwareVersion: nil,
            batteryPercent: nil,
            batteryMV: nil,
            usbPowered: nil,
            chargingState: nil,
            isCharging: false,
            activeSlot: 1,
            slots: [
                VoxChordKeySlot(index: 1, macID: nil, macName: nil, pairedAt: nil),
                VoxChordKeySlot(index: 2, macID: nil, macName: nil, pairedAt: nil),
                VoxChordKeySlot(index: 3, macID: nil, macName: nil, pairedAt: nil)
            ],
            lastSeenAt: nil,
            isUSBAttachedToThisMac: false
        )
    }

    var isExternalPower: Bool {
        isCharging || usbPowered == true || chargingState == "charging_est" || chargingState == "full_est"
    }

    /// Concise battery percentage text (e.g. "96%"), or nil when no real reading is available.
    var batteryShortPercentText: String? {
        guard let batteryPercent else { return nil }
        return "\(max(0, min(100, batteryPercent)))%"
    }

    /// Clean product-facing firmware version (e.g. "v0.3.1"), stripping internal build/CRC labels.
    var cleanFirmwareVersion: String? {
        guard let raw = firmwareVersion?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if let range = raw.range(of: #"\b\d+\.\d+(?:\.\d+)?\b"#, options: .regularExpression) {
            return "v\(raw[range])"
        }
        return raw.hasPrefix("v") ? raw : "v\(raw)"
    }

    var batteryCompactText: String? {
        guard let batteryPercent else {
            return isExternalPower ? "USB ⚡" : nil
        }
        let clamped = max(0, min(100, batteryPercent))
        return isExternalPower ? "\(clamped)% ⚡" : "\(clamped)%"
    }

    var batteryBadgeText: String? {
        guard let batteryPercent else {
            return isExternalPower ? L10n.text("USB Power") : nil
        }
        let clamped = max(0, min(100, batteryPercent))
        if chargingState == "full_est" {
            return L10n.text("%@%% · Full", L10n.argument(clamped))
        }
        if chargingState == "charging_est" || isCharging {
            return L10n.text("%@%% · Charging", L10n.argument(clamped))
        }
        if usbPowered == true {
            return L10n.text("%@%% · USB", L10n.argument(clamped))
        }
        return "\(clamped)%"
    }

    var batterySymbolName: String {
        if isExternalPower { return "battery.100.bolt" }
        guard let pct = batteryPercent else { return "battery.0" }
        if pct >= 88 { return "battery.100" }
        if pct >= 63 { return "battery.75" }
        if pct >= 38 { return "battery.50" }
        if pct >= 15 { return "battery.25" }
        return "battery.0"
    }

    var telemetryTooltip: String? {
        var parts: [String] = []
        if let sn = serialNumber, !sn.isEmpty { parts.append("SN \(sn)") }
        if let fw = firmwareVersion, !fw.isEmpty { parts.append(fw.hasPrefix("v") ? fw : "v\(fw)") }
        if let mv = batteryMV, mv > 0 { parts.append("\(mv) mV") }
        if let state = chargingState {
            switch state {
            case "full_est": parts.append(L10n.text("Full"))
            case "charging_est": parts.append(L10n.text("Charging"))
            case "discharging": parts.append(L10n.text("Battery"))
            default: parts.append(state)
            }
        } else if usbPowered == true || isCharging {
            parts.append(L10n.text("USB Power"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

enum IPhoneTransport: String, Equatable {
    case none
    case wifi
    case ble

    var techTag: String {
        switch self {
        case .none: return "IPHONE"
        case .wifi: return "IPHONE · WI-FI"
        case .ble: return "IPHONE · BLE"
        }
    }
}

struct IPhoneSourceSnapshot: Equatable {
    var connectedName: String?
    var transport: IPhoneTransport
    var pairedCount: Int
    var isRecording: Bool

    var isReady: Bool { connectedName != nil }
}

struct MacMicSourceSnapshot: Equatable {
    var enabled: Bool
    var permission: AVAuthorizationStatus
    var hotkey: MacDirectHotkey
    var triggerMode: MacDirectTriggerMode
    var microphoneName: String
    var isRecording: Bool

    var isReady: Bool { enabled && permission == .authorized }
}

struct ThreeSourceSnapshot: Equatable {
    var key: VoxChordKeySnapshot
    var iphone: IPhoneSourceSnapshot
    var macMic: MacMicSourceSnapshot
    var activeSource: VoiceInputSource?
    var lastSource: VoiceInputSource?

    var anyReady: Bool { key.isReady || iphone.isReady || macMic.isReady }
    var readyCount: Int {
        (key.isReady ? 1 : 0) + (iphone.isReady ? 1 : 0) + (macMic.isReady ? 1 : 0)
    }
}

/// Persists VoxChord Key slot/battery/firmware metadata locally so UI stays informative
/// between wake cycles and allows the parallel 3-source engine to push live telemetry.
final class HardwareKeyMetadataStore {
    private static let storageKey = "voxchord.key.metadata.v1"
    private let defaults: UserDefaults
    private let persist: Bool
    private(set) var snapshot: VoxChordKeySnapshot

    var onChange: (() -> Void)?

    init(defaults: UserDefaults = MacPreferences.defaults, persist: Bool = true) {
        self.defaults = defaults
        self.persist = persist
        if persist,
           let data = defaults.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode(VoxChordKeySnapshot.self, from: data) {
            var normalized = decoded
            if normalized.slots.count != 3 {
                normalized.slots = Self.normalizedSlots(decoded.slots)
            }
            if !(1...3).contains(normalized.activeSlot) {
                normalized.activeSlot = 1
            }
            // Live connection state resets across launches until confirmed again.
            if normalized.linkState == .recording || normalized.linkState == .hotLinked || normalized.linkState == .usbConnected {
                normalized.linkState = normalized.slots.contains(where: \.isOccupied) ? .standby : .unpaired
            }
            self.snapshot = normalized
        } else {
            self.snapshot = .empty()
        }
    }

    func update(_ transform: (inout VoxChordKeySnapshot) -> Void) {
        var next = snapshot
        transform(&next)
        next.slots = Self.normalizedSlots(next.slots)
        next.activeSlot = max(1, min(3, next.activeSlot))
        // Freshness alone doesn't change any UI. Persist it with the next real change.
        snapshot.lastSeenAt = next.lastSeenAt
        guard next != snapshot else { return }
        snapshot = next
        if persist, let encoded = try? JSONEncoder().encode(next) {
            defaults.set(encoded, forKey: Self.storageKey)
        }
        onChange?()
    }

    func recordUSBProvision(
        slot: Int,
        macID: String,
        macName: String,
        serialNumber: String?,
        pairedSlotsMask: Int? = nil
    ) {
        let clamped = max(1, min(3, slot))
        update { state in
            state.activeSlot = clamped
            if let serialNumber, !serialNumber.isEmpty {
                state.serialNumber = serialNumber
            }
            for idx in 0..<3 where idx != (clamped - 1) {
                if state.slots[idx].macID?.caseInsensitiveCompare(macID) == .orderedSame {
                    state.slots[idx] = VoxChordKeySlot(index: idx + 1, macID: nil, macName: nil, pairedAt: nil)
                }
            }
            state.slots[clamped - 1] = VoxChordKeySlot(
                index: clamped,
                macID: macID,
                macName: macName,
                pairedAt: Date()
            )
            if let mask = pairedSlotsMask {
                for idx in 0..<3 where idx != (clamped - 1) {
                    let occupied = (mask & (1 << idx)) != 0
                    if !occupied {
                        state.slots[idx] = VoxChordKeySlot(index: idx + 1, macID: nil, macName: nil, pairedAt: nil)
                    } else if !state.slots[idx].isOccupied {
                        state.slots[idx] = VoxChordKeySlot(
                            index: idx + 1,
                            macID: "paired-slot-\(idx + 1)",
                            macName: nil,
                            pairedAt: Date()
                        )
                    }
                }
            }
            state.linkState = .standby
            state.lastSeenAt = Date()
        }
    }

    func recordUSBDetected(serialNumber: String?, firmwareVersion: String? = nil) {
        update { state in
            if let serialNumber, !serialNumber.isEmpty {
                state.serialNumber = serialNumber
            }
            if let firmwareVersion, !firmwareVersion.isEmpty {
                state.firmwareVersion = firmwareVersion
            }
            state.usbPowered = true
            state.isCharging = true
            state.lastSeenAt = Date()
        }
    }

    func recordUSBDisconnected() {
        update { state in
            state.usbPowered = false
            state.isCharging = false
            if state.chargingState == "charging_est" || state.chargingState == "full_est" {
                state.chargingState = "discharging"
            }
            if state.linkState == .usbConnected {
                state.linkState = state.slots.contains(where: \.isOccupied) ? .standby : .unpaired
            }
        }
    }

    func recordFirmwareUpdated(version: String) {
        update { state in
            state.firmwareVersion = version
            state.lastSeenAt = Date()
        }
    }

    func updateLiveTelemetry(
        hotLinked: Bool? = nil,
        recording: Bool? = nil,
        batteryPercent: Int? = nil,
        batteryMV: Int? = nil,
        usbPowered: Bool? = nil,
        chargingState: String? = nil,
        isCharging: Bool? = nil,
        activeSlot: Int? = nil,
        pairedSlotsMask: Int? = nil,
        slotMacIDs: [String]? = nil,
        currentMacID: String? = nil,
        currentMacName: String? = nil,
        firmwareVersion: String? = nil,
        serialNumber: String? = nil
    ) {
        update { state in
            if let batteryPercent { state.batteryPercent = max(0, min(100, batteryPercent)) }
            if let batteryMV, batteryMV > 0 { state.batteryMV = batteryMV }
            if let usbPowered { state.usbPowered = usbPowered }
            if let chargingState, !chargingState.isEmpty { state.chargingState = chargingState }
            if let isCharging { state.isCharging = isCharging }
            if let activeSlot, (1...3).contains(activeSlot) { state.activeSlot = activeSlot }
            if let firmwareVersion, !firmwareVersion.isEmpty { state.firmwareVersion = firmwareVersion }
            if let serialNumber, !serialNumber.isEmpty { state.serialNumber = serialNumber }
            if let slotMacIDs {
                for idx in 0..<min(3, slotMacIDs.count) {
                    let raw = slotMacIDs[idx].trimmingCharacters(in: .whitespacesAndNewlines)
                    if raw.isEmpty {
                        state.slots[idx] = VoxChordKeySlot(index: idx + 1, macID: nil, macName: nil, pairedAt: nil)
                    } else {
                        let isSelf = currentMacID.map { $0.caseInsensitiveCompare(raw) == .orderedSame } ?? false
                        let existing = state.slots[idx]
                        state.slots[idx] = VoxChordKeySlot(
                            index: idx + 1,
                            macID: raw,
                            macName: isSelf ? (currentMacName ?? existing.macName) : (existing.macID?.caseInsensitiveCompare(raw) == .orderedSame ? existing.macName : nil),
                            pairedAt: existing.pairedAt ?? Date()
                        )
                    }
                }
            } else if let mask = pairedSlotsMask {
                let activeIdx = (1...3).contains(state.activeSlot) ? (state.activeSlot - 1) : -1
                for idx in 0..<3 {
                    let occupied = (mask & (1 << idx)) != 0
                    if !occupied {
                        state.slots[idx] = VoxChordKeySlot(index: idx + 1, macID: nil, macName: nil, pairedAt: nil)
                    } else if idx == activeIdx, hotLinked == true, let currentMacID {
                        // The live BLE link is authoritatively bound to this Mac on activeIdx.
                        state.slots[idx] = VoxChordKeySlot(
                            index: idx + 1,
                            macID: currentMacID,
                            macName: currentMacName ?? state.slots[idx].macName,
                            pairedAt: state.slots[idx].pairedAt ?? Date()
                        )
                    } else if let currentMacID,
                              idx != activeIdx,
                              activeIdx >= 0,
                              hotLinked == true,
                              state.slots[idx].macID?.caseInsensitiveCompare(currentMacID) == .orderedSame {
                        // Demote stale self-ownership on a non-active occupied slot (it belongs to another Mac).
                        state.slots[idx] = VoxChordKeySlot(
                            index: idx + 1,
                            macID: "paired-slot-\(idx + 1)",
                            macName: nil,
                            pairedAt: state.slots[idx].pairedAt ?? Date()
                        )
                    } else if !state.slots[idx].isOccupied {
                        let isActive = idx == activeIdx
                        state.slots[idx] = VoxChordKeySlot(
                            index: idx + 1,
                            macID: isActive ? currentMacID : "paired-slot-\(idx + 1)",
                            macName: isActive ? currentMacName : nil,
                            pairedAt: Date()
                        )
                    }
                }
            }
            if recording == true {
                state.linkState = .recording
            } else if hotLinked == true {
                state.linkState = .hotLinked
            } else if hotLinked == false {
                state.linkState = state.slots.contains(where: \.isOccupied) ? .standby : .unpaired
            }
            state.lastSeenAt = Date()
        }
    }

    func syncWithPairingStore(_ store: PairingStore) {
        let keyDevices = store.devices.filter {
            $0.name == "VoxChord Key" || $0.id.lowercased().hasPrefix("88902f54-466b-4800-")
        }
        guard !keyDevices.isEmpty else { return }
        update { state in
            if !state.slots.contains(where: \.isOccupied) {
                state.slots[0] = VoxChordKeySlot(
                    index: 1,
                    macID: store.macID,
                    macName: store.macName,
                    pairedAt: keyDevices.first?.pairedAt ?? Date()
                )
            }
            if state.linkState == .unpaired {
                state.linkState = .standby
            }
        }
    }

    func reset() {
        snapshot = .empty()
        if persist {
            defaults.removeObject(forKey: Self.storageKey)
        }
        onChange?()
    }

    private static func normalizedSlots(_ input: [VoxChordKeySlot]) -> [VoxChordKeySlot] {
        (1...3).map { index in
            input.first(where: { $0.index == index })
                ?? VoxChordKeySlot(index: index, macID: nil, macName: nil, pairedAt: nil)
        }
    }
}
