import AppKit

/// Pure layout metrics for the cursor overlay. Kept free of panel state so the
/// geometry regressions can exercise compact sizing without ordering a window.
enum CursorOverlayMetrics {
    enum Presentation: Equatable {
        case capsule
        case expanded
        case tag
    }

    static let width: CGFloat = 224
    static let maxHeight: CGFloat = 64
    static let capsuleSize = CGSize(width: 112, height: 24)
    static let tagHeight: CGFloat = 22
    static let tagMaxWidth: CGFloat = 184
    static let horizontalPadding: CGFloat = 9
    static let verticalPadding: CGFloat = 6
    static let headerHeight: CGFloat = 14
    static let headerGap: CGFloat = 6
    static let bodyLineHeight: CGFloat = 16
    static let headerFontSize: CGFloat = 10
    static let bodyFontSize: CGFloat = 12.5
    static let cornerRadius: CGFloat = 8
    static let maxVisibleRows = 2
    static let maxTextCharacters = 240
    static let compactDistance: CGFloat = 48
    static let followDeadZone: CGFloat = 40
    static let sizeTransitionDuration: TimeInterval = 0.16
    static let scanInset: CGFloat = 9
    static let scanWidth: CGFloat = 48
    static let bodyTop: CGFloat = verticalPadding + headerHeight + headerGap
    static let bodyWidth: CGFloat = width - horizontalPadding * 2

    static let headerFont = NSFont.monospacedSystemFont(ofSize: headerFontSize, weight: .semibold)
    static let bodyFont = NSFont.systemFont(ofSize: bodyFontSize)

    static func presentation(status: String, previous: String, text: String,
                             compact: Bool, secure: Bool) -> Presentation {
        if compact || secure || status.hasPrefix("✓") { return .tag }
        if status == "REC" && previous.isEmpty && text.isEmpty { return .capsule }
        return .expanded
    }

    static func wrappingParagraph() -> NSParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.minimumLineHeight = bodyLineHeight
        paragraph.maximumLineHeight = bodyLineHeight
        return paragraph
    }

    static func clampedText(_ text: String) -> String {
        String(text.suffix(maxTextCharacters))
    }

    static func wrappedLineCount(_ text: String, width: CGFloat = bodyWidth) -> Int {
        let value = clampedText(text)
        guard !value.isEmpty else { return 0 }
        let attributed = NSAttributedString(string: value, attributes: [
            .font: bodyFont,
            .paragraphStyle: wrappingParagraph(),
        ])
        let rect = attributed.boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        )
        return max(1, Int(ceil(rect.height / bodyLineHeight - 0.001)))
    }

    static func visibleBodyRows(previous: String, text: String, showsCursor: Bool = false,
                                width: CGFloat = bodyWidth) -> Int {
        let previousRows = previous.isEmpty ? 0 : 1
        let value = clampedText(text)
        let lines: Int
        if value.isEmpty {
            lines = showsCursor ? 1 : 0
        } else {
            lines = wrappedLineCount(showsCursor ? value + "▏" : value, width: width)
        }
        let currentRows = min(lines, max(0, maxVisibleRows - previousRows))
        return max(1, previousRows + currentRows)
    }

    static func expandedSize(previous: String, text: String, showsCursor: Bool = false) -> CGSize {
        let rows = visibleBodyRows(previous: previous, text: text, showsCursor: showsCursor)
        let height = min(maxHeight, bodyTop + CGFloat(rows) * bodyLineHeight + verticalPadding)
        return CGSize(width: width, height: height)
    }

    static func tagWidth(label: String, showsDot: Bool) -> CGFloat {
        let labelWidth = ceil((label as NSString).size(withAttributes: [.font: headerFont]).width)
        let leading = horizontalPadding + (showsDot ? 6 + 4 : 0)
        return min(tagMaxWidth, leading + labelWidth + horizontalPadding)
    }

    static func tagSize(label: String, showsDot: Bool) -> CGSize {
        CGSize(width: tagWidth(label: label, showsDot: showsDot), height: tagHeight)
    }

    static func interpolatedSize(from: CGSize, to: CGSize, progress: CGFloat) -> CGSize {
        let t = max(0, min(1, progress))
        let remaining = (1 - t) * (1 - t) * (1 - t)
        return CGSize(
            width: to.width + (from.width - to.width) * remaining,
            height: to.height + (from.height - to.height) * remaining
        )
    }

    static func position(_ point: CGPoint, size: CGSize, screen: CGRect) -> CGRect {
        // Choose a side for the largest card so expanding or shrinking in place
        // never flips the panel across the pointer halfway through the animation.
        let x = point.x + 16 + max(width, size.width) <= screen.maxX ? point.x + 16 : point.x - 16 - size.width
        let y = point.y + 20 + max(maxHeight, size.height) <= screen.maxY ? point.y + 20 : point.y - 20 - size.height
        return CGRect(x: max(screen.minX, min(x, screen.maxX - size.width)),
                      y: max(screen.minY, min(y, screen.maxY - size.height)),
                      width: size.width, height: size.height)
    }
}

