import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Structured outcome of a live AX attribute query.
/// Distinguishes confirmed absence (`kAXErrorNoValue`) from transient/busy/unsupported AX errors
/// (such as `.cannotComplete` or timeouts), which must never be treated as positive focus loss.
enum AXQueryOutcome<Value: Equatable>: Equatable {
    case value(Value)
    case missing
    case error(AXError)
}

/// Pure accessibility focus snapshot used to check for positive evidence of focus loss
/// without blocking weak-AX or non-AX applications (per AGENTS.md).
struct InputFocusSnapshot: Equatable {
    var hasFocusedWindow: Bool
    /// True when the application explicitly reported no focused window (e.g. desktop or all windows closed).
    var noFocusedWindowConfirmed: Bool
    var elementExists: Bool
    var role: String?
    var subrole: String?
    var editable: Bool?
    var enabled: Bool?
    var valueSettable: Bool
    var selectedTextSettable: Bool
    var selectedRangeReadable: Bool
    var insertionPointReadable: Bool
    var isTerminalApp: Bool
    /// True when one or more attribute queries on the focused element failed with a transient
    /// AX error (e.g. `.cannotComplete` / busy app timeout) rather than confirmed unsupported/noValue.
    var transientQueryError: Bool

    init(
        hasFocusedWindow: Bool,
        noFocusedWindowConfirmed: Bool = false,
        elementExists: Bool,
        role: String?,
        subrole: String?,
        editable: Bool?,
        enabled: Bool?,
        valueSettable: Bool,
        selectedTextSettable: Bool,
        selectedRangeReadable: Bool,
        insertionPointReadable: Bool,
        isTerminalApp: Bool,
        transientQueryError: Bool = false
    ) {
        self.hasFocusedWindow = hasFocusedWindow
        self.noFocusedWindowConfirmed = noFocusedWindowConfirmed
        self.elementExists = elementExists
        self.role = role
        self.subrole = subrole
        self.editable = editable
        self.enabled = enabled
        self.valueSettable = valueSettable
        self.selectedTextSettable = selectedTextSettable
        self.selectedRangeReadable = selectedRangeReadable
        self.insertionPointReadable = insertionPointReadable
        self.isTerminalApp = isTerminalApp
        self.transientQueryError = transientQueryError
    }

    static let none = InputFocusSnapshot(
        hasFocusedWindow: false,
        noFocusedWindowConfirmed: true,
        elementExists: false,
        role: nil,
        subrole: nil,
        editable: nil,
        enabled: nil,
        valueSettable: false,
        selectedTextSettable: false,
        selectedRangeReadable: false,
        insertionPointReadable: false,
        isTerminalApp: false
    )
}

enum InputFocusDecision: Equatable {
    case editable
    /// AX focus metadata is missing, unreadable, or ambiguous (e.g. Sublime, Zed, Qt/Flutter,
    /// Electron before AX tree construction, spreadsheet cells). Normal keyboard typing is allowed.
    case unknown(String)
    /// Positive evidence that focus is lost or sits on a clearly non-editable UI control.
    case focusLost(String)

    var allowsTyping: Bool {
        switch self {
        case .editable, .unknown: return true
        case .focusLost: return false
        }
    }

    var isEditable: Bool {
        if case .editable = self { return true }
        return false
    }

    func acceptsDirectInput(isTerminal: Bool) -> Bool {
        isEditable || (isTerminal && allowsTyping)
    }

    var isFocusLost: Bool {
        if case .focusLost = self { return true }
        return false
    }
}

enum InputFocusPolicy {
    /// Narrow set of unambiguous non-text-entry controls. Intentionally excludes table/list/cell
    /// and generic container roles (`AXCell`, `AXTable`, `AXRow`, `AXColumn`, `AXOutline`, `AXList`,
    /// `AXBrowser`, `AXGroup`, `AXScrollArea`, `AXWindow`) that may accept direct typing or rename.
    static let explicitNonEditableRoles: Set<String> = [
        "AXMenu", "AXMenuBar", "AXMenuBarItem", "AXMenuItem",
        "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXLink", "AXImage",
        "AXStaticText", "AXHeading", "AXToolbar", "AXTabGroup", "AXSlider", "AXSplitter",
        "AXSplitGroup", "AXScrollBar", "AXDockItem", "AXBusyIndicator", "AXProgressIndicator",
        "AXDisclosureTriangle", "AXIncrementor", "AXColorWell"
    ]

    static let cursorNavigationRoles = explicitNonEditableRoles.union(["AXRow", "AXList", "AXTab"])

    static let textInputRoles: Set<String> = [
        kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField"
    ]

