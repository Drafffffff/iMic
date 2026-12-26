import AppKit
import Darwin
import Foundation
import Speech

/// Captures raw 16 kHz mono signed-16-bit PCM frames for real-time oscilloscope
/// visualization, level/DC diagnostics, and one-click WAV playback.
final class DebugAudioCapture {
    private static let maxBytes = IMicLink.sampleRate * 2 * 60 // 60 seconds cap

    private(set) var sessionID: Int?
    private(set) var sourceName: String = "-"
    private(set) var pcmData = Data()
    private(set) var latestSamples: [Int16] = []
    private(set) var frameCount = 0
    private(set) var sampleCount = 0
    private(set) var rmsDB: Double = -96
    private(set) var peakDB: Double = -96
    private(set) var dcOffset: Double = 0
    private(set) var clippedSamples = 0
    private(set) var startedAt: TimeInterval = 0
    private(set) var lastFrameAt: TimeInterval = 0
    private(set) var lastASRResult: String = "-"
    private(set) var wavURL = URL(fileURLWithPath: "/tmp/voxchord-last-capture.wav")

    var durationSeconds: Double { Double(sampleCount) / Double(IMicLink.sampleRate) }

    var effectiveKBps: Double {
        let elapsed = max(0.05, lastFrameAt - startedAt)
        guard pcmData.count > 0 else { return 0 }
        return Double(pcmData.count) / 1000.0 / elapsed
    }

    func begin(session: Int, source: String) {
        sessionID = session
        sourceName = source
        pcmData.removeAll(keepingCapacity: true)
        latestSamples.removeAll(keepingCapacity: true)
        frameCount = 0
        sampleCount = 0
        rmsDB = -96
        peakDB = -96
        dcOffset = 0
        clippedSamples = 0
        startedAt = ProcessInfo.processInfo.systemUptime
        lastFrameAt = startedAt
        lastASRResult = "-"
    }

    func append(pcm: Data) {
        guard pcm.count >= 2 else { return }
        if pcmData.count + pcm.count <= Self.maxBytes {
            pcmData.append(pcm)
        }
        frameCount += 1
        let count = pcm.count / 2
        sampleCount += count
        lastFrameAt = ProcessInfo.processInfo.systemUptime

        var samples = [Int16]()
        samples.reserveCapacity(count)
        var sum: Double = 0
        var energy: Double = 0
        var peak: Int32 = 0
        var clips = 0
        pcm.withUnsafeBytes { raw in
            for i in stride(from: 0, to: count * 2, by: 2) {
                let s = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i, as: Int16.self))
                samples.append(s)
                let v = Double(s)
                sum += v
                energy += v * v
                let a = abs(Int32(s))
                if a > peak { peak = a }
                if a >= 32760 { clips += 1 }
            }
        }
        latestSamples = samples
        dcOffset = sum / Double(max(1, count))
        let rms = sqrt(energy / Double(max(1, count))) / 32768.0
        let pk = Double(peak) / 32768.0
        rmsDB = rms > 1e-6 ? 20.0 * log10(rms) : -96.0
        peakDB = pk > 1e-6 ? 20.0 * log10(pk) : -96.0
        clippedSamples += clips
    }

    func recordASRResult(_ text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        lastASRResult = clean.isEmpty ? "(empty)" : clean
    }

    func clear() {
        sessionID = nil
        sourceName = "-"
        pcmData.removeAll(keepingCapacity: false)
        latestSamples.removeAll(keepingCapacity: false)
        frameCount = 0
        sampleCount = 0
        rmsDB = -96
        peakDB = -96
        dcOffset = 0
        clippedSamples = 0
        lastASRResult = "-"
    }

    func writeWAV() throws -> URL {
        guard !pcmData.isEmpty else {
            throw NSError(domain: "VoxChord.Debug", code: 1, userInfo: [NSLocalizedDescriptionKey: "No audio captured yet"])
        }
        var header = Data(capacity: 44)
        func appendLE32(_ v: UInt32) {
            var x = v.littleEndian
            withUnsafeBytes(of: &x) { header.append(contentsOf: $0) }
        }
        func appendLE16(_ v: UInt16) {
            var x = v.littleEndian
            withUnsafeBytes(of: &x) { header.append(contentsOf: $0) }
        }
        let dataSize = UInt32(pcmData.count)
        let sampleRate = UInt32(IMicLink.sampleRate)
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)

        header.append(contentsOf: "RIFF".utf8)
        appendLE32(36 + dataSize)
        header.append(contentsOf: "WAVE".utf8)
        header.append(contentsOf: "fmt ".utf8)
        appendLE32(16)
        appendLE16(1) // PCM
        appendLE16(channels)
        appendLE32(sampleRate)
        appendLE32(byteRate)
        appendLE16(blockAlign)
        appendLE16(bitsPerSample)
        header.append(contentsOf: "data".utf8)
        appendLE32(dataSize)

        var file = Data(capacity: 44 + pcmData.count)
        file.append(header)
        file.append(pcmData)
        try file.write(to: wavURL, options: .atomic)
        return wavURL
    }
}