final class CursorOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    private struct SizeTransition {
        var from: CGSize
        var to: CGSize
        var start: TimeInterval
    }

    private let card = CursorCard()
    private var anchor: CGPoint?
    private var releasePoint: CGPoint?
    private var compact = false
    private var displaySize: CGSize = .zero
    private var targetSize: CGSize = .zero
    private var sizeTransition: SizeTransition?
    private var sizeTimer: Timer?
    #if DEBUG
    var debugSizeTimer: Timer? { sizeTimer }
    #endif
    private var fade: DispatchWorkItem?
    var secure = false {
        didSet { if oldValue != secure { render() } }
    }
    var destination: String? {
        didSet { if oldValue != destination { render() } }
    }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        sharingType = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        level = .floating
        hasShadow = true
        animationBehavior = .none
        card.wantsLayer = true
        contentView = card
    }

    deinit {
        sizeTimer?.invalidate()
    }

    func record(previous: String) {
        hide()
        releasePoint = nil
        anchor = nil
        compact = false
        card.previous = previous
        card.text = ""
        card.level = 0
        card.status = "REC"
        card.hint = ""
        secure = InputTarget.secureFocus()
        render()
        displaySize = targetSize
        follow()
        orderFrontRegardless()
    }

    func updateLevel(_ level: Double) {
        card.level = CGFloat(level)
        card.needsDisplay = true
    }

    func preview(_ text: String) {
        card.text = text
        render()
        follow()
    }

    func polishing() {
        releasePoint = NSEvent.mouseLocation
        card.status = "POLISHING"
        render()
        follow()
    }

    func ready(_ draft: CursorDraft, allowed: Bool) {
        if releasePoint == nil { releasePoint = NSEvent.mouseLocation }
        card.previous = ""
        card.text = draft.text
        card.status = draft.raw ? "READY · RAW" : "READY"
        card.hint = allowed ? "" : VoiceStrings.text("Copy from the menu bar")
        render()
        follow()
    }

    func pasted(_ name: String) {
        compact = true
        card.status = "✓ PASTED · " + name
        card.previous = ""
        card.text = ""
        card.hint = ""
        render()
        follow()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                self.animator().alphaValue = 0
            } completionHandler: { [weak self] in
                if self?.fade != nil { self?.hide() }
            }
        }
        fade = work
        ensureSizeTimer()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    func hide() {
        fade?.cancel()
        fade = nil
        sizeTransition = nil
        stopSizeTimer()
        card.stopScan()
        displaySize = .zero
        orderOut(nil)
        alphaValue = 1
    }

    private func render() {
        card.secure = secure
        card.destination = destination
        card.compact = compact || secure
        card.updateLabel()
        card.needsDisplay = true
        switch card.presentation {
        case .capsule:
            targetSize = CursorOverlayMetrics.capsuleSize
        case .expanded:
            targetSize = CursorOverlayMetrics.expandedSize(
                previous: card.previous, text: card.text, showsCursor: !card.ready
            )
        case .tag:
            targetSize = CGSize(width: card.tagWidth, height: CursorOverlayMetrics.tagHeight)
        }
    }

    func follow() {
        // NSEvent and NSScreen already share AppKit's primary-screen bottom-left origin.
        let point = NSEvent.mouseLocation
        let time = ProcessInfo.processInfo.systemUptime
        if !compact, let p = releasePoint,
           hypot(point.x - p.x, point.y - p.y) > CursorOverlayMetrics.compactDistance {
            compact = true
            render()
        }
        if compact || secure || anchor.map({
            hypot(point.x - $0.x, point.y - $0.y) > CursorOverlayMetrics.followDeadZone
        }) != false {
            anchor = point
        }
        guard let anchor, let screen = NSScreen.screens.first(where: { $0.frame.contains(anchor) }) ?? NSScreen.main else { return }
        if displaySize == .zero { displaySize = targetSize }
        updateDisplaySize(target: targetSize, at: time)
        let rect = Self.position(anchor, size: displaySize, screen: screen.visibleFrame)
        if frame != rect { setFrame(rect, display: true) }
    }

    private func updateDisplaySize(target: CGSize, at time: TimeInterval) {
        if let transition = sizeTransition {
            let progress = (time - transition.start) / CursorOverlayMetrics.sizeTransitionDuration
            displaySize = CursorOverlayMetrics.interpolatedSize(from: transition.from, to: transition.to, progress: progress)
            if transition.to == target && progress < 1 { return }
            sizeTransition = nil
        }
        if displaySize != target {
            sizeTransition = SizeTransition(from: displaySize, to: target, start: time)
        } else {
            stopSizeTimer()
        }
    }

    private func ensureSizeTimer() {
        // The overlay already follows at 60 Hz until the PASTED acknowledgement.
        guard fade != nil, sizeTransition != nil, sizeTimer == nil else { return }
        let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in self?.follow() }
        RunLoop.main.add(timer, forMode: .common)
        sizeTimer = timer
    }

    private func stopSizeTimer() {
        sizeTimer?.invalidate()
        sizeTimer = nil
    }

    static func position(_ point: CGPoint, size: CGSize, screen: CGRect) -> CGRect {
        CursorOverlayMetrics.position(point, size: size, screen: screen)
    }
}

