import AppKit
import Darwin
import Foundation
import IOKit
import IOKit.serial
import IOKit.usb

/// Wire format and UF2 validation helpers for VoxChord Key B USB provisioning & DFU.
enum HardwareUSBProtocol {
    /// VoxChord Key B (Zephyr CDC ACM) USB VID/PID.
    static let keyVendorID = 0x2FE3
    static let keyProductID = 0x0100

    /// VOXKEYBOOT (Adafruit nRF52 UF2 bootloader) USB VID/PID and volume name.
    static let bootloaderVendorID = 0xCAFE
    static let bootloaderProductID = 0x4011
    static let bootloaderVolumeName = "VOXKEYBOOT"

    static let uf2Command = Data("UF2\n".utf8)
    static let infoCommand = Data("INFO\n".utf8)
    static let bundledFirmwareVersion = "0.3.3"
    static let bundledFirmwareLabel = "Rev B · 0.3.3 (CRC16 7643)"

    /// Parses optional `slot=<1..3>` and `mask=<0..7>` tokens from firmware `OK pairing ...` reply.
    static func parseProvisionReply(_ reply: String?) -> (slot: Int?, mask: Int?) {
        guard let reply else { return (nil, nil) }
        var slot: Int?
        var mask: Int?
        for token in reply.split(whereSeparator: \.isWhitespace) {
            if token.hasPrefix("slot="), let v = Int(token.dropFirst(5)), (1...3).contains(v) {
                slot = v
            } else if token.hasPrefix("mask="), let v = Int(token.dropFirst(5)), (0...7).contains(v) {
                mask = v
            }
        }
        return (slot, mask)
    }

    enum ProtocolError: LocalizedError, Equatable {
        case invalidMacID
        case invalidPairCode
        case invalidSlot
        case invalidUF2
        case serialOpenFailed(Int32)
        case serialWriteFailed(Int32)
        case firmwareMissing
        case bootloaderTimeout
        case buttonNotHeld
        case removableVolumeDenied

        var errorDescription: String? {
            switch self {
            case .invalidMacID: return L10n.text("Invalid Mac identifier.")
            case .invalidPairCode: return L10n.text("Pairing code must be 6 digits.")
            case .invalidSlot: return L10n.text("Select a pairing slot between 1 and 3.")
            case .invalidUF2: return L10n.text("Selected file is not a valid UF2 firmware image.")
            case .serialOpenFailed(let code):
                return L10n.text("Could not open VoxChord Key USB serial port (error %@).", L10n.argument(Int(code)))
            case .serialWriteFailed(let code):
                return L10n.text("Could not send data to VoxChord Key (error %@).", L10n.argument(Int(code)))
            case .firmwareMissing:
                return L10n.text("Built-in application.uf2 firmware was not found. Choose a local .uf2 file.")
            case .bootloaderTimeout:
                return L10n.text("VOXKEYBOOT drive did not appear. Hold the physical key button while in purple light mode, then try again.")
            case .buttonNotHeld:
                return L10n.text("Hold the VoxChord Key button down while clicking Upgrade so the bootloader can unlock.")
            case .removableVolumeDenied:
                return L10n.text("macOS blocked writing to VOXKEYBOOT. Allow VoxChord in System Settings → Privacy & Security → Files & Folders → Removable Volumes, then retry.")
            }
        }
    }

    /// Formats the ASCII provisioning command sent over 115200 8N1 USB CDC.
    /// Rev B 0.3.0+ uses `SLOT <1|2|3> <UUID> <6DIGITS>\n` to target a specific host slot;
    /// `legacy: true` emits `<UUID> <6DIGITS>\n` for pre-0.3.0 single-slot firmware.
    static func provisionLine(macID: String, code: String, slot: Int, legacy: Bool = false) throws -> Data {
        guard UUID(uuidString: macID) != nil else { throw ProtocolError.invalidMacID }
        let normalizedCode = PairingCode.normalize(code)
        guard PairingCode.isValid(normalizedCode) else { throw ProtocolError.invalidPairCode }
        guard (1...3).contains(slot) else { throw ProtocolError.invalidSlot }
        let line = legacy
            ? "\(macID) \(normalizedCode)\n"
            : "SLOT \(slot) \(macID) \(normalizedCode)\n"
        return Data(line.utf8)
    }

    /// Verifies UF2 block alignment and standard UF2 magic numbers (512-byte blocks).
    static func isValidUF2(_ data: Data) -> Bool {
        guard data.count >= 512, data.count % 512 == 0 else { return false }
        let magic0 = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self).littleEndian }
        let magic1 = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self).littleEndian }
        let magicEnd = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 508, as: UInt32.self).littleEndian }
        return magic0 == 0x0A32_4655 && magic1 == 0x9E5D_5157 && magicEnd == 0x0AB1_6F30
    }

    static func parseInfoUF2(_ text: String) -> (model: String?, boardID: String?) {
        var model: String?
        var boardID: String?
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Model:") {
                model = line.dropFirst("Model:".count).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("Board-ID:") {
                boardID = line.dropFirst("Board-ID:".count).trimmingCharacters(in: .whitespaces)
            }
        }
        return (model, boardID)
    }

    /// Resolves the bundled application.uf2 inside VoxChord.app or the development checkout.
    static func bundledUF2URL() -> URL? {
        if let url = Bundle.main.url(forResource: "application", withExtension: "uf2", subdirectory: "Firmware"),
           FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        if let url = Bundle.main.url(forResource: "application", withExtension: "uf2"),
           FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        let devRelative = "hardware/voxchord-key/rev-b/firmware/artifacts/application.uf2"
        let candidates = [
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(devRelative),
            Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(devRelative)
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }
}

struct USBKeyInfoResponse: Decodable, Equatable {
    let deviceType: String?
    let hwRev: String?
    let fwVersion: String?
    let batteryMV: Int?
    let batteryPct: Int?
    let usbPowered: Bool?
    let chargingState: String?
    let hostSlot: Int?
    let pairedSlots: Int?
    let slots: [String]?

    enum CodingKeys: String, CodingKey {
        case deviceType = "device_type"
        case hwRev = "hw_rev"
        case fwVersion = "fw_version"
        case batteryMV = "battery_mv"
        case batteryPct = "battery_pct"
        case usbPowered = "usb_powered"
        case chargingState = "charging_state"
        case hostSlot = "host_slot"
        case pairedSlots = "paired_slots"
        case slots
    }
}

struct USBSerialKeyDevice: Equatable {
    let calloutPath: String
    let serialNumber: String?
    let productName: String
    let vendorID: Int
    let productID: Int

    /// Rev B 0.3.1+ advertises "VoxChord Key B 0.3" in its USB Product String,
    /// allowing Mac to safely auto-query `INFO` without ever sending unknown commands
    /// to legacy pre-0.3.0 firmware (which exits purple mode with red LED on `INFO`).
    var supportsAutoUSBInfo: Bool {
        productName.contains("0.3") || productName.contains("0.4") || productName.contains("1.")
    }
}

struct USBBootloaderVolume: Equatable {
    let volumeURL: URL
    let volumeName: String
    let model: String?
    let boardID: String?
}

enum HardwareUSBState: Equatable {
    case disconnected
    case serialReady(USBSerialKeyDevice)
    case bootloaderMounted(USBBootloaderVolume)
    case pairing(slot: Int, detail: String)
    case awaitingBootloader(detail: String)
    case flashing(progress: Double, detail: String)
    case completed(String)
    case failed(String)

    var isBusy: Bool {
        switch self {
        case .pairing, .awaitingBootloader, .flashing: return true
        default: return false
        }
    }
}

/// Monitors VoxChord Key B USB CDC serial attachment (VID 0x2FE3 / PID 0x0100) and
/// VOXKEYBOOT UF2 volume mounts (VID 0xCAFE / PID 0x4011), and performs zero-CLI
/// USB pairing and automatic UF2 firmware flashing.
final class HardwareUSBManager {
    private let queue = DispatchQueue(label: "imic.hardware.usb")
    private let cacheLock = NSLock()
    private var notificationPort: IONotificationPortRef?
    private var serialAddedIterator: io_iterator_t = 0
    private var serialRemovedIterator: io_iterator_t = 0
    private var bootAddedIterator: io_iterator_t = 0
    private var bootRemovedIterator: io_iterator_t = 0
    private var volumeObservers: [NSObjectProtocol] = []
    private var running = false
    private let disabled: Bool

