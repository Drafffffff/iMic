import AppKit
import Foundation

enum VoiceHUDStatusWord: String, Equatable {
    case listening = "LISTENING"
    case polishing = "POLISHING"
    case done = "DONE"
    case sent = "SENT"
    case busy = "BUSY"
}

enum VoiceHUDResumeState: Equatable {
    case listening(source: VoiceSource)
    case polishing(source: VoiceSource)
}

enum VoiceHUDState: Equatable {
    case hidden
    case listening(source: VoiceSource)
    case polishing(source: VoiceSource)
    case done(source: VoiceSource, pasted: Bool)
    case sent(source: VoiceSource)
    case busy(activeSource: VoiceSource, requestedSource: VoiceSource)

    var statusWord: VoiceHUDStatusWord? {
        switch self {
        case .hidden: return nil
        case .listening: return .listening
        case .polishing: return .polishing
        case .done: return .done
        case .sent: return .sent
        case .busy: return .busy
        }
    }

    var displayedSource: VoiceSource? {
        switch self {
        case .hidden: return nil
        case .listening(let source), .polishing(let source), .done(let source, _), .sent(let source):
            return source
        case .busy(let activeSource, _):
            return activeSource
        }
    }

    var busySubtitle: String? {
        guard case .busy = self else { return nil }
        return VoiceStrings.text("Other device is recording")
    }
}

/// Pure, unit-testable state machine governing HUD visibility, busy-flash restoration,
/// and auto-dismissal after `Done` or `Busy`.
struct VoiceHUDStateMachine {
    private(set) var state: VoiceHUDState = .hidden
    private(set) var pendingResumeAfterBusy: VoiceHUDResumeState?

    mutating func showListening(source: VoiceSource) {
        if case .busy = state {
            pendingResumeAfterBusy = .listening(source: source)
            return
        }
        pendingResumeAfterBusy = nil
        state = .listening(source: source)
    }

    mutating func showPolishing(source: VoiceSource) {
        if case .busy = state {
            pendingResumeAfterBusy = .polishing(source: source)
            return
        }
        pendingResumeAfterBusy = nil
        state = .polishing(source: source)
    }

    mutating func showDone(source: VoiceSource, pasted: Bool) {
        pendingResumeAfterBusy = nil
        state = .done(source: source, pasted: pasted)
    }

    mutating func showSent(source: VoiceSource) {
        pendingResumeAfterBusy = nil
        state = .sent(source: source)
    }

    mutating func showBusy(activeSource: VoiceSource, requestedSource: VoiceSource) {
        switch state {
        case .listening(let source):
            pendingResumeAfterBusy = .listening(source: source)
        case .polishing(let source):
            pendingResumeAfterBusy = .polishing(source: source)
        case .busy:
            // Preserve the already captured resume state when repeated conflicts occur.
            break
        case .hidden, .done, .sent:
            pendingResumeAfterBusy = nil
        }
        state = .busy(activeSource: activeSource, requestedSource: requestedSource)
    }

    mutating func finishBusyFlash() {
        guard case .busy = state else { return }
        if let resume = pendingResumeAfterBusy {
            pendingResumeAfterBusy = nil
            switch resume {
            case .listening(let source):
                state = .listening(source: source)
            case .polishing(let source):
                state = .polishing(source: source)
            }
        } else {
            state = .hidden
        }
    }

    mutating func finishDoneFlash() {
        switch state {
        case .done, .sent:
            state = .hidden
        default:
            break
        }
    }

    mutating func hide() {
        pendingResumeAfterBusy = nil
        state = .hidden
    }

    /// Called when the underlying active session ends while a busy banner might still be flashing.
    mutating func clearActiveSessionDuringBusy() {
        pendingResumeAfterBusy = nil
        if case .busy = state {
            // Keep the busy notice visible until its short auto-dismiss timer finishes.
            return
        }
        state = .hidden
    }
}

