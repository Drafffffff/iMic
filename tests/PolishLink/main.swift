import Foundation
import Darwin

setbuf(stdout, nil)
enum CheckFailure: Error { case failed(String) }
func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw CheckFailure.failed(message) }
}
@MainActor func until(_ description: String, _ condition: () -> Bool) async throws {
    let deadline = ProcessInfo.processInfo.systemUptime + 6
    while !condition() {
        try require(ProcessInfo.processInfo.systemUptime < deadline, "Timed out: \(description)")
        try await Task.sleep(for: .milliseconds(10))
    }
}
let args = ProcessInfo.processInfo.arguments
let port = UInt16(args.first { $0.hasPrefix("--debug-port=") }!.split(separator: "=")[1])!
let directory = FileManager.default.temporaryDirectory.appendingPathComponent("imic-polish-link-\(UUID().uuidString)")
let store = PairingStore(directory: directory)
store.overrideCode("246810")
let server = LinkServer(store: store, port: port)
let features = IMicLink.polishPreferencesFeature | IMicLink.polishOutputFeature | IMicLink.polishModesFeature | IMicLink.resendTextFeature
var saved = LinkPolishPreferences(enabled: true, options: .default)
var requests = 0
var deliverRequests: [LinkMessage] = []
var executedDeliveries = 0
var deliveryCache = TextDeliveryCache()
var simulatedFocusAvailable = false
var simulatedDelayReplySeconds: TimeInterval = 0
server.onState = { state in
    if case .connected = state { server.send(.settings(features: features, polish: saved)) }
}
server.onMessage = { message in
    guard message.t == "text.deliver", let seq = message.seq else { return }
    let clean = (message.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let action = message.action ?? "type"
    deliverRequests.append(message)
    let deviceID = server.connectedDeviceID ?? "peer"
    if let cached = deliveryCache.cachedReply(deviceID: deviceID, seq: seq, action: action, text: clean) {
        server.send(cached)
        return
    }
    let sendReply: () -> Void = {
        if !simulatedFocusAvailable {
            server.send(.textDelivered(seq: seq, action: action, applied: false, pasted: false,
                                       target: "Finder", code: "focus_lost", message: "No focus", copied: true))
        } else {
            executedDeliveries += 1
            let reply = LinkMessage.textDelivered(seq: seq, action: action, applied: true, pasted: true,
                                                  target: "Craft", copied: false)
            deliveryCache.record(deviceID: deviceID, seq: seq, action: action, text: clean, reply: reply)
            server.send(reply)
        }
    }
    if simulatedDelayReplySeconds > 0 {
        DispatchQueue.main.asyncAfter(deadline: .now() + simulatedDelayReplySeconds, execute: sendReply)
    } else {
        sendReply()
    }
}
server.onPolishPreferences = { requested, phoneFeatures in
    requests += 1
    saved = saved.applying(requested, features: phoneFeatures)
    server.send(.settings(features: features, polish: saved))
    // A status broadcast must not be mistaken for the explicit save confirmation.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
        server.send(.polishSaved(features: features, polish: saved))
    }
}
server.start()
Task { @MainActor in
    var result: Int32 = 0
    let keys = ["imic.deviceID", "imic.preferredMacID", "imic.macNames", "imic.macLastConnected"]
    let previous = keys.map { UserDefaults.standard.object(forKey: $0) }
    defer {
        TokenStore.delete(for: store.macID)
        for (key, value) in zip(keys, previous) {
            if let value { UserDefaults.standard.set(value, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
        server.stop()
        try? FileManager.default.removeItem(at: directory)
    }
    do {
        UserDefaults.standard.set(store.macID, forKey: "imic.preferredMacID")
        let client = LinkClient()
        client.start()
        try await until("authenticated settings") { client.phase.isReady && client.polishPreferences == saved }
        try require(client.polishPreferencesSupported, "New capability was not recognized")
        let creative = LinkPolishPreferences(enabled: true,
            options: PolishOptions(output: .japanese, mode: .waffle, tone: .moe))
        try require(client.updatePolishPreferences(creative), "Could not submit creative preset")
        try await until("Mac received request") { requests == 1 }
        try require(client.polishPreferencesSaving, "Ordinary settings acknowledged a pending save")
        try await until("explicit ACK") { !client.polishPreferencesSaving }
        try require(client.polishPreferences == creative && client.polishPreferencesError == nil,
                    "Mode, tone or language changed in transit")
        print("PASS authenticated mode/tone/language save; ordinary broadcast does not ACK")

        var terminal = creative
        terminal.options.mode = .terminal
        try require(client.updatePolishPreferences(terminal), "Could not select terminal")
        try await until("terminal ACK") { requests == 2 && !client.polishPreferencesSaving }
        try require(client.polishPreferences == terminal, "Terminal erased inactive choices")
        print("PASS terminal retains tone and language over real encrypted link")

        saved = LinkPolishPreferences(enabled: false,
            options: PolishOptions(output: .korean, mode: .dubbed, tone: .sarcastic))
        server.send(.settings(features: features, polish: saved))
        try await until("Mac-side change reflected") { client.polishPreferences == saved }
        print("PASS Mac-side changes reflected on phone")

        // End-to-end encrypted text.deliver / text.delivered (focus lost -> refill -> refill & send).
        try require(client.resendSupported, "New Mac must advertise resendTextFeature")
        var deliveredReplies: [LinkMessage] = []
        client.onTextDelivered = { deliveredReplies.append($0) }

        simulatedFocusAvailable = false
        let seq1 = client.deliverText("焦点丢失保留的完整文本", sendReturn: false)
        try require(seq1 != nil, "First resend must transmit")
        try await until("focus-lost rejection received") { deliveredReplies.count == 1 && !client.resendPending }
        try require(deliveredReplies[0].seq == seq1 && deliveredReplies[0].pasted == false
                    && deliveredReplies[0].code == "focus_lost" && deliveredReplies[0].copied == true,
                    "Focus-lost resend rejection preserves code and copied flag")
        print("PASS encrypted text.deliver focus_lost rejection keeps text on phone")

        simulatedFocusAvailable = true
        let seq2 = client.deliverText("焦点丢失保留的完整文本", sendReturn: false)
        try require(seq2 != nil, "Refill after focus returns must transmit")
        try await until("refill applied received") { deliveredReplies.count == 2 && !client.resendPending }
        try require(deliveredReplies[1].seq == seq2 && deliveredReplies[1].pasted == true
                    && deliveredReplies[1].action == "type" && deliveredReplies[1].target == "Craft",
                    "Refill succeeded over encrypted link")

        let seq3 = client.deliverText("回到输入框重填并发送", sendReturn: true)
        try require(seq3 != nil, "Refill & Send must transmit")
        try await until("refill & send applied received") { deliveredReplies.count == 3 && !client.resendPending }
        try require(deliveredReplies[2].seq == seq3 && deliveredReplies[2].pasted == true
                    && deliveredReplies[2].action == "type_and_return" && deliveredReplies[2].target == "Craft",
                    "Refill & Send succeeded over encrypted link")
        print("PASS encrypted text.deliver refill and refill-and-send round-trip")

        // P1-2 & P1-3: Timeout clears resendPending (no gesture deadlock), late pasted=true reply is still delivered,
        // and retrying with the same seq hits Mac idempotency cache without double execution.
        client.resendTimeoutOverride = 0.25
        simulatedDelayReplySeconds = 0.45
        let executedBeforeLate = executedDeliveries
        let seq4 = client.deliverText("超时后迟到回包测试", sendReturn: false)
        try require(seq4 != nil, "Delayed resend must transmit")
        try await until("timeout unlocks resendPending") { deliveredReplies.count == 4 && !client.resendPending }
        try require(deliveredReplies[3].seq == seq4 && deliveredReplies[3].code == "timeout" && deliveredReplies[3].pasted == false,
                    "Timeout must unlock LinkClient.resendPending and report timeout code")
        try await until("late pasted=true reply reconciled") { deliveredReplies.count == 5 }
        try require(deliveredReplies[4].seq == seq4 && deliveredReplies[4].pasted == true && deliveredReplies[4].status == "applied",
                    "Late pasted=true reply after timeout must still be delivered to SessionModel")
        try require(executedDeliveries == executedBeforeLate + 1, "Delayed delivery executed exactly once")

        // Idempotent retry reusing seq4 replays cached confirmation without typing a second time.
        client.resendTimeoutOverride = nil
        simulatedDelayReplySeconds = 0
        let seq4Retry = client.deliverText("超时后迟到回包测试", sendReturn: false, seq: seq4)
        try require(seq4Retry == seq4, "Retry must reuse explicit seq")
        try await until("idempotent replay received") { deliveredReplies.count == 6 && !client.resendPending }
        try require(deliveredReplies[5].seq == seq4 && deliveredReplies[5].pasted == true,
                    "Idempotent replay returns cached applied confirmation")
        try require(executedDeliveries == executedBeforeLate + 1, "Idempotent retry must NEVER double-type on Mac")

        // N1: Same seq with different text or different action must NOT hit old cache and MUST execute on Mac.
        let seq4DiffText = client.deliverText("同序号但内容不同必须真正输入", sendReturn: false, seq: seq4)
        try require(seq4DiffText == seq4, "Explicit seq accepted for different text")
        try await until("different-text delivery applied") { deliveredReplies.count == 7 && !client.resendPending }
        try require(deliveredReplies[6].pasted == true && executedDeliveries == executedBeforeLate + 2,
                    "Same seq with different text must execute fresh delivery instead of replaying cache")

        let seq4DiffAction = client.deliverText("超时后迟到回包测试", sendReturn: true, seq: seq4)
        try require(seq4DiffAction == seq4, "Explicit seq accepted for action switch")
        try await until("different-action delivery applied") { deliveredReplies.count == 8 && !client.resendPending }
        try require(deliveredReplies[7].action == "type_and_return" && executedDeliveries == executedBeforeLate + 3,
                    "Same seq with switched action (type -> type_and_return) must execute fresh delivery")
        print("PASS resend timeout unlocks pending lock, late confirmation reconciles, and cache validates (device, seq, action, textHash)")

        // P2-11: Oversized held text is rejected locally before framing.
        let oversized = String(repeating: "a", count: IMicLink.maxDeliverTextBytes + 1)
        try require(client.deliverText(oversized, sendReturn: false) == nil, "Oversized text.deliver must be blocked locally")

        server.send(.settings(features: IMicLink.polishPreferencesFeature | IMicLink.polishOutputFeature, polish: saved))
        try await until("legacy Mac gated") { !client.polishPreferencesSupported && !client.resendSupported }
        try require(!client.updatePolishPreferences(creative), "New preset was sent to a legacy Mac")
        try require(client.deliverText("legacy blocked", sendReturn: false) == nil, "text.deliver must be gated for legacy Mac")
        try require(requests == 2 && deliverRequests.count == 7, "Unsupported commands reached server")
        print("PASS older Mac cannot receive unsupported new presets or text.deliver")

        // N1: Simulated iPhone app restart gets fresh high-entropy initial seq and never collides with prior cache.
        let restartedClient = LinkClient()
        var restartedReplies: [LinkMessage] = []
        restartedClient.onTextDelivered = { restartedReplies.append($0) }
        restartedClient.start()
        try await until("restarted client authenticated") { restartedClient.phase.isReady && restartedClient.resendSupported }
        let executedBeforeRestart = executedDeliveries
        let restartSeq = restartedClient.deliverText("iPhone 重启后的新保留文本", sendReturn: false)
        try require(restartSeq != nil && restartSeq != seq1 && restartSeq != seq4,
                    "Restarted iPhone client must start from high-entropy seq instead of reusing old seq")
        try await until("restarted client delivery applied") { restartedReplies.count == 1 && !restartedClient.resendPending }
        try require(restartedReplies[0].pasted == true && executedDeliveries == executedBeforeRestart + 1,
                    "Restarted iPhone resend must execute freshly on Mac without stale cache collision")
        print("PASS restarted iPhone uses high-entropy seq and executes fresh delivery without cache collision")
    } catch {
        fputs("FAIL \(error)\n", stderr)
        result = 1
    }
    let exitCode = result
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { exit(exitCode) }
}
dispatchMain()
