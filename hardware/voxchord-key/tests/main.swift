import Foundation

// Production LinkServer + PairingStore. Main queue callbacks run just as in the app.
// The fixture consumes only synthetic PCM; no credentials, ASR or typing required.
let client = URL(fileURLWithPath: CommandLine.arguments[1])
let dir = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
let store = PairingStore(directory: dir)
let server = LinkServer(store: store)
let session = 0xb1e0
var audio = [Int]()
var ended = false
var pong = false
var started = false
var returnSent = false
func pump() { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
func require(_ condition: Bool, _ reason: String) {
    if !condition { fputs(reason + "\n", stderr); exit(1) }
}
func finishIfReplayed() {
    if ended && pong && audio.count == 27 {
        server.send(.result(session: session, text: "互通 / OK", latency: 12, pasted: false, target: nil))
    }
}
server.onMessage = { message in
    switch message.t {
    case "audio.start":
        require(message.session == session, "Wrong start")
        require(!server.canCaptureInputTarget(lastActivation: ProcessInfo.processInfo.systemUptime), "Recent focus change accepted")
        require(server.canCaptureInputTarget(lastActivation: -10), "Stable foreground rejected")
        started = true
    case "audio.end":
        require(started && message.samples == 8000 && message.frames == 25, "Wrong end")
        ended = true
        server.send(.ping(1234.25))
        server.send(.audioNeed(session: session, from: 23))
    case "pong":
        require(message.ts == 1234.25, "Wrong heartbeat")
        pong = true
        finishIfReplayed()
    case "input":
        require(message.action == "return" && message.seq == 42, "Wrong hardware return input")
        require(server.primaryIsHardwareKey, "Hardware key identity not detected")
        server.clearActiveSession()
        server.send(.inputResult(revision: 42, applied: true, action: "return"))
        returnSent = true
    default: break
    }
}
server.onAudio = { packet in
    let seq = audio.count < 25 ? audio.count : audio.count - 2
    require(started && packet.session == session && Int(packet.seq) == seq && packet.pcm.count == 640, "Wrong audio header")
    let bytes = [UInt8](packet.pcm)
    for i in 0..<320 {
        let sample = Int16(bitPattern: UInt16(bytes[i*2]) | (UInt16(bytes[i*2+1]) << 8))
        require(Int(sample) == seq*320+i-4000, "Wrong PCM")
    }
    audio.append(seq)
    finishIfReplayed()
}
server.start()
let deadline = Date().addingTimeInterval(5)
while server.localPort == nil && Date() < deadline { pump() }
guard let port = server.localPort else { fatalError("No listener") }
for pairing in [true, false] {
    audio = []; ended = false; started = false; pong = false; returnSent = false
    let child = Process()
    child.executableURL = client
    child.arguments = [String(port), store.macID, pairing ? store.currentCode() : "-", dir.appendingPathComponent("fixture.bin").path, "1", "1"]
    try child.run()
    while child.isRunning { pump() }
    require(child.terminationStatus == 0 && ended && pong && audio.count == 27 && returnSent, "Client failed")
}
server.stop()

// Multi-slot dual-host verification: pair Mac B into Slot 2 (mask=3) and reconnect independently
let dirB = dir.appendingPathComponent("mac-b", isDirectory: true)
try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
let storeB = PairingStore(directory: dirB)
let serverB = LinkServer(store: storeB)
var seenSlotB = 0
var seenMaskB = 0
var seenFWB: String?
var endedB = false
var pongB = false
var audioB = [Int]()
var returnB = false
func finishBIfReady() {
    if endedB && pongB && audioB.count == 27 {
        serverB.send(.result(session: session, text: "Slot 2 OK", latency: 10, pasted: false, target: nil))
    }
}
serverB.onPeersChange = {
    if let peer = serverB.debugSnapshot().peers.first(where: { $0.isHardwareKey }) {
        if let s = peer.telemetry.hostSlot { seenSlotB = s }
        if let m = peer.telemetry.pairedSlots { seenMaskB = m }
        if let fw = peer.telemetry.fwVersion { seenFWB = fw }
    }
}
serverB.onMessage = { message in
    switch message.t {
    case "audio.start": break
    case "audio.end":
        endedB = true
        serverB.send(.ping(5678.5))
        serverB.send(.audioNeed(session: session, from: 23))
    case "pong":
        require(message.hostSlot == 2 && message.pairedSlots == 3, "Pong must carry Slot 2 & mask 3")
        pongB = true
        finishBIfReady()
    case "input":
        serverB.clearActiveSession()
        serverB.send(.inputResult(revision: 42, applied: true, action: "return"))
        returnB = true
    default: break
    }
}
serverB.onAudio = { packet in
    audioB.append(Int(packet.seq))
    finishBIfReady()
}
serverB.start()
let deadlineB = Date().addingTimeInterval(5)
while serverB.localPort == nil && Date() < deadlineB { pump() }
guard let portB = serverB.localPort else { fatalError("No Mac B listener") }
for pairing in [true, false] {
    audioB = []; endedB = false; pongB = false; returnB = false
    let child = Process()
    child.executableURL = client
    child.arguments = [String(portB), storeB.macID, pairing ? storeB.currentCode() : "-", dir.appendingPathComponent("slot2.bin").path, "2", "3"]
    try child.run()
    while child.isRunning { pump() }
    require(child.terminationStatus == 0 && endedB && pongB && audioB.count == 27 && returnB, "Slot 2 client failed")
}
serverB.stop()
require(seenSlotB == 2 && seenMaskB == 3 && seenFWB == "0.3.1", "Mac B telemetry mismatch: slot=\(seenSlotB) mask=\(seenMaskB) fw=\(seenFWB ?? "-")")
print("PASS firmware ↔ Swift LinkServer: pair, persisted-token auth, dual-host Slot 1/2 telemetry (0.3.1, mask=3), 20-byte uplink, fragmented downlink, 16k PCM, replay, end, heartbeat, result, hardware return ACK")