/// Non-activating, non-focus-stealing floating NSPanel for the bottom-center voice HUD.
private final class VoiceHUDWindow: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Compact real-time audio waveform bar view for the floating HUD.
/// Draws orange RMS bars while listening and a gentle scanning shimmer while polishing.
private final class VoiceHUDWaveformView: NSView {
    private static let barCount = 20
    private static let noiseFloor = 0.006
    private var levels = [Double](repeating: 0, count: VoiceHUDWaveformView.barCount)
    private var writeIndex = 0
    private var shimmerPhase: Double = 0
    private var mode: Mode = .idle

    enum Mode {
        case idle
        case listening
        case polishing
        case done
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 96, height: 22)
    }

    func setMode(_ newMode: Mode) {
        mode = newMode
        if newMode == .idle || newMode == .done {
            resetLevels()
        }
        needsDisplay = true
    }

    func pushLevel(_ rawLevel: Double) {
        let clamped = rawLevel.isFinite ? min(1, max(0, rawLevel)) : 0
        let gate = min(1, max(0, (clamped - Self.noiseFloor) / Self.noiseFloor))
        let soft = gate * gate * (3 - 2 * gate)
        levels[writeIndex] = sqrt(clamped) * soft
        writeIndex = (writeIndex + 1) % Self.barCount
        needsDisplay = true
    }

    func advanceShimmer() {
        shimmerPhase += 0.22
        if shimmerPhase > Double.pi * 2 { shimmerPhase -= Double.pi * 2 }
        needsDisplay = true
    }

    func resetLevels() {
        for idx in levels.indices { levels[idx] = 0 }
        writeIndex = 0
        shimmerPhase = 0
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let plot = bounds.insetBy(dx: 2, dy: 2)
        guard plot.width > 0, plot.height > 0 else { return }
        context.saveGState()
        defer { context.restoreGState() }

        let step = plot.width / CGFloat(Self.barCount)
        let barWidth = max(1.8, min(2.6, step * 0.54))
        let radius = barWidth / 2

        for index in 0..<Self.barCount {
            let x = plot.minX + (CGFloat(index) + 0.5) * step - barWidth / 2
            let normalizedHeight: CGFloat
            let fillColor: NSColor

            switch mode {
            case .listening:
                let sample = levels[(writeIndex + index) % Self.barCount]
                let minBar: CGFloat = 0.14
                normalizedHeight = max(minBar, CGFloat(sample))
                fillColor = sample > 0.03
                    ? MicBrand.orange
                    : NSColor.white.withAlphaComponent(0.18)

            case .polishing:
                let wave = 0.5 + 0.5 * sin(shimmerPhase - Double(index) * 0.42)
                normalizedHeight = CGFloat(0.18 + 0.52 * wave)
                fillColor = MicBrand.orange.withAlphaComponent(CGFloat(0.28 + 0.62 * wave))

            case .done:
                normalizedHeight = 0.16
                fillColor = MicBrand.ivory.withAlphaComponent(0.45)

            case .idle:
                normalizedHeight = 0.12
                fillColor = NSColor.white.withAlphaComponent(0.12)
            }

            let barHeight = max(2.5, plot.height * normalizedHeight)
            let rect = CGRect(
                x: x,
                y: plot.midY - barHeight / 2,
                width: barWidth,
                height: barHeight
            )
            let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            context.setFillColor(fillColor.cgColor)
            context.addPath(path)
            context.fillPath()
        }
    }
}

/// Minimalist bottom-center floating dark HUD panel for 3-source voice sessions.
/// Never steals keyboard focus from the active editor.
final class VoiceHUDPanel {
    static let enabledDefaultsKey = "voiceHUD.enabled"
    static let defaultEnabled = false
    static let normalSize = NSSize(width: 284, height: 44)
    static let busySize = NSSize(width: 356, height: 44)
    static let bottomMargin: CGFloat = 28

