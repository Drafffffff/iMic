import AppKit
import ApplicationServices
import AVFoundation

extension NSColor {
    static let imicInk = NSColor(srgbRed: 0.035, green: 0.035, blue: 0.035, alpha: 1)
    static let imicCard = NSColor(srgbRed: 0.062, green: 0.062, blue: 0.062, alpha: 1)
    static let imicOrange = NSColor(srgbRed: 1.0, green: 0.29, blue: 0.0, alpha: 1)
    static let imicIvory = NSColor(srgbRed: 0.95, green: 0.94, blue: 0.90, alpha: 1)
    static let imicMuted = NSColor(srgbRed: 0.55, green: 0.54, blue: 0.51, alpha: 1)
    static let imicHairline = NSColor(white: 1, alpha: 0.09)
}

final class InkView: NSView {
    override var isOpaque: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.imicInk.setFill()
        dirtyRect.fill()
    }
}

/// Scroll document that starts at the top.
final class FlippedInkView: NSView {
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.imicInk.setFill()
        dirtyRect.fill()
    }
}

/// Interactive status tile for one of the three first-class input sources.
final class SourceStatusCardView: NSView {
    let source: VoiceInputSource
    var onClick: (() -> Void)?

    private let dotLabel = NSTextField(labelWithString: "○")
    private let techLabel = NSTextField(labelWithString: "")
    private let primaryLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")

    init(source: VoiceInputSource) {
        self.source = source
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.imicCard.cgColor
        layer?.cornerRadius = 9
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.imicHairline.cgColor

        dotLabel.font = .systemFont(ofSize: 9, weight: .bold)
        dotLabel.setContentHuggingPriority(.required, for: .horizontal)

        techLabel.font = .monospacedSystemFont(ofSize: 9, weight: .bold)
        techLabel.lineBreakMode = .byTruncatingTail
        techLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        primaryLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        primaryLabel.lineBreakMode = .byTruncatingTail
        primaryLabel.maximumNumberOfLines = 1
        primaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        detailLabel.font = .monospacedSystemFont(ofSize: 9.5, weight: .regular)
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.maximumNumberOfLines = 1
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let topRow = NSStackView(views: [dotLabel, techLabel])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = 5

        let stack = NSStackView(views: [topRow, primaryLabel, detailLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -9),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            topRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            primaryLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            detailLabel.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])

        let click = NSClickGestureRecognizer(target: self, action: #selector(handleClick))
        addGestureRecognizer(click)
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(tag: String, primary: String, detail: String, ready: Bool, active: Bool, accentDetail: Bool = false) {
        dotLabel.stringValue = (active || ready) ? "●" : "○"
        dotLabel.textColor = (active || ready) ? .imicOrange : .imicMuted
        techLabel.attributedStringValue = NSAttributedString(
            string: tag,
            attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 9, weight: .bold),
                .foregroundColor: active ? NSColor.imicOrange : (ready ? NSColor.imicIvory : NSColor.imicMuted),
                .kern: 0.9
            ]
        )
        primaryLabel.stringValue = primary
        primaryLabel.textColor = (active || ready) ? .imicIvory : .imicMuted
        detailLabel.stringValue = detail
        detailLabel.textColor = (active || accentDetail) ? .imicOrange : .imicMuted

        // Orange is used strictly for border/state emphasis, never a large background fill.
        layer?.borderWidth = active ? 1.5 : 1
        layer?.borderColor = active
            ? NSColor.imicOrange.withAlphaComponent(0.85).cgColor
            : (ready ? NSColor.imicOrange.withAlphaComponent(0.28).cgColor : NSColor.imicHairline.cgColor)

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("\(tag): \(primary), \(detail)")
    }

    @objc private func handleClick() {
        onClick?()
    }
}

/// Top bar displaying VoxChord Key, iPhone, and Mac Mic side by side as first-class sources.
final class ThreeSourceStatusBar: NSStackView {
    let keyCard = SourceStatusCardView(source: .voxchordKey)
    let iphoneCard = SourceStatusCardView(source: .iphone)
    let macCard = SourceStatusCardView(source: .macMic)

