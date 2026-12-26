import CoreBluetooth
import Foundation

/// BLE 只搬运 Link 字节流；握手、加密、音频序号与补发仍由 LinkClient 处理。
/// 复用单实例 CBCentralManager（iOS 启用 State Preservation & Restoration），
/// 回调在首次启动前固定绑定并通过队列内 sessionToken 严格隔离代际，避免跨队列竞态。
final class BLELinkClient: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    static let service = CBUUID(string: IMicLink.bleServiceUUID)
    static let uplink = CBUUID(string: IMicLink.bleUplinkUUID)
    static let downlink = CBUUID(string: IMicLink.bleDownlinkUUID)
    static let identity = CBUUID(string: IMicLink.bleIdentityUUID)

    private struct Write {
        let data: Data
        let type: CBCharacteristicWriteType
        let completion: ((Bool) -> Void)?
        var offset = 0
    }

    // 600 秒 PCM16、逐帧加密开销及整段重发仍可容纳；超限整条链路失败，绝不丢帧后继续。
    private static let maximumQueuedBytes = 64 * 1024 * 1024
    private let queue = DispatchQueue(label: "imic.ble.client")
    private let directory: BLEPeripheralDirectory
    private let stateLock = NSLock()
    private var _hasQueuedBacklog = false
    private var _isTransportConnected = false

    private var manager: CBCentralManager?
    private var peripheral: CBPeripheral?
    /// 并行发出的已知/恢复外设挂起连接；在扫描候选通过身份验证前绝不提前取消，确保已知 Mac 与 RPA 轮换扫描共存。
    private var pendingDirectPeripheral: CBPeripheral?
    private var directConnectGraceUntil: TimeInterval = 0
    private var deferredDiscoveryWork: DispatchWorkItem?
    private var restoredPeripherals: [CBPeripheral] = []
    private var uplink: CBCharacteristic?
    private var downlink: CBCharacteristic?
    private var needsResubscribe = false
    private var pending: [Write?] = []
    private var head = 0
    private var queuedBytes = 0
    private var pendingPreviewIndex: Int?
    private var coalescedPreviews = 0
    private var acknowledgedWriteBytes = 0
    private var active = false
    private var inBackground = false
    private var connected = false
    private var lost = false
    private var generation: UInt64 = 0
    private var sessionToken: UInt64 = 0
    private var orderedAcceptedMacIDs: [UUID] = []
    private var acceptedMacIDs: Set<UUID> = []
    private var verifiedMacID: String?
    /// 本轮仅永久排除身份明确不匹配的 Mac；连接超时、瞬断或 GATT 瞬时错误允许重试。
    private var permanentlyRejected: Set<UUID> = []
    /// 后台同一外设连续瞬时失败计数，达到上限后仅保留被动扫描，避免紧循环耗电。
    private var transientFailureCounts: [UUID: Int] = [:]
    private var backgroundThrottledPeripherals: Set<UUID> = []
    private var timeout: DispatchWorkItem?
    private var retryWork: DispatchWorkItem?
    private var transferredBytes = 0
    private var reportedBytes = 0
    private var reportTime = ProcessInfo.processInfo.systemUptime

    /// 回调只在首次启动前绑定一次，所有触发均携带在 BLE 队列中保存的 sessionToken。
    var onConnected: ((UInt64, String) -> Void)?
    var onData: ((UInt64, Data) -> Void)?
    var onLost: ((UInt64, Bool) -> Void)?
    var onWriteProgress: (() -> Void)?

    /// 供 LinkClient 跨队列无死锁读取当前是否有排队中的上行数据。
    var hasQueuedBacklog: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _hasQueuedBacklog
    }

    /// 供 LinkClient 判断 BLE 是否已在 GATT 层建立连接（包含正在读身份/订阅阶段，仅扫描阶段允许 TCP 抢占）。
    var isTransportConnected: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _isTransportConnected
    }

    init(directory: BLEPeripheralDirectory = BLEPeripheralDirectory()) {
        self.directory = directory
        super.init()
    }

    deinit {
        manager?.delegate = nil
    }

    /// 系统因 `.bluetoothCentrals` 拉起时同步创建相同 restoreIdentifier 的 CBCentralManager；
    /// 即使本机已无配对候选也能及时接收 willRestoreState 并释放残留连接。
    func prepareForSystemRestoration() {
        queue.sync {
            self.ensureManagerLocked()
        }
    }

    func start(acceptedMacIDs: [String], background: Bool = false, sessionToken: UInt64 = 0) {
        queue.async { [self] in
            self.resetSessionLocked(keepManager: true)
            self.generation &+= 1
            self.sessionToken = sessionToken
            self.active = true
            self.inBackground = background
            self.lost = false
            self.orderedAcceptedMacIDs = acceptedMacIDs.compactMap(UUID.init(uuidString:))
            self.acceptedMacIDs = Set(self.orderedAcceptedMacIDs)
            self.verifiedMacID = nil
            self.permanentlyRejected.removeAll()
            self.transientFailureCounts.removeAll()
            self.backgroundThrottledPeripherals.removeAll()
            self.transferredBytes = 0
            self.reportedBytes = 0
            self.reportTime = ProcessInfo.processInfo.systemUptime
            guard !self.acceptedMacIDs.isEmpty else {
                self.fail("no paired Mac allowed", retryable: false)
                return
            }
            self.ensureManagerLocked()
            if !self.inBackground {
                self.armForegroundTimeoutLocked()
            }
            if let manager = self.manager, manager.state == .poweredOn {
                self.beginConnectingLocked()
            }
        }
    }

    /// 停止当前会话并暂停扫描/连接，但保留单实例 CBCentralManager 以维持状态恢复与电源事件监听。
    func stop() {
        queue.async { [self] in
            self.active = false
            self.resetSessionLocked(keepManager: true)
        }
    }

    /// 切换前后台模式：后台取消短连接超时，交由 CoreBluetooth 挂起式 connect + 带 Service UUID 扫描原生保活；
    /// 回到前台清除后台节流计数、刷新发现并恢复前台超时保护。
    func setBackgroundMode(_ background: Bool) {
        queue.async { [self] in
            guard self.inBackground != background else { return }
            self.inBackground = background
            IMicLog.write("iphone.ble", "mode=\(background ? "background" : "foreground") active=\(self.active) connected=\(self.connected)")
            if !background {
                self.transientFailureCounts.removeAll()
                self.backgroundThrottledPeripherals.removeAll()
            }
            guard self.active, !self.connected else { return }
            if background {
                self.timeout?.cancel()
                self.timeout = nil
                self.retryWork?.cancel()
                self.retryWork = nil
                self.deferredDiscoveryWork?.cancel()
                self.deferredDiscoveryWork = nil
                if let manager = self.manager, manager.state == .poweredOn, self.peripheral == nil {
                    self.beginConnectingLocked()
                }
            } else {
                self.armForegroundTimeoutLocked()
                if let manager = self.manager, manager.state == .poweredOn, self.peripheral == nil {
                    self.beginConnectingLocked()
                }
            }
        }
    }

    func forgetMac(_ macID: String) {
        queue.async { [self] in
            self.directory.forget(macID: macID)
        }
    }

    /// completion 始终在 BLE 队列调用一次；控制帧最后一个分片收到 ATT 确认才成功。
    func send(_ data: Data, replacingPreview: Bool = false, completion: ((Bool) -> Void)? = nil) {
        queue.async {
            guard self.connected, !self.lost else { completion?(false); return }
            guard !data.isEmpty else { completion?(true); return }
            let kindIndex = data.index(data.startIndex, offsetBy: min(4, data.count))
            let isAudio = data.count > 4 && (data[kindIndex] == LinkFrameKind.sealedAudio.rawValue
                || data[kindIndex] == LinkFrameKind.sealedAudioADPCM.rawValue)
            let replaceable = replacingPreview && completion == nil
            let replacement: Int?
            if replaceable, let index = self.pendingPreviewIndex,
               index >= self.head, index < self.pending.count,
               let old = self.pending[index], old.offset == 0,
               index != self.head || self.acknowledgedWriteBytes == 0 {
                replacement = index
            } else {
                replacement = nil
            }
            let replacedBytes = replacement.flatMap { self.pending[$0]?.data.count } ?? 0
            guard data.count <= Self.maximumQueuedBytes - self.queuedBytes + replacedBytes else {
                completion?(false)
                self.fail("uplink queue capacity exceeded queued=\(self.queuedBytes) incoming=\(data.count)", retryable: true)
                return
            }
            let write = Write(data: data, type: isAudio ? .withoutResponse : .withResponse, completion: completion)
            if let replacement {
                // 只替换一字节也尚未发送的临时预览；音频和已开始的帧绝不改变。
                self.pending[replacement] = write
                self.coalescedPreviews += 1
            } else {
                if replaceable { self.pendingPreviewIndex = self.pending.count }
                else if !isAudio { self.pendingPreviewIndex = nil }
                self.pending.append(write)
            }
            self.queuedBytes += data.count - replacedBytes
            self.syncPublishedFlagsLocked()
            self.pump()
            self.reportTransfer()
        }
    }

    // MARK: - Connection orchestration

    private func ensureManagerLocked() {
        guard manager == nil else { return }
        #if os(iOS)
        let options: [String: Any] = [
            CBCentralManagerOptionRestoreIdentifierKey: BLEReconnectPolicy.restoreIdentifier,
            CBCentralManagerOptionShowPowerAlertKey: false
        ]
        manager = CBCentralManager(delegate: self, queue: queue, options: options)
        #else
        manager = CBCentralManager(delegate: self, queue: queue)
        #endif
    }

    private func armForegroundTimeoutLocked() {
        timeout?.cancel()
        let generation = self.generation
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == generation, self.active, !self.connected, !self.inBackground else { return }
            self.fail("connection timeout", retryable: true)
        }
        timeout = work
        queue.asyncAfter(deadline: .now() + BLEReconnectPolicy.foregroundConnectTimeout, execute: work)
    }

    private func beginConnectingLocked() {
        guard active, !connected, let manager, manager.state == .poweredOn else { return }
        retryWork?.cancel()
        retryWork = nil
        deferredDiscoveryWork?.cancel()
        deferredDiscoveryWork = nil

        // 1. 优先接管 willRestoreState 恢复的外设。
        while !restoredPeripherals.isEmpty {
            let restored = restoredPeripherals.removeFirst()
            guard !permanentlyRejected.contains(restored.identifier) else {
                manager.cancelPeripheralConnection(restored)
                continue
            }
            adoptRestoredPeripheralLocked(restored, via: manager)
            return
        }

        // 2. 检查系统级已连接且提供 VoxChord 服务的外设（跳过后台已节流故障外设以防紧循环）。
        let excludedForDirect = permanentlyRejected.union(inBackground ? backgroundThrottledPeripherals : [])
        let cachedIDs = directory.peripheralIDs(for: orderedAcceptedMacIDs, excluding: excludedForDirect)
        let cachedSet = Set(cachedIDs)
        let osConnected = manager.retrieveConnectedPeripherals(withServices: [Self.service])
            .filter { !excludedForDirect.contains($0.identifier) }
        if let preferred = osConnected.first(where: { cachedSet.contains($0.identifier) }) ?? osConnected.first {
            IMicLog.write("iphone.ble", "attaching OS-connected peripheral cached=\(cachedSet.contains(preferred.identifier))")
            startCandidateConnectionLocked(preferred, via: manager)
            return
        }

        // 3. 对已知配对 Mac 发起挂起式 connect(peripheral)（iOS 后台由 bluetoothd 原生保活唤醒），
        //    同时并行开启带明确 Service UUID 的扫描以兼容 macOS RPA 地址轮换。
        if !cachedIDs.isEmpty {
            let known = manager.retrievePeripherals(withIdentifiers: cachedIDs)
                .filter { !excludedForDirect.contains($0.identifier) }
            if let candidate = known.first {
                armPendingDirectConnectLocked(candidate, via: manager)
            }
        }

        // 4. 始终带明确 Service UUID 扫描（iOS 后台不允许 withServices: nil）。
        manager.scanForPeripherals(withServices: [Self.service], options: nil)
        IMicLog.write("iphone.ble", "scanning service background=\(inBackground) cached=\(cachedIDs.count)")
    }

    private func armPendingDirectConnectLocked(_ candidate: CBPeripheral, via manager: CBCentralManager) {
        if pendingDirectPeripheral?.identifier != candidate.identifier {
            if let stale = pendingDirectPeripheral {
                stale.delegate = nil
                manager.cancelPeripheralConnection(stale)
            }
            pendingDirectPeripheral = candidate
            candidate.delegate = self
            manager.connect(candidate, options: nil)
            directConnectGraceUntil = ProcessInfo.processInfo.systemUptime + BLEReconnectPolicy.directConnectGrace
            IMicLog.write("iphone.ble", "pending direct connect known peripheral background=\(inBackground)")
        }
    }

    private func adoptRestoredPeripheralLocked(_ candidate: CBPeripheral, via manager: CBCentralManager) {
        let state: BLERestoredPeripheralState
        switch candidate.state {
        case .connected: state = .connected
        case .connecting: state = .connecting
        default: state = .disconnected
        }
        let existingService = candidate.services?.first(where: { $0.uuid == Self.service })
        let existingDownlink = existingService?.characteristics?.first(where: { $0.uuid == Self.downlink })
        let action = BLEReconnectPolicy.restoredPeripheralAction(
            state: state,
            downlinkNotifying: existingDownlink?.isNotifying == true
        )
        IMicLog.write("iphone.ble", "adopt restored peripheral action=\(String(describing: action))")
        candidate.delegate = self
        needsResubscribe = false
        switch action {
        case .resubscribeAndVerify:
            peripheral = candidate
            needsResubscribe = true
            syncPublishedFlagsLocked()
            if let existingService,
               let up = existingService.characteristics?.first(where: { $0.uuid == Self.uplink }),
               let down = existingDownlink,
               let idChar = existingService.characteristics?.first(where: { $0.uuid == Self.identity }) {
                uplink = up
                downlink = down
                candidate.readValue(for: idChar)
            } else {
                candidate.discoverServices([Self.service])
            }
        case .discoverAndVerify:
            peripheral = candidate
            syncPublishedFlagsLocked()
            candidate.discoverServices([Self.service])
        case .keepPendingConnect:
            // 尚未连上的恢复外设放入 pendingDirectPeripheral（不占 self.peripheral），
            // 避免 Mac RPA 轮换后并行扫描被阻断。
            pendingDirectPeripheral = candidate
            directConnectGraceUntil = ProcessInfo.processInfo.systemUptime + BLEReconnectPolicy.directConnectGrace
            manager.scanForPeripherals(withServices: [Self.service], options: nil)
        case .reconnect:
            armPendingDirectConnectLocked(candidate, via: manager)
            manager.scanForPeripherals(withServices: [Self.service], options: nil)
        }
    }

    private func startCandidateConnectionLocked(_ candidate: CBPeripheral, via manager: CBCentralManager) {
        manager.stopScan()
        deferredDiscoveryWork?.cancel()
        deferredDiscoveryWork = nil
        // 若扫描到的是其他外设，保留已知外设的 pendingDirectPeripheral 直到本候选完成身份验证，
        // 避免邻近无关 VoxChord Mac 打断真正目标的挂起连接。
        if pendingDirectPeripheral?.identifier == candidate.identifier {
            pendingDirectPeripheral = nil
        }
        peripheral = candidate
        candidate.delegate = self
        needsResubscribe = false
        manager.connect(candidate, options: nil)
    }

    // MARK: - Transfer queue

    private func pump() {
        guard connected, !lost, acknowledgedWriteBytes == 0,
              let peripheral, let uplink else { return }
        // canSend 为 true 时不会保证再回调 ready，必须在本次持续排空。
        while head < pending.count, let item = pending[head] {
            if item.type == .withoutResponse, !peripheral.canSendWriteWithoutResponse { return }
            let limit = peripheral.maximumWriteValueLength(for: item.type)
            guard limit > 0 else { fail("invalid uplink MTU", retryable: true); return }
            let size = min(limit, item.data.count - item.offset)
            let start = item.data.index(item.data.startIndex, offsetBy: item.offset)
            let end = item.data.index(start, offsetBy: size)
            let part = item.data.subdata(in: start..<end)
            if pendingPreviewIndex == head { pendingPreviewIndex = nil }
            if item.type == .withResponse {
                acknowledgedWriteBytes = size
                peripheral.writeValue(part, for: uplink, type: .withResponse)
                return
            }
            peripheral.writeValue(part, for: uplink, type: .withoutResponse)
            consume(size)
        }
        reportTransfer(force: true)
    }

    private func consume(_ size: Int) {
        guard head < pending.count, var item = pending[head] else { return }
        item.offset += size
        queuedBytes -= size
        transferredBytes += size
        if item.offset == item.data.count {
            pending[head] = nil
            head += 1
            compact()
            item.completion?(true)
        } else {
            pending[head] = item
        }
        syncPublishedFlagsLocked()
        onWriteProgress?()
        reportTransfer()
    }

    private func compact() {
        if head == pending.count {
            pending.removeAll(keepingCapacity: true)
            head = 0
            pendingPreviewIndex = nil
        } else if head >= 1024, head >= pending.count / 2 {
            let consumed = head
            pending.removeFirst(consumed)
            head = 0
            if let index = pendingPreviewIndex {
                pendingPreviewIndex = index >= consumed ? index - consumed : nil
            }
        }
    }

    private func reportTransfer(force: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - reportTime
        guard elapsed >= 2 || (force && queuedBytes == 0 && transferredBytes - reportedBytes >= 32_768) else { return }
        let rate = Int(Double(transferredBytes - reportedBytes) / max(elapsed, 0.001))
        IMicLog.write("iphone.ble", "uplink bytes=\(transferredBytes) queued=\(queuedBytes) bytesPerSecond=\(rate) coalescedPreviews=\(coalescedPreviews)")
        reportTime = now
        reportedBytes = transferredBytes
    }

    private func syncPublishedFlagsLocked() {
        let backlog = queuedBytes > 0 || acknowledgedWriteBytes > 0
        let transportConnected = connected || (peripheral != nil && peripheral?.state == .connected)
        stateLock.lock()
        _hasQueuedBacklog = backlog
        _isTransportConnected = transportConnected
        stateLock.unlock()
    }

    private func resetSessionLocked(keepManager: Bool) {
        generation &+= 1
        connected = false
        verifiedMacID = nil
        needsResubscribe = false
        timeout?.cancel()
        timeout = nil
        retryWork?.cancel()
        retryWork = nil
        deferredDiscoveryWork?.cancel()
        deferredDiscoveryWork = nil
        manager?.stopScan()
        peripheral?.delegate = nil
        if let peripheral { manager?.cancelPeripheralConnection(peripheral) }
        pendingDirectPeripheral?.delegate = nil
        if let pendingDirectPeripheral { manager?.cancelPeripheralConnection(pendingDirectPeripheral) }
        peripheral = nil
        pendingDirectPeripheral = nil
        uplink = nil
        downlink = nil
        acknowledgedWriteBytes = 0
        if !keepManager {
            manager?.delegate = nil
            manager = nil
        }
        let completions = pending[head...].compactMap { $0?.completion }
        pending.removeAll()
        head = 0
        queuedBytes = 0
        pendingPreviewIndex = nil
        coalescedPreviews = 0
        syncPublishedFlagsLocked()
        for completion in completions { completion(false) }
    }

    private func fail(_ reason: String, retryable: Bool) {
        guard !lost else { return }
        lost = true
        active = false
        let token = sessionToken
        IMicLog.write("iphone.ble", "lost reason=\(reason) retryable=\(retryable) queued=\(queuedBytes)")
        resetSessionLocked(keepManager: true)
        onLost?(token, retryable)
    }

    private func rejectCandidate(_ reason: BLECandidateRejectionReason, detail: String, target: CBPeripheral? = nil) {
        let candidate = target ?? peripheral
        guard let candidate else { return }
        let permanent = reason.isPermanentForSession
        IMicLog.write("iphone.ble", "candidate rejected reason=\(detail) permanent=\(permanent)")
        if permanent {
            permanentlyRejected.insert(candidate.identifier)
        } else if inBackground {
            let count = transientFailureCounts[candidate.identifier, default: 0] + 1
            transientFailureCounts[candidate.identifier] = count
            if count >= BLEReconnectPolicy.maxBackgroundPeripheralTransientFailures {
                backgroundThrottledPeripherals.insert(candidate.identifier)
                IMicLog.write("iphone.ble", "throttling repeatedly failing peripheral in background count=\(count)")
            }
        }
        candidate.delegate = nil
        manager?.cancelPeripheralConnection(candidate)
        if peripheral?.identifier == candidate.identifier {
            peripheral = nil
            verifiedMacID = nil
            uplink = nil
            downlink = nil
            needsResubscribe = false
        }
        if pendingDirectPeripheral?.identifier == candidate.identifier {
            pendingDirectPeripheral = nil
        }
        syncPublishedFlagsLocked()
        guard active, !connected, let manager, manager.state == .poweredOn else { return }
        if permanent || inBackground {
            // 后台不依赖会被挂起的定时重试；若该外设已达后台节流上限则只保留被动扫描，防止紧循环耗电。
            if inBackground && backgroundThrottledPeripherals.contains(candidate.identifier) {
                manager.scanForPeripherals(withServices: [Self.service], options: nil)
            } else {
                beginConnectingLocked()
            }
        } else {
            let generation = self.generation
            retryWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.generation == generation, self.active, !self.connected else { return }
                self.beginConnectingLocked()
            }
            retryWork = work
            queue.asyncAfter(deadline: .now() + BLEReconnectPolicy.transientRetryDelay, execute: work)
        }
    }

    // MARK: - CBCentralManagerDelegate

    #if os(iOS)
    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        guard central === manager else { return }
        let peripherals = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
        IMicLog.write("iphone.ble", "willRestoreState peripherals=\(peripherals.count) active=\(active)")
        restoredPeripherals = peripherals
        for item in peripherals {
            item.delegate = self
        }
    }
    #endif

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central === manager else { return }
        IMicLog.write("iphone.ble", "state=\(central.state.rawValue) active=\(active) background=\(inBackground)")
        switch central.state {
        case .poweredOn:
            transientFailureCounts.removeAll()
            backgroundThrottledPeripherals.removeAll()
            if active && !connected {
                beginConnectingLocked()
            } else if !active, !restoredPeripherals.isEmpty {
                // 非 BLE 会话时释放残留恢复外设，避免系统保活无效连接。
                for item in restoredPeripherals {
                    item.delegate = nil
                    central.cancelPeripheralConnection(item)
                }
                restoredPeripherals.removeAll()
            }
        case .resetting:
            if connected {
                fail("Bluetooth reset", retryable: true)
            } else if active {
                peripheral?.delegate = nil
                peripheral = nil
                pendingDirectPeripheral?.delegate = nil
                pendingDirectPeripheral = nil
                uplink = nil
                downlink = nil
                syncPublishedFlagsLocked()
            }
        case .poweredOff:
            if connected {
                fail("Bluetooth powered off", retryable: inBackground)
            } else if active, !inBackground {
                fail("Bluetooth unavailable state=\(central.state.rawValue)", retryable: false)
            } else if active, inBackground {
                // 后台关蓝牙时保持 active，用户重新打开蓝牙后 poweredOn 立即恢复重连。
                peripheral?.delegate = nil
                peripheral = nil
                pendingDirectPeripheral?.delegate = nil
                pendingDirectPeripheral = nil
                uplink = nil
                downlink = nil
                syncPublishedFlagsLocked()
            }
        case .unauthorized, .unsupported:
            if active || connected {
                fail("Bluetooth unavailable state=\(central.state.rawValue)", retryable: false)
            }
        case .unknown:
            break
        @unknown default:
            break
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard central === manager, active, !connected,
              self.peripheral == nil,
              !permanentlyRejected.contains(peripheral.identifier) else { return }
        if inBackground && backgroundThrottledPeripherals.contains(peripheral.identifier) {
            return
        }
        if let pending = pendingDirectPeripheral, pending.identifier == peripheral.identifier {
            // 已知外设已在挂起连接中，继续等待 didConnect，无需重复发起。
            return
        }
        // 前台存在已知外设的挂起连接时，给已知外设短暂优先窗口，避免先被扫描到的邻近 Mac 抢跑。
        let now = ProcessInfo.processInfo.systemUptime
        if !inBackground, pendingDirectPeripheral != nil, now < directConnectGraceUntil {
            let remaining = directConnectGraceUntil - now
            let generation = self.generation
            deferredDiscoveryWork?.cancel()
            let work = DispatchWorkItem { [weak self, weak central] in
                guard let self, let central, self.generation == generation,
                      self.active, !self.connected, self.peripheral == nil,
                      !self.permanentlyRejected.contains(peripheral.identifier) else { return }
                IMicLog.write("iphone.ble", "connecting discovered candidate after direct grace")
                self.startCandidateConnectionLocked(peripheral, via: central)
            }
            deferredDiscoveryWork = work
            queue.asyncAfter(deadline: .now() + remaining, execute: work)
            return
        }
        IMicLog.write("iphone.ble", "connecting discovered candidate")
        startCandidateConnectionLocked(peripheral, via: central)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard central === manager else { return }
        guard active else {
            central.cancelPeripheralConnection(peripheral)
            return
        }
        deferredDiscoveryWork?.cancel()
        deferredDiscoveryWork = nil
        if let current = self.peripheral, current.identifier != peripheral.identifier {
            if pendingDirectPeripheral?.identifier == peripheral.identifier {
                // 已知外设先于未验证扫描候选连上：采用已知外设并取消扫描候选。
                current.delegate = nil
                central.cancelPeripheralConnection(current)
                self.peripheral = peripheral
                self.pendingDirectPeripheral = nil
            } else {
                central.cancelPeripheralConnection(peripheral)
                return
            }
        } else if self.peripheral == nil {
            guard pendingDirectPeripheral?.identifier == peripheral.identifier else {
                central.cancelPeripheralConnection(peripheral)
                return
            }
            self.peripheral = peripheral
            self.pendingDirectPeripheral = nil
        }
        central.stopScan()
        peripheral.delegate = self
        needsResubscribe = false
        syncPublishedFlagsLocked()
        IMicLog.write("iphone.ble", "GATT connected; discovering service")
        peripheral.discoverServices([Self.service])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard central === manager else { return }
        guard peripheral === self.peripheral || peripheral === self.pendingDirectPeripheral else { return }
        rejectCandidate(.connectionFailed, detail: error?.localizedDescription ?? "connection failed", target: peripheral)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard central === manager else { return }
        if peripheral === self.pendingDirectPeripheral && peripheral !== self.peripheral {
            self.pendingDirectPeripheral = nil
            if active && !connected && self.peripheral == nil && central.state == .poweredOn {
                beginConnectingLocked()
            }
            return
        }
        guard peripheral === self.peripheral else { return }
        if connected {
            fail(error?.localizedDescription ?? "Bluetooth disconnected", retryable: true)
        } else {
            rejectCandidate(.disconnectedBeforeIdentity, detail: "disconnected before identity", target: peripheral)
        }
    }

    // MARK: - CBPeripheralDelegate

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === self.peripheral else { return }
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == Self.service }) else {
            rejectCandidate(.serviceUnavailable, detail: "service unavailable")
            return
        }
        peripheral.discoverCharacteristics([Self.uplink, Self.downlink, Self.identity], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral === self.peripheral, service.uuid == Self.service else { return }
        guard error == nil else {
            rejectCandidate(.characteristicsUnavailable, detail: "characteristics unavailable")
            return
        }
        for characteristic in service.characteristics ?? [] {
            if characteristic.uuid == Self.uplink { uplink = characteristic }
            if characteristic.uuid == Self.downlink { downlink = characteristic }
        }
        guard uplink != nil, let downlink,
              let identity = service.characteristics?.first(where: { $0.uuid == Self.identity }) else {
            rejectCandidate(.characteristicsUnavailable, detail: "identity or transport characteristic missing")
            return
        }
        if downlink.isNotifying {
            needsResubscribe = true
        }
        peripheral.readValue(for: identity)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === self.peripheral, characteristic === downlink else { return }
        guard let verifiedMacID, let identity = UUID(uuidString: verifiedMacID),
              acceptedMacIDs.contains(identity) else {
            rejectCandidate(.unverifiedIdentity, detail: "unverified Mac identity")
            return
        }
        if needsResubscribe {
            if let error {
                fail("downlink resubscribe failed=\(error.localizedDescription)", retryable: true)
                return
            }
            if !characteristic.isNotifying {
                needsResubscribe = false
                peripheral.setNotifyValue(true, for: characteristic)
                IMicLog.write("iphone.ble", "re-subscribing downlink after state restoration")
                return
            }
        }
        guard error == nil, characteristic.isNotifying else {
            fail("downlink subscription failed", retryable: true)
            return
        }
        // 已验证目标并订阅成功，现在可以安全取消未连上的旧挂起外设。
        if let pending = pendingDirectPeripheral, pending.identifier != peripheral.identifier {
            pending.delegate = nil
            manager?.cancelPeripheralConnection(pending)
        }
        pendingDirectPeripheral = nil
        connected = true
        transientFailureCounts.removeAll()
        backgroundThrottledPeripherals.removeAll()
        timeout?.cancel()
        timeout = nil
        retryWork?.cancel()
        retryWork = nil
        deferredDiscoveryWork?.cancel()
        deferredDiscoveryWork = nil
        directory.remember(peripheralID: peripheral.identifier, for: identity)
        syncPublishedFlagsLocked()
        let token = sessionToken
        IMicLog.write("iphone.ble", "connected uplinkMTU=\(peripheral.maximumWriteValueLength(for: .withoutResponse)) controlMTU=\(peripheral.maximumWriteValueLength(for: .withResponse)) background=\(inBackground)")
        onConnected?(token, verifiedMacID)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === self.peripheral else { return }
        if characteristic.uuid == Self.identity {
            if let error {
                let error = error as NSError
                rejectCandidate(.identityReadFailed, detail: "identity read failed domain=\(error.domain) code=\(error.code)")
                return
            }
            guard let value = characteristic.value,
                  let text = String(data: value, encoding: .utf8),
                  let macID = UUID(uuidString: text) else {
                rejectCandidate(.invalidIdentity, detail: "invalid Mac identity bytes=\(characteristic.value?.count ?? 0)")
                return
            }
            guard acceptedMacIDs.contains(macID) else {
                rejectCandidate(.identityMismatch, detail: "Mac identity mismatch")
                return
            }
            verifiedMacID = macID.uuidString
            guard let downlink else {
                rejectCandidate(.downlinkMissing, detail: "downlink missing")
                return
            }
            if needsResubscribe || downlink.isNotifying {
                needsResubscribe = true
                peripheral.setNotifyValue(false, for: downlink)
            } else {
                peripheral.setNotifyValue(true, for: downlink)
            }
            return
        }
        guard connected, characteristic === downlink else { return }
        guard error == nil else { fail("downlink read failed", retryable: true); return }
        if let value = characteristic.value, !value.isEmpty { onData?(sessionToken, value) }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === self.peripheral, characteristic === uplink,
              connected, acknowledgedWriteBytes > 0 else { return }
        guard error == nil else { fail("uplink ATT write failed", retryable: true); return }
        let count = acknowledgedWriteBytes
        acknowledgedWriteBytes = 0
        consume(count)
        pump()
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        guard peripheral === self.peripheral else { return }
        pump()
    }
}
