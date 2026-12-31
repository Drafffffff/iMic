import AppKit
import Carbon.HIToolbox
import Foundation

enum HotkeyTriggerMode: String, Codable, CaseIterable, Equatable {
    case holdToTalk = "hold"
    case toggle = "toggle"

    /// English technical badge per AGENTS.md.
    var technicalLabel: String {
        switch self {
        case .holdToTalk: return "HOLD"
        case .toggle: return "TOGGLE"
        }
    }

    var localizedTitle: String {
        switch self {
        case .holdToTalk: return VoiceStrings.text("Hold to speak")
        case .toggle: return VoiceStrings.text("Click to toggle")
        }
    }
}

struct HotkeyBinding: Codable, Equatable, Hashable {
    let keyCode: UInt16
    let modifiersRawValue: UInt
    let isModifierOnly: Bool

    static let relevantModifiers: NSEvent.ModifierFlags = [.command, .option, .control, .shift, .function]

    static let defaultRightOption = HotkeyBinding(
        keyCode: UInt16(kVK_RightOption),
        modifiersRawValue: NSEvent.ModifierFlags.option.rawValue,
        isModifierOnly: true
    )

    static let leftOption = HotkeyBinding(
        keyCode: UInt16(kVK_Option),
        modifiersRawValue: NSEvent.ModifierFlags.option.rawValue,
        isModifierOnly: true
    )

    static let rightCommand = HotkeyBinding(
        keyCode: UInt16(kVK_RightCommand),
        modifiersRawValue: NSEvent.ModifierFlags.command.rawValue,
        isModifierOnly: true
    )

    static let rightControl = HotkeyBinding(
        keyCode: UInt16(kVK_RightControl),
        modifiersRawValue: NSEvent.ModifierFlags.control.rawValue,
        isModifierOnly: true
    )

    static let fnKey = HotkeyBinding(
        keyCode: UInt16(kVK_Function),
        modifiersRawValue: NSEvent.ModifierFlags.function.rawValue,
        isModifierOnly: true
    )

    static let optionSpace = HotkeyBinding(
        keyCode: UInt16(kVK_Space),
        modifiersRawValue: NSEvent.ModifierFlags.option.rawValue,
        isModifierOnly: false
    )

    var modifiers: NSEvent.ModifierFlags {
        NSEvent.ModifierFlags(rawValue: modifiersRawValue).intersection(Self.relevantModifiers)
    }

    init(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, isModifierOnly: Bool) {
        self.keyCode = keyCode
        self.modifiersRawValue = modifiers.intersection(Self.relevantModifiers).rawValue
        self.isModifierOnly = isModifierOnly
    }

    init(keyCode: UInt16, modifiersRawValue: UInt, isModifierOnly: Bool) {
        self.keyCode = keyCode
        self.modifiersRawValue = NSEvent.ModifierFlags(rawValue: modifiersRawValue)
            .intersection(Self.relevantModifiers).rawValue
        self.isModifierOnly = isModifierOnly
    }

    static func modifierFlag(forModifierKeyCode keyCode: UInt16) -> NSEvent.ModifierFlags? {
        switch Int(keyCode) {
        case kVK_RightOption, kVK_Option: return .option
        case kVK_RightCommand, kVK_Command: return .command
        case kVK_RightShift, kVK_Shift: return .shift
        case kVK_RightControl, kVK_Control: return .control
        case kVK_Function: return .function
        default: return nil
        }
    }

    static func isModifierKeyCode(_ keyCode: UInt16) -> Bool {
        modifierFlag(forModifierKeyCode: keyCode) != nil
    }

    /// Captures a user-pressed custom shortcut from an NSEvent (for Settings UI shortcut recorder).
    static func capture(from event: NSEvent) -> HotkeyBinding? {
        let cleanModifiers = event.modifierFlags.intersection(Self.relevantModifiers)
        switch event.type {
        case .flagsChanged:
            guard let flag = modifierFlag(forModifierKeyCode: event.keyCode),
                  cleanModifiers == flag else {
                return nil
            }
            return HotkeyBinding(keyCode: event.keyCode, modifiers: flag, isModifierOnly: true)
        case .keyDown:
            guard event.keyCode != UInt16(kVK_Escape), !isModifierKeyCode(event.keyCode) else {
                return nil
            }
            return HotkeyBinding(keyCode: event.keyCode, modifiers: cleanModifiers, isModifierOnly: false)
        default:
            return nil
        }
    }

