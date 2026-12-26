import CoreBluetooth
import Foundation
import Network

struct BLEDebugSessionSnapshot: Equatable {
    let centralID: String
    let downlinkMTU: Int
    let uploadedBytes: Int
    let downloadedBytes: Int
    let incomingQueued: Int
    let outgoingQueued: Int
    let uploadBytesPerSecond: Int
    let downloadBytesPerSecond: Int
}

struct BLEDebugSnapshot: Equatable {
    let stateRaw: Int
    let stateName: String
    let isAdvertising: Bool
    let serviceAdded: Bool
    let sessions: [BLEDebugSessionSnapshot]
}

/// BLE 字节隧道；配对、AES-GCM 与音频校验仍复用本机 LinkServer。
/// 支持多中心并发握手（上限与 LinkServer.maxPendingPeers 一致），避免旧订阅/RPA 轮换或未配对中心阻塞重连；
/// CoreBluetooth delegate、Network 回调和所有缓冲状态都只在 queue 上访问。
final class BLEBridge: NSObject, CBPeripheralManagerDelegate {
    static let service = CBUUID(string: IMicLink.bleServiceUUID)
    static let uplink = CBUUID(string: IMicLink.bleUplinkUUID)
    static let downlink = CBUUID(string: IMicLink.bleDownlinkUUID)
    static let identity = CBUUID(string: IMicLink.bleIdentityUUID)

    private struct Incoming {
        let data: Data
        // 一个 ATT 批次只回复第一个请求，且必须等该批次最后的 loopback 写入完成。
        let acknowledgement: CBATTRequest?
    }

    private final class CentralSession {
        let id: UUID
        let central: CBCentral
        let createdAt: TimeInterval
        var local: NWConnection?
        var incoming: [Incoming?] = []
        var incomingHead = 0
        var incomingBytes = 0
        var outgoing: [Data?] = []
        var outgoingHead = 0
        var outgoingOffset = 0
        var outgoingBytes = 0
        var notificationBlocked = false
        var localReady = false
        var localWriting = false
        var localReceiving = false
        var localEndReason: String?
        var drainTimeout: DispatchWorkItem?
        var generation: UInt64 = 0
        var uploadedBytes = 0
        var downloadedBytes = 0
        var reportedUpload = 0
        var reportedDownload = 0
        var reportTime = ProcessInfo.processInfo.systemUptime
        var lastUploadRate = 0
        var lastDownloadRate = 0
        var rateWindowBytesUp = 0
        var rateWindowBytesDown = 0
        var rateWindowTime = ProcessInfo.processInfo.systemUptime
        var lastWriteTime: TimeInterval?

        init(central: CBCentral) {
            self.id = central.identifier
            self.central = central
            self.createdAt = ProcessInfo.processInfo.systemUptime
        }
    }

    private static let maximumQueuedBytes = 64 * 1024 * 1024
    private let queue = DispatchQueue(label: "imic.ble.bridge")
    private let portProvider: () -> UInt16?
    private let macID: String
    private var manager: CBPeripheralManager?
    private var downlinkCharacteristic: CBMutableCharacteristic?
    private var serviceAdded = false
    private var sessions: [UUID: CentralSession] = [:]
    private var totalIncomingBytes = 0
    private var totalOutgoingBytes = 0
    private var advertisingRetryWork: DispatchWorkItem?
    private var advertisingRetryCount = 0
    private var wakeVerifyWork: DispatchWorkItem?

    convenience init(port: UInt16, macID: String) {
        self.init(portProvider: { port }, macID: macID)
    }

    init(portProvider: @escaping () -> UInt16?, macID: String) {
        self.portProvider = portProvider
        self.macID = macID
        super.init()
    }

    func start() {
        queue.async {
            guard self.manager == nil else { return }
            IMicLog.write("mac.ble", "authorization=\(CBManager.authorization.rawValue)")
            self.manager = CBPeripheralManager(delegate: self, queue: self.queue)
        }
    }

    func stop() {
        queue.async {
            self.advertisingRetryWork?.cancel()
            self.advertisingRetryWork = nil
            self.wakeVerifyWork?.cancel()
            self.wakeVerifyWork = nil
            self.closeAllSessionsLocked(reason: "stop")
            self.downlinkCharacteristic = nil
            self.serviceAdded = false
            self.manager?.stopAdvertising()
            self.manager?.removeAllServices()
            self.manager?.delegate = nil
            self.manager = nil
        }
    }

