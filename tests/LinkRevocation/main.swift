import Foundation
import Network
import CryptoKit

// Real loopback TCP and production LinkServer/PairingStore. No fake ready state,
// private test hooks, keychain writes, or changes to the user's pairing store.
enum Failure: Error { case failed(String) }
func require(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !value() { throw Failure.failed(message) }
}
func until(_ description: String, _ predicate: () -> Bool) throws {
    let deadline = Date().addingTimeInterval(5)
    while !predicate() {
        try require(Date() < deadline, "Timed out: \(description)")
        Thread.sleep(forTimeInterval: 0.01)
    }
}

final class Phone {
    let deviceID: String
    let deviceName: String
    let deviceType: String?
    let key = LinkCrypto.makePrivateKey()
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "imic.revocation.phone")
    private let condition = NSCondition()
    private var decoder = LinkFrameDecoder()
    private var frames: [LinkFrame] = []
    private var closed = false
    private var receiveError: Error?
    private var serverPublicKey: String?
    private var cipher: LinkCipher?

    init(port: UInt16, deviceID: String, deviceName: String = "Revocation fixture", deviceType: String? = nil) {
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.deviceType = deviceType
        connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        connection.start(queue: queue)
        receive()
    }

    func stop() { connection.cancel() }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, error in
            guard let self else { return }
            self.condition.lock()
            do {
                if let data { self.frames.append(contentsOf: try self.decoder.append(data)) }
            } catch { self.receiveError = error }
            self.closed = done || error != nil
            if let error { self.receiveError = error }
            self.condition.broadcast()
            let keepReceiving = !self.closed && self.receiveError == nil
            self.condition.unlock()
            if keepReceiving { self.receive() }
        }
    }

    private func nextFrame() throws -> LinkFrame {
        condition.lock(); defer { condition.unlock() }
        let deadline = Date().addingTimeInterval(5)
        while frames.isEmpty && !closed && receiveError == nil && Date() < deadline {
            _ = condition.wait(until: deadline)
        }
        guard !frames.isEmpty else {
            throw Failure.failed("No response frame; closed=\(closed), error=\(String(describing: receiveError))")
        }
        return frames.removeFirst()
    }

    private func send(_ message: LinkMessage, using cipher: LinkCipher? = nil) throws {
        let payload = try message.encoded()
        let frame = try LinkFrame(kind: cipher == nil ? .json : .sealedJSON,
                                  payload: cipher.map { try $0.seal(payload) } ?? payload)
        connection.send(content: LinkWire.encode(frame), completion: .contentProcessed { _ in })
    }

    func hello(hasToken: Bool) throws {
        try send(.hello(deviceID: deviceID, deviceName: deviceName, publicKey: LinkCrypto.publicKeyBase64(key), hasToken: hasToken, deviceType: deviceType))
        let frame = try nextFrame()
        try require(frame.kind == .json, "Expected plaintext hello")
        let message = try LinkMessage.decode(frame.payload)
        try require(message.t == "hello" && message.status == (hasToken ? "auth" : "pair_required"), "Unexpected hello status")
        guard let publicKey = message.publicKey else { throw Failure.failed("Missing server public key") }
        serverPublicKey = publicKey
    }

    func sendAuth(token: Data) throws {
        guard let serverPublicKey else { throw Failure.failed("Missing hello") }
        cipher = try LinkCrypto.sessionCipher(privateKey: key, peerPublicKey: serverPublicKey, token: token)
        try send(.auth(), using: cipher)
    }

    func authenticate(token: Data) throws {
        try hello(hasToken: true)
        try sendAuth(token: token)
        try expectEncrypted("ready")
    }

    func submitPair(code: String, token: Data) throws {
        guard let serverPublicKey else { throw Failure.failed("Missing hello") }
        let pairing = try LinkCrypto.pairingCipher(privateKey: key, peerPublicKey: serverPublicKey, code: code)
        try send(.pair(deviceID: deviceID, deviceName: "Replacement fixture", token: token.base64EncodedString()), using: pairing)
        let frame = try nextFrame()
        try require(frame.kind == .sealedJSON, "Expected encrypted pairing confirmation")
        try require(try LinkMessage.decode(pairing.open(frame.payload)).t == "paired", "Pairing failed")
        cipher = try LinkCrypto.sessionCipher(privateKey: key, peerPublicKey: serverPublicKey, token: token)
        try expectEncrypted("ready")
    }

    func pair(code: String, token: Data) throws {
        try hello(hasToken: false)
        try submitPair(code: code, token: token)
    }

    func sendEncrypted(_ message: LinkMessage) throws {
        guard let cipher else { throw Failure.failed("Missing session cipher") }
        try send(message, using: cipher)
    }

    func sendAudio(session: UInt16, seq: UInt32, pcm: Data) throws {
        guard let cipher else { throw Failure.failed("Missing session cipher") }
        let sealed = try cipher.seal(AudioPacket(session: session, seq: seq, pcm: pcm).encoded())
        connection.send(content: LinkWire.encode(kind: .sealedAudio, payload: sealed), completion: .contentProcessed { _ in })
    }

    func expectEncryptedMessage(_ type: String) throws -> LinkMessage {
        guard let cipher else { throw Failure.failed("Missing session cipher") }
        let frame = try nextFrame()
        try require(frame.kind == .sealedJSON, "Expected encrypted \(type), got \(frame.kind)")
        let msg = try LinkMessage.decode(cipher.open(frame.payload))
        try require(msg.t == type, "Expected \(type), got \(msg.t)")
        return msg
    }

    func expectEncrypted(_ type: String) throws {
        _ = try expectEncryptedMessage(type)
    }

    func ping() throws { try send(.ping(123), using: cipher) }
    func expectAuthFailure() throws {
        let frame = try nextFrame()
        try require(frame.kind == .json, "Old credential received encrypted response instead of rejection")
        let message = try LinkMessage.decode(frame.payload)
        try require(message.t == "error" && message.code == "auth", "Expected auth rejection")
        try expectClosed()
    }
    func expectClosed() throws {
        condition.lock(); defer { condition.unlock() }
        let deadline = Date().addingTimeInterval(5)
        while !closed && Date() < deadline { _ = condition.wait(until: deadline) }
        try require(closed, "Revoked connection remained open")
    }
}