    init() {
        super.init(frame: .zero)
        orientation = .horizontal
        distribution = .fillEqually
        alignment = .top
        spacing = 8
        for card in [keyCard, iphoneCard, macCard] {
            addArrangedSubview(card)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(with snapshot: ThreeSourceSnapshot, usbConnected: Bool) {
        // 1. VoxChord Key
        let key = snapshot.key
        let keyActive = snapshot.activeSource == .voxchordKey || key.linkState == .recording
        let keyTag = key.slots.contains(where: \.isOccupied) || key.linkState != .unpaired
            ? "KEY · S\(key.activeSlot)"
            : "VOXCHORD KEY"
        let keyPrimary: String
        switch key.linkState {
        case .recording: keyPrimary = L10n.text("Recording")
        case .hotLinked: keyPrimary = L10n.text("Hot-linked")
        case .standby: keyPrimary = L10n.text("Ready standby")
        case .usbConnected: keyPrimary = L10n.text("USB connected")
        case .unpaired: keyPrimary = usbConnected ? L10n.text("USB ready") : L10n.text("Not paired")
        }
        let keyDetail: String
        if let battery = key.batteryBadgeText {
            keyDetail = "S\(key.activeSlot) · \(battery)"
        } else if usbConnected {
            keyDetail = L10n.text("Click to pair")
        } else if key.isReady {
            keyDetail = L10n.text("Slot %@", L10n.argument(key.activeSlot))
        } else {
            keyDetail = L10n.text("USB-C setup")
        }
        keyCard.configure(
            tag: keyTag,
            primary: keyPrimary,
            detail: keyDetail,
            ready: key.isReady || usbConnected,
            active: keyActive,
            accentDetail: key.isCharging || usbConnected
        )

        // 2. iPhone
        let phone = snapshot.iphone
        let phoneActive = snapshot.activeSource == .iphone || phone.isRecording
        let phoneTag = phone.transport.techTag
        let phonePrimary: String
        if phoneActive {
            phonePrimary = L10n.text("Recording")
        } else if let name = phone.connectedName {
            phonePrimary = name
        } else if phone.pairedCount > 0 {
            phonePrimary = L10n.text("Standby")
        } else {
            phonePrimary = L10n.text("Not paired")
        }
        let phoneDetail: String
        switch phone.transport {
        case .wifi: phoneDetail = L10n.text("Wi-Fi online")
        case .ble: phoneDetail = L10n.text("BLE online")
        case .none: phoneDetail = phone.pairedCount > 0 ? L10n.text("Auto-connect") : L10n.text("Click to pair")
        }
        iphoneCard.configure(
            tag: phoneTag,
            primary: phonePrimary,
            detail: phoneDetail,
            ready: phone.isReady,
            active: phoneActive
        )

        // 3. Mac Mic
        let mac = snapshot.macMic
        let macActive = snapshot.activeSource == .macMic || mac.isRecording
        let macTag = "MAC · \(mac.hotkey.shortTag)"
        let macPrimary: String
        let macDetail: String
        if macActive {
            macPrimary = L10n.text("Recording")
            macDetail = mac.hotkey.shortName
        } else if !mac.enabled {
            macPrimary = L10n.text("Disabled")
            macDetail = L10n.text("Enable in Settings")
        } else if mac.permission != .authorized {
            macPrimary = L10n.text("Mic permission")
            macDetail = L10n.text("Click to allow")
        } else {
            macPrimary = L10n.text("%@ ready", L10n.argument(mac.hotkey.shortName))
            macDetail = mac.triggerMode == .hold ? "HOLD · \(mac.hotkey.shortTag)" : "TAP · \(mac.hotkey.shortTag)"
        }
        macCard.configure(
            tag: macTag,
            primary: macPrimary,
            detail: macDetail,
            ready: mac.isReady,
            active: macActive,
            accentDetail: mac.enabled && mac.permission != .authorized
        )
    }
}

/// A fixed 1.92-second history of received 20 ms RMS frames, not a frequency spectrum.
final class AudioActivityView: NSControl {
    private static let frameCount = 96
    // Input is RMS / 7000; this floor is approximately -60 dBFS for signed 16-bit PCM.
    private static let noiseFloor = 0.0047
    private var levels = [Double](repeating: 0, count: AudioActivityView.frameCount)
    private var nextFrame = 0
    private var latestLevel = 0.0
    private var sessionID: Int?
    private var hasFrames = false

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 36)
    }

    override var doubleValue: Double {
        get { latestLevel }
        set {
            latestLevel = newValue.isFinite ? min(1, max(0, newValue)) : 0
            let gate = min(1, max(0, (latestLevel - Self.noiseFloor) / Self.noiseFloor))
            let softGate = gate * gate * (3 - 2 * gate)
            levels[nextFrame] = sqrt(latestLevel) * softGate
            nextFrame = (nextFrame + 1) % Self.frameCount
            hasFrames = true
            needsDisplay = true
        }
    }

