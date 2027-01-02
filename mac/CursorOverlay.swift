import AppKit
import Carbon.HIToolbox

struct CursorPrefix {
    var original = ""
    var text = ""

    static var enabled: Bool {
        get { MacPreferences.defaults.object(forKey: "localMic.cursorOverlay") as? Bool ?? true }
        set { MacPreferences.defaults.set(newValue, forKey: "localMic.cursorOverlay") }
    }

    static func canAppend(_ config: GlobalHotkeyConfig) -> Bool {
        config.enabled && config.mode == .holdToTalk
    }
}

struct CursorClick {
    private var down: (CGPoint, TimeInterval)?
    private(set) var generation = 0
    private var stable = false

    mutating func cancel() {
        generation += 1
        down = nil
        stable = false
    }

    mutating func begin(_ point: CGPoint, at time: TimeInterval, count: Int, modified: Bool) {
        cancel()
        if count == 1 && !modified { down = (point, time) }
    }

    mutating func drag(_ point: CGPoint) {
        if let (start, _) = down, hypot(point.x - start.x, point.y - start.y) > 4 { cancel() }
    }

    mutating func end(_ point: CGPoint, at time: TimeInterval, count: Int, modified: Bool) -> Bool {
        drag(point)
        defer { down = nil }
        guard let (_, start) = down else { return false }
        return count == 1 && !modified && time - start <= 0.5
    }

    mutating func accept(generation id: Int, editable: Bool, elapsed: TimeInterval) -> Bool {
        guard generation == id else { return false }
        let accepted = editable && stable && elapsed >= 0.18 && elapsed <= 0.35
        stable = editable
        if accepted { cancel() }
        return accepted
    }
}

struct CursorPress {
    let start: TimeInterval
    let appending: Bool
    var interrupted = false
    enum Action { case confirm, append, ignore }

    func action(at end: TimeInterval) -> Action {
        if end - start < 0.3 { return interrupted ? .ignore : .confirm }
        return appending ? .append : .ignore
    }
}

struct CursorDraft {
    var entry: TextHistoryEntry
    var readyAt: TimeInterval
    var raw = false
    var text: String { raw ? entry.original : entry.final }

    func shouldDismiss(now: TimeInterval, incoming: VoiceSource? = nil) -> Bool {
        incoming != nil || now - readyAt >= 60
    }
}

struct CursorLatch {
    var target: InputTarget?
    var explicit = false

    static func allows(_ decision: InputFocusDecision, explicit: Bool) -> Bool {
        explicit ? decision.allowsTyping : decision.isEditable
    }

    mutating func validated(using focus: (InputTarget) -> InputFocusDecision) -> InputTarget? {
        guard let target, Self.allows(focus(target), explicit: explicit) else {
            self.target = nil
            return nil
        }
        return target
    }
}

/// Only the capture/transcription half owns the coordinator. READY owns just a history entry.
final class CursorOverlay {
    var canType: () -> Bool = { false }
    var canAppend: () -> Bool = { false }
    var focusDecision: (InputTarget) -> InputFocusDecision = { $0.currentFocusDecision(strict: true) }
    var deliver: ((InputTarget, CursorDraft) -> Bool)?
    var onDismiss: (() -> Void)?
    var hotkey: ((GlobalHotkeyAction) -> Void)?
    private(set) var draft: CursorDraft?
    private(set) var active = false
    private(set) var listening = false
    private var press: CursorPress?
    private var provisional = false
    private var click = CursorClick()
    private var latch = CursorLatch()
    private var monitors: [Any] = []
    private var timer: Timer?
    #if DEBUG
    var debugTrackingTimer: Timer? { timer }
    #endif
    deinit {
        timer?.invalidate()
        monitors.forEach(NSEvent.removeMonitor)
    }

    private var lastCheck = -Double.infinity
    private lazy var panel = CursorOverlayPanel()
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    var ready: Bool { !active && draft != nil }
    var prefix: CursorPrefix { CursorPrefix(original: draft?.entry.original ?? "", text: draft?.text ?? "") }

    var appendPrefix: CursorPrefix? { ready && press?.appending == true ? prefix : nil }

    func followSession(_ phase: VoiceSessionPhase, text: String) {
        if !active { begin() }
        if !text.isEmpty { preview(text) }
        if case .listening = phase { return }
        released()
    }