/// Real-time 20 ms raw PCM oscilloscope view.
private final class PCMScopeView: NSView {
    var samples: [Int16] = [] {
        didSet { needsDisplay = true }
    }

    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.imicInk.setFill()
        dirtyRect.fill()
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let rect = bounds.insetBy(dx: 4, dy: 4)
        guard rect.width > 10, rect.height > 10 else { return }

        // Border & grid lines
        ctx.setStrokeColor(NSColor.imicHairline.cgColor)
        ctx.setLineWidth(1)
        ctx.stroke(rect)
        for frac in [0.25, 0.5, 0.75] as [CGFloat] {
            let y = rect.minY + rect.height * frac
            ctx.move(to: CGPoint(x: rect.minX, y: y))
            ctx.addLine(to: CGPoint(x: rect.maxX, y: y))
        }
        ctx.strokePath()

        guard samples.count >= 2 else { return }
        ctx.setStrokeColor(NSColor.imicOrange.cgColor)
        ctx.setLineWidth(1.5)
        let midY = rect.midY
        let scaleY = (rect.height * 0.46) / 32768.0
        let stepX = rect.width / CGFloat(samples.count - 1)
        ctx.move(to: CGPoint(x: rect.minX, y: midY + CGFloat(samples[0]) * scaleY))
        for idx in 1..<samples.count {
            let x = rect.minX + CGFloat(idx) * stepX
            let y = midY + CGFloat(samples[idx]) * scaleY
            ctx.addLine(to: CGPoint(x: x, y: y))
        }
        ctx.strokePath()
    }
}

private struct USBHardwareProbe {
    var voxkeyPort: String?
    var voxkeybootMounted: Bool = false
    var daplinkPresent: Bool = false
}

/// Dedicated live Debug Playground window for VoxChord Key & multi-source bringup.
final class DebugPlaygroundWindowController: NSWindowController, NSWindowDelegate {
    private weak var app: AppDelegate?
    private var fastTimer: Timer?
    private var usbTimer: Timer?
    private var activeSound: NSSound?
    private var usbState = USBHardwareProbe()
    private var isProbingUSB = false
    private var lastLogOffset: UInt64 = 0
    private var logLines: [String] = []

    // Top row labels
    private let linkSummaryLabel = NSTextField(wrappingLabelWithString: "-")
    private let bleSummaryLabel = NSTextField(wrappingLabelWithString: "-")
    private let bleRateLabel = NSTextField(labelWithString: "0.0 KB/s")
    private let peersView = NSTextView()

    // Middle left: Audio
    private let scopeView = PCMScopeView()
    private let audioStatsLabel = NSTextField(wrappingLabelWithString: "-")
    private let asrResultLabel = NSTextField(wrappingLabelWithString: "-")
    private var playButton: NSButton!
    private var revealButton: NSButton!
    private var speechAuthButton: NSButton!