    func prepareForSession(_ session: Int?) {
        guard sessionID != session else { return }
        sessionID = session
        reset()
    }

    func reset() {
        guard hasFrames else { return }
        for index in levels.indices { levels[index] = 0 }
        nextFrame = 0
        latestLevel = 0
        hasFrames = false
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let plot = bounds.insetBy(dx: 1, dy: 3)
        guard plot.width > 0, plot.height > 0 else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: bounds)
        let pixel = 1 / (window?.backingScaleFactor ?? 2)
        context.setFillColor(NSColor.imicHairline.cgColor)
        context.fill(CGRect(x: plot.minX, y: plot.midY - pixel / 2,
                            width: plot.width, height: pixel))

        let step = plot.width / CGFloat(Self.frameCount)
        let barWidth = min(step, min(2.5, step * 0.68))
        context.setFillColor(NSColor.imicOrange.cgColor)
        for column in 0..<Self.frameCount {
            let level = levels[(nextFrame + column) % Self.frameCount]
            guard level > 0 else { continue }
            let height = plot.height * CGFloat(level)
            let x = plot.minX + (CGFloat(column) + 0.5) * step - barWidth / 2
            context.fill(CGRect(x: x, y: plot.midY - height / 2,
                                width: barWidth, height: height))
        }
    }
}

/// Vertical stack whose attached children always span its full width, even
/// after `detachesHiddenViews` hides and re-attaches them.
private final class FullWidthColumn: NSStackView {
    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        subview.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            subview.leadingAnchor.constraint(equalTo: leadingAnchor),
            subview.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
    }
}

extension AppDelegate {
    // MARK: - Helpers