    private static let busyRed = NSColor(srgbRed: 1.0, green: 0.27, blue: 0.23, alpha: 1.0)
    private static let panelInk = NSColor(srgbRed: 0.035, green: 0.035, blue: 0.035, alpha: 0.94)
    private static let chipFill = NSColor(srgbRed: 0.085, green: 0.085, blue: 0.085, alpha: 1.0)

    private var machine = VoiceHUDStateMachine()
    private var panel: VoiceHUDWindow?
    private var containerView: NSView?
    private var sourceChip: NSView?
    private var sourceIconView: NSImageView?
    private var sourceTagLabel: NSTextField?
    private var statusDot: NSView?
    private var waveformView: VoiceHUDWaveformView?
    private var doneIconView: NSImageView?
    private var completionLabel: NSTextField?
    private var busySubtitleLabel: NSTextField?
    private var statusWordLabel: NSTextField?

    private var dismissWork: DispatchWorkItem?
    private var shimmerTimer: Timer?
    private let headless: Bool
    /// Non-persisted override used exclusively by UI previews / screenshot fixtures.
    var previewForceEnabled = false

    var isEnabled: Bool {
        get { MacPreferences.defaults.object(forKey: Self.enabledDefaultsKey) as? Bool ?? Self.defaultEnabled }
        set {
            MacPreferences.defaults.set(newValue, forKey: Self.enabledDefaultsKey)
            if !newValue && !previewForceEnabled { hide() }
        }
    }

    private var effectiveEnabled: Bool { previewForceEnabled || isEnabled }

    var state: VoiceHUDState { machine.state }

    #if DEBUG
    var debugPanelView: NSView? { containerView }
    var debugShimmerTimer: Timer? { shimmerTimer }
    var debugIsPanelVisible: Bool { panel?.isVisible == true }
    var debugDoneIconFrame: NSRect? {
        guard let icon = doneIconView, !icon.isHidden else { return nil }
        containerView?.layoutSubtreeIfNeeded()
        return icon.frame
    }
    var debugCompletionText: String? {
        guard let label = completionLabel, !label.isHidden else { return nil }
        return label.stringValue
    }
    func debugPrepareForSnapshot() {
        renderCurrentState(resetWaveform: false)
        containerView?.layoutSubtreeIfNeeded()
    }
    #endif

    init(headless: Bool = false) {
        self.headless = headless
    }

    deinit {
        dismissWork?.cancel()
        shimmerTimer?.invalidate()
        panel?.orderOut(nil)
    }

    // MARK: - Public Controls

    func showListening(source: VoiceSource) {
        guard effectiveEnabled else { return }
        machine.showListening(source: source)
        renderCurrentState(resetWaveform: true)
    }

    func updateLevel(_ level: Double) {
        guard effectiveEnabled, case .listening = machine.state else { return }
        waveformView?.pushLevel(level)
    }

    func showPolishing(source: VoiceSource) {
        guard effectiveEnabled else { return }
        machine.showPolishing(source: source)
        renderCurrentState(resetWaveform: false)
    }

    func showDone(source: VoiceSource, pasted: Bool, autoHideDelay: TimeInterval = 1.15) {
        guard effectiveEnabled else { return }
        machine.showDone(source: source, pasted: pasted)
        renderCurrentState(resetWaveform: false)
        scheduleTimer(after: autoHideDelay) { [weak self] in
            guard let self else { return }
            self.machine.finishDoneFlash()
            self.renderCurrentState(resetWaveform: false)
        }
    }

    func showSent(source: VoiceSource, autoHideDelay: TimeInterval = 0.95) {
        guard effectiveEnabled else { return }
        machine.showSent(source: source)
        renderCurrentState(resetWaveform: false)
        scheduleTimer(after: autoHideDelay) { [weak self] in
            guard let self else { return }
            self.machine.finishDoneFlash()
            self.renderCurrentState(resetWaveform: false)
        }
    }