    /// Short uppercase English technical keycap label per AGENTS.md.
    var displayLabel: String {
        if isModifierOnly {
            switch Int(keyCode) {
            case kVK_RightOption: return "RIGHT ⌥"
            case kVK_Option: return "LEFT ⌥"
            case kVK_RightCommand: return "RIGHT ⌘"
            case kVK_Command: return "LEFT ⌘"
            case kVK_RightShift: return "RIGHT ⇧"
            case kVK_Shift: return "LEFT ⇧"
            case kVK_RightControl: return "RIGHT ⌃"
            case kVK_Control: return "LEFT ⌃"
            case kVK_Function: return "FN"
            default: return "MOD \(keyCode)"
            }
        }
        var parts: [String] = []
        if modifiers.contains(.control) { parts.append("⌃") }
        if modifiers.contains(.option) { parts.append("⌥") }
        if modifiers.contains(.shift) { parts.append("⇧") }
        if modifiers.contains(.command) { parts.append("⌘") }
        if modifiers.contains(.function) { parts.append("FN") }
        parts.append(Self.keyName(for: keyCode))
        return parts.joined(separator: " ")
    }

    var localizedDescription: String {
        if isModifierOnly {
            switch Int(keyCode) {
            case kVK_RightOption: return VoiceStrings.text("Right Option")
            case kVK_Option: return VoiceStrings.text("Left Option")
            case kVK_RightCommand: return VoiceStrings.text("Right Command")
            case kVK_Command: return VoiceStrings.text("Left Command")
            case kVK_RightShift: return VoiceStrings.text("Right Shift")
            case kVK_Shift: return VoiceStrings.text("Left Shift")
            case kVK_RightControl: return VoiceStrings.text("Right Control")
            case kVK_Control: return VoiceStrings.text("Left Control")
            case kVK_Function: return VoiceStrings.text("Fn")
            default: return displayLabel
            }
        }
        return displayLabel
    }

    private static func keyName(for keyCode: UInt16) -> String {
        switch Int(keyCode) {
        case kVK_Space: return "SPACE"
        case kVK_Return: return "RETURN"
        case kVK_Tab: return "TAB"
        case kVK_Delete: return "DELETE"
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        default: return "KEY \(keyCode)"
        }
    }
}

struct GlobalHotkeyConfig: Codable, Equatable {
    static let defaultsKey = "localMic.hotkeyConfig"

    var enabled: Bool
    var mode: HotkeyTriggerMode
    var binding: HotkeyBinding

    static let `default` = GlobalHotkeyConfig(
        enabled: true,
        mode: .holdToTalk,
        binding: .defaultRightOption
    )

    static func load(from defaults: UserDefaults = MacPreferences.defaults) -> GlobalHotkeyConfig {
        guard let data = defaults.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode(GlobalHotkeyConfig.self, from: data) else {
            return .default
        }
        return decoded
    }

    func save(to defaults: UserDefaults = MacPreferences.defaults) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}

enum GlobalHotkeyInputEvent: Equatable {
    case flagsChanged(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, timestamp: TimeInterval)
    case keyDown(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, isRepeat: Bool, timestamp: TimeInterval)
    case keyUp(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, timestamp: TimeInterval)
}

enum GlobalHotkeyAction: Equatable {
    case none
    case startRecording
    case stopRecording
    case cancelRecording
}

/// Pure, deterministic state machine for global hotkey recognition.
/// Supports both modifier-only keys (e.g. Right Option) and key combinations (e.g. ⌥+Space)
/// in either Hold-to-Talk or Click-to-Toggle modes, with chord protection and Escape cancel.
struct GlobalHotkeyStateMachine {
    /// If another key is pressed shortly after pressing a solo modifier in hold-to-talk mode,
    /// treat it as a keyboard shortcut chord (e.g. `⌥+Backspace`) and cancel the accidental start.
    static let chordCancelWindow: TimeInterval = 0.25

    var config: GlobalHotkeyConfig {
        didSet {
            if oldValue != config {
                resetAllState()
            }
        }
    }