private final class CursorCard: NSView {
    override var isFlipped: Bool { true }
    var status = "REC"
    var previous = ""
    var text = ""
    var hint = ""
    var destination: String?
    var secure = false
    var compact = false
    private let mono = CursorOverlayMetrics.headerFont
    private let body = CursorOverlayMetrics.bodyFont
    private let scan = CALayer()
    private var scanDistance: CGFloat = 0
    var ready: Bool { status.hasPrefix("READY") }
    private var showsDot: Bool { secure || !status.hasPrefix("✓") }

    var level: CGFloat = 0
    private var label = ""
    private(set) var tagWidth: CGFloat = 0
    var presentation: CursorOverlayMetrics.Presentation {
        CursorOverlayMetrics.presentation(status: status, previous: previous, text: text,
                                          compact: compact, secure: secure)
    }

    private var header: String {
        if secure { return "SECURE" }
        if status.hasPrefix("✓") { return status }
        if status == "POLISHING", let destination { return status + " → " + destination }
        if !hint.isEmpty { return status + "  " + hint }
        if status == "REC" { return status }
        let count = VoiceStrings.text("%d chars", previous.count + text.count)
        return status + "  " + count + (compact && ready ? "  " + text.prefix(32).replacingOccurrences(of: "\n", with: " ") : "")
    }