    func showBusy(
        activeSource: VoiceSource,
        requestedSource: VoiceSource,
        autoDismissDelay: TimeInterval = 1.65
    ) {
        guard effectiveEnabled else { return }
        machine.showBusy(activeSource: activeSource, requestedSource: requestedSource)
        renderCurrentState(resetWaveform: false, pulseRedBorder: true)
        scheduleTimer(after: autoDismissDelay) { [weak self] in
            guard let self else { return }
            self.machine.finishBusyFlash()
            self.renderCurrentState(resetWaveform: false)
        }
    }

    func hide() {
        dismissWork?.cancel()
        dismissWork = nil
        machine.hide()
        renderCurrentState(resetWaveform: false)
    }

    func handleSessionCleared() {
        machine.clearActiveSessionDuringBusy()
        if machine.state == .hidden {
            dismissWork?.cancel()
            dismissWork = nil
            renderCurrentState(resetWaveform: false)
        }
    }

    // MARK: - Positioning

    static func targetFrame(for size: NSSize, on screen: NSScreen?) -> NSRect {
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let x = round(visible.midX - size.width / 2)
        let y = round(visible.minY + bottomMargin)
        return NSRect(origin: NSPoint(x: x, y: y), size: size)
    }

    private func preferredScreen() -> NSScreen? {
        let pointer = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    // MARK: - Panel Construction & Rendering

    private func ensurePanel() -> VoiceHUDWindow {
        if let existing = panel { return existing }

        let initialFrame = Self.targetFrame(for: Self.normalSize, on: preferredScreen())
        let hud = VoiceHUDWindow(
            contentRect: initialFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        hud.isFloatingPanel = true
        hud.becomesKeyOnlyIfNeeded = true
        hud.hidesOnDeactivate = false
        hud.isReleasedWhenClosed = false
        hud.isOpaque = false
        hud.backgroundColor = .clear
        hud.hasShadow = true
        hud.ignoresMouseEvents = true
        hud.level = .statusBar
        hud.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hud.appearance = NSAppearance(named: .darkAqua)

        let root = NSView(frame: NSRect(origin: .zero, size: Self.normalSize))
        root.wantsLayer = true
        root.layer?.backgroundColor = Self.panelInk.cgColor
        root.layer?.cornerRadius = Self.normalSize.height / 2
        root.layer?.borderWidth = 1
        root.layer?.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor
        root.layer?.masksToBounds = true

        // Left: source badge chip (icon + uppercase technical tag)
        let chip = NSView()
        chip.wantsLayer = true
        chip.layer?.backgroundColor = Self.chipFill.cgColor
        chip.layer?.cornerRadius = 13
        chip.layer?.borderWidth = 1
        chip.layer?.borderColor = NSColor.white.withAlphaComponent(0.08).cgColor
        chip.translatesAutoresizingMaskIntoConstraints = false

        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3
        dot.layer?.backgroundColor = MicBrand.orange.cgColor
        dot.translatesAutoresizingMaskIntoConstraints = false

        let iconView = NSImageView()
        iconView.imageScaling = .scaleProportionallyDown
        iconView.contentTintColor = MicBrand.ivory
        iconView.translatesAutoresizingMaskIntoConstraints = false

        let tagLabel = NSTextField(labelWithString: "MAC")
        tagLabel.font = .monospacedSystemFont(ofSize: 9.5, weight: .bold)
        tagLabel.textColor = MicBrand.ivory
        tagLabel.translatesAutoresizingMaskIntoConstraints = false

        chip.addSubview(dot)
        chip.addSubview(iconView)
        chip.addSubview(tagLabel)

        NSLayoutConstraint.activate([
            chip.heightAnchor.constraint(equalToConstant: 26),
            dot.leadingAnchor.constraint(equalTo: chip.leadingAnchor, constant: 9),
            dot.centerYAnchor.constraint(equalTo: chip.centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 6),
            dot.heightAnchor.constraint(equalToConstant: 6),

            iconView.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 6),
            iconView.centerYAnchor.constraint(equalTo: chip.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 13),
            iconView.heightAnchor.constraint(equalToConstant: 13),

            tagLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 5),
            tagLabel.trailingAnchor.constraint(equalTo: chip.trailingAnchor, constant: -10),
            tagLabel.centerYAnchor.constraint(equalTo: chip.centerYAnchor)
        ])

        // Center: waveform / completion label / busy subtitle
        let waveform = VoiceHUDWaveformView()
        waveform.translatesAutoresizingMaskIntoConstraints = false

        let doneLabel = NSTextField(labelWithString: "")
        doneLabel.font = .systemFont(ofSize: 12, weight: .medium)
        doneLabel.textColor = MicBrand.ivory
        doneLabel.lineBreakMode = .byTruncatingTail
        doneLabel.isHidden = true
        doneLabel.translatesAutoresizingMaskIntoConstraints = false

        let doneIcon = NSImageView()
        doneIcon.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "Done")
        doneIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        doneIcon.imageScaling = .scaleProportionallyDown
        doneIcon.contentTintColor = MicBrand.ivory
        doneIcon.isHidden = true
        doneIcon.translatesAutoresizingMaskIntoConstraints = false

