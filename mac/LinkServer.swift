import Foundation
import Network
import CryptoKit

struct LinkPeerSnapshot: Equatable {
    let deviceID: String
    let name: String
    let isHardwareKey: Bool
    let endpoint: String
    let isLoopbackBLE: Bool
    let isPrimary: Bool
    let isSessionOwner: Bool
    let lastReceiveAge: TimeInterval
    let telemetry: DeviceTelemetry

    var deviceType: String? { telemetry.deviceType }
    var transport: String { isLoopbackBLE ? "BLE" : "WIFI" }
}

struct LinkDebugSnapshot: Equatable {
    let localPort: UInt16?
    let pendingCount: Int
    let peers: [LinkPeerSnapshot]
    let activeSessionID: Int?
    let busyRejectCount: Int
    let lastAudioCodec: String
}

/// iMic 在局域网与蓝牙通道上作为服务端出现；支持多台已配对设备并发在线，
/// 录音会话按先发先得独占，活跃录音期间禁止空闲重连或后发音源抢占。
/// 所有链路状态都在私有串行队列上读写，UI 回调统一切回主线程。
final class LinkServer {
    enum State: Equatable {
        case starting
        case advertising
        case connected(String)
        case failed(String)
    }

    private enum Phase {
        case awaitingHello
        case awaitingAuth
        case awaitingPair
        case ready
    }

    /// 单条 TCP 连接及其握手状态。新连接先作为候选完成握手，
    /// 认证或配对成功后才替换当前 iPhone，未认证连接不能挤掉已就绪的链路。
    private final class Peer {
        let connection: NWConnection
        var decoder = LinkFrameDecoder()
        var phase: Phase = .awaitingHello
        var cipher: LinkCipher?
        // Bind authorization to the exact credential used to derive this session.
        // A replacement token must not authorize an older pending handshake.
        var sessionToken: Data?
        var privateKey: Curve25519.KeyAgreement.PrivateKey?
        var peerPublicKey: String?
        var deviceID: String?
        var name: String?
        var telemetry = DeviceTelemetry()
        var pairAttempts = 0
        var authenticatedAt: TimeInterval?
        var lastReceiveAt = Date()
        var handshakeTimeout: DispatchWorkItem?

        init(connection: NWConnection) {
            self.connection = connection
        }
    }

    /// 同时握手的候选连接上限；超出时淘汰最早的候选，不影响已就绪链路。
    private static let maxPendingPeers = 4

    let store: PairingStore
    private let fixedPort: UInt16?
    private let queue = DispatchQueue(label: "imic.link.server")
    private var listener: NWListener?
    private var listenerRestartWork: DispatchWorkItem?
    private var listenerRestartAttempts = 0
    private var running = false
    private var readyPeers: [Peer] = []
    private var primary: Peer?
    private var sessionPeer: Peer?
    private var activeAudioSessionID: Int?
    private var busyRejectCount = 0
    private var lastAudioCodec = "PCM16"
    private var rejectedChallengerSessions: [ObjectIdentifier: Set<Int>] = [:]
    private var pending: [Peer] = []
    private var heartbeat: DispatchSourceTimer?
    private var listenerPort: UInt16?

    var onState: ((State) -> Void)?
    /// 当已有活跃录音会话时，其他已配对设备完成并发认证后触发，便于同步设置而不打断当前录音。
    var onPeerReady: (() -> Void)?
    /// 当在线设备池变化或收到设备遥测更新时触发（主线程）。
    var onPeersChange: (() -> Void)?
    var onMessage: ((LinkMessage) -> Void)?
    /// 第二个参数是 iPhone 在 `polish.settings` 中声明的能力位。
    var onPolishPreferences: ((LinkPolishPreferences, Int) -> Void)?
    var onAudio: ((AudioPacket) -> Void)?
    var onPairRequest: (() -> Void)?
    var onDisconnect: (() -> Void)?

    var connectedDeviceName: String? {
        queue.sync { (sessionPeer ?? primary)?.name }
    }

    var connectedDeviceID: String? {
        queue.sync { (sessionPeer ?? primary)?.deviceID }
    }

    var isConnected: Bool {
        queue.sync { !readyPeers.isEmpty }
    }

    var connectedDeviceCount: Int {
        queue.sync { readyPeers.count }
    }

    var hasActiveAudioSession: Bool {
        queue.sync { sessionPeer != nil }
    }

