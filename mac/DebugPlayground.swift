import AppKit
import AVFoundation
import Foundation

/// Developer diagnostics & 3-source state playground (⌘D).
/// Kept out of user-facing primary navigation; accessible via Advanced Settings or ⌘D.
final class DebugPlaygroundController: NSWindowController, NSWindowDelegate {
    private weak var app: AppDelegate?
    private let summaryText = NSTextView()
    private let slotPicker = NSSegmentedControl(labels: ["SLOT 1", "SLOT 2", "SLOT 3"], trackingMode: .selectOne, target: nil, action: nil)
    private let batterySlider = NSSlider(value: 84, minValue: 5, maxValue: 100, target: nil, action: nil)
    private let batteryLabel = NSTextField(labelWithString: "84%")
    private let chargingCheck = NSButton(checkboxWithTitle: L10n.text("Simulate charging"), target: nil, action: nil)

    init(app: AppDelegate) {
        self.app = app
        let panel = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 480),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        panel.title = L10n.text("Debug Playground")
        panel.isReleasedWhenClosed = false
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.backgroundColor = .imicInk
        super.init(window: panel)
        panel.delegate = self
        buildUI(in: panel)
        panel.center()
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    func present() {
        refresh()
        DockPresence.willShowWindow()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func refresh() {
        guard let app else { return }
        let sources = app.currentThreeSourceSnapshot()
        let lines = [
            "SOURCES READY: \(sources.readyCount)/3 (anyReady=\(sources.anyReady))",
            "ACTIVE SOURCE: \(sources.activeSource?.rawValue ?? "none")  LAST: \(sources.lastSource?.rawValue ?? "none")",
            "VOXCHORD KEY : state=\(sources.key.linkState.rawValue) slot=\(sources.key.activeSlot) battery=\(sources.key.batteryPercent.map { "\($0)%" } ?? "-") charging=\(sources.key.isCharging) fw=\(sources.key.firmwareVersion ?? "-") sn=\(sources.key.serialNumber ?? "-")",
            "IPHONE       : connected=\(sources.iphone.connectedName ?? "none") transport=\(sources.iphone.transport.rawValue) paired=\(sources.iphone.pairedCount)",
            "MAC MIC      : enabled=\(sources.macMic.enabled) perm=\(sources.macMic.permission.rawValue) hotkey=\(sources.macMic.hotkey.rawValue) mode=\(sources.macMic.triggerMode.rawValue) device=\(sources.macMic.microphoneName)",
            "USB MANAGER  : \(String(describing: app.hardwareUSB.state))",
            "LINK SERVER  : connected=\(app.link.isConnected) type=\(app.link.connectedDeviceType ?? "-") port=\(app.link.localPort.map(String.init) ?? "-")"
        ]
        summaryText.string = lines.joined(separator: "\n")
        slotPicker.selectedSegment = max(0, min(2, sources.key.activeSlot - 1))
        if let pct = sources.key.batteryPercent {
            batterySlider.doubleValue = Double(pct)
            batteryLabel.stringValue = "\(pct)%"
        }
        chargingCheck.state = sources.key.isCharging ? .on : .off
    }

    private func buildUI(in panel: NSWindow) {
        let content = InkView()
        panel.contentView = content

        let tag = NSTextField(labelWithString: "DEVELOPER · DEBUG PLAYGROUND (⌘D)")
        tag.font = .monospacedSystemFont(ofSize: 10, weight: .bold)
        tag.textColor = .imicOrange

        summaryText.isEditable = false
        summaryText.isSelectable = true
        summaryText.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        summaryText.textColor = .imicIvory
        summaryText.backgroundColor = .imicCard
        summaryText.textContainerInset = NSSize(width: 10, height: 10)
        let scroll = NSScrollView()
        scroll.documentView = summaryText
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 8
        scroll.layer?.borderWidth = 1
        scroll.layer?.borderColor = NSColor.imicHairline.cgColor
        scroll.heightAnchor.constraint(equalToConstant: 148).isActive = true

        slotPicker.target = self
        slotPicker.action = #selector(applySimulatedKeyTelemetry)
        slotPicker.selectedSegmentBezelColor = .imicOrange
        batterySlider.target = self
        batterySlider.action = #selector(applySimulatedKeyTelemetry)
        batteryLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        batteryLabel.textColor = .imicIvory
        batteryLabel.widthAnchor.constraint(equalToConstant: 40).isActive = true
        chargingCheck.target = self
        chargingCheck.action = #selector(applySimulatedKeyTelemetry)

        let keySimRow = NSStackView(views: [slotPicker, batterySlider, batteryLabel, chargingCheck])
        keySimRow.orientation = .horizontal
        keySimRow.alignment = .centerY
        keySimRow.spacing = 10

        func btn(_ title: String, _ action: Selector) -> NSButton {
            let b = NSButton(title: title, target: self, action: action)
            b.bezelStyle = .rounded
            b.controlSize = .small
            return b
        }

        let row1 = NSStackView(views: [
            btn(L10n.text("Simulate Key Hot-Link"), #selector(simKeyHotLink)),
            btn(L10n.text("Simulate USB Key"), #selector(simUSBSerial)),
            btn(L10n.text("Simulate VOXKEYBOOT"), #selector(simUSBBoot))
        ])
        row1.orientation = .horizontal
        row1.spacing = 8

        let row2 = NSStackView(views: [
            btn(L10n.text("Simulate Mac Recording"), #selector(simMacRecording)),
            btn(L10n.text("Open USB Wizard…"), #selector(openUSBWizard)),
            btn(L10n.text("Reset Simulation"), #selector(resetSimulation))
        ])
        row2.orientation = .horizontal
        row2.spacing = 8

        let root = NSStackView(views: [tag, scroll, keySimRow, row1, row2])
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 14
        root.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(root)
        scroll.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        keySimRow.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: content.topAnchor, constant: 22),
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 22),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -22),
            root.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -20)
        ])
    }

    @objc private func applySimulatedKeyTelemetry() {
        guard let app else { return }
        let slot = slotPicker.selectedSegment + 1
        let pct = Int(batterySlider.doubleValue.rounded())
        batteryLabel.stringValue = "\(pct)%"
        app.hardwareKeyStore.updateLiveTelemetry(
            hotLinked: true,
            batteryPercent: pct,
            isCharging: chargingCheck.state == .on,
            activeSlot: slot,
            firmwareVersion: "Rev B · 1.0.0",
            serialNumber: "VK-B-0042"
        )
        app.refreshUI()
        refresh()
    }

    @objc private func simKeyHotLink() {
        applySimulatedKeyTelemetry()
    }

    @objc private func simUSBSerial() {
        app?.hardwareUSB.setPreviewState(.serialReady(USBSerialKeyDevice(
            calloutPath: "/dev/cu.usbmodemVOXKEY01",
            serialNumber: "VK-B-0042",
            productName: "VoxChord Key B",
            vendorID: HardwareUSBProtocol.keyVendorID,
            productID: HardwareUSBProtocol.keyProductID
        )))
        app?.hardwareUSBWizard?.refresh()
        app?.refreshUI()
        refresh()
    }

    @objc private func simUSBBoot() {
        app?.hardwareUSB.setPreviewState(.bootloaderMounted(USBBootloaderVolume(
            volumeURL: URL(fileURLWithPath: "/Volumes/VOXKEYBOOT"),
            volumeName: "VOXKEYBOOT",
            model: "VoxChord Key B",
            boardID: "nRF52840-VoxKey-revB"
        )))
        app?.hardwareUSBWizard?.refresh()
        app?.refreshUI()
        refresh()
    }

    @objc private func simMacRecording() {
        guard let app else { return }
        if app.activeRecordingSource == .macMic && app.currentSession == 9999 {
            app.currentSession = nil
            app.activeRecordingSource = nil
            app.lastRecordingSource = .macMic
            app.transcriptText = L10n.text("Simulated Mac direct recording output.")
            app.lastInsertSucceeded = true
        } else {
            app.currentSession = 9999
            app.stopAt = nil
            app.activeRecordingSource = .macMic
            app.meter.prepareForSession(9999)
            app.meter.doubleValue = 0.58
            app.elapsedLabel.stringValue = "1.2 s"
        }
        app.refreshUI()
        refresh()
    }

    @objc private func openUSBWizard() {
        app?.showHardwareUSBWizard()
    }

    @objc private func resetSimulation() {
        guard let app else { return }
        if app.currentSession == 9999 {
            app.currentSession = nil
            app.transcriptText = ""
        }
        app.activeRecordingSource = nil
        app.hardwareUSB.setPreviewState(.disconnected)
        app.hardwareUSBWizard?.refresh()
        app.refreshUI()
        refresh()
    }
}