        let busyLabel = NSTextField(labelWithString: "")
        busyLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        busyLabel.textColor = MicBrand.ivory
        busyLabel.lineBreakMode = .byTruncatingTail
        busyLabel.isHidden = true
        busyLabel.translatesAutoresizingMaskIntoConstraints = false

        let centerContainer = NSView()
        centerContainer.translatesAutoresizingMaskIntoConstraints = false
        centerContainer.addSubview(waveform)
        centerContainer.addSubview(doneLabel)
        centerContainer.addSubview(busyLabel)

        NSLayoutConstraint.activate([
            waveform.leadingAnchor.constraint(equalTo: centerContainer.leadingAnchor),
            waveform.trailingAnchor.constraint(equalTo: centerContainer.trailingAnchor),
            waveform.centerYAnchor.constraint(equalTo: centerContainer.centerYAnchor),
            waveform.heightAnchor.constraint(equalToConstant: 22),

            doneLabel.leadingAnchor.constraint(equalTo: centerContainer.leadingAnchor, constant: 2),
            doneLabel.trailingAnchor.constraint(lessThanOrEqualTo: centerContainer.trailingAnchor),
            doneLabel.centerYAnchor.constraint(equalTo: centerContainer.centerYAnchor),

            busyLabel.leadingAnchor.constraint(equalTo: centerContainer.leadingAnchor, constant: 2),
            busyLabel.trailingAnchor.constraint(lessThanOrEqualTo: centerContainer.trailingAnchor),
            busyLabel.centerYAnchor.constraint(equalTo: centerContainer.centerYAnchor)
        ])

        // Right: uppercase technical status word (LISTENING / POLISHING / BUSY) or right-aligned checkmark (DONE / SENT)
        let statusLabel = NSTextField(labelWithString: "LISTENING")
        statusLabel.alignment = .right
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.setContentHuggingPriority(.required, for: .horizontal)
        statusLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        root.addSubview(chip)
        root.addSubview(centerContainer)
        root.addSubview(statusLabel)
        root.addSubview(doneIcon)