    func debugSnapshot() -> LinkDebugSnapshot {
        queue.sync {
            let now = Date()
            let list = readyPeers.map { peer -> LinkPeerSnapshot in
                let id = peer.deviceID ?? "-"
                let name = peer.name ?? "Unknown"
                let endpoint = String(describing: peer.connection.endpoint)
                let isHW = peer.telemetry.deviceType == "voxchord_key"
                    || name == "VoxChord Key"
                    || id.lowercased().hasPrefix("88902f54-466b-4800-")
                let isLoopback = endpoint.hasPrefix("127.0.0.1:") || endpoint.hasPrefix("::1.") || endpoint.hasPrefix("[::1]:")
                return LinkPeerSnapshot(
                    deviceID: id,
                    name: name,
                    isHardwareKey: isHW,
                    endpoint: endpoint,
                    isLoopbackBLE: isLoopback,
                    isPrimary: peer === primary,
                    isSessionOwner: peer === sessionPeer,
                    lastReceiveAge: max(0, now.timeIntervalSince(peer.lastReceiveAt)),
                    telemetry: peer.telemetry
                )
            }
            return LinkDebugSnapshot(
                localPort: listenerPort,
                pendingCount: pending.count,
                peers: list,
                activeSessionID: activeAudioSessionID,
                busyRejectCount: busyRejectCount,
                lastAudioCodec: lastAudioCodec
            )
        }
    }

    private static func isHardwareKey(_ peer: Peer) -> Bool {
        peer.telemetry.deviceType == "voxchord_key"
            || (peer.name == "VoxChord Key"
                && peer.deviceID?.lowercased().hasPrefix("88902f54-466b-4800-") == true)
    }

    var primaryIsHardwareKey: Bool {
        queue.sync { primary.map(Self.isHardwareKey) ?? false }
    }

    /// Alias kept for 3-source VoiceSessionCoordinator integration.
    var isVoxChordKeyPeer: Bool { primaryIsHardwareKey }

    var connectedDeviceType: String? {
        queue.sync {
            guard let peer = sessionPeer ?? primary else { return nil }
            if let explicit = peer.telemetry.deviceType { return explicit }
            return Self.isHardwareKey(peer) ? "voxchord_key" : "iphone"
        }
    }

    var sessionSourceIsHardwareKey: Bool {
        queue.sync {
            guard let peer = sessionPeer ?? primary else { return false }
            return Self.isHardwareKey(peer)
        }
    }

    /// The one-button key can have up to four seconds of PCM from before authentication
    /// on a cold connect. On a persistent hot connection (>= 4.5 s after auth), audio.start
    /// arrives immediately on button press with no pre-auth buffer, so normal capture applies.
    func canCaptureInputTarget(lastActivation: TimeInterval) -> Bool {
        queue.sync {
            guard let peer = sessionPeer ?? primary else { return true }
            guard Self.isHardwareKey(peer) else { return true }
            guard let ready = peer.authenticatedAt else { return false }
            if ProcessInfo.processInfo.systemUptime - ready >= 4.5 { return true }
            return lastActivation < ready - 4
        }
    }

    /// 释放当前活跃录音会话锁（会话结束、取消或中止后由上层调用）。
    func clearActiveSession() {
        queue.async {
            self.sessionPeer = nil
            self.activeAudioSessionID = nil
            self.rejectedChallengerSessions.removeAll()
        }
    }

    /// 仅当当前活跃会话仍匹配指定 externalSessionID 时释放会话锁，避免覆盖并发到达的新会话。
    func clearActiveSession(ifSessionID sessionID: Int) {
        queue.async {
            guard self.activeAudioSessionID == sessionID else { return }
            self.sessionPeer = nil
            self.activeAudioSessionID = nil
            self.rejectedChallengerSessions.removeAll()
        }
    }

    var hasPendingPair: Bool {
        queue.sync { pending.contains { $0.phase == .awaitingPair } }
    }

    /// 本机回环端口，供蓝牙 GATT 兜底桥接使用。
    var localPort: UInt16? {
        queue.sync { listenerPort }
    }

    init(store: PairingStore, port: UInt16? = nil) {
        self.store = store
        self.fixedPort = port
        let previousRevoke = store.onRevoke
        store.onRevoke = { [weak self] deviceID in
            previousRevoke?(deviceID)
            if let deviceID {
                self?.disconnect(deviceID: deviceID)
            } else {
                self?.disconnect()
            }
        }
    }

    func start() {
        queue.async {
            self.running = true
            self.startLocked()
        }
    }