    private(set) var isRecording = false
    private var modifierHoldPressedAt: TimeInterval?
    private var modifierToggleArmed = false
    private var comboHoldActive = false

    init(config: GlobalHotkeyConfig = .default) {
        self.config = config
    }

    mutating func resetSession() {
        isRecording = false
        modifierHoldPressedAt = nil
        comboHoldActive = false
    }

    mutating func resetAllState() {
        isRecording = false
        modifierHoldPressedAt = nil
        modifierToggleArmed = false
        comboHoldActive = false
    }

    mutating func handle(_ event: GlobalHotkeyInputEvent) -> GlobalHotkeyAction {
        guard config.enabled else { return .none }

        // Escape always cancels an active Mac local recording.
        if case .keyDown(let keyCode, _, let isRepeat, _) = event,
           !isRepeat,
           keyCode == UInt16(kVK_Escape),
           isRecording {
            resetAllState()
            return .cancelRecording
        }

        if config.binding.isModifierOnly {
            return handleModifierOnly(event)
        } else {
            return handleKeyCombo(event)
        }
    }

    private mutating func handleModifierOnly(_ event: GlobalHotkeyInputEvent) -> GlobalHotkeyAction {
        let targetKey = config.binding.keyCode
        let targetFlag = HotkeyBinding.modifierFlag(forModifierKeyCode: targetKey) ?? config.binding.modifiers

        switch config.mode {
        case .holdToTalk:
            switch event {
            case .flagsChanged(let keyCode, let rawModifiers, let timestamp):
                let modifiers = rawModifiers.intersection(HotkeyBinding.relevantModifiers)
                let targetPresent = modifiers.contains(targetFlag)
                if !isRecording {
                    if keyCode == targetKey && modifiers == targetFlag {
                        isRecording = true
                        modifierHoldPressedAt = timestamp
                        return .startRecording
                    }
                    return .none
                } else {
                    if !targetPresent {
                        resetSession()
                        return .stopRecording
                    }
                    // Additional modifier pressed immediately after solo modifier -> likely a chord.
                    if modifiers != targetFlag,
                       let pressedAt = modifierHoldPressedAt,
                       timestamp - pressedAt <= Self.chordCancelWindow {
                        resetSession()
                        return .cancelRecording
                    }
                    return .none
                }

            case .keyDown(_, _, _, let timestamp):
                if isRecording,
                   let pressedAt = modifierHoldPressedAt,
                   timestamp - pressedAt <= Self.chordCancelWindow {
                    resetSession()
                    return .cancelRecording
                }
                return .none

            case .keyUp:
                return .none
            }

        case .toggle:
            switch event {
            case .flagsChanged(let keyCode, let rawModifiers, _):
                let modifiers = rawModifiers.intersection(HotkeyBinding.relevantModifiers)
                let targetPresent = modifiers.contains(targetFlag)
                if keyCode == targetKey && modifiers == targetFlag {
                    modifierToggleArmed = true
                    return .none
                }
                if modifierToggleArmed {
                    if !targetPresent && modifiers.isEmpty {
                        modifierToggleArmed = false
                        if isRecording {
                            isRecording = false
                            return .stopRecording
                        } else {
                            isRecording = true
                            return .startRecording
                        }
                    } else if modifiers != targetFlag {
                        // Combined with another modifier -> not a clean tap.
                        modifierToggleArmed = false
                    }
                }
                return .none

            case .keyDown:
                // Any non-modifier key pressed while holding the modifier disqualifies toggle tap.
                modifierToggleArmed = false
                return .none

            case .keyUp:
                return .none
            }
        }
    }