    func debugSnapshot() -> BLEDebugSnapshot {
        queue.sync {
            let state = manager?.state ?? .unknown
            let name: String
            switch state {
            case .poweredOn: name = "poweredOn"
            case .poweredOff: name = "poweredOff"
            case .unauthorized: name = "unauthorized"
            case .unsupported: name = "unsupported"
            case .resetting: name = "resetting"
            default: name = "unknown"
            }
            let now = ProcessInfo.processInfo.systemUptime
            let list = sessions.values.sorted { $0.createdAt < $1.createdAt }.map { s -> BLEDebugSessionSnapshot in
                let dt = now - s.rateWindowTime
                if dt >= 0.4 {
                    s.lastUploadRate = Int(Double(s.uploadedBytes - s.rateWindowBytesUp) / dt)
                    s.lastDownloadRate = Int(Double(s.downloadedBytes - s.rateWindowBytesDown) / dt)
                    s.rateWindowBytesUp = s.uploadedBytes
                    s.rateWindowBytesDown = s.downloadedBytes
                    s.rateWindowTime = now
                }
                return BLEDebugSessionSnapshot(
                    centralID: String(s.id.uuidString.prefix(8)),
                    downlinkMTU: s.central.maximumUpdateValueLength,
                    uploadedBytes: s.uploadedBytes,
                    downloadedBytes: s.downloadedBytes,
                    incomingQueued: s.incomingBytes,
                    outgoingQueued: s.outgoingBytes,
                    uploadBytesPerSecond: s.lastUploadRate,
                    downloadBytesPerSecond: s.lastDownloadRate
                )
            }
            return BLEDebugSnapshot(
                stateRaw: state.rawValue,
                stateName: name,
                isAdvertising: manager?.isAdvertising ?? false,
                serviceAdded: serviceAdded,
                sessions: list
            )
        }
    }

    /// 系统即将休眠：清理已订阅会话与回环连接，防止休眠唤醒后残留僵尸状态。
    func handleSystemWillSleep() {
        queue.async {
            IMicLog.write("mac.ble", "system will sleep sessions=\(self.sessions.count)")
            self.advertisingRetryWork?.cancel()
            self.advertisingRetryWork = nil
            self.wakeVerifyWork?.cancel()
            self.wakeVerifyWork = nil
            self.closeAllSessionsLocked(reason: "system sleep")
        }
    }

    /// 系统休眠唤醒：macOS CoreBluetooth 经常保持 poweredOn 但静默停止广播，强制重建/重启广播并在 1.5s 后复检。
    func handleSystemDidWake() {
        queue.async { [weak self] in
            guard let self, let manager = self.manager else { return }
            IMicLog.write("mac.ble", "system did wake state=\(manager.state.rawValue) advertising=\(manager.isAdvertising) sessions=\(self.sessions.count)")
            self.closeAllSessionsLocked(reason: "system wake reset")
            self.advertisingRetryCount = 0
            self.advertisingRetryWork?.cancel()
            self.advertisingRetryWork = nil
            if manager.state == .poweredOn {
                self.restartAdvertisingAfterWakeLocked(manager)
            }
            self.wakeVerifyWork?.cancel()
            let verify = DispatchWorkItem { [weak self] in
                guard let self, let manager = self.manager, manager.state == .poweredOn else { return }
                if !self.serviceAdded {
                    self.registerServiceLocked(manager)
                } else if !manager.isAdvertising {
                    self.startAdvertisingLocked(manager)
                }
            }
            self.wakeVerifyWork = verify
            self.queue.asyncAfter(deadline: .now() + 1.5, execute: verify)
        }
    }

    /// 仅屏幕唤醒：不中断已连接的活跃会话，只在广播静默停止时恢复广播。
    func handleScreenDidWake() {
        queue.async {
            guard let manager = self.manager, manager.state == .poweredOn else { return }
            self.ensureAdvertisingLocked(manager)
        }
    }