    func stop() {
        queue.async {
            self.running = false
            self.listenerRestartWork?.cancel()
            self.listenerRestartWork = nil
            self.closeAllLocked(notify: false)
            self.listener?.cancel()
            self.listener = nil
            self.listenerPort = nil
        }
    }

    /// 系统休眠唤醒后检查监听与活跃连接：监听失效则立即重建，活跃连接立刻触发心跳探测。
    func handleSystemDidWake() {
        queue.async {
            guard self.running else { return }
            IMicLog.write("mac.link", "system did wake listener=\(self.listener != nil) readyPeers=\(self.readyPeers.count)")
            self.listenerRestartAttempts = 0
            if self.listener == nil {
                self.startLocked()
            } else {
                let now = Date()
                for peer in Array(self.readyPeers) {
                    if now.timeIntervalSince(peer.lastReceiveAt) > 40 {
                        self.sendErrorAndClose(peer, "connection_timeout", L10n.text("Connection expired"))
                    } else {
                        do { try self.sendLocked(.ping(now.timeIntervalSince1970), to: peer) }
                        catch { self.sendErrorAndClose(peer, "protocol_send", L10n.text("Connection send failed")) }
                    }
                }
            }
        }
    }

    /// 主动断开全部已连接设备（例如用户在设置里解除全部配对）。
    func disconnect() {
        queue.async { self.closeAllLocked(notify: true) }
    }

    func disconnect(deviceID: String) {
        queue.async {
            for peer in Array(self.pending) where peer.deviceID == deviceID {
                self.closeLocked(peer, notify: false)
            }
            for peer in Array(self.readyPeers) where peer.deviceID == deviceID {
                self.closeLocked(peer, notify: true)
            }
        }
    }