    private var currentSerial: USBSerialKeyDevice? {
        didSet {
            cacheLock.lock()
            cachedSerial = currentSerial
            cacheLock.unlock()
        }
    }
    private var currentBootloader: USBBootloaderVolume? {
        didSet {
            cacheLock.lock()
            cachedBootloader = currentBootloader
            cacheLock.unlock()
        }
    }
    private var cachedSerial: USBSerialKeyDevice?
    private var cachedBootloader: USBBootloaderVolume?
    private var currentKeyInfo: USBKeyInfoResponse?
    private var pendingUF2URL: URL?
    private var bootloaderTimeoutWork: DispatchWorkItem?
    private var activeOperation = false

    private(set) var state: HardwareUSBState = .disconnected {
        didSet {
            guard oldValue != state else { return }
            let snapshot = state
            DispatchQueue.main.async { [weak self] in
                self?.onStateChange?(snapshot)
            }
        }
    }

    var onStateChange: ((HardwareUSBState) -> Void)?
    var onSerialDeviceChanged: ((USBSerialKeyDevice?) -> Void)?
    var onDeviceInfo: ((USBKeyInfoResponse, String?) -> Void)?
    var onProvisionSent: ((Int, String?, Int?) -> Void)?
    var onFirmwareFlashed: ((String) -> Void)?

    init(disabled: Bool = false) {
        self.disabled = disabled
    }

    deinit {
        stop()
    }