    // MARK: - CBPeripheralManagerDelegate

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        guard peripheral === manager else { return }
        IMicLog.write("mac.ble", "state=\(peripheral.state.rawValue)")
        advertisingRetryWork?.cancel()
        advertisingRetryWork = nil
        advertisingRetryCount = 0
        guard peripheral.state == .poweredOn else {
            closeAllSessionsLocked(reason: "bluetooth state=\(peripheral.state.rawValue)")
            downlinkCharacteristic = nil
            serviceAdded = false
            return
        }
        registerServiceLocked(peripheral)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        guard peripheral === manager else { return }
        if let error {
            serviceAdded = false
            IMicLog.write("mac.ble", "add service failed=\(error.localizedDescription)")
            scheduleServiceOrAdvertisingRetryLocked(registerService: true)
            return
        }
        serviceAdded = true
        advertisingRetryCount = 0
        startAdvertisingLocked(peripheral)
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        guard peripheral === manager else { return }
        if let error {
            IMicLog.write("mac.ble", "start advertising failed=\(error.localizedDescription)")
            scheduleServiceOrAdvertisingRetryLocked(registerService: !serviceAdded)
            return
        }
        advertisingRetryCount = 0
        IMicLog.write("mac.ble", "advertising confirmed")
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        guard peripheral === manager, let first = requests.first else { return }
        let centralID = first.central.identifier
        guard requests.allSatisfy({ $0.central.identifier == centralID }),
              let session = sessions[centralID] else {
            peripheral.respond(to: first, withResult: .insufficientAuthorization)
            return
        }
        guard session.localEndReason == nil else {
            peripheral.respond(to: first, withResult: .unlikelyError)
            return
        }
        guard requests.allSatisfy({ $0.characteristic.uuid == Self.uplink && $0.offset == 0 && $0.value != nil }) else {
            peripheral.respond(to: first, withResult: .invalidAttributeValueLength)
            closeSessionLocked(session, reason: "invalid ATT write")
            return
        }
        var size = 0
        for request in requests {
            let count = request.value?.count ?? 0
            guard count <= Self.maximumQueuedBytes - totalIncomingBytes - size else {
                peripheral.respond(to: first, withResult: .insufficientResources)
                closeSessionLocked(session, reason: "uplink queue capacity exceeded")
                return
            }
            size += count
        }
        guard size > 0 else {
            peripheral.respond(to: first, withResult: .success)
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if let prev = session.lastWriteTime {
            let gapMS = Int(((now - prev) * 1000.0).rounded())
            if gapMS > 150, session.uploadedBytes >= 294 {
                IMicLog.write("mac.ble", "uplink gap_ms=\(gapMS) bytes=\(session.uploadedBytes) incomingSize=\(size) queued=\(session.incomingBytes)")
            }
        }
        session.lastWriteTime = now
        // 不在入队时假装成功；有响应写直到最后一片到 loopback 后才回复。
        for (index, request) in requests.enumerated() {
            session.incoming.append(Incoming(data: request.value ?? Data(), acknowledgement: index == requests.count - 1 ? first : nil))
        }
        session.incomingBytes += size
        totalIncomingBytes += size
        openLocalLocked(session)
        flushIncomingLocked(session)
        reportTransferLocked(session)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral,
                           didSubscribeTo characteristic: CBCharacteristic) {
        guard peripheral === manager, characteristic.uuid == Self.downlink else { return }
        let id = central.identifier
        // 同一个中心重新订阅（如 iOS 恢复或休眠后重连）：必须关闭旧回环并建立新链路，
        // 避免新明文 hello 被送进旧已就绪连接导致 protocol_plaintext。
        if let existing = sessions[id] {
            IMicLog.write("mac.ble", "resubscribed central=\(id.uuidString.prefix(8)) replacing stale loopback")
            closeSessionLocked(existing, reason: "resubscribed")
        } else if sessions.count >= BLEReconnectPolicy.bridgeMaxSessions {
            if let oldest = sessions.values.min(by: { $0.createdAt < $1.createdAt }) {
                IMicLog.write("mac.ble", "evicting oldest central=\(oldest.id.uuidString.prefix(8)) sessions=\(sessions.count)")
                closeSessionLocked(oldest, reason: "evicted")
            }
        }
        let session = CentralSession(central: central)
        sessions[id] = session
        peripheral.setDesiredConnectionLatency(.low, for: central)
        IMicLog.write("mac.ble", "subscribed central=\(id.uuidString.prefix(8)) downlinkMTU=\(central.maximumUpdateValueLength) sessions=\(sessions.count)")
        openLocalLocked(session)
        ensureAdvertisingLocked(peripheral)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral,
                           didUnsubscribeFrom characteristic: CBCharacteristic) {
        guard peripheral === manager, characteristic.uuid == Self.downlink else { return }
        if let session = sessions[central.identifier] {
            IMicLog.write("mac.ble", "unsubscribed central=\(central.identifier.uuidString.prefix(8))")
            closeSessionLocked(session, reason: "unsubscribed")
        }
        ensureAdvertisingLocked(peripheral)
    }

    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        guard peripheral === manager else { return }
        let activeSessions = Array(sessions.values)
        for session in activeSessions where sessions[session.id] === session {
            session.notificationBlocked = false
            flushOutgoingLocked(session)
        }
    }

    // MARK: - Service & advertising helpers

    private func registerServiceLocked(_ peripheral: CBPeripheralManager) {
        let uplink = CBMutableCharacteristic(
            type: Self.uplink, properties: [.write, .writeWithoutResponse],
            value: nil, permissions: [.writeable]
        )
        let downlink = CBMutableCharacteristic(
            type: Self.downlink, properties: [.notify], value: nil, permissions: []
        )
        // 静态只读值由 CoreBluetooth 处理读取；这是 PairingStore 的 Mac ID，不是外设 UUID。
        let identity = CBMutableCharacteristic(
            type: Self.identity, properties: [.read], value: Data(macID.utf8), permissions: [.readable]
        )
        downlinkCharacteristic = downlink
        serviceAdded = false
        let service = CBMutableService(type: Self.service, primary: true)
        service.characteristics = [uplink, downlink, identity]
        peripheral.stopAdvertising()
        peripheral.removeAllServices()
        peripheral.add(service)
    }

    private func startAdvertisingLocked(_ peripheral: CBPeripheralManager) {
        guard peripheral.state == .poweredOn, serviceAdded else { return }
        let localName = IMicLink.bleLocalName(macID: macID)
        peripheral.startAdvertising([
            CBAdvertisementDataServiceUUIDsKey: [Self.service],
            CBAdvertisementDataLocalNameKey: localName
        ])
        IMicLog.write("mac.ble", "advertising requested name=\(localName)")
    }

    private func ensureAdvertisingLocked(_ peripheral: CBPeripheralManager) {
        guard peripheral.state == .poweredOn else { return }
        if !serviceAdded {
            registerServiceLocked(peripheral)
        } else if !peripheral.isAdvertising {
            startAdvertisingLocked(peripheral)
        }
    }

    private func restartAdvertisingAfterWakeLocked(_ peripheral: CBPeripheralManager) {
        guard peripheral.state == .poweredOn else { return }
        if !serviceAdded {
            registerServiceLocked(peripheral)
        } else {
            peripheral.stopAdvertising()
            startAdvertisingLocked(peripheral)
        }
    }

    private func scheduleServiceOrAdvertisingRetryLocked(registerService: Bool) {
        guard advertisingRetryCount < BLEReconnectPolicy.bridgeMaxAdvertisingRetries else {
            IMicLog.write("mac.ble", "advertising retry exhausted")
            return
        }
        advertisingRetryCount += 1
        advertisingRetryWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let manager = self.manager, manager.state == .poweredOn else { return }
            if registerService || !self.serviceAdded {
                self.registerServiceLocked(manager)
            } else {
                self.startAdvertisingLocked(manager)
            }
        }
        advertisingRetryWork = work
        queue.asyncAfter(deadline: .now() + BLEReconnectPolicy.bridgeAdvertisingRetryDelay, execute: work)
    }

    // MARK: - Loopback TCP forwarding

    private func openLocalLocked(_ session: CentralSession) {
        guard sessions[session.id] === session, session.local == nil else { return }
        guard let port = portProvider(), let endpointPort = NWEndpoint.Port(rawValue: port) else {
            closeSessionLocked(session, reason: "loopback port unavailable")
            return
        }
        session.generation &+= 1
        let generation = session.generation
        let connection = NWConnection(
            host: NWEndpoint.Host("127.0.0.1"),
            port: endpointPort,
            using: .tcp
        )
        session.local = connection
        connection.stateUpdateHandler = { [weak self, weak session, weak connection] state in
            guard let self, let session, let connection,
                  self.sessions[session.id] === session,
                  session.generation == generation,
                  session.local === connection else { return }
            switch state {
            case .ready:
                session.localReady = true
                IMicLog.write("mac.ble", "loopback ready central=\(session.id.uuidString.prefix(8)) port=\(port)")
                self.flushIncomingLocked(session)
                self.receiveLocalLocked(session)
            case .failed(let error):
                self.closeSessionLocked(session, reason: "loopback failed=\(error.localizedDescription)")
            case .cancelled:
                self.closeSessionLocked(session, reason: "loopback cancelled")
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func flushIncomingLocked(_ session: CentralSession) {
        guard sessions[session.id] === session, session.localReady, !session.localWriting,
              let local = session.local,
              session.incomingHead < session.incoming.count,
              let firstItem = session.incoming[session.incomingHead] else { return }
        let generation = session.generation
        // Coalesce consecutive unacknowledged writes (writeWithoutResponse) into one loopback send.
        var payload = firstItem.data
        var ack: CBATTRequest? = firstItem.acknowledgement
        var count = 1
        if ack == nil {
            var idx = session.incomingHead + 1
            while idx < session.incoming.count, payload.count < 16_384, let next = session.incoming[idx] {
                payload.append(next.data)
                count += 1
                if let nextAck = next.acknowledgement {
                    ack = nextAck
                    break
                }
                idx += 1
            }
        }
        let batchBytes = payload.count
        let batchCount = count
        session.localWriting = true
        local.send(content: payload, completion: .contentProcessed { [weak self, weak session, weak local] error in
            guard let self, let session, let local,
                  self.sessions[session.id] === session,
                  session.generation == generation,
                  session.local === local else { return }
            session.localWriting = false
            if let error {
                self.closeSessionLocked(session, reason: "loopback write failed=\(error.localizedDescription)")
                return
            }
            if let request = ack { self.manager?.respond(to: request, withResult: .success) }
            session.incomingBytes -= batchBytes
            self.totalIncomingBytes = max(0, self.totalIncomingBytes - batchBytes)
            session.uploadedBytes += batchBytes
            for i in 0..<batchCount {
                session.incoming[session.incomingHead + i] = nil
            }
            session.incomingHead += batchCount
            self.compactIncomingLocked(session)
            self.reportTransferLocked(session)
            self.flushIncomingLocked(session)
        })
    }

    private func receiveLocalLocked(_ session: CentralSession) {
        guard sessions[session.id] === session, session.localEndReason == nil,
              session.localReady, !session.localReceiving, let local = session.local else { return }
        let generation = session.generation
        session.localReceiving = true
        local.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self, weak session, weak local] data, _, complete, error in
            guard let self, let session, let local,
                  self.sessions[session.id] === session,
                  session.generation == generation,
                  session.local === local else { return }
            session.localReceiving = false
            if let data, !data.isEmpty {
                guard data.count <= Self.maximumQueuedBytes - self.totalOutgoingBytes else {
                    self.closeSessionLocked(session, reason: "downlink queue capacity exceeded")
                    return
                }
                session.outgoing.append(data)
                session.outgoingBytes += data.count
                self.totalOutgoingBytes += data.count
            }
            if complete || error != nil {
                // 先排空已收到的末尾控制帧；若背压阻塞则设置 2 秒排空上限，绝不永久卡死槽位。
                session.localEndReason = error.map { "loopback read failed=\($0.localizedDescription)" } ?? "loopback closed"
                self.flushOutgoingLocked(session)
                if self.sessions[session.id] === session {
                    self.armDrainTimeoutLocked(session)
                }
                return
            }
            self.flushOutgoingLocked(session)
            self.receiveLocalLocked(session)
        }
    }

    private func flushOutgoingLocked(_ session: CentralSession) {
        guard sessions[session.id] === session, !session.notificationBlocked,
              let manager, let downlink = downlinkCharacteristic else { return }
        let mtu = session.central.maximumUpdateValueLength
        guard mtu > 0 else { closeSessionLocked(session, reason: "invalid downlink MTU"); return }
        while session.outgoingHead < session.outgoing.count, let chunk = session.outgoing[session.outgoingHead] {
            let size = min(chunk.count - session.outgoingOffset, mtu)
            let start = chunk.index(chunk.startIndex, offsetBy: session.outgoingOffset)
            let end = chunk.index(start, offsetBy: size)
            guard manager.updateValue(chunk.subdata(in: start..<end), for: downlink, onSubscribedCentrals: [session.central]) else {
                session.notificationBlocked = true
                return
            }
            session.outgoingBytes -= size
            totalOutgoingBytes = max(0, totalOutgoingBytes - size)
            session.downloadedBytes += size
            session.outgoingOffset += size
            if session.outgoingOffset == chunk.count {
                session.outgoing[session.outgoingHead] = nil
                session.outgoingHead += 1
                session.outgoingOffset = 0
                compactOutgoingLocked(session)
            }
        }
        reportTransferLocked(session)
        if let reason = session.localEndReason {
            closeSessionLocked(session, reason: reason)
        }
    }

    private func armDrainTimeoutLocked(_ session: CentralSession) {
        session.drainTimeout?.cancel()
        let generation = session.generation
        let work = DispatchWorkItem { [weak self, weak session] in
            guard let self, let session,
                  self.sessions[session.id] === session,
                  session.generation == generation else { return }
            self.closeSessionLocked(session, reason: "\(session.localEndReason ?? "loopback closed") (drain timeout)")
        }
        session.drainTimeout = work
        queue.asyncAfter(deadline: .now() + BLEReconnectPolicy.bridgeDrainTimeout, execute: work)
    }

    private func compactIncomingLocked(_ session: CentralSession) {
        if session.incomingHead == session.incoming.count {
            session.incoming.removeAll(keepingCapacity: true)
            session.incomingHead = 0
        } else if session.incomingHead >= 1024, session.incomingHead >= session.incoming.count / 2 {
            session.incoming.removeFirst(session.incomingHead)
            session.incomingHead = 0
        }
    }

    private func compactOutgoingLocked(_ session: CentralSession) {
        if session.outgoingHead == session.outgoing.count {
            session.outgoing.removeAll(keepingCapacity: true)
            session.outgoingHead = 0
        } else if session.outgoingHead >= 1024, session.outgoingHead >= session.outgoing.count / 2 {
            session.outgoing.removeFirst(session.outgoingHead)
            session.outgoingHead = 0
        }
    }

    private func reportTransferLocked(_ session: CentralSession) {
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - session.reportTime
        guard elapsed >= 2 else { return }
        let uploadRate = Int(Double(session.uploadedBytes - session.reportedUpload) / elapsed)
        let downloadRate = Int(Double(session.downloadedBytes - session.reportedDownload) / elapsed)
        IMicLog.write("mac.ble", "uplink bytes=\(session.uploadedBytes) queued=\(session.incomingBytes) bytesPerSecond=\(uploadRate) downlinkBytes=\(session.downloadedBytes) downlinkQueued=\(session.outgoingBytes) downlinkBytesPerSecond=\(downloadRate)")
        session.reportedUpload = session.uploadedBytes
        session.reportedDownload = session.downloadedBytes
        session.reportTime = now
    }

    private func closeSessionLocked(_ session: CentralSession, reason: String) {
        guard sessions[session.id] === session else { return }
        sessions.removeValue(forKey: session.id)
        IMicLog.write("mac.ble", "session closed central=\(session.id.uuidString.prefix(8)) reason=\(reason) uplinkQueued=\(session.incomingBytes) downlinkQueued=\(session.outgoingBytes) remaining=\(sessions.count)")
        session.generation &+= 1
        session.drainTimeout?.cancel()
        session.drainTimeout = nil
        session.local?.stateUpdateHandler = nil
        session.local?.cancel()
        session.local = nil
        session.localReady = false
        session.localWriting = false
        session.localReceiving = false
        session.notificationBlocked = false
        session.localEndReason = nil
        for item in session.incoming[session.incomingHead...] {
            if let request = item?.acknowledgement { manager?.respond(to: request, withResult: .unlikelyError) }
        }
        totalIncomingBytes = max(0, totalIncomingBytes - session.incomingBytes)
        totalOutgoingBytes = max(0, totalOutgoingBytes - session.outgoingBytes)
        session.incoming.removeAll()
        session.incomingHead = 0
        session.incomingBytes = 0
        session.outgoing.removeAll()
        session.outgoingHead = 0
        session.outgoingOffset = 0
        session.outgoingBytes = 0
    }

    private func closeAllSessionsLocked(reason: String) {
        for session in Array(sessions.values) {
            closeSessionLocked(session, reason: reason)
        }
        totalIncomingBytes = 0
        totalOutgoingBytes = 0
    }
}
