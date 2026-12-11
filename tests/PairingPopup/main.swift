import AppKit
import CryptoKit
import Foundation
import Network

var failures = 0
func check(_ value: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    if value() {
        print("PASS \(message)")
    } else {
        failures += 1
        fputs("FAIL (line \(line)): \(message)\n", stderr)
    }
}

func wait(until condition: () -> Bool, timeout: TimeInterval = 5, line: Int = #line) {
    let end = Date().addingTimeInterval(timeout)
    while !condition(), Date() < end {
        if let event = NSApplication.shared.nextEvent(matching: .any, until: Date().addingTimeInterval(0.01), inMode: .default, dequeue: true) {
            NSApplication.shared.sendEvent(event)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
    if !condition() {
        failures += 1
        fputs("FAIL (line \(line)): Timed out waiting for condition\n", stderr)
    }
}

final class PairingFixturePhone {
    let deviceID: String
    let name: String
    let key = LinkCrypto.makePrivateKey()
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "imic.pairing-popup.fixture")
    private let lock = NSLock()
    private var decoder = LinkFrameDecoder()
    private var frames: [LinkFrame] = []
    private var serverPublicKey: String?
    private var cipher: LinkCipher?

    init(port: UInt16, deviceID: String = UUID().uuidString, name: String) {
        self.deviceID = deviceID
        self.name = name
        connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        connection.start(queue: queue)
        receive()
    }

    func stop() { connection.cancel() }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, error in
            guard let self else { return }
            self.lock.lock()
            if let data, let decoded = try? self.decoder.append(data) {
                self.frames.append(contentsOf: decoded)
            }
            let cont = !done && error == nil
            self.lock.unlock()
            if cont { self.receive() }
        }
    }

    private func popFrame() -> LinkFrame? {
        lock.lock(); defer { lock.unlock() }
        return frames.isEmpty ? nil : frames.removeFirst()
    }

    private func waitFrame() -> LinkFrame {
        var frame: LinkFrame?
        wait(until: {
            if frame == nil { frame = self.popFrame() }
            return frame != nil
        })
        return frame!
    }

    private func send(_ message: LinkMessage, using explicit: LinkCipher? = nil) {
        let payload = try! message.encoded()
        let frame = LinkFrame(
            kind: explicit == nil ? .json : .sealedJSON,
            payload: explicit.map { try! $0.seal(payload) } ?? payload
        )
        connection.send(content: LinkWire.encode(frame), completion: .contentProcessed { _ in })
    }

    func sendHello(hasToken: Bool) -> LinkMessage {
        send(.hello(deviceID: deviceID, deviceName: name, publicKey: LinkCrypto.publicKeyBase64(key), hasToken: hasToken))
        let reply = waitFrame()
        check(reply.kind == .json, "Expected plaintext hello reply")
        let message = try! LinkMessage.decode(reply.payload)
        serverPublicKey = message.publicKey
        return message
    }

    func authenticate(token: Data) {
        let reply = sendHello(hasToken: true)
        check(reply.status == "auth", "Expected auth challenge for paired phone")
        cipher = try! LinkCrypto.sessionCipher(privateKey: key, peerPublicKey: serverPublicKey!, token: token)
        send(.auth(), using: cipher)
        let ready = waitFrame()
        check(ready.kind == .sealedJSON && (try! LinkMessage.decode(cipher!.open(ready.payload))).t == "ready",
              "Expected encrypted ready after auth")
    }

    func completePair(code: String, token: Data) {
        let pairCipher = try! LinkCrypto.pairingCipher(privateKey: key, peerPublicKey: serverPublicKey!, code: code)
        send(.pair(deviceID: deviceID, deviceName: name, token: token.base64EncodedString()), using: pairCipher)
        let paired = waitFrame()
        check(paired.kind == .sealedJSON && (try! LinkMessage.decode(pairCipher.open(paired.payload))).t == "paired",
              "Expected encrypted paired confirmation")
        cipher = try! LinkCrypto.sessionCipher(privateKey: key, peerPublicKey: serverPublicKey!, token: token)
        let ready = waitFrame()
        check(ready.kind == .sealedJSON && (try! LinkMessage.decode(cipher!.open(ready.payload))).t == "ready",
              "Expected encrypted ready after pairing")
    }
}

let application = NSApplication.shared
application.setActivationPolicy(.accessory)
application.finishLaunching()

let app = AppDelegate()
app.buildUI()
DockPresence.shared = DockPresence(app: application)

let oldPhoneID = UUID().uuidString
let oldPhoneToken = Data(repeating: 0x11, count: 32)
try! app.store.trust(deviceID: oldPhoneID, name: "Old iPhone", token: oldPhoneToken)
app.window.orderOut(nil)
DockPresence.shared?.update()
check(application.activationPolicy() == .accessory && !app.window.isVisible,
      "starts hidden in menu bar (.accessory) with existing paired device")
check(app.window.collectionBehavior.contains(.moveToActiveSpace),
      "main window moves to the active Space when surfaced")

// 1. Retained transcript from an earlier session + hidden in menu bar:
//    a real TCP new phone sending hello(hasToken: false) pops up window and reveals pairPanel.
app.transcriptText = "Earlier utterance retained in VoxChord window"
app.lastInsertSucceeded = true
app.refreshUI()
check(app.pairPanel.isHidden && !app.stageStack.isHidden,
      "retained transcript shows stageStack while idle")