    var detectedSerialDevice: USBSerialKeyDevice? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return cachedSerial
    }

    var detectedBootloaderVolume: USBBootloaderVolume? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return cachedBootloader
    }

    func start() {
        guard !disabled else { return }
        queue.async { [weak self] in
            guard let self, !self.running else { return }
            self.running = true
            self.startIOKitMonitoringLocked()
            self.installVolumeObservers()
            self.rescanLocked()
        }
    }

    func stop() {
        queue.sync {
            guard running else { return }
            running = false
            bootloaderTimeoutWork?.cancel()
            bootloaderTimeoutWork = nil
            pendingUF2URL = nil
            if serialAddedIterator != 0 { IOObjectRelease(serialAddedIterator); serialAddedIterator = 0 }
            if serialRemovedIterator != 0 { IOObjectRelease(serialRemovedIterator); serialRemovedIterator = 0 }
            if bootAddedIterator != 0 { IOObjectRelease(bootAddedIterator); bootAddedIterator = 0 }
            if bootRemovedIterator != 0 { IOObjectRelease(bootRemovedIterator); bootRemovedIterator = 0 }
            if let port = notificationPort {
                IONotificationPortDestroy(port)
                notificationPort = nil
            }
        }
        let center = NSWorkspace.shared.notificationCenter
        for observer in volumeObservers { center.removeObserver(observer) }
        volumeObservers.removeAll()
    }

    func refresh() {
        guard !disabled else { return }
        queue.async { [weak self] in
            self?.rescanLocked(clearError: true)
        }
    }

    /// Explicitly queries `INFO\n` over USB CDC to synchronize all 3 NVS host slots,
    /// firmware version, and battery telemetry into this Mac (safe on 0.3.0+ firmware).
    func queryDeviceInfoNow() {
        guard !disabled else { return }
        queue.async { [weak self] in
            guard let self, !self.activeOperation else { return }
            self.rescanLocked(clearError: true)
            guard let device = self.currentSerial else { return }
            if let info = Self.queryDeviceInfo(path: device.calloutPath) {
                self.currentKeyInfo = info
                let serial = device.serialNumber
                DispatchQueue.main.async { [weak self] in
                    self?.onDeviceInfo?(info, serial)
                }
            }
        }
    }

    /// Preview/debug hook for testing graphical wizard states without physical hardware.
    func setPreviewState(_ previewState: HardwareUSBState) {
        queue.async { [weak self] in
            guard let self else { return }
            switch previewState {
            case .serialReady(let device):
                self.currentSerial = device
                self.currentBootloader = nil
            case .bootloaderMounted(let volume):
                self.currentSerial = nil
                self.currentBootloader = volume
            case .disconnected:
                self.currentSerial = nil
                self.currentBootloader = nil
            default:
                break
            }
            self.state = previewState
        }
    }

    /// One-click USB pairing: writes `SLOT <1|2|3> <macID> <6-digit-code>` (or legacy `<macID> <6-digit-code>`
    /// only for Slot 1 on pre-0.3.0 firmware) to VoxChord Key B.
    func provision(slot: Int, macID: String, pairCode: String, knownMultiSlot: Bool = false) {
        queue.async { [weak self] in
            guard let self else { return }
            if self.disabled {
                self.state = .completed(L10n.text("Preview · Sent pairing credentials to Slot %@", L10n.argument(slot)))
                return
            }
            guard !self.activeOperation else { return }
            self.rescanLocked(clearError: true)
            guard let device = self.currentSerial else {
                let message = L10n.text("No VoxChord Key detected on USB. Plug in the USB-C cable and quad-tap (4 quick taps) the key to enter purple mode.")
                IMicLog.write("mac.usb", "provision aborted: no serial device")
                self.state = .failed(message)
                return
            }
            let supportsExplicitSlot = (slot > 1) || device.supportsAutoUSBInfo || (self.currentKeyInfo != nil) || knownMultiSlot
            let useLegacy = !supportsExplicitSlot
            let payload: Data
            do {
                payload = try HardwareUSBProtocol.provisionLine(macID: macID, code: pairCode, slot: slot, legacy: useLegacy)
            } catch {
                IMicLog.write("mac.usb", "provision payload invalid error=\(error.localizedDescription)")
                self.state = .failed(error.localizedDescription)
                return
            }
            self.activeOperation = true
            self.state = .pairing(
                slot: slot,
                detail: L10n.text("Sending encrypted pairing code to Slot %@…", L10n.argument(slot))
            )
            do {
                let reply = try Self.writeSerialPort(path: device.calloutPath, data: payload, readReplyTimeout: 0.30)
                if let reply, reply.hasPrefix("ERR") {
                    IMicLog.write("mac.usb", "provision rejected slot=\(slot) port=\(device.calloutPath) reply=\(reply)")
                    self.activeOperation = false
                    self.state = .failed(L10n.text("VoxChord Key rejected pairing (%@). Re-enter purple mode and try again.", L10n.argument(reply)))
                    return
                }
                let parsed = HardwareUSBProtocol.parseProvisionReply(reply)
                let confirmedSlot = parsed.slot ?? slot
                IMicLog.write("mac.usb", "provision sent requested=\(slot) confirmed=\(confirmedSlot) legacy=\(useLegacy) port=\(device.calloutPath) serial=\(device.serialNumber ?? "-") reply=\(reply ?? "-")")
                self.activeOperation = false
                let serial = device.serialNumber
                DispatchQueue.main.async { [weak self] in
                    self?.onProvisionSent?(confirmedSlot, serial, parsed.mask)
                }
                self.state = .completed(L10n.text("Pairing sent to Slot %@. The key will light up in the slot color once pairing completes.", L10n.argument(confirmedSlot)))
            } catch {
                IMicLog.write("mac.usb", "provision failed error=\(error.localizedDescription)")
                self.activeOperation = false
                self.state = .failed(error.localizedDescription)
            }
        }
    }

    /// One-click UF2 upgrade: either flashes directly if VOXKEYBOOT is mounted, or triggers
    /// `UF2\n` over serial and automatically copies `application.uf2` once VOXKEYBOOT mounts.
    func startUF2Upgrade(customUF2URL: URL? = nil) {
        queue.async { [weak self] in
            guard let self else { return }
            if self.disabled {
                self.state = .completed(L10n.text("Preview · Firmware upgraded successfully."))
                return
            }
            guard !self.activeOperation else { return }
            guard let uf2URL = customUF2URL ?? HardwareUSBProtocol.bundledUF2URL() else {
                IMicLog.write("mac.usb", "UF2 aborted: bundled application.uf2 missing")
                self.state = .failed(HardwareUSBProtocol.ProtocolError.firmwareMissing.localizedDescription)
                return
            }
            guard let firmwareData = try? Data(contentsOf: uf2URL),
                  HardwareUSBProtocol.isValidUF2(firmwareData) else {
                IMicLog.write("mac.usb", "UF2 aborted: invalid UF2 file path=\(uf2URL.path)")
                self.state = .failed(HardwareUSBProtocol.ProtocolError.invalidUF2.localizedDescription)
                return
            }
            self.rescanLocked(clearError: true)
            if let volume = self.currentBootloader {
                self.flashUF2Locked(data: firmwareData, fileName: uf2URL.lastPathComponent, to: volume)
                return
            }
            guard let device = self.currentSerial else {
                IMicLog.write("mac.usb", "UF2 aborted: neither VOXKEYBOOT nor serial key detected")
                self.state = .failed(L10n.text("Quad-tap (4 quick taps) VoxChord Key on USB-C to enter purple light mode, or connect in VOXKEYBOOT mode."))
                return
            }
            self.activeOperation = true
            self.pendingUF2URL = uf2URL
            self.state = .awaitingBootloader(
                detail: L10n.text("Sent UF2 command · Waiting for VOXKEYBOOT drive…")
            )
            do {
                let reply = try Self.writeSerialPort(path: device.calloutPath, data: HardwareUSBProtocol.uf2Command, readReplyTimeout: 0.25)
                if let reply, reply.localizedCaseInsensitiveContains("ERR ptt") {
                    IMicLog.write("mac.usb", "UF2 rejected port=\(device.calloutPath) reply=\(reply)")
                    self.activeOperation = false
                    self.pendingUF2URL = nil
                    self.state = .failed(HardwareUSBProtocol.ProtocolError.buttonNotHeld.localizedDescription)
                    return
                }
                IMicLog.write("mac.usb", "UF2 trigger sent port=\(device.calloutPath) reply=\(reply ?? "-")")
            } catch {
                IMicLog.write("mac.usb", "UF2 trigger failed port=\(device.calloutPath) error=\(error.localizedDescription)")
                self.activeOperation = false
                self.pendingUF2URL = nil
                self.state = .failed(error.localizedDescription)
                return
            }
            self.armBootloaderTimeoutLocked()
            // Re-check periodically in case mount notification arrives slightly before volume info settles.
            self.pollForBootloaderMountLocked(attemptsRemaining: 30)
        }
    }

    // MARK: - Private IOKit + Volume monitoring

    private func startIOKitMonitoringLocked() {
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        notificationPort = port
        IONotificationPortSetDispatchQueue(port, queue)

        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOServiceMatchingCallback = { refCon, iterator in
            guard let refCon else { return }
            let manager = Unmanaged<HardwareUSBManager>.fromOpaque(refCon).takeUnretainedValue()
            manager.drain(iterator)
            manager.rescanLocked()
        }

        if let serialMatchAdd = IOServiceMatching(kIOSerialBSDServiceValue) {
            let kr = IOServiceAddMatchingNotification(port, kIOFirstMatchNotification, serialMatchAdd, callback, context, &serialAddedIterator)
            if kr == KERN_SUCCESS { drain(serialAddedIterator) }
        }
        if let serialMatchRemove = IOServiceMatching(kIOSerialBSDServiceValue) {
            let kr = IOServiceAddMatchingNotification(port, kIOTerminatedNotification, serialMatchRemove, callback, context, &serialRemovedIterator)
            if kr == KERN_SUCCESS { drain(serialRemovedIterator) }
        }

        if let bootMatchAdd = Self.usbMatchingDict(vendor: HardwareUSBProtocol.bootloaderVendorID, product: HardwareUSBProtocol.bootloaderProductID) {
            let kr = IOServiceAddMatchingNotification(port, kIOFirstMatchNotification, bootMatchAdd, callback, context, &bootAddedIterator)
            if kr == KERN_SUCCESS { drain(bootAddedIterator) }
        }
        if let bootMatchRemove = Self.usbMatchingDict(vendor: HardwareUSBProtocol.bootloaderVendorID, product: HardwareUSBProtocol.bootloaderProductID) {
            let kr = IOServiceAddMatchingNotification(port, kIOTerminatedNotification, bootMatchRemove, callback, context, &bootRemovedIterator)
            if kr == KERN_SUCCESS { drain(bootRemovedIterator) }
        }
    }

    private func installVolumeObservers() {
        let center = NSWorkspace.shared.notificationCenter
        let didMount = center.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: nil) { [weak self] _ in
            self?.queue.async { self?.rescanLocked() }
        }
        let didUnmount = center.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: nil) { [weak self] _ in
            self?.queue.async { self?.rescanLocked() }
        }
        volumeObservers = [didMount, didUnmount]
    }

    private func drain(_ iterator: io_iterator_t) {
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            IOObjectRelease(entry)
        }
    }

    private func rescanLocked(clearError: Bool = false) {
        let previousSerial = currentSerial
        let previousBoot = currentBootloader
        let foundSerial = Self.scanSerialKeyDevice()
        let foundBoot = Self.scanBootloaderVolume()

        currentSerial = foundSerial
        currentBootloader = foundBoot

        if previousSerial != foundSerial {
            currentKeyInfo = nil
            DispatchQueue.main.async { [weak self] in
                self?.onSerialDeviceChanged?(foundSerial)
            }
            if let serial = foundSerial {
                IMicLog.write("mac.usb", "passive serial detected port=\(serial.calloutPath) product=\(serial.productName) autoInfo=\(serial.supportsAutoUSBInfo) serial=\(serial.serialNumber ?? "-")")
                if serial.supportsAutoUSBInfo && !activeOperation {
                    if let info = Self.queryDeviceInfo(path: serial.calloutPath) {
                        currentKeyInfo = info
                        let sn = serial.serialNumber
                        DispatchQueue.main.async { [weak self] in
                            self?.onDeviceInfo?(info, sn)
                        }
                    }
                }
            }
        }
        if previousBoot != foundBoot, let boot = foundBoot {
            IMicLog.write("mac.usb", "bootloader mounted path=\(boot.volumeURL.path) model=\(boot.model ?? "-")")
        }

        if let boot = foundBoot, let pendingURL = pendingUF2URL, activeOperation {
            bootloaderTimeoutWork?.cancel()
            bootloaderTimeoutWork = nil
            pendingUF2URL = nil
            if let data = try? Data(contentsOf: pendingURL), HardwareUSBProtocol.isValidUF2(data) {
                flashUF2Locked(data: data, fileName: pendingURL.lastPathComponent, to: boot)
                return
            }
            IMicLog.write("mac.usb", "UF2 pending file invalid path=\(pendingURL.path)")
            activeOperation = false
            state = .failed(HardwareUSBProtocol.ProtocolError.invalidUF2.localizedDescription)
            return
        }

        guard !activeOperation else { return }
        let topologyChanged = (previousSerial != foundSerial) || (previousBoot != foundBoot)
        if !clearError && !topologyChanged {
            if case .failed = state { return }
            if case .completed = state { return }
        }
        if let boot = foundBoot {
            state = .bootloaderMounted(boot)
        } else if let serial = foundSerial {
            state = .serialReady(serial)
        } else {
            if !clearError, case .completed = state { return }
            state = .disconnected
        }
    }

    private func armBootloaderTimeoutLocked() {
        bootloaderTimeoutWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.activeOperation, self.pendingUF2URL != nil else { return }
            IMicLog.write("mac.usb", "UF2 timeout waiting for VOXKEYBOOT")
            self.activeOperation = false
            self.pendingUF2URL = nil
            self.state = .failed(HardwareUSBProtocol.ProtocolError.bootloaderTimeout.localizedDescription)
        }
        bootloaderTimeoutWork = work
        queue.asyncAfter(deadline: .now() + 15, execute: work)
    }

    private func pollForBootloaderMountLocked(attemptsRemaining: Int) {
        guard activeOperation, pendingUF2URL != nil, attemptsRemaining > 0 else { return }
        queue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.activeOperation, self.pendingUF2URL != nil else { return }
            self.rescanLocked()
            if self.pendingUF2URL != nil {
                self.pollForBootloaderMountLocked(attemptsRemaining: attemptsRemaining - 1)
            }
        }
    }

    private func flashUF2Locked(data: Data, fileName: String, to volume: USBBootloaderVolume) {
        activeOperation = true
        state = .flashing(progress: 0.08, detail: L10n.text("Writing %@ to VOXKEYBOOT…", L10n.argument(fileName)))
        let destination = volume.volumeURL.appendingPathComponent("application.uf2")
        let chunkSize = 8 * 1024 // 16 x 512-byte UF2 blocks
        var written = 0
        do {
            var fd: Int32 = -1
            var lastOpenErrno: Int32 = 0
            for attempt in 0..<5 {
                fd = Darwin.open(destination.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
                if fd >= 0 { break }
                lastOpenErrno = errno
                if lastOpenErrno == EPERM || lastOpenErrno == EACCES { break }
                if attempt < 4 { usleep(150_000) }
            }
            guard fd >= 0 else {
                if lastOpenErrno == EPERM || lastOpenErrno == EACCES {
                    IMicLog.write("mac.usb", "UF2 open permission denied errno=\(lastOpenErrno) dest=\(destination.path)")
                    throw HardwareUSBProtocol.ProtocolError.removableVolumeDenied
                }
                IMicLog.write("mac.usb", "UF2 open failed errno=\(lastOpenErrno) dest=\(destination.path)")
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(lastOpenErrno))
            }
            defer { Darwin.close(fd) }

            var rebootAck = false
            try data.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress else { return }
                while written < data.count {
                    let remaining = data.count - written
                    let step = min(chunkSize, remaining)
                    let result = Darwin.write(fd, base.advanced(by: written), step)
                    if result < 0 {
                        let code = errno
                        if code == EINTR { continue }
                        // Adafruit nRF52 UF2 bootloader reboots immediately upon receiving the final block,
                        // which drops USB MSD and surfaces EIO/ENXIO/ENODEV/EPIPE on macOS.
                        let isDisconnectError = (code == EIO || code == ENXIO || code == ENODEV || code == EPIPE)
                        if isDisconnectError && written >= max(0, data.count - chunkSize) {
                            usleep(150_000)
                            if Self.scanBootloaderVolume() == nil {
                                rebootAck = true
                                break
                            }
                        }
                        throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
                    }
                    written += result
                    let progress = min(0.95, Double(written) / Double(max(1, data.count)))
                    self.state = .flashing(
                        progress: progress,
                        detail: L10n.text("Flashing firmware · %@%%", L10n.argument(Int(progress * 100)))
                    )
                }
            }
            if !rebootAck {
                let syncResult = Darwin.fsync(fd)
                if syncResult < 0 {
                    let code = errno
                    let isDisconnectError = (code == EIO || code == ENXIO || code == ENODEV || code == EPIPE)
                    if isDisconnectError {
                        rebootAck = true
                    } else {
                        IMicLog.write("mac.usb", "UF2 fsync warning errno=\(code) bytes=\(written)")
                    }
                }
            }
            IMicLog.write("mac.usb", "UF2 flashed bytes=\(written)/\(data.count) rebootAck=\(rebootAck) dest=\(destination.path)")
            activeOperation = false
            let versionLabel = HardwareUSBProtocol.bundledFirmwareVersion
            DispatchQueue.main.async { [weak self] in
                self?.onFirmwareFlashed?(versionLabel)
            }
            state = .completed(L10n.text("Firmware updated. VoxChord Key is rebooting automatically."))
        } catch {
            IMicLog.write("mac.usb", "UF2 flash failed bytes=\(written)/\(data.count) error=\(error.localizedDescription)")
            activeOperation = false
            if let protoErr = error as? HardwareUSBProtocol.ProtocolError {
                state = .failed(protoErr.localizedDescription)
            } else {
                state = .failed(L10n.text("Firmware copy failed: %@", L10n.argument(error.localizedDescription)))
            }
        }
    }

    // MARK: - Low-level IOKit & POSIX serial helpers

    private static func usbMatchingDict(vendor: Int, product: Int, className: String = kIOUSBDeviceClassName) -> CFMutableDictionary? {
        guard let dict = IOServiceMatching(className) as NSMutableDictionary? else { return nil }
        dict[kUSBVendorID] = NSNumber(value: vendor)
        dict[kUSBProductID] = NSNumber(value: product)
        return dict
    }

    private static func scanSerialKeyDevice() -> USBSerialKeyDevice? {
        guard let matching = IOServiceMatching(kIOSerialBSDServiceValue) else { return nil }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }

        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let callout = cfProperty(service, key: kIOCalloutDeviceKey) as? String,
                  callout.contains("usbmodem") else { continue }
            guard let vendor = parentIntProperty(service, key: kUSBVendorID),
                  let product = parentIntProperty(service, key: kUSBProductID),
                  vendor == HardwareUSBProtocol.keyVendorID,
                  product == HardwareUSBProtocol.keyProductID else {
                continue
            }
            let serial = parentStringProperty(service, key: kUSBSerialNumberString)
            let name = parentStringProperty(service, key: kUSBProductString) ?? "VoxChord Key B"
            return USBSerialKeyDevice(
                calloutPath: callout,
                serialNumber: serial,
                productName: name,
                vendorID: vendor,
                productID: product
            )
        }
        return nil
    }

    private static func mountedVolumeURLsNonBlocking() -> [URL] {
        let count = getfsstat(nil, 0, MNT_NOWAIT)
        guard count > 0 else { return [] }
        let capacity = Int(count) + 4
        let buffer = UnsafeMutablePointer<Darwin.statfs>.allocate(capacity: capacity)
        buffer.initialize(repeating: Darwin.statfs(), count: capacity)
        defer {
            buffer.deinitialize(count: capacity)
            buffer.deallocate()
        }
        let bytes = Int32(capacity * MemoryLayout<Darwin.statfs>.stride)
        let actual = getfsstat(buffer, bytes, MNT_NOWAIT)
        guard actual > 0 else { return [] }
        var urls: [URL] = []
        for i in 0..<Int(actual) {
            var entry = buffer[i]
            let path = withUnsafePointer(to: &entry.f_mntonname) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            }
            if path.hasPrefix("/Volumes/") {
                urls.append(URL(fileURLWithPath: path, isDirectory: true))
            }
        }
        return urls
    }

    private static func scanBootloaderVolume() -> USBBootloaderVolume? {
        let fm = FileManager.default
        let volumeURLs = mountedVolumeURLsNonBlocking()
        let hasBootUSB = hasUSBDevice(vendor: HardwareUSBProtocol.bootloaderVendorID, product: HardwareUSBProtocol.bootloaderProductID)
        for url in volumeURLs {
            let name = url.lastPathComponent
            let upper = name.uppercased()
            // Match VOXKEYBOOT and numbered variants like "VOXKEYBOOT 1" created when a stale mountpoint exists.
            let isNamedBoot = upper == HardwareUSBProtocol.bootloaderVolumeName
                || upper.hasPrefix(HardwareUSBProtocol.bootloaderVolumeName + " ")
            // Never stat unrelated USB MSD volumes (e.g. DAPLINK) that can block in kernel I/O.
            guard isNamedBoot || (hasBootUSB && upper != "DAPLINK") else { continue }
            let infoURL = url.appendingPathComponent("INFO_UF2.TXT")
            guard isNamedBoot || fm.fileExists(atPath: infoURL.path) else { continue }
            let infoText = try? String(contentsOf: infoURL, encoding: .utf8)
            let parsed: (model: String?, boardID: String?) = infoText.map(HardwareUSBProtocol.parseInfoUF2) ?? (nil, nil)
            if !isNamedBoot {
                let combined = ((parsed.model ?? "") + " " + (parsed.boardID ?? "")).lowercased()
                guard combined.contains("voxkey") || combined.contains("nrf52840") else { continue }
            }
            return USBBootloaderVolume(
                volumeURL: url,
                volumeName: name,
                model: parsed.model,
                boardID: parsed.boardID
            )
        }
        return nil
    }

    private static func hasUSBDevice(vendor: Int, product: Int) -> Bool {
        for className in [kIOUSBDeviceClassName, "IOUSBHostDevice"] {
            guard let dict = usbMatchingDict(vendor: vendor, product: product, className: className) else { continue }
            var iterator: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, dict, &iterator) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(iterator) }
            let service = IOIteratorNext(iterator)
            if service != 0 {
                IOObjectRelease(service)
                return true
            }
        }
        return false
    }

    private static func cfProperty(_ entry: io_registry_entry_t, key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private static func parentIntProperty(_ entry: io_registry_entry_t, key: String) -> Int? {
        let value = IORegistryEntrySearchCFProperty(
            entry,
            kIOServicePlane,
            key as CFString,
            kCFAllocatorDefault,
            IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
        )
        return (value as? NSNumber)?.intValue
    }

    private static func parentStringProperty(_ entry: io_registry_entry_t, key: String) -> String? {
        let value = IORegistryEntrySearchCFProperty(
            entry,
            kIOServicePlane,
            key as CFString,
            kCFAllocatorDefault,
            IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
        )
        return value as? String
    }

    @discardableResult
    private static func writeSerialPort(path: String, data: Data, readReplyTimeout: TimeInterval = 0) throws -> String? {
        var fd: Int32 = -1
        var openErr: Int32 = 0
        for attempt in 0..<2 {
            fd = Darwin.open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
            if fd >= 0 { break }
            openErr = errno
            if attempt == 0 && (openErr == EBUSY || openErr == EAGAIN || openErr == ENOENT) {
                usleep(120_000)
                continue
            }
            break
        }
        guard fd >= 0 else {
            throw HardwareUSBProtocol.ProtocolError.serialOpenFailed(openErr)
        }
        defer { Darwin.close(fd) }

        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK)
        }

        var tty = termios()
        if tcgetattr(fd, &tty) == 0 {
            cfmakeraw(&tty)
            cfsetspeed(&tty, speed_t(B115200))
            tty.c_cflag |= tcflag_t(CLOCAL | CREAD | CS8)
            tty.c_cflag &= ~tcflag_t(PARENB | CSTOPB | CRTSCTS)
            _ = tcsetattr(fd, TCSANOW, &tty)
        }

        // Assert DTR & RTS so Zephyr USB CDC ACM line control activates reliably.
        var modem = TIOCM_DTR | TIOCM_RTS
        _ = ioctl(fd, TIOCMBIS, &modem)
        usleep(20_000)
        _ = tcflush(fd, TCIFLUSH)

        var sent = 0
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            while sent < data.count {
                let written = Darwin.write(fd, base.advanced(by: sent), data.count - sent)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw HardwareUSBProtocol.ProtocolError.serialWriteFailed(errno)
                }
                sent += written
            }
        }
        _ = tcdrain(fd)

        guard readReplyTimeout > 0 else { return nil }
        var replyData = Data()
        var buf = [UInt8](repeating: 0, count: 128)
        let deadline = Date().addingTimeInterval(readReplyTimeout)
        while Date() < deadline {
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = Darwin.poll(&pfd, 1, 30)
            if ready > 0 {
                if (pfd.revents & Int16(POLLIN)) != 0 {
                    let n = Darwin.read(fd, &buf, buf.count)
                    if n > 0 {
                        replyData.append(contentsOf: buf[0..<n])
                        if replyData.contains(0x0A) { break }
                    } else {
                        break
                    }
                } else if (pfd.revents & Int16(POLLHUP | POLLERR)) != 0 {
                    // Device disconnected immediately (e.g. rebooting into VOXKEYBOOT).
                    break
                }
            }
        }
        guard !replyData.isEmpty,
              let line = String(data: replyData, encoding: .utf8)?
                .split(whereSeparator: \.isNewline)
                .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
                .first(where: { !$0.isEmpty }) else {
            return nil
        }
        return line
    }

    private static func queryDeviceInfo(path: String) -> USBKeyInfoResponse? {
        let fd = Darwin.open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK)
        }

        var tty = termios()
        if tcgetattr(fd, &tty) == 0 {
            cfmakeraw(&tty)
            cfsetspeed(&tty, speed_t(B115200))
            tty.c_cflag |= tcflag_t(CLOCAL | CREAD | CS8)
            tty.c_cflag &= ~tcflag_t(PARENB | CSTOPB | CRTSCTS)
            _ = tcsetattr(fd, TCSANOW, &tty)
        }
        var modem = TIOCM_DTR | TIOCM_RTS
        _ = ioctl(fd, TIOCMBIS, &modem)
        usleep(20_000)
        _ = tcflush(fd, TCIFLUSH)

        let cmd = HardwareUSBProtocol.infoCommand
        let written = cmd.withUnsafeBytes { raw -> Int in
            guard let base = raw.baseAddress else { return -1 }
            return Darwin.write(fd, base, cmd.count)
        }
        guard written == cmd.count else { return nil }
        _ = tcdrain(fd)

        var response = Data()
        var buf = [UInt8](repeating: 0, count: 512)
        let deadline = Date().addingTimeInterval(0.45)
        while Date() < deadline {
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = Darwin.poll(&pfd, 1, 50)
            if ready > 0, (pfd.revents & Int16(POLLIN)) != 0 {
                let n = Darwin.read(fd, &buf, buf.count)
                if n > 0 {
                    response.append(contentsOf: buf[0..<n])
                    if response.contains(0x0A) { break }
                }
            }
        }
        guard let line = String(data: response, encoding: .utf8)?
            .split(whereSeparator: \.isNewline)
            .map(String.init)
            .first(where: { $0.hasPrefix("{") && $0.hasSuffix("}") }),
              let jsonData = line.data(using: .utf8),
              let info = try? JSONDecoder().decode(USBKeyInfoResponse.self, from: jsonData) else {
            return nil
        }
        IMicLog.write("mac.usb", "INFO fw=\(info.fwVersion ?? "-") bat=\(info.batteryPct ?? -1)% slot=\(info.hostSlot ?? 0) mask=\(info.pairedSlots ?? 0) slots=\(info.slots?.filter { !$0.isEmpty }.count ?? 0)")
        return info
    }
}