    func updateLabel() {
        label = header
        tagWidth = CursorOverlayMetrics.tagWidth(label: label, showsDot: showsDot)
        if status == "POLISHING" && !secure {
            let distance: CGFloat
            switch presentation {
            case .tag:
                distance = max(0, tagWidth - CursorOverlayMetrics.scanInset * 2 - CursorOverlayMetrics.scanWidth)
            case .capsule, .expanded:
                distance = CursorOverlayMetrics.width - CursorOverlayMetrics.scanInset * 2 - CursorOverlayMetrics.scanWidth
            }
            if scan.superlayer == nil || scanDistance != distance {
                scanDistance = distance
                scan.backgroundColor = MicBrand.orange.cgColor
                if scan.superlayer == nil { layer?.addSublayer(scan) }
                scan.removeAllAnimations()
                let animation = CABasicAnimation(keyPath: "transform.translation.x")
                animation.fromValue = 0
                animation.toValue = distance
                animation.autoreverses = true
                animation.duration = 1.1
                animation.repeatCount = .infinity
                scan.add(animation, forKey: "scan")
            }
            scan.frame = CGRect(x: CursorOverlayMetrics.scanInset, y: 0,
                                width: CursorOverlayMetrics.scanWidth,
                                height: 1 / (window?.backingScaleFactor ?? 2))
        } else {
            stopScan()
        }
    }

    func stopScan() {
        guard scan.superlayer != nil else { return }
        scan.removeAllAnimations()
        scan.removeFromSuperlayer()
        scanDistance = 0
    }

