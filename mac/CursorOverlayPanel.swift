import AppKit

final class CursorOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    private let card = CursorCard()
    private var anchor: CGPoint?
    private var releasePoint: CGPoint?
    private var compact = false
    private var shrinkingAt: TimeInterval?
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

    func record(previous: String) {
        hide()
        releasePoint = nil
        anchor = nil
        compact = false
        shrinkingAt = nil
        card.previous = previous
        card.text = ""
        card.level = 0
        card.status = "REC"
        card.hint = ""
        secure = InputTarget.secureFocus()
        render()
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
    }

    func polishing() {
        releasePoint = NSEvent.mouseLocation
        card.status = "POLISHING"
        render()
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
        shrinkingAt = nil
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    func hide() {
        fade?.cancel()
        fade = nil
        orderOut(nil)
        alphaValue = 1
    }

    private func render() {
        card.secure = secure
        card.destination = destination
        card.compact = compact || secure
        card.updateLabel()
        card.needsDisplay = true
    }

    func follow() {
        // NSEvent and NSScreen already share AppKit's primary-screen bottom-left origin.
        let point = NSEvent.mouseLocation
        let time = ProcessInfo.processInfo.systemUptime
        if !compact, let p = releasePoint, hypot(point.x - p.x, point.y - p.y) > 48 {
            compact = true
            shrinkingAt = time
            render()
        }
        if compact || secure || anchor.map({ hypot(point.x - $0.x, point.y - $0.y) > 40 }) != false {
            anchor = point
        }
        guard let anchor, let screen = NSScreen.screens.first(where: { $0.frame.contains(anchor) }) ?? NSScreen.main else { return }
        var size = card.compact ? CGSize(width: card.tagWidth, height: 24) : CGSize(width: 320, height: 96)
        if let start = shrinkingAt, !secure {
            let remaining = pow(max(0, 1 - (time - start) / 0.16), 3)
            size.width += (320 - size.width) * remaining
            size.height += 72 * remaining
            if remaining == 0 { shrinkingAt = nil }
        }
        let rect = Self.position(anchor, size: size, screen: screen.visibleFrame)
        if frame != rect { setFrame(rect, display: true) }
    }

    static func position(_ point: CGPoint, size: CGSize, screen: CGRect) -> CGRect {
        let x = point.x + 16 + size.width <= screen.maxX ? point.x + 16 : point.x - 16 - size.width
        let y = point.y + 20 + size.height <= screen.maxY ? point.y + 20 : point.y - 20 - size.height
        return CGRect(x: max(screen.minX, min(x, screen.maxX - size.width)),
                      y: max(screen.minY, min(y, screen.maxY - size.height)), width: size.width, height: size.height)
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
    private let mono = NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold)
    private let body = NSFont.systemFont(ofSize: 15)
    private let scan = CALayer()
    private var scanDistance: CGFloat = 0
    private var ready: Bool { status.hasPrefix("READY") }

    var level: CGFloat = 0
    private var label = ""
    private(set) var tagWidth: CGFloat = 0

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
        tagWidth = min(240, ceil((label as NSString).size(withAttributes: [.font: mono]).width) + 34)
        if status == "POLISHING" && !secure {
            let distance = compact ? max(0, tagWidth - 76) : 244
            if scan.superlayer == nil || scanDistance != distance {
                scanDistance = distance
                scan.backgroundColor = MicBrand.orange.cgColor
                layer?.addSublayer(scan)
                let animation = CABasicAnimation(keyPath: "transform.translation.x")
                animation.fromValue = 0
                animation.toValue = distance
                animation.autoreverses = true
                animation.duration = 1.1
                animation.repeatCount = .infinity
                scan.add(animation, forKey: "scan")
            }
            scan.frame = CGRect(x: 10, y: 0, width: 56, height: 1 / (window?.backingScaleFactor ?? 2))
        } else { scan.removeFromSuperlayer() }
    }

    override func draw(_ dirtyRect: NSRect) {
        let pixel = 1 / (window?.backingScaleFactor ?? 2)
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: pixel / 2, dy: pixel / 2), xRadius: 10, yRadius: 10)
        MicBrand.ink.withAlphaComponent(0.94).setFill()
        path.fill()
        (ready && !secure ? MicBrand.orange : NSColor.white.withAlphaComponent(0.1)).setStroke()
        path.lineWidth = pixel
        path.stroke()
        let y: CGFloat = compact ? 5 : 10
        if secure || !status.hasPrefix("✓") {
            let dot = NSBezierPath(ovalIn: CGRect(x: 10, y: y + 4, width: 6, height: 6))
            MicBrand.orange.set()
            if !secure && status == "POLISHING" { dot.stroke() } else { dot.fill() }
        }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let x: CGFloat = !secure && status.hasPrefix("✓") ? 10 : 22
        (label as NSString).draw(in: CGRect(x: x, y: y, width: bounds.width - x - 9, height: 16),
                                 withAttributes: [.foregroundColor: MicBrand.ivory, .font: mono, .paragraphStyle: style])
        guard !compact else { return }
        if status == "REC" {
            MicBrand.orange.setFill()
            for (index, scale) in [0.4, 0.8, 1.0, 0.55, 0.75].enumerated() {
                let height = 2 + 12 * level * CGFloat(scale)
                NSBezierPath(rect: CGRect(x: CGFloat(56 + index * 4), y: 17 - height / 2, width: 2, height: height)).fill()
            }
        }
        let dim = MicBrand.ivory.withAlphaComponent(0.62)
        if !previous.isEmpty {
            style.lineBreakMode = .byTruncatingHead
            (previous as NSString).draw(in: CGRect(x: 12, y: 30, width: 296, height: 19),
                                         withAttributes: [.foregroundColor: dim, .font: body, .paragraphStyle: style])
        }
        let start: CGFloat = previous.isEmpty ? 30 : 49
        // Keep the clipping boundary between complete lines, including mixed CJK/Latin text.
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = 19
        paragraph.maximumLineHeight = 19
        let value = NSMutableAttributedString(string: String(text.suffix(240)),
            attributes: [.font: body, .foregroundColor: ready ? MicBrand.ivory : dim, .paragraphStyle: paragraph])
        if !ready {
            value.append(NSAttributedString(string: "▏", attributes: [
                .font: body, .foregroundColor: MicBrand.orange, .paragraphStyle: paragraph
            ]))
        }
        let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        let size = CGSize(width: 296, height: CGFloat.greatestFiniteMagnitude)
        let height = ceil(value.boundingRect(with: size, options: options, context: nil).height)
        NSRect(x: 12, y: start, width: 296, height: 87 - start).clip()
        value.draw(with: CGRect(x: 12, y: min(start, 87 - height), width: 296, height: height), options: options)
    }
}