    // Middle right: Hardware toolbox
    private let usbStatusLabel = NSTextField(wrappingLabelWithString: "-")
    private let pairCodeField = NSTextField(labelWithString: "000 000")
    private let hwFeedbackLabel = NSTextField(wrappingLabelWithString: "")
    private var usbPairButton: NSButton!
    private var usbUF2Button: NSButton!
    private var flashUF2Button: NSButton!

    // Bottom: Live log
    private let logTextView = NSTextView()
    private var showPongCheck: NSButton!

    init(app: AppDelegate) {
        self.app = app
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 700),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = L10n.text("VoxChord Debug Playground")
        win.isReleasedWhenClosed = false
        win.appearance = NSAppearance(named: .darkAqua)
        win.backgroundColor = .imicInk
        win.minSize = NSSize(width: 840, height: 600)
        win.center()
        super.init(window: win)
        win.delegate = self
        buildContent(in: win)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show() {
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        startTimers()
        refreshFast()
        probeUSBAsync()
        seedRecentLog()
    }

    func windowWillClose(_ notification: Notification) {
        stopTimers()
        activeSound?.stop()
    }

    private func startTimers() {
        stopTimers()
        fastTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            self?.refreshFast()
        }
        usbTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            self?.probeUSBAsync()
        }
    }

    private func stopTimers() {
        fastTimer?.invalidate(); fastTimer = nil
        usbTimer?.invalidate(); usbTimer = nil
    }

    // MARK: - UI construction

    private func card(title: String, body: [NSView]) -> NSView {
        let box = NSStackView()
        box.orientation = .vertical
        box.alignment = .leading
        box.spacing = 8
        box.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        box.wantsLayer = true
        box.layer?.backgroundColor = NSColor.imicCard.cgColor
        box.layer?.cornerRadius = 10
        box.layer?.borderWidth = 1
        box.layer?.borderColor = NSColor.imicHairline.cgColor

        let header = NSTextField(labelWithString: title)
        header.font = .monospacedSystemFont(ofSize: 10, weight: .bold)
        header.textColor = .imicOrange
        box.addArrangedSubview(header)

        for v in body {
            v.translatesAutoresizingMaskIntoConstraints = false
            box.addArrangedSubview(v)
            v.widthAnchor.constraint(equalTo: box.widthAnchor, constant: -28).isActive = true
        }
        return box
    }

    private func monoLabel(_ text: String, size: CGFloat = 11, color: NSColor = .imicIvory) -> NSTextField {
        let f = NSTextField(wrappingLabelWithString: text)
        f.font = .monospacedSystemFont(ofSize: size, weight: .regular)
        f.textColor = color
        f.isSelectable = true
        return f
    }

    private func actionButton(_ title: String, _ sel: Selector) -> NSButton {
        let b = NSButton(title: title, target: self, action: sel)
        b.bezelStyle = .rounded
        b.controlSize = .small
        return b
    }

    private func configureScrollText(_ tv: NSTextView, height: CGFloat, fontSize: CGFloat = 11) -> NSScrollView {
        tv.isEditable = false
        tv.isSelectable = true
        tv.font = .monospacedSystemFont(ofSize: fontSize, weight: .regular)
        tv.textColor = .imicIvory
        tv.drawsBackground = false
        tv.isVerticallyResizable = true
        tv.textContainer?.widthTracksTextView = true
        let scroll = NSScrollView()
        scroll.documentView = tv
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.heightAnchor.constraint(equalToConstant: height).isActive = true
        return scroll
    }

    private func buildContent(in window: NSWindow) {
        let root = InkView()
        window.contentView = root

        // Card 1: Link & BLE telemetry
        linkSummaryLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        linkSummaryLabel.textColor = .imicIvory
        linkSummaryLabel.isSelectable = true
        bleSummaryLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        bleSummaryLabel.textColor = .imicMuted
        bleSummaryLabel.isSelectable = true
        bleRateLabel.font = .monospacedDigitSystemFont(ofSize: 22, weight: .semibold)
        bleRateLabel.textColor = .imicOrange
        let linkCard = card(title: "LINK & BLE TELEMETRY", body: [bleRateLabel, linkSummaryLabel, bleSummaryLabel])

        // Card 2: Connected peers pool
        let peersScroll = configureScrollText(peersView, height: 108, fontSize: 11)
        let peersCard = card(title: "CONNECTED DEVICES POOL (MULTI-SOURCE)", body: [peersScroll])

        let topRow = NSStackView(views: [linkCard, peersCard])
        topRow.orientation = .horizontal
        topRow.distribution = .fillEqually
        topRow.spacing = 12
        topRow.alignment = .top

        // Card 3: PDM / Raw PCM Audio Inspector
        scopeView.heightAnchor.constraint(equalToConstant: 92).isActive = true
        audioStatsLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        audioStatsLabel.textColor = .imicIvory
        audioStatsLabel.isSelectable = true
        asrResultLabel.font = .systemFont(ofSize: 12, weight: .regular)
        asrResultLabel.textColor = .imicMuted
        asrResultLabel.maximumNumberOfLines = 2
        asrResultLabel.isSelectable = true

        playButton = actionButton(L10n.text("Play Last WAV"), #selector(playLastWAV))
        revealButton = actionButton(L10n.text("Reveal WAV"), #selector(revealLastWAV))
        let clearAudioBtn = actionButton(L10n.text("Clear"), #selector(clearAudio))
        speechAuthButton = actionButton(L10n.text("Enable Local Preview"), #selector(authorizeLocalSpeech))
        let audioBtns = NSStackView(views: [playButton, revealButton, clearAudioBtn, speechAuthButton])
        audioBtns.orientation = .horizontal
        audioBtns.spacing = 8

        let audioCard = card(title: "PDM / RAW PCM AUDIO INSPECTOR (16 kHz MONO)", body: [
            scopeView, audioStatsLabel, asrResultLabel, audioBtns
        ])

        // Card 4: Rev B Hardware Toolbox
        usbStatusLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        usbStatusLabel.textColor = .imicIvory
        usbStatusLabel.isSelectable = true
        pairCodeField.font = .monospacedDigitSystemFont(ofSize: 22, weight: .semibold)
        pairCodeField.textColor = .imicOrange
        hwFeedbackLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        hwFeedbackLabel.textColor = .imicMuted
        hwFeedbackLabel.maximumNumberOfLines = 3
        hwFeedbackLabel.isSelectable = true

        usbPairButton = actionButton(L10n.text("Send Pairing Code via USB"), #selector(sendPairingCodeUSB))
        usbUF2Button = actionButton(L10n.text("Trigger UF2 (Hold PTT)"), #selector(triggerUF2USB))
        flashUF2Button = actionButton(L10n.text("Flash application.uf2"), #selector(flashUF2))
        let rotateBtn = actionButton(L10n.text("Rotate Code"), #selector(rotateCode))
        let swdBtn = actionButton(L10n.text("Copy SWD Dump Cmd"), #selector(copySWDDumpCmd))

        let hwRow1 = NSStackView(views: [usbPairButton, rotateBtn])
        hwRow1.orientation = .horizontal; hwRow1.spacing = 8
        let hwRow2 = NSStackView(views: [usbUF2Button, flashUF2Button, swdBtn])
        hwRow2.orientation = .horizontal; hwRow2.spacing = 8

        let hwCard = card(title: "VOXCHORD KEY REV B TOOLBOX", body: [
            usbStatusLabel, pairCodeField, hwRow1, hwRow2, hwFeedbackLabel
        ])

        let midRow = NSStackView(views: [audioCard, hwCard])
        midRow.orientation = .horizontal
        midRow.distribution = .fillEqually
        midRow.spacing = 12
        midRow.alignment = .top

        // Bottom Card: Live Event Log
        showPongCheck = NSButton(checkboxWithTitle: L10n.text("Show pong heartbeats"), target: self, action: #selector(toggleShowPong))
        showPongCheck.state = .off
        showPongCheck.font = .systemFont(ofSize: 11)
        let copyLogBtn = actionButton(L10n.text("Copy Log"), #selector(copyLog))
        let clearLogBtn = actionButton(L10n.text("Clear"), #selector(clearLog))
        let logSpacer = NSView()
        logSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let logToolbar = NSStackView(views: [showPongCheck, logSpacer, copyLogBtn, clearLogBtn])
        logToolbar.orientation = .horizontal; logToolbar.spacing = 8

        let logScroll = configureScrollText(logTextView, height: 185, fontSize: 10.5)
        let logCard = card(title: "LIVE EVENT STREAM (iMic.log)", body: [logToolbar, logScroll])

        let stack = NSStackView(views: [topRow, midRow, logCard])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            topRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            midRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            logCard.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    // MARK: - Live refresh

    func refresh() {
        if window?.isVisible == true {
            refreshFast()
        }
    }

    private func refreshFast() {
        guard let app else { return }
        let linkSnap = app.link.debugSnapshot()
        let bleSnap = app.bleBridge?.debugSnapshot()

        // BLE rate & summary
        let topSession = bleSnap?.sessions.last
        let upKB = Double(topSession?.uploadBytesPerSecond ?? 0) / 1000.0
        let downKB = Double(topSession?.downloadBytesPerSecond ?? 0) / 1000.0
        let isADPCM = linkSnap.lastAudioCodec.hasPrefix("ADPCM")
        let targetKB = isADPCM ? 10.3 : 32.0
        bleRateLabel.stringValue = String(format: "BLE UP %.1f KB/s  (target >= %.1f KB/s · %@)", upKB, targetKB, linkSnap.lastAudioCodec)
        if upKB >= targetKB {
            bleRateLabel.textColor = .systemGreen
        } else if upKB > 0.1 {
            bleRateLabel.textColor = .imicOrange
        } else {
            bleRateLabel.textColor = .imicMuted
        }

        let portStr = linkSnap.localPort.map { String($0) } ?? "-"
        let sessStr = linkSnap.activeSessionID.map { "#\($0)" } ?? "idle"
        linkSummaryLabel.stringValue = "LinkServer port=\(portStr)  pending=\(linkSnap.pendingCount)  session=\(sessStr)  busyRejects=\(linkSnap.busyRejectCount)"

        if let bleSnap {
            let adv = bleSnap.isAdvertising ? "ADV ON" : "ADV OFF"
            let mtu = topSession.map { "\($0.downlinkMTU)" } ?? "-"
            let upTotal = topSession.map { "\($0.uploadedBytes) B" } ?? "0 B"
            let qIn = topSession.map { "\($0.incomingQueued) B" } ?? "0 B"
            bleSummaryLabel.stringValue = String(
                format: "BLE=%@ (%@)  sessions=%d  MTU=%@  upTotal=%@  queued=%@  down=%.1f KB/s",
                bleSnap.stateName, adv, bleSnap.sessions.count, mtu, upTotal, qIn, downKB
            )
        } else {
            bleSummaryLabel.stringValue = "BLEBridge not started (bleFallback disabled or starting)"
        }

        // Connected peers pool
        if linkSnap.peers.isEmpty {
            peersView.string = "(No active peers connected)\nTip: VoxChord Key sleeps between presses and connects on PTT hold."
        } else {
            let lines = linkSnap.peers.map { p -> String in
                let kind = p.isHardwareKey ? "[KEY]  " : "[PHONE]"
                let via = p.isLoopbackBLE ? "BLE " : "WIFI"
                let role = p.isSessionOwner ? "● REC LOCK" : (p.isPrimary ? "○ PRIMARY " : "○ STANDBY ")
                var extra = ""
                if let pct = p.telemetry.batteryPct {
                    let mv = p.telemetry.batteryMV.map { "\($0)mV" } ?? ""
                    let chg = p.telemetry.chargingState ?? ""
                    extra += "  BAT \(pct)%(\(mv) \(chg))"
                }
                if let slot = p.telemetry.hostSlot {
                    extra += "  S\(slot)"
                }
                if let fw = p.telemetry.fwVersion {
                    extra += "  fw=\(fw)"
                }
                return String(format: "%@ %@ %@  %@  (%@)  age=%.1fs%@", kind, via, role, p.name, String(p.deviceID.prefix(8)), p.lastReceiveAge, extra)
            }
            peersView.string = lines.joined(separator: "\n")
        }

        // Audio inspector
        let cap = app.debugAudioCapture
        scopeView.samples = cap.latestSamples
        audioStatsLabel.stringValue = String(
            format: "Src: %@ [%@]  |  RMS: %.1f dBFS  Peak: %.1f dBFS  DC: %.0f  Clip: %d\nFrames: %d  Samples: %d (%.2fs)  EffRate: %.1f KB/s",
            cap.sourceName, linkSnap.lastAudioCodec, cap.rmsDB, cap.peakDB, cap.dcOffset, cap.clippedSamples,
            cap.frameCount, cap.sampleCount, cap.durationSeconds, cap.effectiveKBps
        )
        let speechStatus = SFSpeechRecognizer.authorizationStatus()
        let speechTag: String
        switch speechStatus {
        case .authorized: speechTag = "On-Device Ready"
        case .notDetermined: speechTag = "Needs Auth"
        case .denied: speechTag = "Denied"
        case .restricted: speechTag = "Restricted"
        @unknown default: speechTag = "Unknown"
        }
        speechAuthButton.isHidden = (speechStatus == .authorized)
        asrResultLabel.stringValue = "Preview: \(app.previewSource.rawValue) (\(speechTag))  |  ASR: \(cap.lastASRResult)"
        let hasAudio = !cap.pcmData.isEmpty
        playButton.isEnabled = hasAudio
        revealButton.isEnabled = hasAudio

        // Pairing code & USB controls
        pairCodeField.stringValue = "CODE  " + PairingCode.formatted(app.store.currentCode())
        let portDesc = usbState.voxkeyPort ?? "not detected (double-tap PTT on USB-C)"
        let bootDesc = usbState.voxkeybootMounted ? "MOUNTED (/Volumes/VOXKEYBOOT)" : "not mounted"
        let dapDesc = usbState.daplinkPresent ? "connected" : "none"
        usbStatusLabel.stringValue = "USB CDC: \(portDesc)\nVOXKEYBOOT: \(bootDesc)\nDAPLink: \(dapDesc)"
        usbPairButton.isEnabled = usbState.voxkeyPort != nil
        usbUF2Button.isEnabled = usbState.voxkeyPort != nil
        flashUF2Button.isEnabled = usbState.voxkeybootMounted

        // Tail live log
        pollLogTail()
    }

    // MARK: - USB probing (safe: uses ioreg & mount, never ls /Volumes)

    private func probeUSBAsync() {
        guard !isProbingUSB else { return }
        isProbingUSB = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var probe = USBHardwareProbe()
            if let out = Self.runCapture("/usr/sbin/ioreg", ["-r", "-c", "IOUSBHostDevice", "-n", "VoxChord Key B", "-l", "-w", "0"]) {
                if let range = out.range(of: #""IOCalloutDevice"\s*=\s*"([^"]+)""#, options: .regularExpression) {
                    let match = String(out[range])
                    if let firstQ = match.lastIndex(of: "\"") {
                        let beforeLast = match[..<firstQ]
                        if let prevQ = beforeLast.lastIndex(of: "\"") {
                            let path = String(beforeLast[match.index(after: prevQ)...])
                            if FileManager.default.fileExists(atPath: path) {
                                probe.voxkeyPort = path
                            }
                        }
                    }
                }
            }
            if let mountOut = Self.runCapture("/sbin/mount", []) {
                probe.voxkeybootMounted = mountOut.contains("/Volumes/VOXKEYBOOT")
            }
            if let dapOut = Self.runCapture("/usr/sbin/ioreg", ["-r", "-c", "IOUSBHostDevice", "-n", "CMSIS-DAP-MuseLab", "-w", "0"]) {
                probe.daplinkPresent = dapOut.contains("CMSIS-DAP")
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.usbState = probe
                self.isProbingUSB = false
            }
        }
    }

    private static func runCapture(_ path: String, _ args: [String]) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }

    // MARK: - POSIX serial helper (115200 8N1)

    private static func writeSerialLine(port: String, line: String) throws {
        let fd = Darwin.open(port, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "open(\(port)) failed errno=\(errno)"])
        }
        defer { Darwin.close(fd) }
        var opts = termios()
        tcgetattr(fd, &opts)
        cfmakeraw(&opts)
        cfsetispeed(&opts, speed_t(B115200))
        cfsetospeed(&opts, speed_t(B115200))
        opts.c_cflag |= tcflag_t(CLOCAL | CREAD)
        tcsetattr(fd, TCSANOW, &opts)
        let bytes = Array(line.utf8)
        var written = 0
        while written < bytes.count {
            let n = bytes.withUnsafeBytes { raw -> Int in
                Darwin.write(fd, raw.baseAddress!.advanced(by: written), bytes.count - written)
            }
            if n < 0 {
                if errno == EAGAIN { usleep(5000); continue }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "write failed errno=\(errno)"])
            }
            written += n
        }
        tcdrain(fd)
    }

    // MARK: - Actions

    @objc private func playLastWAV() {
        guard let app else { return }
        do {
            let url = try app.debugAudioCapture.writeWAV()
            activeSound?.stop()
            let sound = NSSound(contentsOf: url, byReference: false)
            activeSound = sound
            sound?.play()
            hwFeedbackLabel.stringValue = "Playing \(url.lastPathComponent) (\(String(format: "%.2fs", app.debugAudioCapture.durationSeconds)))"
        } catch {
            hwFeedbackLabel.stringValue = "WAV play failed: \(error.localizedDescription)"
        }
    }

    @objc private func revealLastWAV() {
        guard let app else { return }
        do {
            let url = try app.debugAudioCapture.writeWAV()
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            hwFeedbackLabel.stringValue = "WAV save failed: \(error.localizedDescription)"
        }
    }

    @objc private func clearAudio() {
        activeSound?.stop()
        app?.debugAudioCapture.clear()
        refreshFast()
    }

    @objc private func authorizeLocalSpeech() {
        app?.requestLocalSpeechPermission { [weak self] status in
            self?.hwFeedbackLabel.stringValue = "Mac Speech authorization status=\(status.rawValue) (3=authorized)."
            self?.refreshFast()
        }
    }

    @objc private func rotateCode() {
        app?.rotatePairCode()
        refreshFast()
    }

    @objc private func sendPairingCodeUSB() {
        guard let app, let port = usbState.voxkeyPort else { return }
        let payload = "\(app.store.macID) \(app.store.currentCode())\n"
        do {
            try Self.writeSerialLine(port: port, line: payload)
            hwFeedbackLabel.stringValue = "Sent macID + pairing code to \(port). Watch for blue -> green LED."
        } catch {
            hwFeedbackLabel.stringValue = "USB pair failed: \(error.localizedDescription)"
        }
    }

    @objc private func triggerUF2USB() {
        guard let port = usbState.voxkeyPort else { return }
        do {
            try Self.writeSerialLine(port: port, line: "UF2\n")
            hwFeedbackLabel.stringValue = "Sent UF2\\n to \(port). Keep holding PTT until VOXKEYBOOT mounts."
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in self?.probeUSBAsync() }
        } catch {
            hwFeedbackLabel.stringValue = "UF2 trigger failed: \(error.localizedDescription)"
        }
    }

    @objc private func flashUF2() {
        guard usbState.voxkeybootMounted else {
            hwFeedbackLabel.stringValue = "VOXKEYBOOT is not mounted."
            return
        }
        let defaultUF2 = defaultArtifactUF2URL()
        if let src = defaultUF2, FileManager.default.fileExists(atPath: src.path) {
            copyUF2Async(from: src)
            return
        }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = []
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = L10n.text("Select application.uf2 to flash to VOXKEYBOOT")
        if panel.runModal() == .OK, let src = panel.url {
            copyUF2Async(from: src)
        }
    }

    private func defaultArtifactUF2URL() -> URL? {
        // Walk up from bundle path (e.g. build/mac.noindex/VoxChord.app) to locate repo artifacts/application.uf2
        var dir = Bundle.main.bundleURL.deletingLastPathComponent()
        for _ in 0..<5 {
            let candidate = dir.appendingPathComponent("hardware/voxchord-key/rev-b/firmware/artifacts/application.uf2")
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            dir.deleteLastPathComponent()
        }
        return nil
    }

    private func copyUF2Async(from src: URL) {
        hwFeedbackLabel.stringValue = "Flashing \(src.lastPathComponent) -> /Volumes/VOXKEYBOOT..."
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let dest = URL(fileURLWithPath: "/Volumes/VOXKEYBOOT/application.uf2")
            do {
                let data = try Data(contentsOf: src)
                try data.write(to: dest)
                DispatchQueue.main.async {
                    self?.hwFeedbackLabel.stringValue = "Flashed \(data.count) B. Waiting for VOXKEYBOOT auto-reboot..."
                    self?.probeUSBAsync()
                }
            } catch {
                // Adafruit UF2 bootloader auto-reboots immediately on final block, which can surface EIO on close.
                DispatchQueue.main.async {
                    self?.hwFeedbackLabel.stringValue = "UF2 write finished (\(error.localizedDescription)); verifying reboot..."
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self?.probeUSBAsync() }
                }
            }
        }
    }

    @objc private func copySWDDumpCmd() {
        let cmd = """
        openocd -f interface/cmsis-dap.cfg -c 'transport select swd' -f target/nrf52.cfg -c 'adapter speed 1000' -c 'init; halt; echo [capture "reg psp"]; echo [capture "reg msp"]; echo [capture "reg lr"]; echo [capture "mdw 0xE000ED28 6"]; echo [capture "mdw 0x50000504 1"]; if {[regexp {0x[0-9a-fA-F]+} [capture "reg psp"] p]} { echo "=== PSP $p ==="; echo [capture "mdw $p 16"] }; if {[regexp {0x[0-9a-fA-F]+} [capture "reg msp"] m]} { echo "=== MSP $m ==="; echo [capture "mdw $m 16"] }; exit'
        """
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cmd, forType: .string)
        hwFeedbackLabel.stringValue = "Copied 3-wire (I/C/G only, NO V) OpenOCD fault dump command."
    }

    // MARK: - Live log tail

    private func seedRecentLog() {
        let url = IMicLog.fileURL
        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        let end = handle.seekToEndOfFile()
        let start = end > 24_000 ? end - 24_000 : 0
        handle.seek(toFileOffset: start)
        let data = handle.readDataToEndOfFile()
        lastLogOffset = end
        if let text = String(data: data, encoding: .utf8) {
            logLines = text.components(separatedBy: .newlines).filter { !$0.isEmpty }
            if logLines.count > 200 { logLines = Array(logLines.suffix(200)) }
            renderLog()
        }
    }

    private func pollLogTail() {
        let url = IMicLog.fileURL
        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        let end = handle.seekToEndOfFile()
        if end < lastLogOffset { lastLogOffset = 0 }
        guard end > lastLogOffset else { return }
        handle.seek(toFileOffset: lastLogOffset)
        let data = handle.readDataToEndOfFile()
        lastLogOffset = end
        guard let chunk = String(data: data, encoding: .utf8), !chunk.isEmpty else { return }
        let incoming = chunk.components(separatedBy: .newlines).filter { !$0.isEmpty }
        guard !incoming.isEmpty else { return }
        logLines.append(contentsOf: incoming)
        if logLines.count > 300 { logLines = Array(logLines.suffix(300)) }
        renderLog()
    }

    private func renderLog() {
        let showPong = showPongCheck?.state == .on
        let filtered = showPong ? logLines : logLines.filter { !$0.contains("message=pong") }
        logTextView.string = filtered.joined(separator: "\n")
        logTextView.scrollToEndOfDocument(nil)
    }

    @objc private func toggleShowPong() { renderLog() }

    @objc private func clearLog() {
        logLines.removeAll()
        logTextView.string = ""
    }

    @objc private func copyLog() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(logTextView.string, forType: .string)
        hwFeedbackLabel.stringValue = "Copied visible log lines to clipboard."
    }
}