    static func evaluate(_ snapshot: InputFocusSnapshot) -> InputFocusDecision {
        if snapshot.editable == false {
            return .focusLost("not_editable")
        }
        if !snapshot.elementExists {
            if snapshot.isTerminalApp && snapshot.hasFocusedWindow {
                return .editable
            }
            if !snapshot.hasFocusedWindow && snapshot.noFocusedWindowConfirmed {
                return .focusLost("no_focused_window")
            }
            // Per AGENTS.md, normal typing does not require a readable AX text field.
            return .unknown("no_focused_element")
        }
        let role = snapshot.role ?? ""
        if explicitNonEditableRoles.contains(role) {
            if snapshot.editable == true { return .editable }
            return .focusLost("non_editable_role:\(role)")
        }
        if role == "AXWebArea" {
            if snapshot.editable == true || snapshot.valueSettable || snapshot.selectedTextSettable {
                return .editable
            }
            if snapshot.transientQueryError {
                return .unknown("ax_query_error")
            }
            return .focusLost("non_editable_web_area")
        }
        if role == kAXTextAreaRole {
            // Read-only NSTextView (Mail viewer, Help, transcript pane) often exposes
            // AXInsertionPointLineNumber while neither AXValue nor AXSelectedText is settable.
            if snapshot.editable == true
                || snapshot.valueSettable
                || snapshot.selectedTextSettable
                || snapshot.isTerminalApp {
                return .editable
            }
            if snapshot.transientQueryError {
                return .unknown("ax_query_error")
            }
            return .focusLost("readonly_text_area")
        }
        if textInputRoles.contains(role) {
            if snapshot.editable == true
                || snapshot.valueSettable
                || snapshot.selectedTextSettable
                || snapshot.isTerminalApp {
                return .editable
            }
            return .unknown("unconfirmed_text_role:\(role)")
        }
        if snapshot.editable == true || snapshot.valueSettable || snapshot.selectedTextSettable {
            return .editable
        }
        if snapshot.isTerminalApp && snapshot.hasFocusedWindow {
            return .editable
        }
        return .unknown(role.isEmpty ? "unknown_role" : "ambiguous_role:\(role)")
    }

    static func evaluateLiveQuery(
        userIntervened: Bool,
        activeAppMatches: Bool,
        hadInitialWindow: Bool,
        windowQuery: AXQueryOutcome<Bool>,
        hadInitialElement: Bool,
        requireSameElement: Bool,
        elementQuery: AXQueryOutcome<Bool>,
        snapshot: () -> InputFocusSnapshot
    ) -> InputFocusDecision {
        guard !userIntervened else { return .focusLost("user_intervened") }
        guard activeAppMatches else { return .focusLost("active_app_changed") }

        switch windowQuery {
        case .value(let matchesInitial):
            if hadInitialWindow && !matchesInitial {
                return .focusLost("window_changed")
            }
        case .missing:
            if hadInitialWindow {
                return .focusLost("window_changed")
            }
        case .error:
            // Busy/transient AX error (e.g. .cannotComplete / timeout) is never positive evidence of focus loss.
            break
        }

        switch elementQuery {
        case .value(let matchesInitial):
            if hadInitialElement && requireSameElement && !matchesInitial {
                return .focusLost("element_changed")
            }
            return evaluate(snapshot())
        case .missing:
            if hadInitialElement {
                return .focusLost("element_lost")
            }
            return evaluate(snapshot())
        case .error(let axError):
            // Any non-.noValue AX error on focused-element lookup must stay .unknown so busy apps keep typing.
            return .unknown("ax_element_error:\(axError.rawValue)")
        }
    }

    static func windowValidationInterrupted(
        hadInitialWindow: Bool,
        windowQuery: AXQueryOutcome<Bool>
    ) -> Bool {
        guard hadInitialWindow else { return false }
        switch windowQuery {
        case .value(let matchesInitial): return !matchesInitial
        case .missing: return true
        case .error: return false
        }
    }
}

/// Persists and applies the Mac preference for copying retained text to the system
/// clipboard when focus loss blocks automatic typing. Defaults to off so existing
/// user clipboards are never overwritten unless explicitly opted in.
enum FocusLossClipboardPolicy {
    static let preferenceKey = "autoCopyOnFocusLoss"
    static let defaultEnabled = false

    static func isEnabled(defaults: UserDefaults) -> Bool {
        defaults.object(forKey: preferenceKey) as? Bool ?? defaultEnabled
    }

    static func setEnabled(_ enabled: Bool, defaults: UserDefaults) {
        defaults.set(enabled, forKey: preferenceKey)
    }

    @discardableResult
    static func backupIfEnabled(
        _ text: String,
        defaults: UserDefaults,
        writeClipboard: (String) -> Void = { value in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
        }
    ) -> Bool {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, isEnabled(defaults: defaults) else { return false }
        writeClipboard(clean)
        return true
    }
}

/// A read-only AX presentation may insert line breaks when the editor wraps.
/// Match the complete emitted suffix and its anchor, never just a character count.
enum InputRangeMatcher {
    static func range(in rendered: String, location: Int, text: String, context: String) -> CFRange? {
        guard !text.isEmpty else { return nil }
        let units = rendered.utf16
        var cursor = units.endIndex
        func consume(_ expected: String, ignoringContextBreaks: Bool = false) -> Bool {
            for wanted in expected.utf16.reversed() {
                if ignoringContextBreaks, wanted == 10 || wanted == 13 { continue }
                var matched = false
                while cursor != units.startIndex {
                    let previous = units.index(before: cursor)
                    let actual = units[previous]
                    cursor = previous
                    if actual == wanted { matched = true; break }
                    if actual != 10 && actual != 13 { return false }
                }
                if !matched { return false }
            }
            return true
        }
        guard consume(text) else { return nil }
        let start = cursor
        guard consume(context, ignoringContextBreaks: true) else { return nil }
        let offset = units.distance(from: units.startIndex, to: start)
        return CFRange(location: location + offset, length: units.count - offset)
    }
}

enum InputTailTransaction {
    enum Outcome { case applied, needsConfirmation, keyboard, blocked }

    /// Selection can be recovered before a text write. Once a write was attempted,
    /// a failure is ambiguous: never replay it through a second delivery channel.
    static func perform(
        select: () -> Bool, verify: () -> Bool, restoreOriginal: () -> Bool,
        write: () -> Bool, restoreFinal: () -> Bool
    ) -> Outcome {
        guard select(), verify() else { return restoreOriginal() ? .keyboard : .blocked }
        guard write() else { return .needsConfirmation }
        return restoreFinal() ? .applied : .needsConfirmation
    }
}