// MARK: - Graphical USB Pairing & UF2 Upgrade Wizard

/// Minimal, focused 2-step graphical wizard for VoxChord Key USB pairing (slots 1–3)
/// and one-click UF2 firmware upgrades.
final class HardwareUSBWizardController: NSWindowController, NSWindowDelegate {
    enum Mode: Int, CaseIterable {
        case pair = 0
        case upgrade = 1
    }

    private struct SlotTile {
        let button: NSButton
        let dot: NSView
        let tagLabel: NSTextField
        let statusLabel: NSTextField
    }

    private weak var app: AppDelegate?
    private(set) var mode: Mode = .pair
    private var selectedSlot = 1
    private var userPickedSlot = false
    private var customUF2URL: URL?

    private let modeSwitch = NSSegmentedControl(labels: ["", ""], trackingMode: .selectOne, target: nil, action: nil)
    private let usbDot = NSView()
    private let usbStatusLabel = NSTextField(labelWithString: "")

    // Pair mode views
    private let pairContainer = NSStackView()
    private var slotTiles: [SlotTile] = []
    private let readSlotsButton = NSButton(title: "", target: nil, action: nil)
    private let pairButton = NSButton(title: "", target: nil, action: nil)
    private let pairProgressBar = NSProgressIndicator()
    private let pairFeedbackLabel = NSTextField(wrappingLabelWithString: "")