    private mutating func handleKeyCombo(_ event: GlobalHotkeyInputEvent) -> GlobalHotkeyAction {
        let targetKey = config.binding.keyCode
        let requiredModifiers = config.binding.modifiers

        switch config.mode {
        case .holdToTalk:
            switch event {
            case .keyDown(let keyCode, let rawModifiers, let isRepeat, _):
                guard !isRepeat, !isRecording else { return .none }
                let modifiers = rawModifiers.intersection(HotkeyBinding.relevantModifiers)
                if keyCode == targetKey && modifiers == requiredModifiers {
                    isRecording = true
                    comboHoldActive = true
                    return .startRecording
                }
                return .none

            case .keyUp(let keyCode, _, _):
                if isRecording && comboHoldActive && keyCode == targetKey {
                    resetSession()
                    return .stopRecording
                }
                return .none

            case .flagsChanged(_, let rawModifiers, _):
                if isRecording && comboHoldActive && !requiredModifiers.isEmpty {
                    let modifiers = rawModifiers.intersection(HotkeyBinding.relevantModifiers)
                    if !modifiers.isSuperset(of: requiredModifiers) {
                        resetSession()
                        return .stopRecording
                    }
                }
                return .none
            }

        case .toggle:
            switch event {
            case .keyDown(let keyCode, let rawModifiers, let isRepeat, _):
                guard !isRepeat else { return .none }
                let modifiers = rawModifiers.intersection(HotkeyBinding.relevantModifiers)
                guard keyCode == targetKey && modifiers == requiredModifiers else { return .none }
                if isRecording {
                    isRecording = false
                    return .stopRecording
                } else {
                    isRecording = true
                    return .startRecording
                }

            case .flagsChanged, .keyUp:
                return .none
            }
        }
    }
}

/// Global + local macOS keyboard monitor wired to `GlobalHotkeyStateMachine`.
/// Default: hold Right Option to speak, release to transcribe.
final class GlobalHotkeyMonitor {
    static let configDidChangeNotification = Notification.Name("VoxChordGlobalHotkeyConfigDidChange")

    private let defaults: UserDefaults
    private var stateMachine: GlobalHotkeyStateMachine
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private(set) var isRunning = false

    /// Temporarily pauses hotkey triggering (e.g. while the user records a new shortcut in Settings).
    var isSuspended = false {
        didSet {
            if isSuspended { stateMachine.resetAllState() }
        }
    }

    var onKeyboardEvent: ((NSEvent) -> Bool)?
    var onAction: ((GlobalHotkeyAction) -> Void)?

    var config: GlobalHotkeyConfig {
        get { stateMachine.config }
        set {
            guard stateMachine.config != newValue else { return }
            stateMachine.config = newValue
            newValue.save(to: defaults)
            IMicLog.write(
                "mac.hotkey",
                "config enabled=\(newValue.enabled) mode=\(newValue.mode.rawValue) binding=\(newValue.binding.displayLabel)"
            )
            NotificationCenter.default.post(name: Self.configDidChangeNotification, object: self)
        }
    }

    var isRecording: Bool { stateMachine.isRecording }

    init(defaults: UserDefaults = MacPreferences.defaults) {
        self.defaults = defaults
        self.stateMachine = GlobalHotkeyStateMachine(config: GlobalHotkeyConfig.load(from: defaults))
    }

    deinit {
        stop()
    }

    func start() {
        guard !isRunning else { return }
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .keyUp]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            self?.processNSEvent(event)
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.processNSEvent(event)
            return event
        }
        isRunning = true
        IMicLog.write(
            "mac.hotkey",
            "started enabled=\(config.enabled) mode=\(config.mode.rawValue) binding=\(config.binding.displayLabel)"
        )
    }

    func stop() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        isRunning = false
        stateMachine.resetAllState()
    }

    /// Resets active recording state when the coordinator rejects (`source_busy`) or aborts a session.
    func resetActiveSession() {
        stateMachine.resetSession()
    }

    private func processNSEvent(_ event: NSEvent) {
        guard !isSuspended, onKeyboardEvent?(event) != true else { return }
        let input: GlobalHotkeyInputEvent
        switch event.type {
        case .flagsChanged:
            input = .flagsChanged(
                keyCode: event.keyCode,
                modifiers: event.modifierFlags,
                timestamp: event.timestamp
            )
        case .keyDown:
            input = .keyDown(
                keyCode: event.keyCode,
                modifiers: event.modifierFlags,
                isRepeat: event.isARepeat,
                timestamp: event.timestamp
            )
        case .keyUp:
            input = .keyUp(
                keyCode: event.keyCode,
                modifiers: event.modifierFlags,
                timestamp: event.timestamp
            )
        default:
            return
        }

        let action = stateMachine.handle(input)
        guard action != .none else { return }
        if Thread.isMainThread {
            onAction?(action)
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.onAction?(action)
            }
        }
    }
}