    func label(_ text: String, size: CGFloat = 13, color: NSColor = .imicMuted,
               mono: Bool = false, weight: NSFont.Weight = .regular) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = mono
            ? .monospacedSystemFont(ofSize: size, weight: weight)
            : .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        field.maximumNumberOfLines = 0
        field.lineBreakMode = .byWordWrapping
        return field
    }

    func button(_ title: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        button.setAccessibilityLabel(title)
        return button
    }

    func linkButton(_ title: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.isBordered = false
        button.contentTintColor = nil
        button.font = .systemFont(ofSize: 12, weight: .medium)
        button.setAccessibilityLabel(title)
        return button
    }

    func symbolButton(_ symbol: String, _ title: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: "", target: self, action: action)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        button.isBordered = false
        button.toolTip = title
        button.setAccessibilityLabel(title)
        button.widthAnchor.constraint(equalToConstant: 28).isActive = true
        button.heightAnchor.constraint(equalToConstant: 28).isActive = true
        return button
    }

    func row(_ views: [NSView], spacing: CGFloat = 10) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = spacing
        return stack
    }

    func column(_ views: [NSView], spacing: CGFloat = 12) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        return stack
    }

    func fullWidthColumn(_ views: [NSView], spacing: CGFloat = 12) -> NSStackView {
        let stack = FullWidthColumn()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        stack.detachesHiddenViews = true
        for view in views { stack.addArrangedSubview(view) }
        return stack
    }

    func fullWidth(_ view: NSView, in stack: NSStackView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    func checkbox(_ title: String, _ action: Selector, key: String, defaultValue: Bool) -> NSButton {
        let button = NSButton(checkboxWithTitle: title, target: self, action: action)
        button.font = .systemFont(ofSize: 12)
        button.setAccessibilityLabel(title)
        button.contentTintColor = nil
        button.state = (MacPreferences.defaults.object(forKey: key) as? Bool ?? defaultValue) ? .on : .off
        return button
    }

    func divider() -> NSBox {
        let line = NSBox()
        line.boxType = .separator
        return line
    }

    func attach(_ stack: NSStackView, to content: NSView, inset: CGFloat = 26, top: CGFloat = 50) {
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: inset),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -inset),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: top),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20)
        ])
    }

    private func overline(_ text: String) -> NSTextField {
        let field = label(text, size: 10, color: .imicOrange, mono: true, weight: .bold)
        field.attributedStringValue = NSAttributedString(
            string: text,
            attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .bold),
                .foregroundColor: NSColor.imicOrange,
                .kern: 2.2
            ]
        )
        return field
    }

    // MARK: - Main window

    func buildUI() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = MicStatusBarIcons.image(MicStatusBarPresentation(phase: .offline))
        statusItem.button?.imagePosition = .imageLeading
        statusItem.button?.font = .monospacedSystemFont(ofSize: 9, weight: .medium)
        statusItem.button?.target = self
        statusItem.button?.action = #selector(statusClicked)
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        statusItem.button?.setAccessibilityLabel("VoxChord")

        buildStatusMenu()

        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 610),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "VoxChord"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.collectionBehavior.insert(.moveToActiveSpace)
        window.delegate = self
        window.backgroundColor = .imicInk
        window.appearance = NSAppearance(named: .darkAqua)
        window.minSize = NSSize(width: 470, height: 570)
        window.center()
        let content = InkView()
        window.contentView = content

        // Header
        let logo = NSImageView(image: MicBrand.logo(size: 26))
        logo.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            logo.widthAnchor.constraint(equalToConstant: 26),
            logo.heightAnchor.constraint(equalToConstant: 26)
        ])
        let wordmark = label("VoxChord", size: 18, color: .imicIvory, mono: true, weight: .semibold)
        wordmark.attributedStringValue = NSAttributedString(
            string: "VoxChord",
            attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 18, weight: .semibold),
                .foregroundColor: NSColor.imicIvory,
                .kern: 0.6
            ]
        )
        stateLabel.font = .monospacedSystemFont(ofSize: 10, weight: .medium)
        stateLabel.textColor = .imicOrange
        stateLabel.lineBreakMode = .byTruncatingTail
        stateLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        stateLabel.alignment = .right
        let headerSpacer = NSView()
        headerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let header = row([
            logo, wordmark, stateLabel, headerSpacer,
            symbolButton("gearshape", L10n.text("Settings"), #selector(showSettings)),
            symbolButton("ellipsis", L10n.text("More actions"), #selector(statusMenuButton))
        ], spacing: 9)
        stateLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 90).isActive = true

        cueView = NSView()
        cueView.wantsLayer = true
        cueView.layer?.backgroundColor = NSColor.imicOrange.cgColor
        cueView.alphaValue = 0
        cueView.heightAnchor.constraint(equalToConstant: 3).isActive = true

        // Three-source status bar (VoxChord Key · iPhone · Mac Mic)
        sourceBarView = ThreeSourceStatusBar()
        sourceBarView.translatesAutoresizingMaskIntoConstraints = false
        sourceBarView.keyCard.onClick = { [weak self] in self?.showHardwareUSBWizard() }
        sourceBarView.iphoneCard.onClick = { [weak self] in
            guard let self else { return }
            if self.store.isPaired {
                self.settingsCoordinator?.select(.devices)
                self.showSettings()
            } else {
                self.pairNewPhone()
            }
        }
        sourceBarView.macCard.onClick = { [weak self] in
            guard let self else { return }
            if self.currentThreeSourceSnapshot().macMic.permission != .authorized {
                self.settingsCoordinator?.select(.permissions)
            } else {
                self.settingsCoordinator?.select(.devices)
            }
            self.showSettings()
        }

        // On-demand iPhone pairing card (never blocks ready sources unless explicitly opened or requested)
        pairPanel.orientation = .vertical
        pairPanel.alignment = .leading
        pairPanel.spacing = 12
        pairPanel.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 18, right: 20)
        pairPanel.wantsLayer = true
        pairPanel.layer?.backgroundColor = NSColor.imicCard.cgColor
        pairPanel.layer?.cornerRadius = 12
        pairPanel.layer?.borderWidth = 1
        pairPanel.layer?.borderColor = NSColor.imicOrange.withAlphaComponent(0.32).cgColor

        let eyebrow = overline("PAIR IPHONE")
        pairCodeLabel.font = .monospacedDigitSystemFont(ofSize: 38, weight: .semibold)
        pairCodeLabel.textColor = .imicOrange
        pairHint.font = .systemFont(ofSize: 12)
        pairHint.textColor = .imicMuted
        pairHint.maximumNumberOfLines = 2
        pairHint.lineBreakMode = .byWordWrapping
        pairHint.preferredMaxLayoutWidth = 420
        for view in [eyebrow, pairCodeLabel, pairHint] as [NSView] {
            pairPanel.addArrangedSubview(view)
        }

        let pairActions = row([linkButton(L10n.text("Copy pairing code"), #selector(copyPairCode)),
            linkButton(L10n.text("Regenerate"), #selector(rotatePairCode))], spacing: 16)
        pairCollapseButton = linkButton(L10n.text("Collapse"), #selector(hidePairCode))
        pairActions.addArrangedSubview(pairCollapseButton)
        pairPanel.addArrangedSubview(pairActions)
        firstPairSteps.stringValue = L10n.text("01   Install and open VoxChord on your iPhone\n\n02   Connect your iPhone and Mac to the same Wi-Fi\n\n03   Tap the computer name at the top of your iPhone and enter the pairing code")
        firstPairSteps.font = .systemFont(ofSize: 12.5)
        firstPairSteps.textColor = .imicMuted
        firstPairSteps.preferredMaxLayoutWidth = 428
        waitingPanel.isHidden = true

        // Stage
        emptyMark.image = MicBrand.logo(size: 40)
        emptyMark.imageAlignment = .alignLeft
        emptyMark.imageScaling = .scaleProportionallyDown
        emptyMark.translatesAutoresizingMaskIntoConstraints = false
        emptyMark.heightAnchor.constraint(equalToConstant: 44).isActive = true

        activeSourceBadge.font = .monospacedSystemFont(ofSize: 10, weight: .bold)
        activeSourceBadge.textColor = .imicOrange
        activeSourceBadge.setContentHuggingPriority(.required, for: .vertical)

        stageTitle.font = .systemFont(ofSize: 20, weight: .semibold)
        stageTitle.textColor = .imicIvory
        stageTitle.setContentHuggingPriority(.required, for: .vertical)
        stageTitle.setContentCompressionResistancePriority(.required, for: .vertical)
        stageHint.font = .systemFont(ofSize: 12)
        stageHint.textColor = .imicMuted
        stageHint.maximumNumberOfLines = 3
        stageHint.lineBreakMode = .byWordWrapping
        stageHint.setContentHuggingPriority(.required, for: .vertical)
        stageHint.setContentCompressionResistancePriority(.required, for: .vertical)

        transcript.isEditable = false
        transcript.isSelectable = true
        transcript.font = .systemFont(ofSize: 19, weight: .regular)
        transcript.textColor = .imicIvory
        transcript.drawsBackground = false
        transcript.textContainerInset = NSSize(width: 0, height: 10)
        transcript.isVerticallyResizable = true
        transcript.textContainer?.widthTracksTextView = true
        transcript.textContainer?.lineFragmentPadding = 0
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 7
        transcript.defaultParagraphStyle = paragraph
        transcript.setAccessibilityLabel(L10n.text("Recognized text"))
        resultScroll.documentView = transcript
        resultScroll.hasVerticalScroller = true
        resultScroll.autohidesScrollers = true
        resultScroll.drawsBackground = false
        resultScroll.borderType = .noBorder
        resultScroll.translatesAutoresizingMaskIntoConstraints = false
        resultScroll.setContentHuggingPriority(.init(1), for: .vertical)
        resultScroll.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        resultScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true

        meter.translatesAutoresizingMaskIntoConstraints = false
        meter.setContentHuggingPriority(.init(1), for: .horizontal)
        meter.heightAnchor.constraint(equalToConstant: 36).isActive = true
        meter.setAccessibilityLabel(L10n.text("Received volume"))
        meter.setAccessibilityHelp(L10n.text("Shows actual volume over the last 1.92 seconds from left to right, rather than a frequency distribution."))
        meter.toolTip = L10n.text("Received volume · Last 1.92 seconds")
        elapsedLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        elapsedLabel.textColor = .imicMuted
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.widthAnchor.constraint(equalToConstant: 16).isActive = true
        spinner.heightAnchor.constraint(equalToConstant: 16).isActive = true
        activityHint.font = .systemFont(ofSize: 11)
        activityHint.textColor = .imicMuted
        let activityDetails = row([elapsedLabel, spinner, activityHint], spacing: 10)
        activityRow = fullWidthColumn([meter, activityDetails], spacing: 8)

        stageStack = fullWidthColumn([emptyMark, activeSourceBadge, stageTitle, stageHint, resultScroll, activityRow], spacing: 10)

        issueLabel.font = .systemFont(ofSize: 11); issueLabel.textColor = .imicMuted
        issueLabel.preferredMaxLayoutWidth = 310
        issueLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        issueButton = linkButton(L10n.text("Open Settings"), #selector(performIssueAction))
        issueButton.setContentHuggingPriority(.required, for: .horizontal)
        issueRow = row([issueLabel, issueButton], spacing: 12)
        issueRow.isHidden = true

        // Controls
        automatic.target = self
        automatic.action = #selector(toggleAutoInput)
        automatic.font = .systemFont(ofSize: 12)
        automatic.contentTintColor = .imicOrange
        automatic.title = L10n.text("Type into the active app after recognition")
        copyButton = button(L10n.text("Copy text"), #selector(copyText))
        copyButton.isEnabled = false
        let controlsSpacer = NSView()
        controlsSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let historyButton = linkButton(L10n.text("Text History…"), #selector(showTextHistory))
        controlsRow = row([historyButton, controlsSpacer, copyButton], spacing: 12)

        permissionState.font = .systemFont(ofSize: 11)
        permissionState.textColor = .imicMuted
        permissionState.maximumNumberOfLines = 2
        permissionButton = linkButton(L10n.text("Continue setup…"), #selector(showSetupAction))
        let permissionSpacer = NSView()
        permissionSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        permissionRow = row([permissionState, permissionSpacer, permissionButton], spacing: 10)

        // Pin fixed header, 3-source status bar, isolated body container, and footer separately.
        header.translatesAutoresizingMaskIntoConstraints = false
        cueView.translatesAutoresizingMaskIntoConstraints = false
        let bodyContainer = NSView()
        bodyContainer.translatesAutoresizingMaskIntoConstraints = false
        bodyContainer.clipsToBounds = true

        let pairingStack = fullWidthColumn([pairPanel, firstPairSteps], spacing: 14)
        pairingStack.translatesAutoresizingMaskIntoConstraints = false

        stageStack.translatesAutoresizingMaskIntoConstraints = false

        let footerStack = fullWidthColumn([issueRow!, controlsRow!, permissionRow!], spacing: 12)
        footerStack.translatesAutoresizingMaskIntoConstraints = false
        footerStack.setContentHuggingPriority(.required, for: .vertical)
        footerStack.setContentCompressionResistancePriority(.required, for: .vertical)

        content.addSubview(header)
        content.addSubview(cueView)
        content.addSubview(sourceBarView)
        content.addSubview(bodyContainer)
        content.addSubview(footerStack)
        bodyContainer.addSubview(pairingStack)
        bodyContainer.addSubview(stageStack)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: content.topAnchor, constant: 44),
            header.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            header.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            header.heightAnchor.constraint(equalToConstant: 28),

            cueView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 10),
            cueView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            cueView.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),

            sourceBarView.topAnchor.constraint(equalTo: cueView.bottomAnchor, constant: 10),
            sourceBarView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            sourceBarView.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),

            footerStack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            footerStack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            footerStack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),

            bodyContainer.topAnchor.constraint(equalTo: sourceBarView.bottomAnchor, constant: 16),
            bodyContainer.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            bodyContainer.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            bodyContainer.bottomAnchor.constraint(equalTo: footerStack.topAnchor, constant: -12),

            pairingStack.topAnchor.constraint(equalTo: bodyContainer.topAnchor),
            pairingStack.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor),
            pairingStack.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor),
            pairingStack.bottomAnchor.constraint(lessThanOrEqualTo: bodyContainer.bottomAnchor),

            stageStack.topAnchor.constraint(equalTo: bodyContainer.topAnchor),
            stageStack.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor),
            stageStack.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor),
            stageStack.bottomAnchor.constraint(equalTo: bodyContainer.bottomAnchor)
        ])

        buildSettings()
        refreshUI()
    }

    @objc func statusMenuButton(_ sender: NSButton) {
        statusMenu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY), in: sender)
    }

    // MARK: - State rendering

    func refreshUI() {
        guard window != nil else { return }
        let sources = currentThreeSourceSnapshot()
        let usbConnected = hardwareUSB.detectedSerialDevice != nil || hardwareUSB.detectedBootloaderVolume != nil
        sourceBarView?.update(with: sources, usbConnected: usbConnected)

        let revealingPairCode = (pairPanelVisible || pairingRequested) && currentSession == nil
        // Never block the main window with a single-device "Waiting for your iPhone" wall:
        // as soon as any source is ready (Key / iPhone / Mac Mic), or there is text/session, enter stage.
        let showStage = !revealingPairCode
        waitingPanel.isHidden = true
        pairCollapseButton.isHidden = false
        pairPanel.isHidden = !revealingPairCode
        firstPairSteps.isHidden = !revealingPairCode || store.isPaired
        stageStack.isHidden = !showStage

        let code = PairingCode.formatted(store.currentCode())
        pairCodeLabel.attributedStringValue = NSAttributedString(
            string: code,
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 38, weight: .semibold),
                .foregroundColor: NSColor.imicOrange,
                .kern: 4
            ]
        )
        pairHint.stringValue = pairingRequested
            ? L10n.text("Enter this pairing code on your iPhone to establish an encrypted connection.")
            : store.isPaired
                ? L10n.text("Open VoxChord on your iPhone to connect automatically. New devices use the pairing code above.")
                : L10n.text("Open VoxChord on your iPhone, tap the computer name at the top, and enter this pairing code.")

        copyButton.title = L10n.text("Copy text")
        copyButton.isEnabled = !transcriptText.isEmpty
        controlsRow?.isHidden = transcriptText.isEmpty
        transcript.string = transcriptText

        let listening = currentSession != nil && stopAt == nil
        let processing = currentSession != nil && stopAt != nil
        let hasText = !transcriptText.isEmpty
        meter.prepareForSession(listening ? currentSession : nil)

        emptyMark.isHidden = hasText || listening || processing
        resultScroll.isHidden = !hasText
        stageTitle.isHidden = false
        stageHint.isHidden = false
        activityRow.isHidden = !(listening || processing)
        spinner.isHidden = !processing
        meter.isHidden = !listening
        elapsedLabel.isHidden = !listening

        let activeSource = sources.activeSource
        let displaySource = activeSource ?? sources.lastSource

        if listening {
            let sourceName = (activeSource ?? .iphone).displayName
            let sourceTag = (activeSource ?? .iphone).techTag
            setActiveSourceBadge("ACTIVE · \(sourceTag)", highlighted: true)
            stageTitle.font = .systemFont(ofSize: 20, weight: .semibold)
            stageTitle.stringValue = L10n.text("Listening via %@…", L10n.argument(sourceName))
            switch activeSource ?? .iphone {
            case .voxchordKey:
                stageHint.stringValue = L10n.text("Release VoxChord Key to recognize and type into the active app.")
            case .macMic:
                stageHint.stringValue = sources.macMic.triggerMode == .hold
                    ? L10n.text("Release %@ to recognize and type into the active app.", L10n.argument(sources.macMic.hotkey.shortName))
                    : L10n.text("Press %@ again to stop and recognize.", L10n.argument(sources.macMic.hotkey.shortName))
            case .iphone:
                stageHint.stringValue = L10n.text("Release on your iPhone to recognize. Slide up to cancel.")
            }
            activityHint.stringValue = L10n.text("%@ · 16 kHz", L10n.argument(sourceName))
        } else if processing {
            let sourceName = (activeSource ?? .iphone).displayName
            let sourceTag = (activeSource ?? .iphone).techTag
            setActiveSourceBadge("PROCESSING · \(sourceTag)", highlighted: true)
            stageTitle.font = .systemFont(ofSize: 20, weight: .semibold)
            stageTitle.stringValue = L10n.text("Preparing text…")
            stageHint.stringValue = L10n.text("Recognizing and polishing voice from %@. Please wait.", L10n.argument(sourceName))
            activityHint.stringValue = L10n.text("Recognizing")
            spinner.startAnimation(nil)
        } else if hasText {
            let sourceSuffix = displaySource.map { " · \($0.techTag)" } ?? ""
            setActiveSourceBadge("TRANSCRIPT\(sourceSuffix)", highlighted: false)
            stageTitle.font = .systemFont(ofSize: 17, weight: .semibold)
            let sourceLabel = displaySource?.displayName
            if lastInsertSucceeded {
                stageTitle.stringValue = sourceLabel.map { L10n.text("Typed · %@", L10n.argument($0)) } ?? L10n.text("Typed")
                stageHint.stringValue = L10n.text("Text typed into %@. You can also copy it to the clipboard.", L10n.argument(targetAppName ?? L10n.text("the active app")))
            } else if lastInsertFailureCode == "focus_lost" {
                stageTitle.stringValue = lastFocusLossCopied
                    ? L10n.text("Focus lost · Copied to clipboard")
                    : L10n.text("Focus lost · Text kept")
                stageHint.stringValue = lastFocusLossCopied
                    ? L10n.text("No editable text field was focused. The full text was copied to your clipboard and kept for resending.")
                    : L10n.text("No editable text field was focused. Your clipboard was left untouched, and the full text is kept here.")
            } else {
                stageTitle.stringValue = sourceLabel.map { L10n.text("Recognition complete · %@", L10n.argument($0)) } ?? L10n.text("Recognition complete")
                stageHint.stringValue = L10n.text("Your text is kept here. Click Copy to use it.")
            }
        } else {
            stageTitle.font = .systemFont(ofSize: 20, weight: .semibold)
            if key.stringValue.isEmpty {
                setActiveSourceBadge("SETUP REQUIRED", highlighted: true)
                stageTitle.stringValue = L10n.text("Configure your Model Studio API Key first##b5e24567")
                stageHint.stringValue = L10n.text("Open setup and paste your Model Studio Key to get started.")
            } else if sources.anyReady {
                setActiveSourceBadge("READY · \(sources.readyCount)/3 SOURCES", highlighted: true)
                stageTitle.stringValue = L10n.text("Ready to speak")
                stageHint.stringValue = readySourcesHint(for: sources)
            } else {
                setActiveSourceBadge("NO READY SOURCE", highlighted: false)
                stageTitle.stringValue = L10n.text("Connect or enable an input source")
                stageHint.stringValue = L10n.text("Allow Mac Microphone for instant hotkey input, plug in VoxChord Key via USB-C, or open VoxChord on your iPhone.")
            }
        }
        if !processing { spinner.stopAnimation(nil) }

        refreshInputPermission()
        updateStatusBar()
        refreshStatusMenu()
        refreshCloudFailure()
        if settingsWindow != nil {
            settingsCoordinator?.refreshPairCode()
            settingsCoordinator?.refreshDevicesAndInputs()
            rebuildPairedList()
        }
        hardwareUSBWizard?.refresh()
        debugPlayground?.refresh()
    }

    private func setActiveSourceBadge(_ text: String, highlighted: Bool) {
        activeSourceBadge.isHidden = text.isEmpty
        activeSourceBadge.attributedStringValue = NSAttributedString(
            string: text,
            attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .bold),
                .foregroundColor: highlighted ? NSColor.imicOrange : NSColor.imicMuted,
                .kern: 1.6
            ]
        )
    }

    private func readySourcesHint(for sources: ThreeSourceSnapshot) -> String {
        var prompts: [String] = []
        if sources.macMic.isReady {
            prompts.append(
                sources.macMic.triggerMode == .hold
                    ? L10n.text("Hold %@ on this Mac", L10n.argument(sources.macMic.hotkey.shortName))
                    : L10n.text("Press %@ on this Mac", L10n.argument(sources.macMic.hotkey.shortName))
            )
        }
        if sources.key.isReady {
            prompts.append(L10n.text("hold VoxChord Key"))
        }
        if sources.iphone.isReady {
            prompts.append(L10n.text("hold on your iPhone"))
        }
        if prompts.isEmpty {
            return L10n.text("Release to type into the active app automatically.")
        }
        return L10n.text("%@ — release to type into the active app automatically.", L10n.argument(prompts.joined(separator: " / ")))
    }

    func refreshInputPermission() {
        let state = inputPermissionState()
        let keyMissing = key.stringValue.isEmpty
        permissionState.stringValue = keyMissing ? L10n.text("No Model Studio API Key yet")
            : state.allowed ? "" : (state.accessibility ? L10n.text("Typing permission has not taken effect") : L10n.text("Accessibility permission required"))
        permissionState.textColor = .imicOrange
        let showRow = keyMissing || (automatic.state == .on && !state.allowed)
        permissionRow?.isHidden = !showRow
        permissionButton?.isHidden = !showRow
        settingsPermissionLabel.stringValue = state.message
        settingsPermissionLabel.textColor = state.allowed ? .imicMuted : .imicOrange
        settingsPermissionButton?.isHidden = state.allowed
        testInputButton?.isEnabled = state.allowed
        setupWizard?.refresh()
    }

    func updateStatusBar() {
        guard let button = statusItem?.button else { return }
        let sources = currentThreeSourceSnapshot()
        let phase: MicStatusBarPresentation.Phase
        if currentSession != nil {
            phase = stopAt == nil ? .listening : .processing
        } else if pairingRequested {
            phase = .pairing
        } else if !sources.anyReady {
            phase = .offline
        } else {
            phase = .ready
        }
        let presentation = MicStatusBarPresentation(
            phase: phase,
            activeSource: sources.activeSource,
            readySourceCount: sources.readyCount,
            keyBatteryPercent: sources.key.batteryPercent,
            keyCharging: sources.key.isCharging
        )
        let key = "\(phase)|\(presentation.menuTitle)|\(sources.readyCount)|\(sources.activeSource?.rawValue ?? "")"
        if key != lastStatusBarKey {
            lastStatusBarKey = key
            button.image = MicStatusBarIcons.image(presentation)
            button.title = presentation.menuTitle.isEmpty ? "" : " " + presentation.menuTitle
            button.setAccessibilityLabel(presentation.label)
        }
        button.toolTip = presentation.tooltip(
            connectedPhone: sources.iphone.connectedName,
            keySlot: sources.key.isReady ? sources.key.activeSlot : nil,
            macHotkey: sources.macMic.isReady ? sources.macMic.hotkey.shortName : nil
        )
    }

    // MARK: - Settings

}