/// Prefer verified AX ranges; keyboard compatibility is explicitly authorized for
/// unreadable/unreliable targets and stops on any external input or app switch.
final class InputTarget {
    /// Explicit whole-field clear, separate from streaming tail revisions. A keyboard
    /// fallback deletes only after the complete, unchanged editable field is selected.
    static func clearFocusedText(pid: pid_t, completion: @escaping (Bool) -> Void) {
        let target = capture(pid: pid)
        func finish(_ applied: Bool, _ reason: String) {
            IMicLog.write("mac.input", "clear applied=\(applied) reason=\(reason)")
            completion(applied)
        }
        func acquire() {
            guard !target.userIntervened, target.compatibilityFocusMatches(),
                  let element = focusedElement(pid: pid) else { finish(false, "focus_unavailable"); return }
            func attribute(_ name: String) -> String? {
                var value: CFTypeRef?
                guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
                return value as? String
            }
            let valueSettable = isSettable(kAXValueAttribute, on: element)
            let selectedTextSettable = isSettable(kAXSelectedTextAttribute, on: element)
            var editable: CFTypeRef?
            _ = AXUIElementCopyAttributeValue(element, kAXIsEditableAttribute as CFString, &editable)
            guard clearRoleAllowed(attribute(kAXRoleAttribute), valueSettable: valueSettable,
                      selectedTextSettable: selectedTextSettable,
                      subrole: attribute(kAXSubroleAttribute), editable: editable as? Bool),
                  let original = attribute(kAXValueAttribute) else { finish(false, "not_readable_editable_text"); return }
            guard !original.isEmpty else { finish(true, "already_empty"); return }
            func owns() -> Bool { target.isFocused(element) }
            func post(_ key: CGKeyCode, flags: CGEventFlags = []) -> Bool {
                guard owns(), let source = CGEventSource(stateID: .privateState),
                      let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
                      let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else { return false }
                for event in [down, up] {
                    event.flags = flags
                    event.setIntegerValueField(.eventSourceUserData, value: keyboardEventTag)
                    event.postToPid(pid)
                }
                return true
            }
            func verifyEmpty(until deadline: Date, keyboard: Bool) {
                guard owns() else { finish(false, "user_or_focus_changed"); return }
                if attribute(kAXValueAttribute)?.isEmpty == true { finish(true, keyboard ? "verified_keyboard" : "verified_value"); return }
                guard Date() < deadline else { finish(false, "empty_not_confirmed"); return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { verifyEmpty(until: deadline, keyboard: keyboard) }
            }
            func selectAndClear() {
                guard owns(), attribute(kAXValueAttribute) == original, target.inputMonitor != nil,
                      let previousSelection = selectedRange(element), post(0, flags: .maskCommand) else {
                    finish(false, "selection_fallback_unavailable"); return
                }
                let deadline = Date().addingTimeInterval(0.4)
                func verifySelection() {
                    guard owns(), attribute(kAXValueAttribute) == original else { finish(false, "user_or_text_changed"); return }
                    if clearSelectionMatches(original: original, current: attribute(kAXValueAttribute), selected: selectedRange(element)) {
                        guard post(51) else { finish(false, "delete_unavailable"); return }
                        verifyEmpty(until: Date().addingTimeInterval(0.4), keyboard: true)
                        return
                    }
                    guard Date() < deadline else {
                        // Restore our selection without touching text. Do not move a caret
                        // after the user or another application has taken control.
                        if owns(), attribute(kAXValueAttribute) == original {
                            _ = setRange(previousSelection, on: element)
                        }
                        finish(false, "whole_field_selection_not_confirmed"); return
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.03, execute: verifySelection)
                }
                verifySelection()
            }
            guard owns() else { finish(false, "focus_changed"); return }
            guard valueSettable else { selectAndClear(); return }
            let result = AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, "" as CFString)
            let deadline = Date().addingTimeInterval(0.2)
            func verifyValue() {
                guard owns() else { finish(false, "user_or_focus_changed"); return }
                let current = attribute(kAXValueAttribute)
                if current?.isEmpty == true { finish(true, "verified_value"); return }
                guard current == original else { finish(false, "text_changed_after_value_write"); return }
                if result != .success || Date() >= deadline { selectAndClear(); return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.03, execute: verifyValue)
            }
            verifyValue()
        }
        // Electron's documented switch exposes a real text field instead of an
        // opaque web surface. This requests app AX support, never TCC permission.
        let application = AXUIElementCreateApplication(pid)
        if focusedElement(pid: pid) == nil,
           AXUIElementSetAttributeValue(application, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: acquire)
        } else { acquire() }
    }

    /// Terminal emulators by bundle, or a terminal pane inside an editor by the
    /// focused control's role description, title, description or identifier.
    static func looksLikeTerminal(pid: pid_t, element: AXUIElement?) -> Bool {
        let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        var resolvedElement = element
        if resolvedElement == nil {
            let application = appElement(pid: pid)
            _ = AXUIElementSetAttributeValue(application, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            resolvedElement = focusedElement(pid: pid)
        }
        guard let resolvedElement else {
            return TypedTextSafety.isTerminal(bundleIdentifier: bundle, labels: [])
        }
        let labels = [kAXRoleDescriptionAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXIdentifierAttribute, kAXHelpAttribute]
            .map { name -> String? in
                var value: CFTypeRef?
                return AXUIElementCopyAttributeValue(resolvedElement, name as CFString, &value) == .success ? value as? String : nil
            }
        return TypedTextSafety.isTerminal(bundleIdentifier: bundle, labels: labels)
    }

    static func isSecureInputActive(
        element: AXUIElement?,
        secureEventInput: Bool = IsSecureEventInputEnabled(),
        role: String? = nil,
        subrole: String? = nil,
        protectedContent: Bool? = nil
    ) -> Bool {
        if secureEventInput { return true }
        let resolvedRole = role ?? element.flatMap { stringAttribute(kAXRoleAttribute, on: $0) }
        let resolvedSubrole = subrole ?? element.flatMap { stringAttribute(kAXSubroleAttribute, on: $0) }
        if resolvedRole == "AXSecureTextField" || resolvedSubrole == kAXSecureTextFieldSubrole {
            return true
        }
        let resolvedProtected = protectedContent ?? element.flatMap { boolAttribute("AXProtectedContent", on: $0) }
        return resolvedProtected == true
    }

    static func clearRoleAllowed(_ role: String?, valueSettable: Bool,
                                 selectedTextSettable: Bool? = nil, subrole: String? = nil,
                                 editable: Bool? = nil) -> Bool {
        editable != false && (valueSettable || selectedTextSettable == true)
            && (editable == true || selectedTextSettable != false) && subrole != "AXSecureTextField"
            && [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role ?? "")
    }

    static func clearSelectionMatches(original: String, current: String?, selected: CFRange?) -> Bool {
        guard !original.isEmpty, current == original, let selected else { return false }
        return selected.location == 0 && selected.length == original.utf16.count
    }
    enum InitialPreparation { case ready, collapseSelection, changed }

    static func keyboardInitialPreparation(selection: CFRange?) -> InitialPreparation {
        // Unknown is not selected. A speculative Right key can accept an editor's
        // ghost completion before the first dictated character reaches it.
        selection.map { $0.length > 0 ? .collapseSelection : .ready } ?? .ready
    }
    enum Validation {
        case ready
        case waiting(String)
        case interrupted(String)
    }
    enum Mode: String {
        case verifiedRange = "verified_range"
        case keyboard = "keyboard_compatibility"
        case finalOnly = "final_only"
    }
    enum Replacement { case applied, pending, blocked }
    enum PendingResolution { case none, waiting, applied(String), blocked }
    private struct PendingReplacement {
        let next: String
        let deadline: Date
        var attemptedCaretRecovery = false
    }
    private var pendingReplacement: PendingReplacement?

    private static let rexBundle = "com.superlogical.rex"

    static func initialMode(bundleIdentifier: String?, electron: Bool = false, webArea: Bool = false, canObserveRange: Bool) -> Mode {
        // Rex and Otty expose rendered screen offsets that drift from the
        // TUI editor cursor on redraw. Codex's
        // rich-text composer advertises range support but AX tail selection can
        // leave a visible selection/formatting popover when replacement fails.
        // Electron editors (Qoder, Cursor, VS Code, Claude) expose ranges only once
        // AXManualAccessibility is on, which the polish sweep requests; their
        // Monaco/rich-text inputs move the real caret asynchronously, so AX tail
        // edits land in the wrong place and leave stray text after the result.
        // WKWebView (WebKit2) and Tauri web areas update DOM selection and consume
        // key events asynchronously across UIProcess and WebContent; large
        // backspace bursts get dropped and leave unpolished prefixes or truncated
        // tails. Deliver only the final polished text once instead of streaming.
        // Choose the mode before any range mutation, not after a timeout.
        if electron { return .keyboard }
        if webArea { return .finalOnly }
        switch bundleIdentifier {
        case rexBundle, "io.appmakes.otty", "com.openai.codex": return .keyboard
        case "com.industryai.duiyoudakaifa": return .finalOnly
        default: return canObserveRange ? .verifiedRange : .keyboard
        }
    }

    static func isInsideWebArea(_ element: AXUIElement?) -> Bool {
        var current = element
        var depth = 0
        while let node = current, depth < 24 {
            var role: CFTypeRef?
            if AXUIElementCopyAttributeValue(node, kAXRoleAttribute as CFString, &role) == .success,
               role as? String == "AXWebArea" {
                return true
            }
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(node, kAXParentAttribute as CFString, &parent) == .success,
                  let parentElement = parent,
                  CFGetTypeID(parentElement) == AXUIElementGetTypeID() else {
                return false
            }
            current = unsafeBitCast(parentElement, to: AXUIElement.self)
            depth += 1
        }
        return false
    }

    static func isElectron(_ bundleURL: URL?) -> Bool {
        guard let bundleURL else { return false }
        let framework = bundleURL.appendingPathComponent("Contents/Frameworks/Electron Framework.framework")
        return FileManager.default.fileExists(atPath: framework.path)
    }

    let pid: pid_t
    private let element: AXUIElement?
    private let initialWindow: AXUIElement?
    private let initialSelection: CFRange?
    private var ownedStart: Int?
    private let leadingContext: String?
    static let keyboardEventTag = Int64.random(in: 1...Int64.max)

    private(set) var mode: Mode
    let isWebArea: Bool
    let isTerminal: Bool
    private let isRex: Bool
    var allowsStreaming: Bool { mode != .finalOnly }
    var requiresConfirmation: Bool { mode == .verifiedRange }
    var visualElement: AXUIElement? { element }
    var hasUserIntervened: Bool { userIntervened }
    var permitsVisualEffect: Bool { !userIntervened && compatibilityFocusMatches() }
    private let replacesSelectionDirectly: Bool
    private var inputMonitor: Any?
    private var applicationMonitor: NSObjectProtocol?
    private var userIntervened = false

    /// Bounded messaging timeout used exclusively on dedicated read-only focus probes.
    /// Never applied to captured AXUIElement handles used for AX writes, isFocused, or clear.
    private static let axProbeMessagingTimeout: Float = 0.2

    private static func appElement(pid: pid_t, probeTimeout: Bool = false) -> AXUIElement {
        let application = AXUIElementCreateApplication(pid)
        if probeTimeout {
            _ = AXUIElementSetMessagingTimeout(application, axProbeMessagingTimeout)
        }
        return application
    }

    static func capture(pid: pid_t) -> InputTarget {
        let application = NSRunningApplication(processIdentifier: pid)
        let electron = isElectron(application?.bundleURL)
        let element = focusedElement(pid: pid)
        let window = focusedWindow(pid: pid)
        let selection = element.flatMap(selectedRange)
        var canObserve = false
        var canReplace = false
        if let element, selection != nil {
            var names: CFArray?
            canObserve = AXUIElementCopyParameterizedAttributeNames(element, &names) == .success
                && (names as? [String])?.contains(kAXStringForRangeParameterizedAttribute) == true
            canReplace = canObserve && isSettable(kAXSelectedTextRangeAttribute, on: element)
                && isSettable(kAXSelectedTextAttribute, on: element)
        }
        let webArea = isInsideWebArea(element)
        let terminal = looksLikeTerminal(pid: pid, element: element)
        return InputTarget(pid: pid, element: element, initialWindow: window, initialSelection: selection,
                           mode: initialMode(bundleIdentifier: application?.bundleIdentifier,
                                             electron: electron,
                                             webArea: webArea,
                                             canObserveRange: canObserve),
                           isWebArea: webArea || application?.bundleIdentifier == "com.industryai.duiyoudakaifa",
                           isTerminal: terminal, isRex: application?.bundleIdentifier == rexBundle,
                           replacesSelectionDirectly: canReplace)
    }

    private init(pid: pid_t, element: AXUIElement?, initialWindow: AXUIElement?, initialSelection: CFRange?,
                 mode: Mode, isWebArea: Bool, isTerminal: Bool, isRex: Bool, replacesSelectionDirectly: Bool) {
        self.pid = pid
        self.element = element
        self.initialWindow = initialWindow
        self.initialSelection = initialSelection
        self.mode = mode
        self.isWebArea = isWebArea
        self.isTerminal = isTerminal
        self.isRex = isRex
        self.replacesSelectionDirectly = replacesSelectionDirectly
        let start = initialSelection.map { $0.location + $0.length }
        ownedStart = start
        if mode == .verifiedRange, let start, let element {
            let count = min(32, start)
            leadingContext = Self.text(in: CFRange(location: start - count, length: count), on: element)
        } else {
            leadingContext = nil
        }
        inputMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            // Only inspect origin metadata, never key contents. Terminal AX cursors
            // can stay parked while the application's own editor cursor moves.
            guard event.cgEvent?.getIntegerValueField(.eventSourceUserData) != Self.keyboardEventTag else { return }
            self?.userIntervened = true
        }
        applicationMonitor = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != self?.pid else { return }
            self?.userIntervened = true
        }
        if Self.isSecureInputActive(element: element) {
            self.mode = .finalOnly
        } else if inputMonitor == nil, mode == .keyboard || !replacesSelectionDirectly {
            self.mode = .finalOnly
        }
    }

    deinit {
        if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }
        if let applicationMonitor { NSWorkspace.shared.notificationCenter.removeObserver(applicationMonitor) }
    }

    private static func isTransientAXError(_ error: AXError) -> Bool {
        switch error {
        case .success, .noValue, .attributeUnsupported, .parameterizedAttributeUnsupported, .notImplemented:
            return false
        default:
            return true
        }
    }

    static func focusSnapshot(
        pid: pid_t,
        element: AXUIElement?,
        hasFocusedWindow: Bool,
        noFocusedWindowConfirmed: Bool = false,
        isTerminalApp: Bool
    ) -> InputFocusSnapshot {
        guard let element else {
            return InputFocusSnapshot(
                hasFocusedWindow: hasFocusedWindow,
                noFocusedWindowConfirmed: noFocusedWindowConfirmed,
                elementExists: false,
                role: nil,
                subrole: nil,
                editable: nil,
                enabled: nil,
                valueSettable: false,
                selectedTextSettable: false,
                selectedRangeReadable: false,
                insertionPointReadable: false,
                isTerminalApp: isTerminalApp,
                transientQueryError: false
            )
        }
        // Scope the probe timeout strictly to this read-only inspection and restore the
        // system default timeout (0) immediately so write handles never inherit a short cap.
        _ = AXUIElementSetMessagingTimeout(element, axProbeMessagingTimeout)
        defer { _ = AXUIElementSetMessagingTimeout(element, 0) }
        var transientError = false
        let roleQuery = probeStringAttribute(kAXRoleAttribute, on: element)
        if roleQuery.transientError { transientError = true }
        let subroleQuery = probeStringAttribute(kAXSubroleAttribute, on: element)
        if subroleQuery.transientError { transientError = true }
        let editableQuery = probeBoolAttribute(kAXIsEditableAttribute, on: element)
        if editableQuery.transientError { transientError = true }
        let enabledQuery = probeBoolAttribute(kAXEnabledAttribute, on: element)
        if enabledQuery.transientError { transientError = true }
        let valueSettableQuery = probeSettable(kAXValueAttribute, on: element)
        if valueSettableQuery.transientError { transientError = true }
        let selectedTextSettableQuery = probeSettable(kAXSelectedTextAttribute, on: element)
        if selectedTextSettableQuery.transientError { transientError = true }
        let selectedRangeReadable = selectedRange(element) != nil
        let insertionPointReadable = attributeExists(kAXInsertionPointLineNumberAttribute, on: element)
        return InputFocusSnapshot(
            hasFocusedWindow: hasFocusedWindow,
            noFocusedWindowConfirmed: noFocusedWindowConfirmed,
            elementExists: true,
            role: roleQuery.value,
            subrole: subroleQuery.value,
            editable: editableQuery.value,
            enabled: enabledQuery.value,
            valueSettable: valueSettableQuery.value,
            selectedTextSettable: selectedTextSettableQuery.value,
            selectedRangeReadable: selectedRangeReadable,
            insertionPointReadable: insertionPointReadable,
            isTerminalApp: isTerminalApp,
            transientQueryError: transientError
        )
    }

    static func secureFocus() -> Bool {
        if IsSecureEventInputEnabled() { return true }
        guard AXIsProcessTrusted(), let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return false }
        guard case .value(let element) = probeFocusedElement(pid: pid) else { return false }
        return isSecureInputActive(element: element)
    }

    // A toolbar or link can leave the old editor focused. Check the actual hit as well.
    static func clickedPID(at point: CGPoint) -> pid_t? {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success,
              let hit, !isSecureInputActive(element: hit) else { return nil }
        let role = stringAttribute(kAXRoleAttribute, on: hit) ?? ""
        guard !InputFocusPolicy.cursorNavigationRoles.contains(role) else { return nil }
        var pid: pid_t = 0
        guard AXUIElementGetPid(hit, &pid) == .success, pid != getpid() else { return nil }
        return pid
    }

    // Terminals may expose only a focused window. Tolerate missing AX metadata,
    // never a different window, element, secure field or navigation control.
    var hasFocusedInput: Bool {
        let decision = currentFocusDecision(strict: true)
        if isTerminal, decision == .focusLost("unverified") {
            return currentFocusDecision().allowsTyping
        }
        return decision.acceptsDirectInput(isTerminal: isTerminal)
    }

    func currentFocusDecision(strict: Bool = false) -> InputFocusDecision {
        guard !userIntervened else { return .focusLost("user_intervened") }
        guard compatibilityFocusMatches() else { return .focusLost("active_app_changed") }
        let windowOutcome = Self.probeFocusedWindow(pid: pid)
        let windowComparison: AXQueryOutcome<Bool>
        let hasFocusedWindow: Bool
        let noFocusedWindowConfirmed: Bool
        switch windowOutcome {
        case .value(let currentWindow):
            hasFocusedWindow = true
            noFocusedWindowConfirmed = false
            windowComparison = .value(initialWindow.map { CFEqual(currentWindow, $0) } ?? true)
        case .missing:
            hasFocusedWindow = false
            noFocusedWindowConfirmed = true
            windowComparison = .missing
        case .error(let axError):
            hasFocusedWindow = false
            noFocusedWindowConfirmed = false
            windowComparison = .error(axError)
        }

        let elementOutcome = Self.probeFocusedElement(pid: pid)
        let elementComparison: AXQueryOutcome<Bool>
        let currentElement: AXUIElement?
        switch elementOutcome {
        case .value(let probedElement):
            currentElement = probedElement
            elementComparison = .value(element.map { CFEqual(probedElement, $0) } ?? true)
        case .missing:
            currentElement = nil
            elementComparison = .missing
        case .error(let axError):
            currentElement = nil
            elementComparison = .error(axError)
        }

        if strict {
            if noFocusedWindowConfirmed { return .focusLost("no_focused_window") }
            if Self.isSecureInputActive(element: currentElement) { return .focusLost("secure") }
            if let currentElement, Self.probeBoolAttribute(kAXEnabledAttribute, on: currentElement).value == false {
                return .focusLost("disabled")
            }
            if element != nil, case .error = elementOutcome { return .focusLost("unverified") }
            if initialWindow != nil, case .error = windowOutcome { return .focusLost("unverified") }
            if let currentElement, let role = Self.stringAttribute(kAXRoleAttribute, on: currentElement),
               InputFocusPolicy.cursorNavigationRoles.contains(role) {
                return .focusLost("navigation")
            }
        }
        return InputFocusPolicy.evaluateLiveQuery(
            userIntervened: userIntervened,
            activeAppMatches: compatibilityFocusMatches(),
            hadInitialWindow: initialWindow != nil,
            windowQuery: windowComparison,
            hadInitialElement: element != nil,
            requireSameElement: strict || isRex || mode != .keyboard,
            elementQuery: elementComparison,
            snapshot: {
                Self.focusSnapshot(
                    pid: pid,
                    element: currentElement,
                    hasFocusedWindow: hasFocusedWindow,
                    noFocusedWindowConfirmed: noFocusedWindowConfirmed,
                    isTerminalApp: isTerminal
                )
            }
        )
    }

    func prepareInitialInsertion() -> InitialPreparation {
        guard currentFocusDecision().allowsTyping else { return .changed }
        if mode == .keyboard {
            return Self.keyboardInitialPreparation(selection: Self.focusedElement(pid: pid).flatMap(Self.selectedRange))
        }
        guard let element else { return .ready }
        guard isFocused(element) else { return .changed }
        guard let initialSelection else { return .collapseSelection }
        guard let current = Self.selectedRange(element), Self.equal(current, initialSelection) else { return .changed }
        guard initialSelection.length > 0 else { return .ready }
        let caret = CFRange(location: initialSelection.location + initialSelection.length, length: 0)
        // Collapse an existing selection, preserving its contents instead of replacing it.
        return Self.setRange(caret, on: element) ? .ready : .collapseSelection
    }

    func validate(_ committed: String) -> Validation {
        guard !userIntervened else { return .interrupted("user_input") }
        guard compatibilityFocusMatches() else { return .interrupted("active_app_changed") }
        if let initialWindow {
            let windowComparison: AXQueryOutcome<Bool>
            switch Self.probeFocusedWindow(pid: pid) {
            case .value(let currentWindow):
                windowComparison = .value(CFEqual(currentWindow, initialWindow))
            case .missing:
                windowComparison = .missing
            case .error(let axError):
                windowComparison = .error(axError)
            }
            if InputFocusPolicy.windowValidationInterrupted(hadInitialWindow: true, windowQuery: windowComparison) {
                return .interrupted("window_changed")
            }
        }
        if mode == .keyboard {
            // Ignore Rex's drifting caret offset, but keep the captured pane
            // and never backspace over a fresh selection.
            if isRex, let element {
                guard case .value(let current) = Self.probeFocusedElement(pid: pid),
                      CFEqual(current, element), Self.selectedRange(current)?.length ?? 0 == 0 else {
                    userIntervened = true
                    return .interrupted("focus_or_selection_changed")
                }
            }
            if Self.isSecureInputActive(element: element) {
                userIntervened = true
                return .interrupted("secure_input")
            }
            return .ready
        }
        guard let element, isFocused(element) else { return .interrupted("focus_changed") }
        guard allowsStreaming, let start = ownedStart,
              let caret = Self.selectedRange(element) else { return .waiting("range_unavailable") }
        let count = committed.utf16.count
        if caret.length == 0, caret.location == start + count,
           Self.text(in: CFRange(location: start, length: count), on: element) == committed {
            return .ready
        }
        // Read-only AX surfaces can add display-only line breaks and move their
        // offsets during wrapping/scrolling. Verify the actual span, not an
        // assumed caret = start + UTF-16 count. Editable AX fields stay exact.
        if !replacesSelectionDirectly, !committed.isEmpty, caret.length == 0,
           let leadingContext {
            let windowLength = min(caret.location, 2 * (count + leadingContext.utf16.count) + 2)
            let windowStart = caret.location - windowLength
            if let rendered = Self.text(in: CFRange(location: windowStart, length: windowLength), on: element),
               rendered.utf16.count == windowLength,
               let range = InputRangeMatcher.range(in: rendered, location: windowStart,
                                                   text: committed, context: leadingContext),
               !leadingContext.isEmpty || range.location == start {
                if ownedStart != range.location {
                    IMicLog.write("mac.input", "range rebased from=\(start) to=\(range.location) span=\(range.length) chars=\(count)")
                }
                ownedStart = range.location
                return .ready
            }
        }
        return .waiting("caret=\(caret.location):\(caret.length) expected=\(start + count) chars=\(count)")
    }

    func replaceTail(
        previous: String, next: String, revision: TextRevision,
        keyboardRevision: (Int, String) -> Bool
    ) -> Replacement {
        guard revision.deleteCount > 0, revision.deleteCount <= previous.count,
              pendingReplacement == nil,
              case .ready = validate(previous) else { return .blocked }
        if mode == .keyboard {
            return keyboardRevision(revision.deleteCount, revision.insertion) ? .applied : .blocked
        }
        guard let element, let start = ownedStart else { return .blocked }
        if !replacesSelectionDirectly {
            return keyboardRevision(revision.deleteCount, revision.insertion) ? .applied : .blocked
        }
        let tail = previous.suffix(revision.deleteCount)
        let range = CFRange(location: start + previous.utf16.count - tail.utf16.count, length: tail.utf16.count)
        let outcome = InputTailTransaction.perform(
            select: { Self.setRange(range, on: element) },
            verify: {
                guard self.isFocused(element),
                      let selected = Self.text(in: range, on: element), selected.utf16.elementsEqual(tail.utf16),
                      let current = Self.selectedRange(element) else { return false }
                return Self.equal(current, range)
            },
            restoreOriginal: {
                let caret = CFRange(location: start + previous.utf16.count, length: 0)
                guard self.isFocused(element),
                      Self.text(in: CFRange(location: start, length: previous.utf16.count), on: element) == previous,
                      let current = Self.selectedRange(element),
                      Self.equal(current, range) || Self.equal(current, caret) else { return false }
                return (Self.equal(current, caret) || Self.setRange(caret, on: element))
                    && self.enableKeyboardCompatibility()
            },
            write: {
                guard self.isFocused(element), let current = Self.selectedRange(element),
                      Self.equal(current, range) else { return false }
                return AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString,
                                                   revision.insertion as CFString) == .success
            },
            restoreFinal: {
                self.isFocused(element)
                    && Self.setRange(CFRange(location: start + next.utf16.count, length: 0), on: element)
            }
        )
        switch outcome {
        case .applied:
            // Even a successful AX setter is not an editor acceptance receipt.
            // Keep ownership of reconciliation so a timeout cannot replay it.
            pendingReplacement = PendingReplacement(next: next, deadline: Date().addingTimeInterval(1.5))
            return .pending
        case .keyboard:
            IMicLog.write("mac.input", "mode=keyboard_compatibility reason=ax_selection_recovered")
            return keyboardRevision(revision.deleteCount, revision.insertion) ? .applied : .blocked
        case .needsConfirmation:
            pendingReplacement = PendingReplacement(next: next, deadline: Date().addingTimeInterval(0.3))
            IMicLog.write("mac.input", "AX write outcome uncertain; reconciling without replay")
            return .pending
        case .blocked: return .blocked
        }
    }

    func settlePendingReplacement() -> PendingResolution {
        guard var pending = pendingReplacement else { return .none }
        if case .ready = validate(pending.next) {
            pendingReplacement = nil
            return .applied(pending.next)
        }
        guard !userIntervened, let element, isFocused(element), let start = ownedStart,
              Date() < pending.deadline else {
            pendingReplacement = nil
            return .blocked
        }
        // Recover a stranded selection only after the complete NEW span is visible
        // and the selection is entirely inside it. Never restore a stale old caret.
        if !pending.attemptedCaretRecovery,
           Self.text(in: CFRange(location: start, length: pending.next.utf16.count), on: element) == pending.next,
           let selection = Self.selectedRange(element), selection.location >= start,
           selection.location + selection.length <= start + pending.next.utf16.count {
            pending.attemptedCaretRecovery = true
            pendingReplacement = pending
            _ = Self.setRange(CFRange(location: start + pending.next.utf16.count, length: 0), on: element)
        }
        return .waiting
    }

    func enableKeyboardCompatibility() -> Bool {
        guard pendingReplacement == nil, inputMonitor != nil, !userIntervened,
              !Self.isSecureInputActive(element: element), currentFocusDecision().allowsTyping else { return false }
        mode = .keyboard
        return true
    }

    private func compatibilityFocusMatches() -> Bool {
        // AX element identity can be missing/stale in precisely these editors.
        // The captured app plus user-input/app-switch monitors own this mode.
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }

    private func isFocused(_ element: AXUIElement) -> Bool {
        guard !userIntervened, compatibilityFocusMatches(),
              let focused = Self.focusedElement(pid: pid) else { return false }
        return CFEqual(focused, element)
    }

    /// Standard focused-element lookup using default system AX timeout (for capture, isFocused, clear, and AX writes).
    private static func focusedElement(pid: pid_t) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement(pid: pid), kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    /// Standard focused-window lookup using default system AX timeout (for capture).
    private static func focusedWindow(pid: pid_t) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement(pid: pid), kAXFocusedWindowAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    /// Bounded read-only focus probe. Only `.noValue` maps to `.missing`; any other error
    /// (including `.cannotComplete` / busy app timeouts) maps to `.error` so callers treat it as `.unknown`.
    private static func probeFocusedElement(pid: pid_t) -> AXQueryOutcome<AXUIElement> {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(appElement(pid: pid, probeTimeout: true), kAXFocusedUIElementAttribute as CFString, &value)
        if error == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() {
            return .value(value as! AXUIElement)
        }
        if error == .noValue {
            return .missing
        }
        return .error(error == .success ? .failure : error)
    }

    /// Bounded read-only window probe. Only `.noValue` maps to `.missing`; any other error
    /// (including `.cannotComplete` / busy app timeouts) maps to `.error` so callers treat it as `.unknown`.
    private static func probeFocusedWindow(pid: pid_t) -> AXQueryOutcome<AXUIElement> {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(appElement(pid: pid, probeTimeout: true), kAXFocusedWindowAttribute as CFString, &value)
        if error == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() {
            return .value(value as! AXUIElement)
        }
        if error == .noValue {
            return .missing
        }
        return .error(error == .success ? .failure : error)
    }

    private static func probeSettable(_ attribute: String, on element: AXUIElement) -> (value: Bool, transientError: Bool) {
        var settable: DarwinBoolean = false
        let error = AXUIElementIsAttributeSettable(element, attribute as CFString, &settable)
        if error == .success {
            return (settable.boolValue, false)
        }
        return (false, isTransientAXError(error))
    }

    private static func probeStringAttribute(_ attribute: String, on element: AXUIElement) -> (value: String?, transientError: Bool) {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        if error == .success {
            return (value as? String, false)
        }
        return (nil, isTransientAXError(error))
    }

    private static func probeBoolAttribute(_ attribute: String, on element: AXUIElement) -> (value: Bool?, transientError: Bool) {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        if error == .success {
            return (value as? Bool, false)
        }
        return (nil, isTransientAXError(error))
    }

    private static func attributeExists(_ attribute: String, on element: AXUIElement) -> Bool {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success && value != nil
    }

    private static func selectedRange(_ element: AXUIElement) -> CFRange? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let rangeValue = value as! AXValue
        var range = CFRange()
        guard AXValueGetType(rangeValue) == .cfRange, AXValueGetValue(rangeValue, .cfRange, &range),
              range.location >= 0, range.length >= 0, range.location < Int.max - range.length else { return nil }
        return range
    }

    private static func setRange(_ range: CFRange, on element: AXUIElement) -> Bool {
        var range = range
        guard let value = AXValueCreate(.cfRange, &range),
              AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value) == .success,
              let actual = selectedRange(element) else { return false }
        return equal(actual, range)
    }

    private static func text(in range: CFRange, on element: AXUIElement) -> String? {
        var range = range
        guard let parameter = AXValueCreate(.cfRange, &range) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString, parameter, &value) == .success else { return nil }
        return value as? String
    }

    private static func isSettable(_ attribute: String, on element: AXUIElement) -> Bool {
        var settable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success && settable.boolValue
    }

    private static func stringAttribute(_ attribute: String, on element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func boolAttribute(_ attribute: String, on element: AXUIElement) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? Bool
    }

    private static func equal(_ lhs: CFRange, _ rhs: CFRange) -> Bool {
        lhs.location == rhs.location && lhs.length == rhs.length
    }
}