let directory = FileManager.default.temporaryDirectory.appendingPathComponent("imic-revocation-\(UUID().uuidString)")
let store = PairingStore(directory: directory)
let server = LinkServer(store: store)
var phones: [Phone] = []
var exitCode: Int32 = 0
do {
    server.start()
    try until("listener") { server.localPort != nil }
    let port = server.localPort!
    func phone(_ id: String, name: String = "Revocation fixture", deviceType: String? = nil) -> Phone {
        let result = Phone(port: port, deviceID: id, deviceName: name, deviceType: deviceType)
        phones.append(result)
        return result
    }
    let deviceID = UUID().uuidString
    let oldToken = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    let newToken = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    try store.trust(deviceID: deviceID, name: "Original fixture", token: oldToken)
    let pending = phone(deviceID)
    try pending.hello(hasToken: true)
    let replacement = phone(deviceID)
    try replacement.pair(code: store.currentCode(), token: newToken)
    try pending.sendAuth(token: oldToken)
    try pending.expectAuthFailure()
    try replacement.ping()
    try replacement.expectEncrypted("pong")
    print("PASS old pending handshake rejected after real re-pairing; replacement connection survives")

    // Exercise the ready gate independently: authoritative store replacement
    // occurs before a new peer takes ownership of the server's active slot.
    let latestToken = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    try store.trust(deviceID: deviceID, name: "Latest fixture", token: latestToken)
    try replacement.ping()
    try replacement.expectAuthFailure()
    let latest = phone(deviceID)
    try latest.authenticate(token: latestToken)
    try latest.ping()
    try latest.expectEncrypted("pong")
    print("PASS ready session rejects replaced token; current token reconnects normally")

    let otherID = UUID().uuidString
    try store.trust(deviceID: otherID, name: "Other fixture", token: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
    let other = phone(otherID)
    try other.hello(hasToken: true)
    store.forget(deviceID: otherID)
    try other.expectClosed()
    try latest.ping()
    try latest.expectEncrypted("pong")
    store.forget(deviceID: deviceID)
    try latest.expectClosed()
    try until("active peer revoked") { !server.isConnected }
    print("PASS single-device revocation closes matching pending/active peers and preserves unrelated connection")

    // Verify onPairRequest and hasPendingPair across an old phone reconnecting while
    // a new phone is mid-pairing (.awaitingPair), then clearing once the new phone finishes pairing.
    RunLoop.main.add(Port(), forMode: .default)
    _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
    let pairCountLock = NSLock()
    var pairRequestCount = 0
    server.onPairRequest = {
        pairCountLock.lock(); pairRequestCount += 1; pairCountLock.unlock()
    }
    let existingID = UUID().uuidString
    let existingToken = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    try store.trust(deviceID: existingID, name: "Existing phone", token: existingToken)
    let incomingNew = phone(UUID().uuidString)
    try incomingNew.hello(hasToken: false)
    try require(server.hasPendingPair, "Server must report hasPendingPair while new phone awaits 6-digit code")
    try until("onPairRequest delivered on main queue") {
        _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        pairCountLock.lock(); defer { pairCountLock.unlock() }
        return pairRequestCount == 1
    }
    let reconnectingOld = phone(existingID)
    try reconnectingOld.authenticate(token: existingToken)
    try require(server.isConnected && server.hasPendingPair,
                "Old phone authenticating must not clear hasPendingPair for in-flight new phone")
    let incomingNewToken = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    try incomingNew.submitPair(code: store.currentCode(), token: incomingNewToken)
    try require(server.isConnected && !server.hasPendingPair,
                "Completing new phone pairing clears hasPendingPair and promotes new phone")
    print("PASS onPairRequest and hasPendingPair survive concurrent old-phone reconnect and clear on pair completion")

    // Multi-device anti-preemption: active recording session must survive idle reconnect of another device,
    // and any challenger trying to record during an active session must be immediately rejected with source_busy.
    let keyID = "88902f54-466b-4800-a5aa-e37ca0bd7233"
    let keyToken = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    let phoneID = UUID().uuidString
    let phoneToken = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    try store.trust(deviceID: keyID, name: "VoxChord Key", token: keyToken)
    try store.trust(deviceID: phoneID, name: "iPhone", token: phoneToken)

    let stateLock = NSLock()
    var receivedStarts: [Int] = []
    var receivedAudioSeqs: [UInt32] = []
    var disconnectCount = 0
    server.onMessage = { msg in
        if msg.t == "audio.start", let sid = msg.session {
            stateLock.lock(); receivedStarts.append(sid); stateLock.unlock()
        }
    }
    server.onAudio = { pkt in
        stateLock.lock(); receivedAudioSeqs.append(pkt.seq); stateLock.unlock()
    }
    server.onDisconnect = {
        stateLock.lock(); disconnectCount += 1; stateLock.unlock()
    }

    let keyClient = phone(keyID, name: "VoxChord Key", deviceType: "voxchord_key")
    try keyClient.authenticate(token: keyToken)
    let idlePhone1 = phone(phoneID)
    try idlePhone1.authenticate(token: phoneToken)
    try require(server.connectedDeviceCount >= 2, "Both VoxChord Key and iPhone must coexist in ready pool")

    try keyClient.sendEncrypted(.audioStart(session: 77))
    try keyClient.sendAudio(session: 77, seq: 0, pcm: Data(repeating: 1, count: 640))
    try until("VoxChord Key audio.start and seq=0 delivered") {
        _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        stateLock.lock(); defer { stateLock.unlock() }
        return receivedStarts.contains(77) && receivedAudioSeqs.contains(0)
    }
    try require(server.hasActiveAudioSession, "Server must track active audio session owner")

    // Idle iPhone drops and auto-reconnects while VoxChord Key is actively recording.
    idlePhone1.stop()
    let idlePhone2 = phone(phoneID)
    try idlePhone2.authenticate(token: phoneToken)
    _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
    stateLock.lock()
    let disconnectsAfterIdleReconnect = disconnectCount
    stateLock.unlock()
    try require(disconnectsAfterIdleReconnect == 0, "Idle iPhone reconnect must not trigger onDisconnect or abort VoxChord Key")
    try require(server.hasActiveAudioSession, "Active recording session must remain owned by VoxChord Key")

    // Challenger iPhone attempts to start recording while VoxChord Key is still active.
    try idlePhone2.sendEncrypted(.audioStart(session: 88))
    let busyReply = try idlePhone2.expectEncryptedMessage("failure")
    try require(busyReply.session == 88 && busyReply.code == "source_busy",
                "Challenger audio.start must be immediately rejected with source_busy")
    _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
    stateLock.lock()
    let startsAfterChallenge = receivedStarts
    stateLock.unlock()
    try require(!startsAfterChallenge.contains(88), "Rejected challenger audio.start must not reach AppDelegate")

    // Reverse check: while iPhone is recording, hardware key double-tap return must receive input.result(source_busy).
    server.clearActiveSession()
    try until("session lock cleared before reverse check") { !server.hasActiveAudioSession }
    try idlePhone2.sendEncrypted(.audioStart(session: 89))
    try until("iPhone audio.start accepted") {
        _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        stateLock.lock(); defer { stateLock.unlock() }
        return receivedStarts.contains(89)
    }
    try keyClient.sendEncrypted(.input("return", revision: 99))
    let keyReturnBusy = try keyClient.expectEncryptedMessage("input.result")
    try require(keyReturnBusy.action == "return" && keyReturnBusy.seq == 99
                && keyReturnBusy.status == "rejected" && keyReturnBusy.code == "source_busy",
                "Hardware double-tap return during another device recording must be rejected with source_busy")
    server.clearActiveSession()
    try until("session lock cleared after reverse check") { !server.hasActiveAudioSession }

    // Resume VoxChord Key session for remaining assertions.
    try keyClient.sendEncrypted(.audioStart(session: 77))
    try until("VoxChord Key resumed session 77") {
        _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        return server.hasActiveAudioSession
    }

    // VoxChord Key continues sending audio and receives session responses cleanly.
    try keyClient.sendAudio(session: 77, seq: 1, pcm: Data(repeating: 2, count: 640))
    try until("VoxChord Key seq=1 delivered after challenger rejection") {
        _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        stateLock.lock(); defer { stateLock.unlock() }
        return receivedAudioSeqs.contains(1)
    }
    server.send(.result(session: 77, text: "ok", latency: 10, pasted: true, target: "Orca"))
    let keyResult = try keyClient.expectEncryptedMessage("result")
    try require(keyResult.session == 77, "Session result must route to active recording owner")
    server.clearActiveSession()
    try until("session lock cleared") { !server.hasActiveAudioSession }

    // Now that session 77 finished, iPhone can start session 99 cleanly.
    try idlePhone2.sendEncrypted(.audioStart(session: 99))
    try until("iPhone session 99 accepted after lock released") {
        _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        stateLock.lock(); defer { stateLock.unlock() }
        return receivedStarts.contains(99)
    }
    server.clearActiveSession()
    print("PASS multi-device anti-preemption: idle reconnect preserves active recording and challenger is rejected with source_busy")
} catch {
    fputs("FAIL \(error)\n", stderr)
    exitCode = 1
}
phones.forEach { $0.stop() }
server.stop()
_ = server.isConnected // Drain the server queue before removing the isolated store.
try? FileManager.default.removeItem(at: directory)
exit(exitCode)