app.installLinkHandlers()
app.link.start()
wait(until: { app.link.localPort != nil })
let port = app.link.localPort!

let newPhone = PairingFixturePhone(port: port, name: "New iPhone")
let pairReply = newPhone.sendHello(hasToken: false)
check(pairReply.status == "pair_required", "server replies pair_required to new phone")
wait(until: { app.window.isVisible && !app.pairPanel.isHidden })
check(application.activationPolicy() == .regular,
      "automatic pairing popup promotes menu-bar app to regular Dock presence")
check(!app.pairPanel.isHidden && app.stageStack.isHidden && !app.pairCollapseButton.isHidden,
      "pairing code card replaces retained transcript stage")
check(app.pairCodeLabel.stringValue == PairingCode.formatted(app.store.currentCode()),
      "popup renders formatted 6-digit pairing code")
check(app.statusItem.button?.title == " PAIR",
      "menu bar badge shows PAIR")
check(app.menuStatusItem.title == L10n.text("Enter the pairing code on your iPhone"),
      "status menu shows pairing instruction")

// 2. Old paired phone auto-reconnecting in background while new phone awaits pairing code
//    must not hide the pairing code card.
let oldPhone = PairingFixturePhone(port: port, deviceID: oldPhoneID, name: "Old iPhone")
oldPhone.authenticate(token: oldPhoneToken)
wait(until: { app.connectedName == "Old iPhone" })
check(app.link.hasPendingPair && !app.pairPanel.isHidden && app.stageStack.isHidden,
      "old phone background reconnect keeps pairing code visible for pending new phone")

// 3. New phone submits 6-digit code over real encrypted pairing handshake:
//    pairing popup dismisses and transitions to ready stage.
let newPhoneToken = Data(repeating: 0x22, count: 32)
newPhone.completePair(code: app.store.currentCode(), token: newPhoneToken)
wait(until: { app.connectedName == "New iPhone" && !app.pairingRequested })
check(app.pairPanel.isHidden && !app.stageStack.isHidden && app.statusItem.button?.title == "",
      "completing 6-digit pairing dismisses pair card and shows connected stage")

// 4. Another new phone requesting pairing while an existing phone is actively connected
//    reveals the pairing code over the connected stage; closing window resets prompt state.
app.window.orderOut(nil)
DockPresence.shared?.update()
let thirdPhone = PairingFixturePhone(port: port, name: "Third iPhone")
check(thirdPhone.sendHello(hasToken: false).status == "pair_required",
      "third phone triggers pair_required while second phone is connected")
wait(until: { app.window.isVisible && !app.pairPanel.isHidden })
check(app.stageStack.isHidden && app.statusItem.button?.title == " PAIR",
      "pairing code card reveals even while an existing phone is actively connected")
thirdPhone.stop()
app.window.performClose(nil)
wait(until: { !app.window.isVisible && !app.pairingRequested })
check(!app.pairPanelVisible && app.statusItem.button?.title == ""
      && app.stateLabel.stringValue == L10n.text("Connected to %@", L10n.argument("New iPhone")),
      "closing main window resets PAIR badge and restores connected status")

// 5. Minimized window deminiaturizes on incoming pairing request.
app.show()
app.window.miniaturize(nil)
wait(until: { app.window.isMiniaturized })
let fourthPhone = PairingFixturePhone(port: port, name: "Fourth iPhone")
check(fourthPhone.sendHello(hasToken: false).status == "pair_required",
      "fourth phone triggers pair_required while window is minimized")
wait(until: { !app.window.isMiniaturized && app.window.isVisible && !app.pairPanel.isHidden })
check(!app.window.isMiniaturized && !app.pairPanel.isHidden,
      "minimized window deminiaturizes and reveals pairing code")
fourthPhone.stop()
app.hidePairCode()
check(app.pairPanel.isHidden && !app.pairingRequested,
      "collapsing pair code hides pairPanel and clears pairingRequested")
app.window.orderOut(nil)

// 6. Pairing request arriving during an active voice session defers focus-stealing
//    until the session ends, then pops up the pairing code.
app.currentSession = 88
app.refreshUI()
let fifthPhone = PairingFixturePhone(port: port, name: "Fifth iPhone")
check(fifthPhone.sendHello(hasToken: false).status == "pair_required",
      "fifth phone triggers pair_required during active voice session")
wait(until: { app.pendingPairPresentation })
check(!app.window.isVisible && !app.stageStack.isHidden && app.pairPanel.isHidden,
      "mid-session pairing request does not steal focus or hide recording stage")
app.currentSession = nil
app.presentPendingPairRequestIfNeeded()
wait(until: { app.window.isVisible && !app.pairPanel.isHidden && !app.pendingPairPresentation })
check(app.window.isVisible && !app.pairPanel.isHidden,
      "deferred pairing popup appears as soon as active session completes")

fifthPhone.stop()
oldPhone.stop()
newPhone.stop()
app.link.stop()
_ = app.link.isConnected
app.window.orderOut(nil)
DockPresence.shared?.update()

print(failures == 0 ? "pairing popup: all passed" : "pairing popup: \(failures) failed")
exit(failures == 0 ? 0 : 1)