    private func startLocked() {
        stopListenerLocked()
        do {
            let parameters = NWParameters.tcp
            parameters.includePeerToPeer = true
            let listener: NWListener
            if let port = fixedPort, let endpointPort = NWEndpoint.Port(rawValue: port) {
                listener = try NWListener(using: parameters, on: endpointPort)
            } else {
                listener = try NWListener(using: parameters)
            }
            let txt = NetService.data(fromTXTRecord: [
                "id": Data(store.macID.utf8),
                "v": Data("1".utf8)
            ])
            listener.service = NWListener.Service(
                name: Self.serviceName(store.macName),
                type: IMicLink.serviceType,
                domain: nil,
                txtRecord: txt
            )
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                guard let self, let listener, self.listener === listener else { return }
                switch state {
                case .ready:
                    self.listenerRestartWork?.cancel()
                    self.listenerRestartWork = nil
                    self.listenerRestartAttempts = 0
                    self.listenerPort = listener.port?.rawValue
                    self.emit(.advertising)
                case .failed(let error):
                    self.emit(.failed(error.localizedDescription))
                    self.listener?.cancel()
                    self.listener = nil
                    self.listenerPort = nil
                    self.scheduleListenerRestartLocked()
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            self.listener = listener
            emit(.starting)
            listener.start(queue: queue)
        } catch {
            emit(.failed(error.localizedDescription))
        }
    }

    private func stopListenerLocked() {
        listenerRestartWork?.cancel()
        listenerRestartWork = nil
        listener?.cancel()
        listener = nil
    }

    private func scheduleListenerRestartLocked() {
        guard running else { return }
        guard listenerRestartAttempts < 10 else {
            IMicLog.write("mac.link", "listener restart limit reached; waiting for wake or manual restart")
            return
        }
        listenerRestartAttempts += 1
        let delay = min(30.0, 2.0 * pow(2.0, Double(listenerRestartAttempts - 1)))
        listenerRestartWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.running, self.listener == nil else { return }
            IMicLog.write("mac.link", "restarting listener attempt=\(self.listenerRestartAttempts)")
            self.startLocked()
        }
        listenerRestartWork = work
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func accept(_ connection: NWConnection) {
        IMicLog.write("mac.link", "accept candidate peer=\(connection.endpoint) pending=\(pending.count) ready=\(readyPeers.count) recording=\(sessionPeer != nil)")
        if pending.count >= Self.maxPendingPeers {
            closeLocked(pending[0], notify: false)
        }
        let peer = Peer(connection: connection)
        pending.append(peer)

        connection.stateUpdateHandler = { [weak self, weak peer] state in
            guard let self, let peer, self.isCurrent(peer) else { return }
            switch state {
            case .ready:
                self.armHandshakeTimeout(peer)
                self.receiveLocked(peer)
            case .failed, .cancelled:
                self.closeLocked(peer, notify: true)
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func isCurrent(_ peer: Peer) -> Bool {
        readyPeers.contains { $0 === peer } || pending.contains { $0 === peer }
    }

    private func armHandshakeTimeout(_ peer: Peer) {
        peer.handshakeTimeout?.cancel()
        let work = DispatchWorkItem { [weak self, weak peer] in
            guard let self, let peer, self.isCurrent(peer), peer.phase != .ready else { return }
            self.sendErrorAndClose(peer, "handshake_timeout", L10n.text("Connection timed out. Please retry."))
        }
        peer.handshakeTimeout = work
        queue.asyncAfter(deadline: .now() + IMicLink.handshakeTimeout, execute: work)
    }

    private func receiveLocked(_ peer: Peer) {
        peer.connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self = self else { return }
            self.queue.async {
                guard self.isCurrent(peer) else { return }
                peer.lastReceiveAt = Date()
                if let data = data, !data.isEmpty {
                    do {
                        let frames = try peer.decoder.append(data)
                        for frame in frames {
                            try self.handle(frame, from: peer)
                            guard self.isCurrent(peer) else { return }
                        }
                    } catch {
                        self.sendErrorAndClose(peer, "protocol_data", L10n.text("Invalid connection data"))
                        return
                    }
                }
                if isComplete || error != nil {
                    self.closeLocked(peer, notify: true)
                    return
                }
                self.receiveLocked(peer)
            }
        }
    }

    private func handle(_ frame: LinkFrame, from peer: Peer) throws {
        switch peer.phase {
        case .ready:
            guard hasCurrentToken(peer) else {
                sendErrorAndClose(peer, "auth", L10n.text("Incorrect pairing code or expired connection"))
                return
            }
            guard frame.kind != .json else {
                sendErrorAndClose(peer, "protocol_plaintext", L10n.text("Plaintext frames are not accepted after connection"))
                return
            }
            guard let cipher = peer.cipher else {
                sendErrorAndClose(peer, "protocol_key_missing", L10n.text("Connection key missing"))
                return
            }
            let plaintext = try cipher.open(frame.payload)
            switch frame.kind {
            case .sealedAudio, .sealedAudioADPCM:
                let packet: AudioPacket
                if frame.kind == .sealedAudioADPCM {
                    packet = try AudioPacket.decodeADPCM(plaintext)
                    lastAudioCodec = "ADPCM 4:1"
                } else {
                    packet = try AudioPacket.decode(plaintext)
                    lastAudioCodec = "PCM16"
                }
                if let owner = sessionPeer, owner !== peer {
                    let key = ObjectIdentifier(peer)
                    let sid = Int(packet.session)
                    if rejectedChallengerSessions[key]?.contains(sid) != true {
                        rejectedChallengerSessions[key, default: []].insert(sid)
                        busyRejectCount += 1
                        IMicLog.write("mac.link", "reject audio packet challenger=\(peer.name ?? "-") owner=\(owner.name ?? "-") session=\(sid)")
                        try sendLocked(.failure(session: sid, code: "source_busy", message: L10n.text("Another device is currently recording")), to: peer)
                    }
                    return
                }
                if sessionPeer == nil {
                    sessionPeer = peer
                    activeAudioSessionID = Int(packet.session)
                    if primary !== peer {
                        primary = peer
                        emit(.connected(peer.name ?? "iPhone"))
                    }
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.queue.sync(execute: { self.sessionPeer === peer }) else { return }
                    self.onAudio?(packet)
                }
            case .sealedJSON:
                let message = try LinkMessage.decode(plaintext)
                if message.t == "audio.end" {
                    guard let samples = message.samples, let frames = message.frames,
                          IMicLink.isValidAudioEnd(samples: samples, frames: frames) else {
                        sendErrorAndClose(peer, "audio_end_invalid", L10n.text("Invalid audio end frame or sample count"))
                        return
                    }
                }
                if message.t == "polish.settings", let preferences = message.polish {
                    // LinkMessage 已验证 bit7 请求包含合法的完整模式、语气与语言。
                    // 将能力位一并交给 Mac 保存层，旧手机只能改开关，不覆盖新选项。
                    let features = message.features ?? 0
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.queue.sync(execute: { self.readyPeers.contains { $0 === peer } }) else { return }
                        self.onPolishPreferences?(preferences, features)
                    }
                } else if ["polish.saved", "settings", "input.state", "input.result", "text.delivered"].contains(message.t) {
                    sendErrorAndClose(peer, "protocol_settings_direction", L10n.text("An iPhone cannot send Mac settings state"))
                } else if message.t == "ping" {
                    try sendLocked(.pong(message.ts ?? 0), to: peer)
                } else if message.t == "pong" {
                    peer.telemetry.merge(from: message)
                    if message.batteryPct != nil || message.batteryMV != nil || message.chargingState != nil || message.hostSlot != nil {
                        let t = peer.telemetry
                        IMicLog.write(
                            "mac.link",
                            "pong telemetry device=\(peer.name ?? "-") fw=\(t.fwVersion ?? "-") bat=\(t.batteryPct.map { "\($0)%" } ?? "-") mv=\(t.batteryMV.map(String.init) ?? "-") usb=\(t.usbPowered.map(String.init) ?? "-") chg=\(t.chargingState ?? "-") slot=\(t.hostSlot.map(String.init) ?? "-") mask=\(t.pairedSlots.map(String.init) ?? "-")"
                        )
                    }
                    emitPeersChange()
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.queue.sync(execute: { self.primary === peer || self.sessionPeer === peer }) else { return }
                        self.onMessage?(message)
                    }
                } else if message.t == "audio.start" {
                    let sid = message.session ?? 0
                    if let owner = sessionPeer, owner !== peer {
                        busyRejectCount += 1
                        IMicLog.write("mac.link", "reject audio.start challenger=\(peer.name ?? "-") owner=\(owner.name ?? "-") session=\(sid)")
                        try sendLocked(.failure(session: sid, code: "source_busy", message: L10n.text("Another device is currently recording")), to: peer)
                        return
                    }
                    sessionPeer = peer
                    activeAudioSessionID = sid
                    if primary !== peer {
                        primary = peer
                        emit(.connected(peer.name ?? "iPhone"))
                    }
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.queue.sync(execute: { self.sessionPeer === peer }) else { return }
                        self.onMessage?(message)
                    }
                } else if ["audio.end", "audio.cancel", "preview"].contains(message.t) {
                    if let owner = sessionPeer, owner !== peer {
                        IMicLog.write("mac.link", "ignore \(message.t) from non-owner=\(peer.name ?? "-") owner=\(owner.name ?? "-")")
                        return
                    }
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.queue.sync(execute: { self.sessionPeer === peer || (self.sessionPeer == nil && self.primary === peer) }) else { return }
                        self.onMessage?(message)
                    }
                } else if message.t == "text.deliver" {
                    if let owner = sessionPeer, owner !== peer {
                        IMicLog.write("mac.link", "reject text.deliver challenger=\(peer.name ?? "-") owner=\(owner.name ?? "-")")
                        try sendLocked(.textDelivered(
                            seq: message.seq ?? 0,
                            action: message.action ?? "type",
                            applied: false,
                            pasted: false,
                            code: "source_busy",
                            message: L10n.text("Another device is currently recording")
                        ), to: peer)
                        return
                    }
                    if primary !== peer {
                        primary = peer
                        emit(.connected(peer.name ?? "iPhone"))
                    }
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.queue.sync(execute: { self.primary === peer }) else { return }
                        self.onMessage?(message)
                    }
                } else if message.t == "input" {
                    if let owner = sessionPeer, owner !== peer {
                        if let seq = message.seq,
                           message.action == "clear" || (message.action == "return" && Self.isHardwareKey(peer)) {
                            try sendLocked(.inputResult(
                                revision: seq,
                                applied: false,
                                action: message.action ?? "clear",
                                code: "source_busy",
                                message: L10n.text("Another device is currently recording")
                            ), to: peer)
                        }
                        return
                    }
                    if primary !== peer {
                        primary = peer
                        emit(.connected(peer.name ?? "iPhone"))
                    }
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.queue.sync(execute: { self.primary === peer }) else { return }
                        self.onMessage?(message)
                    }
                } else {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.queue.sync(execute: { self.primary === peer || self.sessionPeer === peer }) else { return }
                        self.onMessage?(message)
                    }
                }
            case .json:
                break
            }

        case .awaitingAuth:
            guard frame.kind == .sealedJSON, let cipher = peer.cipher else {
                sendErrorAndClose(peer, "handshake_frame", L10n.text("Invalid handshake frame"))
                return
            }
            guard let message = try? LinkMessage.decode(cipher.open(frame.payload)) else {
                sendErrorAndClose(peer, "auth", L10n.text("Incorrect pairing code or expired connection"))
                return
            }
            IMicLog.write("mac.link", "handshake message=\(message.t)")
            guard message.t == "auth",
                  let deviceID = peer.deviceID,
                  message.deviceID == nil || message.deviceID == deviceID,
                  hasCurrentToken(peer) else {
                sendErrorAndClose(peer, "auth", L10n.text("Device token mismatch"))
                return
            }
            becomeReady(peer)
        case .awaitingPair:
            guard frame.kind == .sealedJSON,
                  let key = peer.privateKey,
                  let peerPublic = peer.peerPublicKey,
                  let deviceID = peer.deviceID else {
                sendErrorAndClose(peer, "handshake_frame", L10n.text("Invalid handshake frame"))
                return
            }
            // 冷却期间不解密，也不计入错误次数，避免冷却本身成为猜码通道。
            if let remaining = store.pairingLockRemaining() {
                try sendPlainLocked(.error("pair_locked", Self.lockedMessage(remaining)), to: peer)
                return
            }
            // 每次尝试都按当前配对码派生密钥，配对码在等待期间过期或被手动更换也能用新码配对。
            let pairCipher = try LinkCrypto.pairingCipher(
                privateKey: key,
                peerPublicKey: peerPublic,
                code: store.currentCode()
            )
            guard let message = try? LinkMessage.decode(pairCipher.open(frame.payload)) else {
                peer.pairAttempts += 1
                if let remaining = store.recordPairFailure() {
                    IMicLog.write("mac.link", "pair locked seconds=\(Int(remaining.rounded(.up)))")
                    try sendPlainLocked(.error("pair_locked", Self.lockedMessage(remaining)), to: peer)
                } else if peer.pairAttempts < 3 {
                    try sendPlainLocked(.error("pair_code", L10n.text("Incorrect pairing code")), to: peer)
                } else {
                    sendErrorAndClose(peer, "auth", L10n.text("Incorrect pairing code or expired connection"))
                }
                return
            }
            IMicLog.write("mac.link", "handshake message=\(message.t)")
            guard message.t == "pair",
                  message.deviceID == deviceID,
                  let rawToken = message.token,
                  let token = Data(base64Encoded: rawToken),
                  token.count == 32,
                  let name = message.deviceName ?? peer.name
            else {
                sendErrorAndClose(peer, "pair_invalid", L10n.text("Invalid pairing information"))
                return
            }
            do {
                try store.trust(deviceID: deviceID, name: name, token: token)
            } catch {
                IMicLog.write("mac.link", "trust save failed=\(String(describing: error))")
                sendErrorAndClose(peer, "pair_save_failed", L10n.text("Could not save pairing information"))
                return
            }
            // 先用配对密钥确认成功，再切换到长期令牌派生的会话密钥。
            try sendLocked(.paired(macID: store.macID, name: store.macName), to: peer, using: pairCipher)
            peer.cipher = try LinkCrypto.sessionCipher(privateKey: key, peerPublicKey: peerPublic, token: token)
            peer.sessionToken = token
            becomeReady(peer)

        case .awaitingHello:
            guard frame.kind == .json else {
                sendErrorAndClose(peer, "handshake_required", L10n.text("Handshake required"))
                return
            }
            let message = try LinkMessage.decode(frame.payload)
            var helloLog = "hello device=\(message.deviceName ?? "-") hasToken=\(message.hasToken ?? false)"
            if message.deviceType != nil || message.fwVersion != nil || message.batteryPct != nil || message.batteryMV != nil {
                helloLog += " type=\(message.deviceType ?? "-") fw=\(message.fwVersion ?? "-") bat=\(message.batteryPct.map { "\($0)%" } ?? "-") mv=\(message.batteryMV.map(String.init) ?? "-") usb=\(message.usbPowered.map(String.init) ?? "-") chg=\(message.chargingState ?? "-") slot=\(message.hostSlot.map(String.init) ?? "-") mask=\(message.pairedSlots.map(String.init) ?? "-")"
            }
            IMicLog.write("mac.link", helloLog)
            guard message.t == "hello",
                  let deviceID = message.deviceID,
                  UUID(uuidString: deviceID) != nil,
                  let name = message.deviceName, !name.isEmpty,
                  let peerPublic = message.publicKey,
                  (try? LinkCrypto.parsePublicKey(peerPublic)) != nil
            else {
                sendErrorAndClose(peer, "handshake_invalid", L10n.text("Invalid handshake information"))
                return
            }
            peer.deviceID = deviceID
            peer.name = String(name.prefix(64))
            peer.telemetry.merge(from: message)
            peer.peerPublicKey = peerPublic
            let key = LinkCrypto.makePrivateKey()
            peer.privateKey = key
            let serverPublic = LinkCrypto.publicKeyBase64(key)

            if message.hasToken == true, let token = store.token(for: deviceID) {
                guard let session = try? LinkCrypto.sessionCipher(
                    privateKey: key,
                    peerPublicKey: peerPublic,
                    token: token
                ) else {
                    sendErrorAndClose(peer, "crypto", L10n.text("Could not negotiate a session key"))
                    return
                }
                peer.cipher = session
                peer.sessionToken = token
                peer.phase = .awaitingAuth
                try sendPlainLocked(.helloReply(
                    macID: store.macID,
                    name: store.macName,
                    publicKey: serverPublic,
                    status: "auth"
                ), to: peer)
            } else {
                peer.phase = .awaitingPair
                try sendPlainLocked(.helloReply(
                    macID: store.macID,
                    name: store.macName,
                    publicKey: serverPublic,
                    status: "pair_required"
                ), to: peer)
                DispatchQueue.main.async { [weak self] in self?.onPairRequest?() }
            }
        }
    }

    private func hasCurrentToken(_ peer: Peer) -> Bool {
        guard let deviceID = peer.deviceID, let token = peer.sessionToken else { return false }
        return store.token(for: deviceID) == token
    }

    private func becomeReady(_ peer: Peer) {
        let sameDevice = readyPeers.first { $0.deviceID == peer.deviceID }
        IMicLog.write("mac.link", "become ready device=\(peer.name ?? "-") replacingSameDevice=\(sameDevice != nil) readyCount=\(readyPeers.count) recording=\(sessionPeer != nil)")
        pending.removeAll { $0 === peer }
        // 同设备重连时替换其旧连接；不同已配对设备并发共存，绝不踢掉正在录音的先发音源。
        if let previous = sameDevice {
            closeLocked(previous, notify: previous === sessionPeer)
        }
        peer.authenticatedAt = ProcessInfo.processInfo.systemUptime
        peer.phase = .ready
        peer.handshakeTimeout?.cancel()
        peer.handshakeTimeout = nil
        readyPeers.append(peer)
        do { try sendLocked(.ready(), to: peer) }
        catch {
            sendErrorAndClose(peer, "protocol_send", L10n.text("Connection send failed"))
            return
        }
        if sessionPeer == nil {
            primary = peer
            emit(.connected(peer.name ?? "iPhone"))
        } else {
            DispatchQueue.main.async { [weak self] in self?.onPeerReady?() }
        }
        emitPeersChange()
        if heartbeat == nil { startHeartbeat() }
    }

    private func emitPeersChange() {
        DispatchQueue.main.async { [weak self] in self?.onPeersChange?() }
    }

    private func startHeartbeat() {
        heartbeat?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 10, repeating: 10)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let now = Date()
            for peer in Array(self.readyPeers) {
                if now.timeIntervalSince(peer.lastReceiveAt) > 40 {
                    self.sendErrorAndClose(peer, "connection_timeout", L10n.text("Connection expired"))
                    continue
                }
                do { try self.sendLocked(.ping(now.timeIntervalSince1970), to: peer) }
                catch { self.sendErrorAndClose(peer, "protocol_send", L10n.text("Connection send failed")) }
            }
        }
        heartbeat = timer
        timer.resume()
    }

    private func closeLocked(_ peer: Peer, notify: Bool) {
        let wasReady = readyPeers.contains { $0 === peer }
        let wasPrimary = primary === peer
        let wasSession = sessionPeer === peer
        guard wasReady || pending.contains(where: { $0 === peer }) else { return }
        IMicLog.write("mac.link", "close connection notify=\(notify) ready=\(wasReady) session=\(wasSession) phase=\(String(describing: peer.phase))")
        peer.handshakeTimeout?.cancel()
        peer.handshakeTimeout = nil
        peer.connection.stateUpdateHandler = nil
        peer.connection.cancel()
        peer.decoder.reset()
        peer.cipher = nil
        peer.sessionToken = nil
        peer.privateKey = nil
        rejectedChallengerSessions.removeValue(forKey: ObjectIdentifier(peer))
        readyPeers.removeAll { $0 === peer }
        pending.removeAll { $0 === peer }
        if wasSession {
            sessionPeer = nil
            activeAudioSessionID = nil
        }
        guard wasReady else { return }
        if readyPeers.isEmpty {
            primary = nil
            heartbeat?.cancel()
            heartbeat = nil
            if notify {
                DispatchQueue.main.async { [weak self] in self?.onDisconnect?() }
            }
        } else if wasSession {
            primary = readyPeers.last
            if notify {
                DispatchQueue.main.async { [weak self] in self?.onDisconnect?() }
            }
            if let remaining = primary {
                emit(.connected(remaining.name ?? "iPhone"))
            }
        } else if wasPrimary {
            primary = sessionPeer ?? readyPeers.last
            if let remaining = primary {
                emit(.connected(remaining.name ?? "iPhone"))
            }
        }
        emitPeersChange()
    }

    private func closeAllLocked(notify: Bool) {
        for peer in Array(pending) { closeLocked(peer, notify: false) }
        for peer in Array(readyPeers) { closeLocked(peer, notify: notify) }
    }

    private func sendErrorAndClose(_ peer: Peer, _ code: String, _ message: String) {
        IMicLog.write("mac.link", "error code=\(code) message=\(message)")
        guard isCurrent(peer) else { return }
        // 发送失败也要确保连接被回收；错误文本只描述原因，不包含令牌或音频。
        let data = LinkWire.encode(kind: .json, payload: (try? LinkMessage.error(code, message).encoded()) ?? Data())
        peer.connection.send(content: data, completion: .contentProcessed { [weak self] _ in
            self?.queue.async { self?.closeLocked(peer, notify: true) }
        })
        queue.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.closeLocked(peer, notify: true)
        }
    }

    // MARK: - Sending

    // Keep message populated for old phones; new phones translate code locally.
    func send(_ message: LinkMessage) {
        sendActiveAsync(message)
    }

    private func sendActiveAsync(_ message: LinkMessage) {
        queue.async {
            if ["settings", "polish.saved", "input.state"].contains(message.t) {
                for peer in Array(self.readyPeers) where peer.cipher != nil {
                    do { try self.sendLocked(message, to: peer) }
                    catch { self.sendErrorAndClose(peer, "protocol_send", L10n.text("Connection send failed")) }
                }
                return
            }
            let target: Peer?
            if ["state", "result", "failure", "audio.need"].contains(message.t) {
                target = self.sessionPeer ?? self.primary
            } else {
                target = self.primary ?? self.readyPeers.last
            }
            guard let peer = target, peer.cipher != nil else { return }
            do { try self.sendLocked(message, to: peer) }
            catch { self.sendErrorAndClose(peer, "protocol_send", L10n.text("Connection send failed")) }
        }
    }

    private func sendPlainLocked(_ message: LinkMessage, to peer: Peer) throws {
        let payload = try message.encoded()
        writeFrameLocked(LinkFrame(kind: .json, payload: payload), to: peer)
    }

    private func sendLocked(_ message: LinkMessage, to peer: Peer, using explicit: LinkCipher? = nil) throws {
        guard let cipher = explicit ?? peer.cipher else { throw LinkError.encodingFailed }
        let payload = try message.encoded()
        let sealed = try cipher.seal(payload)
        writeFrameLocked(LinkFrame(kind: .sealedJSON, payload: sealed), to: peer)
    }

    private func writeFrameLocked(_ frame: LinkFrame, to peer: Peer) {
        let data = LinkWire.encode(frame)
        peer.connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard error != nil else { return }
            IMicLog.write("mac.link", "send error: \(String(describing: error))")
            self?.queue.async { self?.closeLocked(peer, notify: true) }
        })
    }

    private func emit(_ state: State) {
        DispatchQueue.main.async { [weak self] in self?.onState?(state) }
    }

    private static func lockedMessage(_ remaining: TimeInterval) -> String {
        L10n.text("Too many attempts. The pairing code has changed. Wait %@ seconds, then enter the new code shown on your Mac.", L10n.argument(Int(remaining.rounded(.up))))
    }

    private static func serviceName(_ macName: String) -> String {
        var name = "VoxChord · \(macName)"
        // Bonjour 服务名上限为 63 字节，按 UTF-8 截断且不切断字符。
        while name.utf8.count > 60 { name.removeLast() }
        return name
    }
}