        NSLayoutConstraint.activate([
            chip.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 9),
            chip.centerYAnchor.constraint(equalTo: root.centerYAnchor),

            statusLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            statusLabel.centerYAnchor.constraint(equalTo: root.centerYAnchor),

            doneIcon.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            doneIcon.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            doneIcon.widthAnchor.constraint(equalToConstant: 17),
            doneIcon.heightAnchor.constraint(equalToConstant: 17),

            centerContainer.leadingAnchor.constraint(equalTo: chip.trailingAnchor, constant: 10),
            centerContainer.trailingAnchor.constraint(equalTo: statusLabel.leadingAnchor, constant: -10),
            centerContainer.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            centerContainer.heightAnchor.constraint(equalToConstant: 26)
        ])

        hud.contentView = root
        panel = hud
        containerView = root
        sourceChip = chip
        sourceIconView = iconView
        sourceTagLabel = tagLabel
        statusDot = dot
        waveformView = waveform
        doneIconView = doneIcon
        completionLabel = doneLabel
        busySubtitleLabel = busyLabel
        statusWordLabel = statusLabel
        return hud
    }

    private func renderCurrentState(resetWaveform: Bool, pulseRedBorder: Bool = false) {
        guard !headless else { return }

        if machine.state == .hidden || !effectiveEnabled {
            stopShimmerTimer()
            fadeOutAndHide()
            return
        }

        let hud = ensurePanel()
        let isBusy: Bool
        if case .busy = machine.state { isBusy = true } else { isBusy = false }
        let targetSize = isBusy ? Self.busySize : Self.normalSize
        let targetFrame = Self.targetFrame(for: targetSize, on: preferredScreen())
        let wasVisible = hud.isVisible

        if resetWaveform {
            waveformView?.resetLevels()
        }

        // Update source badge
        if let source = machine.state.displayedSource {
            sourceIconView?.image = NSImage(
                systemSymbolName: source.symbolName,
                accessibilityDescription: source.displayName
            )
            sourceTagLabel?.attributedStringValue = NSAttributedString(
                string: source.technicalLabel,
                attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 9.5, weight: .bold),
                    .foregroundColor: MicBrand.ivory,
                    .kern: 1.2
                ]
            )
        }

        // Update visual state
        switch machine.state {
        case .hidden:
            break

        case .listening:
            stopShimmerTimer()
            waveformView?.isHidden = false
            waveformView?.setMode(.listening)
            doneIconView?.isHidden = true
            completionLabel?.isHidden = true
            busySubtitleLabel?.isHidden = true
            statusWordLabel?.isHidden = false
            statusDot?.layer?.backgroundColor = MicBrand.orange.cgColor
            sourceIconView?.contentTintColor = MicBrand.orange
            containerView?.layer?.backgroundColor = Self.panelInk.cgColor
            containerView?.layer?.borderColor = MicBrand.orange.withAlphaComponent(0.50).cgColor
            containerView?.layer?.borderWidth = 1
            setStatusWord(.listening, color: MicBrand.orange)

        case .polishing:
            waveformView?.isHidden = false
            waveformView?.setMode(.polishing)
            doneIconView?.isHidden = true
            completionLabel?.isHidden = true
            busySubtitleLabel?.isHidden = true
            statusWordLabel?.isHidden = false
            statusDot?.layer?.backgroundColor = MicBrand.orange.cgColor
            sourceIconView?.contentTintColor = MicBrand.ivory
            containerView?.layer?.backgroundColor = Self.panelInk.cgColor
            containerView?.layer?.borderColor = MicBrand.orange.withAlphaComponent(0.32).cgColor
            containerView?.layer?.borderWidth = 1
            setStatusWord(.polishing, color: MicBrand.ivory)
            startShimmerTimer()

        case .done(_, let pasted):
            stopShimmerTimer()
            waveformView?.isHidden = true
            waveformView?.setMode(.done)
            busySubtitleLabel?.isHidden = true
            statusWordLabel?.isHidden = true
            completionLabel?.isHidden = false
            completionLabel?.stringValue = VoiceStrings.text("Done")
            completionLabel?.textColor = MicBrand.ivory
            doneIconView?.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: VoiceStrings.text("Done"))
            doneIconView?.isHidden = false
            doneIconView?.contentTintColor = pasted ? MicBrand.orange : MicBrand.ivory
            statusDot?.layer?.backgroundColor = (pasted ? MicBrand.orange : MicBrand.ivory).cgColor
            sourceIconView?.contentTintColor = MicBrand.ivory
            containerView?.layer?.backgroundColor = Self.panelInk.cgColor
            containerView?.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
            containerView?.layer?.borderWidth = 1

        case .sent:
            stopShimmerTimer()
            waveformView?.isHidden = true
            waveformView?.setMode(.done)
            busySubtitleLabel?.isHidden = true
            statusWordLabel?.isHidden = true
            completionLabel?.isHidden = false
            completionLabel?.stringValue = VoiceStrings.text("Sent")
            completionLabel?.textColor = MicBrand.ivory
            doneIconView?.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: VoiceStrings.text("Sent"))
            doneIconView?.isHidden = false
            doneIconView?.contentTintColor = MicBrand.orange
            statusDot?.layer?.backgroundColor = MicBrand.orange.cgColor
            sourceIconView?.contentTintColor = MicBrand.orange
            containerView?.layer?.backgroundColor = Self.panelInk.cgColor
            containerView?.layer?.borderColor = MicBrand.orange.withAlphaComponent(0.45).cgColor
            containerView?.layer?.borderWidth = 1

        case .busy:
            stopShimmerTimer()
            waveformView?.isHidden = true
            doneIconView?.isHidden = true
            completionLabel?.isHidden = true
            busySubtitleLabel?.isHidden = false
            statusWordLabel?.isHidden = false
            busySubtitleLabel?.stringValue = machine.state.busySubtitle ?? VoiceStrings.text("Other device is recording")
            statusDot?.layer?.backgroundColor = Self.busyRed.cgColor
            sourceIconView?.contentTintColor = Self.busyRed
            containerView?.layer?.borderColor = Self.busyRed.withAlphaComponent(0.92).cgColor
            containerView?.layer?.borderWidth = 1.5
            setStatusWord(.busy, color: Self.busyRed)
            if pulseRedBorder {
                flashRedAccent()
            }
        }

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !wasVisible {
            var startFrame = targetFrame
            if !reduceMotion { startFrame.origin.y -= 6 }
            hud.setFrame(startFrame, display: true)
            hud.alphaValue = reduceMotion ? 1 : 0
            hud.orderFrontRegardless()
            if !reduceMotion {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.14
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    hud.animator().alphaValue = 1
                    hud.animator().setFrame(targetFrame, display: true)
                }
            }
        } else {
            if hud.frame != targetFrame {
                if reduceMotion {
                    hud.setFrame(targetFrame, display: true)
                } else {
                    NSAnimationContext.runAnimationGroup { context in
                        context.duration = 0.12
                        hud.animator().setFrame(targetFrame, display: true)
                    }
                }
            }
            hud.alphaValue = 1
            hud.orderFrontRegardless()
        }
    }

    private func setStatusWord(_ word: VoiceHUDStatusWord, color: NSColor) {
        statusWordLabel?.attributedStringValue = NSAttributedString(
            string: word.rawValue,
            attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .bold),
                .foregroundColor: color,
                .kern: 1.4
            ]
        )
    }

    private func flashRedAccent() {
        guard let layer = containerView?.layer else { return }
        let flashInk = NSColor(srgbRed: 0.22, green: 0.04, blue: 0.04, alpha: 0.96).cgColor
        let baseInk = Self.panelInk.cgColor
        layer.backgroundColor = flashInk
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            guard let self, case .busy = self.machine.state else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.28
                self.containerView?.layer?.backgroundColor = baseInk
            }
        }
    }

    private func fadeOutAndHide() {
        guard let hud = panel, hud.isVisible else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            hud.orderOut(nil)
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.15
            hud.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, self.machine.state == .hidden else { return }
            self.panel?.orderOut(nil)
        })
    }

    private func scheduleTimer(after delay: TimeInterval, action: @escaping () -> Void) {
        dismissWork?.cancel()
        let work = DispatchWorkItem(block: action)
        dismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func startShimmerTimer() {
        guard shimmerTimer == nil else { return }
        shimmerTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            guard self.panel?.isVisible == true else { self.stopShimmerTimer(); return }
            self.waveformView?.advanceShimmer()
        }
    }

    private func stopShimmerTimer() {
        shimmerTimer?.invalidate()
        shimmerTimer = nil
    }
}