    // Upgrade mode views
    private let upgradeContainer = NSStackView()
    private let holdCalloutBox = NSView()
    private let holdCalloutHeader = NSTextField(labelWithString: "")
    private let holdCalloutBody = NSTextField(wrappingLabelWithString: "")
    private let firmwareVersionLabel = NSTextField(labelWithString: "")
    private let chooseUF2Button = NSButton(title: "", target: nil, action: nil)
    private let uf2Button = NSButton(title: "", target: nil, action: nil)
    private let upgradeProgressBar = NSProgressIndicator()
    private let upgradeFeedbackLabel = NSTextField(wrappingLabelWithString: "")

    private var rootStack: NSStackView?

    init(app: AppDelegate) {
        self.app = app
        self.selectedSlot = max(1, min(3, app.hardwareKeyStore.snapshot.activeSlot))
        let panel = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 420),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        panel.title = L10n.text("VoxChord Key")
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isReleasedWhenClosed = false
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.backgroundColor = .imicInk
        panel.isMovableByWindowBackground = true
        super.init(window: panel)
        panel.delegate = self
        buildContent(in: panel)
        panel.center()
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    func present(mode: Mode = .pair) {
        self.mode = mode
        modeSwitch.selectedSegment = mode.rawValue
        userPickedSlot = false
        app?.hardwareUSB.refresh()
        autoSelectSuggestedSlot()
        refresh()
        DockPresence.willShowWindow()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func selectMode(_ newMode: Mode) {
        mode = newMode
        modeSwitch.selectedSegment = newMode.rawValue
        refresh()
    }

    func autoSelectSuggestedSlot() {
        guard !userPickedSlot, let app else { return }
        let slots = app.hardwareKeyStore.snapshot.slots
        if let existing = slots.first(where: { $0.macID?.caseInsensitiveCompare(app.store.macID) == .orderedSame }) {
            selectedSlot = existing.index
        } else if let firstEmpty = slots.first(where: { !$0.isOccupied }) {
            selectedSlot = firstEmpty.index
        } else {
            selectedSlot = max(1, min(3, app.hardwareKeyStore.snapshot.activeSlot))
        }
    }

    func refresh() {
        guard let app else { return }
        let usbState = app.hardwareUSB.state
        let keyMeta = app.hardwareKeyStore.snapshot
        let serialDevice = app.hardwareUSB.detectedSerialDevice
        let hasSerial = serialDevice != nil
        let hasBoot = app.hardwareUSB.detectedBootloaderVolume != nil
        let busy = usbState.isBusy

        pairContainer.isHidden = (mode != .pair)
        upgradeContainer.isHidden = (mode != .upgrade)
        modeSwitch.selectedSegment = mode.rawValue

        // Clean single-line USB connection status (no raw serial paths or debug noise)
        let fwSuffix = keyMeta.cleanFirmwareVersion.map { " · \($0)" } ?? ""
        switch usbState {
        case .disconnected:
            usbDot.layer?.backgroundColor = NSColor.imicMuted.withAlphaComponent(0.55).cgColor
            usbStatusLabel.stringValue = L10n.text("Waiting for USB connection")
            usbStatusLabel.textColor = .imicMuted
        case .serialReady:
            usbDot.layer?.backgroundColor = NSColor.imicOrange.cgColor
            usbStatusLabel.stringValue = L10n.text("USB on this Mac") + fwSuffix
            usbStatusLabel.textColor = .imicIvory
        case .bootloaderMounted:
            usbDot.layer?.backgroundColor = NSColor.imicOrange.cgColor
            usbStatusLabel.stringValue = L10n.text("Ready to write firmware")
            usbStatusLabel.textColor = .imicOrange
        case .pairing(let slot, _):
            usbDot.layer?.backgroundColor = NSColor.imicOrange.cgColor
            usbStatusLabel.stringValue = L10n.text("Pairing to Slot %@…", L10n.argument(slot))
            usbStatusLabel.textColor = .imicOrange
        case .awaitingBootloader:
            usbDot.layer?.backgroundColor = NSColor.imicOrange.cgColor
            usbStatusLabel.stringValue = L10n.text("Entering upgrade mode…")
            usbStatusLabel.textColor = .imicOrange
        case .flashing(let progress, _):
            usbDot.layer?.backgroundColor = NSColor.imicOrange.cgColor
            usbStatusLabel.stringValue = L10n.text("Writing firmware · %@%%", L10n.argument(Int(progress * 100)))
            usbStatusLabel.textColor = .imicOrange
        case .completed:
            usbDot.layer?.backgroundColor = NSColor.imicOrange.cgColor
            usbStatusLabel.stringValue = L10n.text("Done")
            usbStatusLabel.textColor = .imicOrange
        case .failed:
            usbDot.layer?.backgroundColor = NSColor.imicOrange.cgColor
            usbStatusLabel.stringValue = L10n.text("Action needed")
            usbStatusLabel.textColor = .imicOrange
        }

        // Update 3 slot tiles (S1 / S2 / S3) — 1:1 aligned with Rev B 0.3.3 soft hardware RGB
        let slotDotColors: [NSColor] = [
            NSColor(srgbRed: 0.44, green: 0.67, blue: 0.96, alpha: 1.0), // S1: Soft Mist Blue
            NSColor(srgbRed: 0.42, green: 0.82, blue: 0.60, alpha: 1.0), // S2: Soft Sage Green
            NSColor(srgbRed: 0.94, green: 0.50, blue: 0.72, alpha: 1.0)  // S3: Soft Sakura Pink-Magenta
        ]
        for idx in 0..<min(slotTiles.count, keyMeta.slots.count) {
            let slot = keyMeta.slots[idx]
            let tile = slotTiles[idx]
            let isSelected = (idx + 1) == selectedSlot

            let statusText: String
            if let macID = slot.macID {
                statusText = macID.caseInsensitiveCompare(app.store.macID) == .orderedSame
                    ? L10n.text("This Mac")
                    : (slot.macName ?? L10n.text("Paired"))
            } else {
                statusText = L10n.text("Empty")
            }

            tile.statusLabel.stringValue = statusText
            tile.dot.layer?.backgroundColor = (slot.isOccupied || isSelected)
                ? slotDotColors[idx].cgColor
                : NSColor.imicMuted.withAlphaComponent(0.35).cgColor
            tile.tagLabel.textColor = isSelected ? .imicOrange : (slot.isOccupied ? .imicIvory : .imicMuted)
            tile.statusLabel.textColor = isSelected ? .imicIvory : (slot.isOccupied ? .imicIvory.withAlphaComponent(0.85) : .imicMuted)
            tile.button.layer?.borderWidth = isSelected ? 1.5 : 1
            tile.button.layer?.borderColor = isSelected
                ? NSColor.imicOrange.cgColor
                : NSColor.imicHairline.cgColor
            tile.button.layer?.backgroundColor = isSelected
                ? NSColor.imicOrange.withAlphaComponent(0.08).cgColor
                : NSColor.imicInk.cgColor
        }

        // Only expose "Read slots" for pre-0.3.1 boards that cannot auto-report INFO on USB attach.
        let showReadSlots = hasSerial && !(serialDevice?.supportsAutoUSBInfo ?? true)
        readSlotsButton.isHidden = !showReadSlots
        readSlotsButton.isEnabled = !busy && showReadSlots

        pairButton.title = L10n.text("Start Pairing")
        pairButton.isEnabled = !busy && (hasSerial || app.preview != nil)

        // Upgrade mode: prominent physical key hold callout + clean version label
        if hasBoot {
            holdCalloutHeader.stringValue = L10n.text("READY TO WRITE")
            holdCalloutBody.stringValue = L10n.text("Upgrade mode is ready. You can release the key and click Start Writing.")
        } else {
            holdCalloutHeader.stringValue = L10n.text("HOLD KEY · DO NOT RELEASE")
            holdCalloutBody.stringValue = L10n.text("Keep holding the physical key without letting go, then click Start Writing. Do not release until writing progress appears.")
        }

        let uf2URL = customUF2URL ?? HardwareUSBProtocol.bundledUF2URL()
        if let custom = customUF2URL {
            firmwareVersionLabel.stringValue = custom.lastPathComponent
            firmwareVersionLabel.textColor = .imicIvory
        } else if uf2URL != nil {
            firmwareVersionLabel.stringValue = L10n.text("Built-in v%@", L10n.argument(HardwareUSBProtocol.bundledFirmwareVersion))
            firmwareVersionLabel.textColor = .imicMuted
        } else {
            firmwareVersionLabel.stringValue = L10n.text("No firmware file")
            firmwareVersionLabel.textColor = .imicMuted
        }

        uf2Button.title = L10n.text("Start Writing")
        uf2Button.isEnabled = !busy && uf2URL != nil && (hasSerial || hasBoot || app.preview != nil)
        chooseUF2Button.isEnabled = !busy

        // Progress & feedback routed cleanly to the active mode
        let activeProgress = (mode == .pair) ? pairProgressBar : upgradeProgressBar
        let inactiveProgress = (mode == .pair) ? upgradeProgressBar : pairProgressBar
        let activeFeedback = (mode == .pair) ? pairFeedbackLabel : upgradeFeedbackLabel
        let inactiveFeedback = (mode == .pair) ? upgradeFeedbackLabel : pairFeedbackLabel

        inactiveProgress.isHidden = true
        inactiveProgress.stopAnimation(nil)
        inactiveFeedback.isHidden = true
        inactiveFeedback.stringValue = ""

        switch usbState {
        case .flashing(let progress, let detail):
            activeProgress.isHidden = false
            activeProgress.isIndeterminate = false
            activeProgress.doubleValue = progress * 100
            activeFeedback.isHidden = false
            activeFeedback.stringValue = detail
            activeFeedback.textColor = .imicIvory
        case .pairing(_, let detail), .awaitingBootloader(let detail):
            activeProgress.isHidden = false
            activeProgress.isIndeterminate = true
            activeProgress.startAnimation(nil)
            activeFeedback.isHidden = false
            activeFeedback.stringValue = detail
            activeFeedback.textColor = .imicIvory
        case .completed(let detail):
            activeProgress.isHidden = true
            activeProgress.stopAnimation(nil)
            activeFeedback.isHidden = false
            activeFeedback.stringValue = detail
            activeFeedback.textColor = .imicOrange
        case .failed(let detail):
            activeProgress.isHidden = true
            activeProgress.stopAnimation(nil)
            activeFeedback.isHidden = false
            activeFeedback.stringValue = detail
            activeFeedback.textColor = .imicOrange
        default:
            activeProgress.isHidden = true
            activeProgress.stopAnimation(nil)
            activeFeedback.isHidden = true
            activeFeedback.stringValue = ""
        }

        resizeToFit()
    }

    private func resizeToFit() {
        guard let window, let rootStack else { return }
        window.contentView?.layoutSubtreeIfNeeded()
        let contentHeight = max(320, ceil(rootStack.fittingSize.height) + 64)
        let targetSize = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: 460, height: contentHeight)).size
        guard abs(window.frame.height - targetSize.height) > 2 || abs(window.frame.width - targetSize.width) > 2 else { return }
        let top = window.frame.maxY
        let frame = NSRect(x: window.frame.minX, y: top - targetSize.height, width: targetSize.width, height: targetSize.height)
        window.setFrame(frame, display: true, animate: window.isVisible)
    }

    private func buildContent(in panel: NSWindow) {
        let content = InkView()
        panel.contentView = content

        // Header: overline + clean mode switcher + single-line USB status
        let overline = makeTechLabel("VOXCHORD KEY", color: .imicOrange)

        modeSwitch.setLabel(L10n.text("USB Pair"), forSegment: Mode.pair.rawValue)
        modeSwitch.setLabel(L10n.text("Firmware Upgrade"), forSegment: Mode.upgrade.rawValue)
        modeSwitch.segmentStyle = .rounded
        modeSwitch.segmentDistribution = .fillEqually
        modeSwitch.selectedSegmentBezelColor = .imicOrange
        modeSwitch.font = .systemFont(ofSize: 12, weight: .medium)
        modeSwitch.target = self
        modeSwitch.action = #selector(modeChanged(_:))
        modeSwitch.heightAnchor.constraint(equalToConstant: 28).isActive = true

        usbDot.translatesAutoresizingMaskIntoConstraints = false
        usbDot.wantsLayer = true
        usbDot.layer?.cornerRadius = 3.5
        NSLayoutConstraint.activate([
            usbDot.widthAnchor.constraint(equalToConstant: 7),
            usbDot.heightAnchor.constraint(equalToConstant: 7)
        ])
        usbStatusLabel.font = .systemFont(ofSize: 12, weight: .medium)
        usbStatusLabel.textColor = .imicMuted
        let statusRow = horizontal([usbDot, usbStatusLabel, flexibleSpacer()], spacing: 7)

        // --- PAIR MODE (2 minimal steps) ---
        let pairStep1Title = makeLabel(
            L10n.text("Plug in USB-C and press the key 4 times until it turns purple"),
            size: 13,
            color: .imicIvory,
            weight: .semibold
        )
        pairStep1Title.preferredMaxLayoutWidth = 380
        let pairStep1Hint = makeLabel(
            L10n.text("Brand-new unpaired keys enter purple mode with 1 press."),
            size: 11,
            color: .imicMuted
        )
        pairStep1Hint.preferredMaxLayoutWidth = 380
        let pairStep1Card = makeCard([
            makeTechLabel("STEP 01", color: .imicOrange),
            pairStep1Title,
            pairStep1Hint
        ], borderColor: .imicHairline)

        readSlotsButton.title = L10n.text("Read Slots")
        readSlotsButton.target = self
        readSlotsButton.action = #selector(readHardwareSlots)
        readSlotsButton.bezelStyle = .rounded
        readSlotsButton.controlSize = .small
        readSlotsButton.isHidden = true
        let pairStep2Header = horizontal([makeTechLabel("STEP 02", color: .imicOrange), flexibleSpacer(), readSlotsButton], spacing: 8)
        pairStep2Header.detachesHiddenViews = true

        let pairStep2Title = makeLabel(
            L10n.text("Choose a slot and start pairing"),
            size: 13,
            color: .imicIvory,
            weight: .semibold
        )
        pairStep2Title.preferredMaxLayoutWidth = 380

        slotTiles = []
        var tileViews: [NSView] = []
        for idx in 1...3 {
            let btn = NSButton(title: "", target: self, action: #selector(selectSlot(_:)))
            btn.tag = idx
            btn.isBordered = false
            btn.wantsLayer = true
            btn.layer?.cornerRadius = 8
            btn.layer?.borderWidth = 1
            btn.layer?.borderColor = NSColor.imicHairline.cgColor
            btn.layer?.backgroundColor = NSColor.imicInk.cgColor
            btn.heightAnchor.constraint(equalToConstant: 50).isActive = true
            btn.setAccessibilityLabel("S\(idx)")

            let dot = NSView()
            dot.translatesAutoresizingMaskIntoConstraints = false
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 3
            NSLayoutConstraint.activate([
                dot.widthAnchor.constraint(equalToConstant: 6),
                dot.heightAnchor.constraint(equalToConstant: 6)
            ])

            let tag = NSTextField(labelWithString: "S\(idx)")
            tag.font = .monospacedSystemFont(ofSize: 10, weight: .semibold)
            tag.textColor = .imicMuted

            let topLine = NSStackView(views: [dot, tag])
            topLine.orientation = .horizontal
            topLine.alignment = .centerY
            topLine.spacing = 5

            let status = NSTextField(labelWithString: L10n.text("Empty"))
            status.font = .systemFont(ofSize: 11, weight: .medium)
            status.textColor = .imicMuted
            status.alignment = .center
            status.lineBreakMode = .byTruncatingTail

            let centered = NSStackView(views: [topLine, status])
            centered.orientation = .vertical
            centered.alignment = .centerX
            centered.spacing = 2
            centered.translatesAutoresizingMaskIntoConstraints = false
            btn.addSubview(centered)
            NSLayoutConstraint.activate([
                centered.centerXAnchor.constraint(equalTo: btn.centerXAnchor),
                centered.centerYAnchor.constraint(equalTo: btn.centerYAnchor),
                centered.leadingAnchor.constraint(greaterThanOrEqualTo: btn.leadingAnchor, constant: 6),
                centered.trailingAnchor.constraint(lessThanOrEqualTo: btn.trailingAnchor, constant: -6)
            ])

            slotTiles.append(SlotTile(button: btn, dot: dot, tagLabel: tag, statusLabel: status))
            tileViews.append(btn)
        }
        let slotsRow = NSStackView(views: tileViews)
        slotsRow.orientation = .horizontal
        slotsRow.distribution = .fillEqually
        slotsRow.spacing = 8

        pairButton.title = L10n.text("Start Pairing")
        pairButton.target = self
        pairButton.action = #selector(triggerPair)
        pairButton.bezelStyle = .rounded
        pairButton.controlSize = .regular
        pairButton.font = .systemFont(ofSize: 12, weight: .semibold)
        pairButton.contentTintColor = .imicOrange
        pairButton.setContentHuggingPriority(.required, for: .horizontal)
        pairButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        let pairFooter = horizontal([flexibleSpacer(), pairButton], spacing: 10)

        configureProgress(pairProgressBar, pairFeedbackLabel)
        let pairStep2Card = makeCard([
            pairStep2Header,
            pairStep2Title,
            slotsRow,
            pairFooter,
            pairProgressBar,
            pairFeedbackLabel
        ], borderColor: .imicHairline)

        pairContainer.orientation = .vertical
        pairContainer.alignment = .leading
        pairContainer.spacing = 12
        pairContainer.detachesHiddenViews = true
        pairContainer.addArrangedSubview(pairStep1Card)
        pairContainer.addArrangedSubview(pairStep2Card)
        pairStep1Card.widthAnchor.constraint(equalTo: pairContainer.widthAnchor).isActive = true
        pairStep2Card.widthAnchor.constraint(equalTo: pairContainer.widthAnchor).isActive = true

        // --- UPGRADE MODE (2 minimal steps + unmistakable orange hold-key callout) ---
        let upStep1Title = makeLabel(
            L10n.text("Plug in USB-C, press the key 4 times, and wait for the purple light"),
            size: 13,
            color: .imicIvory,
            weight: .semibold
        )
        upStep1Title.preferredMaxLayoutWidth = 380
        let upStep1Hint = makeLabel(
            L10n.text("(Double-press on older firmware)"),
            size: 11,
            color: .imicMuted
        )
        upStep1Hint.preferredMaxLayoutWidth = 380
        let upStep1Card = makeCard([
            makeTechLabel("STEP 01", color: .imicOrange),
            upStep1Title,
            upStep1Hint
        ], borderColor: .imicHairline)

        // Prominent orange emphasized callout box for holding the physical button
        holdCalloutBox.translatesAutoresizingMaskIntoConstraints = false
        holdCalloutBox.wantsLayer = true
        holdCalloutBox.layer?.cornerRadius = 8
        holdCalloutBox.layer?.backgroundColor = NSColor.imicOrange.withAlphaComponent(0.14).cgColor
        holdCalloutBox.layer?.borderWidth = 1.5
        holdCalloutBox.layer?.borderColor = NSColor.imicOrange.withAlphaComponent(0.85).cgColor

        let holdIcon = NSImageView()
        holdIcon.translatesAutoresizingMaskIntoConstraints = false
        holdIcon.image = NSImage(systemSymbolName: "hand.raised.fill", accessibilityDescription: nil)
        holdIcon.contentTintColor = .imicOrange
        holdIcon.imageScaling = .scaleProportionallyDown
        NSLayoutConstraint.activate([
            holdIcon.widthAnchor.constraint(equalToConstant: 14),
            holdIcon.heightAnchor.constraint(equalToConstant: 14)
        ])

        holdCalloutHeader.font = .monospacedSystemFont(ofSize: 10, weight: .bold)
        holdCalloutHeader.textColor = .imicOrange
        let holdHeaderRow = horizontal([holdIcon, holdCalloutHeader, flexibleSpacer()], spacing: 6)

        holdCalloutBody.font = .systemFont(ofSize: 13, weight: .bold)
        holdCalloutBody.textColor = .imicIvory
        holdCalloutBody.maximumNumberOfLines = 0
        holdCalloutBody.lineBreakMode = .byWordWrapping
        holdCalloutBody.preferredMaxLayoutWidth = 352

        let holdInner = vertical([holdHeaderRow, holdCalloutBody], spacing: 6)
        holdInner.translatesAutoresizingMaskIntoConstraints = false
        holdCalloutBox.addSubview(holdInner)
        NSLayoutConstraint.activate([
            holdInner.topAnchor.constraint(equalTo: holdCalloutBox.topAnchor, constant: 12),
            holdInner.bottomAnchor.constraint(equalTo: holdCalloutBox.bottomAnchor, constant: -12),
            holdInner.leadingAnchor.constraint(equalTo: holdCalloutBox.leadingAnchor, constant: 14),
            holdInner.trailingAnchor.constraint(equalTo: holdCalloutBox.trailingAnchor, constant: -14),
            holdHeaderRow.widthAnchor.constraint(equalTo: holdInner.widthAnchor),
            holdCalloutBody.widthAnchor.constraint(equalTo: holdInner.widthAnchor)
        ])

        firmwareVersionLabel.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
        firmwareVersionLabel.textColor = .imicMuted
        firmwareVersionLabel.setContentHuggingPriority(.required, for: .horizontal)

        chooseUF2Button.title = L10n.text("Choose file…")
        chooseUF2Button.target = self
        chooseUF2Button.action = #selector(chooseUF2File)
        chooseUF2Button.bezelStyle = .rounded
        chooseUF2Button.controlSize = .small
        chooseUF2Button.setContentHuggingPriority(.required, for: .horizontal)
        chooseUF2Button.setContentCompressionResistancePriority(.required, for: .horizontal)

        uf2Button.title = L10n.text("Start Writing")
        uf2Button.target = self
        uf2Button.action = #selector(triggerUF2)
        uf2Button.bezelStyle = .rounded
        uf2Button.controlSize = .regular
        uf2Button.font = .systemFont(ofSize: 12, weight: .semibold)
        uf2Button.contentTintColor = .imicOrange
        uf2Button.setContentHuggingPriority(.required, for: .horizontal)
        uf2Button.setContentCompressionResistancePriority(.required, for: .horizontal)

        let upFooter = horizontal([firmwareVersionLabel, chooseUF2Button, flexibleSpacer(), uf2Button], spacing: 8)
        configureProgress(upgradeProgressBar, upgradeFeedbackLabel)

        let upStep2Card = makeCard([
            makeTechLabel("STEP 02", color: .imicOrange),
            holdCalloutBox,
            upFooter,
            upgradeProgressBar,
            upgradeFeedbackLabel
        ], borderColor: .imicHairline)

        upgradeContainer.orientation = .vertical
        upgradeContainer.alignment = .leading
        upgradeContainer.spacing = 12
        upgradeContainer.detachesHiddenViews = true
        upgradeContainer.addArrangedSubview(upStep1Card)
        upgradeContainer.addArrangedSubview(upStep2Card)
        upStep1Card.widthAnchor.constraint(equalTo: upgradeContainer.widthAnchor).isActive = true
        upStep2Card.widthAnchor.constraint(equalTo: upgradeContainer.widthAnchor).isActive = true

        let root = vertical([overline, modeSwitch, statusRow, pairContainer, upgradeContainer], spacing: 12)
        root.detachesHiddenViews = true
        root.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(root)
        rootStack = root
        for view in [modeSwitch, statusRow, pairContainer, upgradeContainer] {
            view.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: content.topAnchor, constant: 40),
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            root.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -24)
        ])
    }

    private func configureProgress(_ bar: NSProgressIndicator, _ feedback: NSTextField) {
        bar.style = .bar
        bar.minValue = 0
        bar.maxValue = 100
        bar.isHidden = true
        feedback.font = .systemFont(ofSize: 11, weight: .medium)
        feedback.preferredMaxLayoutWidth = 380
        feedback.isHidden = true
    }

    @objc private func modeChanged(_ sender: NSSegmentedControl) {
        if let next = Mode(rawValue: sender.selectedSegment) {
            mode = next
            refresh()
        }
    }

    @objc private func selectSlot(_ sender: NSButton) {
        selectedSlot = max(1, min(3, sender.tag))
        userPickedSlot = true
        refresh()
    }

    @objc private func readHardwareSlots() {
        app?.hardwareUSB.queryDeviceInfoNow()
    }

    @objc private func triggerPair() {
        guard let app else { return }
        let fw = app.hardwareKeyStore.snapshot.firmwareVersion ?? ""
        let knownMultiSlot = fw.hasPrefix("0.3") || fw.hasPrefix("0.4") || fw.hasPrefix("1.")
        app.hardwareUSB.provision(
            slot: selectedSlot,
            macID: app.store.macID,
            pairCode: app.store.currentCode(),
            knownMultiSlot: knownMultiSlot
        )
    }

    @objc private func triggerUF2() {
        app?.hardwareUSB.startUF2Upgrade(customUF2URL: customUF2URL)
    }

    @objc private func chooseUF2File() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = []
        panel.prompt = L10n.text("Select UF2")
        if panel.runModal() == .OK, let url = panel.url {
            customUF2URL = url
            refresh()
        }
    }

    // MARK: - Local layout helpers

    private func makeTechLabel(_ text: String, color: NSColor) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.attributedStringValue = NSAttributedString(
            string: text,
            attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .bold),
                .foregroundColor: color,
                .kern: 1.6
            ]
        )
        return field
    }

    private func makeLabel(_ text: String, size: CGFloat, color: NSColor, weight: NSFont.Weight = .regular) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        field.maximumNumberOfLines = 0
        field.lineBreakMode = .byWordWrapping
        return field
    }

    private func flexibleSpacer() -> NSView {
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        return spacer
    }

    private func horizontal(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = spacing
        return stack
    }

    private func vertical(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        return stack
    }

    private func makeCard(_ views: [NSView], borderColor: NSColor) -> NSStackView {
        let stack = vertical(views, spacing: 10)
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        stack.wantsLayer = true
        stack.layer?.backgroundColor = NSColor.imicCard.cgColor
        stack.layer?.cornerRadius = 10
        stack.layer?.borderWidth = 1
        stack.layer?.borderColor = borderColor.cgColor
        stack.detachesHiddenViews = true
        for view in views {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true
        }
        return stack
    }
}