    override func draw(_ dirtyRect: NSRect) {
        let pixel = 1 / (window?.backingScaleFactor ?? 2)
        let current = presentation
        let radius: CGFloat = current == .capsule ? bounds.height / 2 : CursorOverlayMetrics.cornerRadius
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: pixel / 2, dy: pixel / 2),
                                xRadius: radius, yRadius: radius)
        MicBrand.ink.withAlphaComponent(0.94).setFill()
        path.fill()
        (ready && !secure ? MicBrand.orange : NSColor.white.withAlphaComponent(0.1)).setStroke()
        path.lineWidth = pixel
        path.stroke()

        switch current {
        case .capsule:
            drawCapsule()
        case .tag:
            let y = (bounds.height - CursorOverlayMetrics.headerHeight) / 2
            drawHeader(y: y)
        case .expanded:
            drawExpanded()
        }
    }

    private func drawCapsule() {
        let dotSize: CGFloat = 6
        let barWidth: CGFloat = 2
        let barGap: CGFloat = 4
        let barsWidth = 5 * barWidth + 4 * barGap
        let labelWidth = ceil((label as NSString).size(withAttributes: [.font: mono]).width)
        let total = dotSize + 5 + labelWidth + 8 + barsWidth
        let startX = max(CursorOverlayMetrics.horizontalPadding, (bounds.width - total) / 2)
        let centerY = bounds.height / 2
        let dot = NSBezierPath(ovalIn: CGRect(x: startX, y: centerY - dotSize / 2,
                                             width: dotSize, height: dotSize))
        MicBrand.orange.setFill()
        dot.fill()
        let labelX = startX + dotSize + 5
        drawLabel(x: labelX, y: (bounds.height - CursorOverlayMetrics.headerHeight) / 2,
                  width: labelWidth + 1)
        let barsX = labelX + labelWidth + 8
        MicBrand.orange.withAlphaComponent(0.72).setFill()
        for (index, scale) in [0.4, 0.8, 1.0, 0.55, 0.75].enumerated() {
            let height = 2 + 12 * min(1, max(0, level)) * CGFloat(scale)
            NSBezierPath(rect: CGRect(x: barsX + CGFloat(index) * (barWidth + barGap),
                                      y: centerY - height / 2,
                                      width: barWidth, height: height)).fill()
        }
    }

    private func drawExpanded() {
        let y = CursorOverlayMetrics.verticalPadding
        drawHeader(y: y)
        drawBody()
    }

    private func drawHeader(y: CGFloat) {
        if showsDot {
            let dotY = y + (CursorOverlayMetrics.headerHeight - 6) / 2
            let dot = NSBezierPath(ovalIn: CGRect(x: CursorOverlayMetrics.horizontalPadding, y: dotY,
                                                  width: 6, height: 6))
            MicBrand.orange.set()
            if !secure && status == "POLISHING" { dot.stroke() } else { dot.fill() }
        }
        let x = CursorOverlayMetrics.horizontalPadding + (showsDot ? 6 + 4 : 0)
        drawLabel(x: x, y: y, width: bounds.width - x - CursorOverlayMetrics.horizontalPadding)
        if presentation == .expanded && status == "REC" {
            let barsX = bounds.width - CursorOverlayMetrics.horizontalPadding - 26
            let centerY = y + CursorOverlayMetrics.headerHeight / 2
            MicBrand.orange.withAlphaComponent(0.72).setFill()
            for (index, scale) in [0.4, 0.8, 1.0, 0.55, 0.75].enumerated() {
                let height = 2 + 10 * min(1, max(0, level)) * CGFloat(scale)
                NSBezierPath(rect: CGRect(x: barsX + CGFloat(index) * 6,
                                          y: centerY - height / 2,
                                          width: 2, height: height)).fill()
            }
        }
    }

    private func drawLabel(x: CGFloat, y: CGFloat, width: CGFloat) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        (label as NSString).draw(in: CGRect(x: x, y: y, width: width,
                                            height: CursorOverlayMetrics.headerHeight),
                                 withAttributes: [.foregroundColor: MicBrand.ivory,
                                                  .font: mono, .paragraphStyle: style])
    }

    private func drawBody() {
        let bodyX = CursorOverlayMetrics.horizontalPadding
        let bodyWidth = CursorOverlayMetrics.bodyWidth
        let bodyTop = CursorOverlayMetrics.bodyTop
        let bodyBottom = bounds.height - CursorOverlayMetrics.verticalPadding
        let dim = MicBrand.ivory.withAlphaComponent(0.62)
        if !previous.isEmpty {
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingHead
            style.minimumLineHeight = CursorOverlayMetrics.bodyLineHeight
            style.maximumLineHeight = CursorOverlayMetrics.bodyLineHeight
            (previous as NSString).draw(in: CGRect(x: bodyX, y: bodyTop, width: bodyWidth,
                                                   height: CursorOverlayMetrics.bodyLineHeight),
                                        withAttributes: [.foregroundColor: dim,
                                                         .font: body, .paragraphStyle: style])
        }
        let start: CGFloat = previous.isEmpty ? bodyTop : bodyTop + CursorOverlayMetrics.bodyLineHeight
        let paragraph = CursorOverlayMetrics.wrappingParagraph()
        let value = NSMutableAttributedString(
            string: CursorOverlayMetrics.clampedText(text),
            attributes: [.font: body, .foregroundColor: ready ? MicBrand.ivory : dim,
                         .paragraphStyle: paragraph]
        )
        if !ready {
            value.append(NSAttributedString(string: "▏", attributes: [
                .font: body, .foregroundColor: MicBrand.orange, .paragraphStyle: paragraph
            ]))
        }
        guard value.length > 0 else { return }
        let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        let size = CGSize(width: bodyWidth, height: .greatestFiniteMagnitude)
        let height = ceil(value.boundingRect(with: size, options: options, context: nil).height)
        NSRect(x: bodyX, y: start, width: bodyWidth, height: max(0, bodyBottom - start)).clip()
        value.draw(with: CGRect(x: bodyX, y: min(start, bodyBottom - height),
                                width: bodyWidth, height: height),
                   options: options)
    }
}