    func begin() {
        active = true
        listening = true
        invalidateTarget()
        provisional = press != nil
        if !provisional { panel.record(previous: prefix.text) }
        guard timer == nil else { return }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp,
            .rightMouseDown, .otherMouseDown, .rightMouseUp, .otherMouseUp, .scrollWheel, .mouseMoved]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] in
            self?.mouse($0, local: false)
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            self?.mouse(event, local: true)
            return event
        }) { monitors.append(local) }
        let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        tick()
    }

    func updateLevel(_ level: Double) {
        if listening && !provisional { panel.updateLevel(level) }
    }

    func released() {
        guard listening else { return }
        listening = false
        panel.polishing()
    }

    func preview(_ text: String) {
        if active && !provisional { panel.preview(text) }
    }

    func finish(_ entry: TextHistoryEntry?) {
        active = false
        listening = false
        if press?.appending == true { press = nil }
        panel.secure = InputTarget.secureFocus()
        if let entry { draft = CursorDraft(entry: entry, readyAt: now) }
        else { invalidateTarget(); draft?.readyAt = now }
        guard let draft else { dismiss(); return }
        panel.ready(draft, allowed: canType())
        if entry != nil { attemptDelivery() }
    }

    func yield(to source: VoiceSource) {
        if draft?.shouldDismiss(now: now, incoming: source) == true { dismiss() }
    }

    func dismiss() {
        guard timer != nil else { return }
        if active {
            hotkey?(.cancelRecording)
            guard timer != nil else { return }
        }
        clear()
        panel.hide()
        onDismiss?()
    }

    private func clear() {
        invalidateTarget()
        press = nil
        draft = nil
        timer?.invalidate()
        timer = nil
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
    }

    func useOriginal() {
        guard ready, var draft, draft.entry.hasDistinctOriginal else { return }
        draft.raw = true
        self.draft = draft
        panel.ready(draft, allowed: canType())
    }

    private func tick() {
        if ready, draft?.shouldDismiss(now: now) == true { dismiss(); return }
        if provisional, let press, press.appending, active, now - press.start >= 0.3 {
            provisional = false
            panel.record(previous: prefix.text)
        }
        if now - lastCheck >= 0.15 {
            lastCheck = now
            panel.secure = InputTarget.secureFocus()
            if panel.secure { invalidateTarget() }
            if latch.target != nil, latch.validated(using: focusDecision) == nil { panel.destination = nil }
        }
        panel.follow()
    }

    // Right Option is handled here only while a draft is pending. The normal monitor
    // still owns the first recording, custom bindings and all direct sessions.
    func keyboard(_ event: NSEvent) -> Bool {
        guard timer != nil else { return false }
        if event.type == .keyDown {
            invalidateTarget()
            if event.keyCode == kVK_Escape {
                if !event.isARepeat {
                    press = nil
                    if active { hotkey?(.cancelRecording) } else { dismiss() }
                }
                return true
            }
        }
        guard event.type == .flagsChanged, event.keyCode == kVK_RightOption else {
            press?.interrupted = true
            if press?.appending == true, provisional, event.type == .keyDown || event.type == .flagsChanged {
                press = nil
                hotkey?(.cancelRecording)
            }
            return false
        }
        if let held = press {
            guard !event.modifierFlags.contains(.option) else { return true }
            press = nil
            let action = held.action(at: event.timestamp)
            if held.appending && active {
                hotkey?(action == .append ? .stopRecording : .cancelRecording)
            }
            if action == .confirm { confirm() }
            return true
        }
        guard !listening, event.modifierFlags.intersection(HotkeyBinding.relevantModifiers) == .option else {
            return false
        }
        invalidateTarget()
        let appending = ready && canAppend()
        press = CursorPress(start: event.timestamp, appending: appending)
        if appending {
            // Capture from key-down. ShortClipGate retains these first 300 ms locally.
            hotkey?(.startRecording)
        }
        return true
    }

    private func invalidateTarget() {
        click.cancel()
        latch.target = nil
        panel.destination = nil
    }

    private func mouse(_ event: NSEvent, local: Bool) {
        press?.interrupted = true
        if event.type == .mouseMoved { return }
        if [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type) { invalidateTarget() }
        guard !listening, press == nil, !local, let point = event.cgEvent?.location else { return }
        let modified = !event.modifierFlags.intersection(HotkeyBinding.relevantModifiers).isEmpty
        switch event.type {
        case .leftMouseDown:
            click.begin(point, at: event.timestamp, count: event.clickCount, modified: modified)
        case .leftMouseDragged:
            click.drag(point)
        case .leftMouseUp:
            if click.end(point, at: event.timestamp, count: event.clickCount, modified: modified), canType() {
                sample(point, generation: click.generation)
            }
        default: break
        }
    }

    private func sample(_ point: CGPoint, generation: Int) {
        let start = now
        var candidate: InputTarget?
        for delay in [0.0, 0.04, 0.09, 0.15, 0.18, 0.22, 0.30, 0.34] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.click.generation == generation, self.now - start <= 0.35 else { return }
                if let pid = InputTarget.clickedPID(at: point),
                   NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
                    if candidate?.pid != pid { candidate = InputTarget.capture(pid: pid) }
                } else { candidate = nil }
                let editable = candidate.map(self.focusDecision)?.isEditable == true
                if !editable { candidate = nil }
                if self.click.accept(generation: generation, editable: editable, elapsed: self.now - start),
                   let candidate { self.select(candidate, explicit: false) }
            }
        }
    }

    private func confirm() {
        guard canType(), let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              pid != getpid() else { return }
        select(InputTarget.capture(pid: pid), explicit: true)
    }

    func select(_ target: InputTarget, explicit: Bool) {
        guard !listening, active || ready else { return }
        latch = CursorLatch(target: target, explicit: explicit)
        if ready { attemptDelivery() }
        else if latch.validated(using: focusDecision) != nil {
            panel.destination = NSRunningApplication(processIdentifier: target.pid)?.localizedName
        }
    }

    private func attemptDelivery() {
        guard let draft, let target = latch.validated(using: focusDecision) else { return }
        invalidateTarget()
        guard canType(), deliver?(target, draft) == true else { return }
        clear()
        onDismiss?()
        panel.pasted(NSRunningApplication(processIdentifier: target.pid)?.localizedName ?? "")
    }
}
