import Foundation
import XCTest

private final class RecognitionTransport: ASRMessageTransport {
    private var receiver: ((Result<Data, Error>) -> Void)?
    private(set) var taskID = ""
    var deferSend = false
    private var pendingSends: [() -> Void] = []
    private(set) var sentEvents: [String] = []
    private(set) var sentAudioChunks: [Data] = []
    private(set) var runTasks: [[String: Any]] = []
    private(set) var resumeOnMainThread: [Bool] = []
    private(set) var sendOnMainThread: [Bool] = []
    private(set) var receiveOnMainThread: [Bool] = []
    func resume() { resumeOnMainThread.append(Thread.isMainThread) }
    func send(_ message: ASRWireMessage, completion: @escaping (Error?) -> Void) {
        sendOnMainThread.append(Thread.isMainThread)
        switch message {
        case .text(let text):
            if let data = text.data(using: .utf8),
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let header = object["header"] as? [String: Any] {
                if let id = header["task_id"] as? String { taskID = id }
                if let action = header["action"] as? String { sentEvents.append(action) }
                if header["action"] as? String == "run-task", let payload = object["payload"] as? [String: Any] { runTasks.append(payload) }
            }
        case .audio(let pcm):
            sentEvents.append("audio:\(pcm.count)")
            sentAudioChunks.append(pcm)
        }
        if deferSend {
            pendingSends.append { completion(nil) }
        } else {
            completion(nil)
        }
    }
    func flushNextSend() {
        guard !pendingSends.isEmpty else { return }
        let next = pendingSends.removeFirst()
        next()
    }
    func receive(completion: @escaping (Result<Data, Error>) -> Void) {
        receiveOnMainThread.append(Thread.isMainThread)
        receiver = completion
    }
    // Retain a queued receive so cancellation is exercised against an in-flight callback.
    func cancel() {}
    func event(_ event: String, sentence: [String: Any]? = nil, task: String? = nil) throws {
        var object: [String: Any] = ["header": ["task_id": task ?? taskID, "event": event]]
        if let sentence { object["payload"] = ["output": ["sentence": sentence]] }
        let data = try JSONSerialization.data(withJSONObject: object)
        let callback = receiver
        receiver = nil
        callback?(.success(data))
    }
    func fail(_ error: Error) { let callback = receiver; receiver = nil; callback?(.failure(error)) }
    func serviceFailure(_ code: String) throws {
        let value: [String: Any] = ["header": ["task_id": taskID, "event": "task-failed", "error_code": code,
            "error_message": "sensitive service detail must not reach UI"]]
        let callback = receiver; receiver = nil
        callback?(.success(try JSONSerialization.data(withJSONObject: value)))
    }
    func sentence(_ id: Int, _ text: String, ended: Bool, heartbeat: Bool = false, task: String? = nil) throws {
        try event("result-generated", sentence: ["sentence_id": id, "text": text, "sentence_end": ended, "heartbeat": heartbeat], task: task)
    }
}

final class ASRStreamingTests: XCTestCase {
    private var workQueue: DispatchQueue!
    private var transport: RecognitionTransport!
    private var recognizer: BailianASR!
    private var confirmed: [String] = []
    private var previews: [String] = []
    private var finals: [String] = []
    private var failures: [String] = []

    override func setUpWithError() throws {
        workQueue = DispatchQueue(label: "test.asr.\(UUID().uuidString)")
        transport = RecognitionTransport()
        recognizer = BailianASR(workQueue: workQueue, transportFactory: { [transport = transport!] _ in transport })
        recognizer.previewEnabled = true
        recognizer.onConfirmed = { [weak self] in self?.confirmed.append($0) }
        recognizer.onPreview = { [weak self] in self?.previews.append($0) }
        recognizer.onFinal = { [weak self] text, _ in self?.finals.append(text) }
        recognizer.onError = { [weak self] in self?.failures.append($0) }
        recognizer.start(key: "sk-isolated-test", endpoint: "wss://dashscope.aliyuncs.com/api-ws/v1/inference", model: ASRConfiguration.model)
        settle()
        try event("task-started")
        guard failures.isEmpty else {
            throw NSError(domain: "ASRStreamingFixture", code: 1, userInfo: [NSLocalizedDescriptionKey: failures.joined(separator: "; ")])
        }
    }
    override func tearDown() {
        recognizer.cancel()
        settle()
        recognizer = nil
        transport = nil
    }
    /// Drains chained work-queue hops (send completion -> pump -> next send) and
    /// then delivers public callbacks that are expected on the main thread.
    private func settle(rounds: Int = 20) {
        guard workQueue != nil else { return }
        for _ in 0..<rounds { workQueue.sync {} }
        let flushed = expectation(description: "Pending public callbacks delivered")
        DispatchQueue.main.async { flushed.fulfill() }
        wait(for: [flushed], timeout: 2)
    }
    private func sentence(_ id: Int, _ text: String, ended: Bool, heartbeat: Bool = false, task: String? = nil) throws {
        try transport.sentence(id, text, ended: ended, heartbeat: heartbeat, task: task)
        settle()
    }
    private func event(_ event: String, sentence: [String: Any]? = nil, task: String? = nil) throws {
        try transport.event(event, sentence: sentence, task: task)
        settle()
    }
    private func finish() throws {
        recognizer.end()
        settle()
        try event("task-finished")
    }

    func testTransportFailuresCarryActionableReasonsWithoutServiceBody() throws {
        var issue: CloudFailure?
        recognizer.onFailure = { issue = $0 }
        transport.fail(NSError(domain: "iMic.ASR.HTTP", code: 401))
        settle()
        XCTAssertEqual(issue, .key)
        XCTAssertEqual(failures, [BailianIssue.invalidKey.message])
        XCTAssertTrue(finals.isEmpty)
    }
    func testNetworkFailureIsRetryableWithoutRetainingAudio() throws {
        var issue: CloudFailure?
        recognizer.onFailure = { issue = $0 }
        transport.fail(URLError(.notConnectedToInternet))
        settle()
        XCTAssertEqual(issue, .network)
        XCTAssertEqual(failures, [BailianIssue.network.message])
        XCTAssertTrue(finals.isEmpty)
    }
    func testRegionOrModelFailureOffersAddressCheckAndRedactsBody() throws {
        var issue: CloudFailure?
        recognizer.onFailure = { issue = $0 }
        try transport.serviceFailure("ModelNotFound")
        settle()
        XCTAssertEqual(issue, .bailian(.permission))
        XCTAssertFalse(failures.joined().contains("sensitive"))
    }
    func testRuntimeCodesShareOnboardingMessages() throws {
        // Each test fixture owns an injected transport; these never open a socket.
        for (code, expected) in [("Arrearage", BailianIssue.billing), ("AccessDenied.IPRestriction", .ip),
                                 ("Model.AccessDenied", .permission), ("AllocationQuota.FreeTierOnly", .billing),
                                 ("Workspace.AccessDenied", .workspace)] {
            let fake = RecognitionTransport()
            let asr = BailianASR(workQueue: workQueue, transportFactory: { _ in fake })
            var reason = ""
            asr.onError = { reason = $0 }
            asr.start(key: "sk-isolated-test", endpoint: ASRConfiguration.defaultEndpoint, model: ASRConfiguration.model)
            settle()
            try fake.serviceFailure(code)
            settle()
            XCTAssertEqual(reason, expected.message)
        }
    }
    func testUnsafeRecognitionEndpointsNeverCreateTransport() {
        for endpoint in ["wss://evil.example/api-ws/v1/inference", "wss://token-plan.cn-beijing.maas.aliyuncs.com/api-ws/v1/inference", "wss://dashscope.aliyuncs.com:444/api-ws/v1/inference", "wss://user@dashscope.aliyuncs.com/api-ws/v1/inference"] {
            let asr = BailianASR(workQueue: workQueue, transportFactory: { _ in XCTFail("Must not send Key to unsafe host"); return RecognitionTransport() })
            asr.start(key: "sk-isolated-test", endpoint: endpoint, model: ASRConfiguration.model)
        }
        settle()
    }
    func testInterimCorrectionsStayDisplayOnlyUntilSentenceEnds() throws {
        try sentence(1, "明天上午", ended: false)
        try sentence(1, "明天下午三点开会", ended: false)
        XCTAssertEqual(previews, ["明天上午", "明天下午三点开会"])
        XCTAssertEqual(confirmed, [])
        XCTAssertEqual(finals, [])
        try sentence(1, "明天下午三点开会。", ended: true)
        XCTAssertEqual(confirmed, ["明天下午三点开会。"])
        XCTAssertEqual(finals, [])
        try finish()
        XCTAssertEqual(finals, ["明天下午三点开会。"])
    }
    func testMissingSentenceHoldsLaterCompletionAndFlushesInOrder() throws {
        try sentence(3, "第三句。", ended: true)
        XCTAssertEqual(confirmed, [])
        try sentence(1, "第一句。", ended: true)
        try sentence(3, "迟到临时第三句", ended: false)
        XCTAssertEqual(confirmed, ["第一句。"])
        XCTAssertEqual(previews.last, "第一句。")
        try sentence(2, "第二句。", ended: true)
        try sentence(2, "第二句。", ended: true)
        XCTAssertEqual(confirmed, ["第一句。", "第一句。第二句。第三句。"])
        try finish()
        XCTAssertEqual(finals, ["第一句。第二句。第三句。"])
    }
    func testCompletedCorrectionRebuildsPrefixWithoutReplayingOldInterim() throws {
        try sentence(1, "明天上午，", ended: true)
        try sentence(2, "三点开会。", ended: true)
        try sentence(1, "已经过期的临时文字", ended: false)
        try sentence(1, "明天下午，", ended: true)
        XCTAssertEqual(confirmed, ["明天上午，", "明天上午，三点开会。", "明天下午，三点开会。"])
        XCTAssertEqual(previews.last, "明天下午，三点开会。")
        try finish()
        XCTAssertEqual(finals, ["明天下午，三点开会。"])
    }
    func testOtherTasksAndHeartbeatsNeverReachCurrentTranscript() throws {
        try sentence(1, "别的会话", ended: true, task: "obsolete-task")
        try sentence(1, "心跳内容", ended: true, heartbeat: true)
        try sentence(1, "当前会话。", ended: true)
        XCTAssertEqual(confirmed, ["当前会话。"])
        try finish()
        XCTAssertEqual(finals, ["当前会话。"])
    }
    func testCancellationRejectsQueuedCompletion() throws {
        try sentence(1, "未完成文字", ended: false)
        recognizer.cancel()
        settle()
        XCTAssertNil(recognizer.onFinal)
        try sentence(1, "取消后的迟到句子。", ended: true)
        XCTAssertEqual(previews, ["未完成文字"])
        XCTAssertEqual(confirmed, [])
        XCTAssertEqual(finals, [])
        XCTAssertEqual(failures, [])
    }
    func testCancellationSuppressesResultsAlreadyWaitingOnMain() throws {
        var metrics = 0
        recognizer.onMetrics = { _ in metrics += 1 }
        try transport.sentence(1, "queued", ended: true)
        recognizer.end()
        workQueue.sync {}
        workQueue.sync {}
        XCTAssertEqual(transport.sentEvents.last, "finish-task")
        try transport.event("task-finished")
        workQueue.sync {}
        // The worker has finished, but main has not yielded to any callbacks.
        recognizer.cancel()
        settle()
        XCTAssertTrue(confirmed.isEmpty && previews.isEmpty && finals.isEmpty)
        XCTAssertEqual(metrics, 0)
    }
    func testCancellationSuppressesQueuedServiceFailure() throws {
        var issues = 0
        recognizer.onFailure = { _ in issues += 1 }
        try transport.serviceFailure("ModelNotFound")
        workQueue.sync {}
        recognizer.cancel()
        settle()
        XCTAssertTrue(failures.isEmpty)
        XCTAssertEqual(issues, 0)
    }
    func testOversizedCompletionFailsBeforeAnyTextCanBeCommitted() throws {
        try sentence(1, String(repeating: "字", count: 24_001), ended: true)
        XCTAssertEqual(failures.count, 1)
        XCTAssertEqual(confirmed, [])
        XCTAssertEqual(finals, [])
    }
    func testOddPCMByteCountFailsBeforeUpload() throws {
        recognizer.append(Data([0x01, 0x02, 0x03]))
        settle()
        XCTAssertEqual(failures.count, 1)
        XCTAssertEqual(recognizer.failureCode, "asr_audio")
        XCTAssertTrue(transport.sentAudioChunks.isEmpty)
    }
    func testBlockedMainDoesNotDelayBacklogOrFinish() throws {
        recognizer.append(Data(repeating: 1, count: 37_000))
        recognizer.end()
        // Do not spin the main run loop until the complete upload has drained.
        for _ in 0..<6 { workQueue.sync {} }
        XCTAssertEqual(transport.sentEvents, ["run-task", "audio:16000", "audio:16000", "audio:5000", "finish-task"])
        XCTAssertFalse(transport.sendOnMainThread.contains(true))
        XCTAssertGreaterThan(try XCTUnwrap(recognizer.completionDeadline).timeIntervalSinceNow, 55)
    }
    func testLiveStreamingKeepsLowLatencyChunks() throws {
        let first = Data(repeating: 0x01, count: 3200)
        let second = Data(repeating: 0x02, count: 3200)
        recognizer.append(first)
        settle()
        recognizer.append(second)
        settle()
        XCTAssertEqual(transport.sentAudioChunks.map(\.count), [3200, 3200])
        XCTAssertEqual(transport.sentAudioChunks.reduce(Data(), +), first + second)
    }
    func testBacklogCoalescesIntoCompliantEvenFrames() throws {
        let queuedTransport = RecognitionTransport()
        let asr = BailianASR(workQueue: workQueue, transportFactory: { _ in queuedTransport })
        asr.start(key: "sk-isolated-test", endpoint: ASRConfiguration.defaultEndpoint, model: ASRConfiguration.model)
        settle()
        let sizes = [2, 6, 1002, 640, 3198, 3202, 11950]
        let total = sizes.reduce(0, +)
        XCTAssertEqual(total, 20_000)
        var full = Data(capacity: total)
        for index in 0..<total { full.append(UInt8(index % 256)) }
        var offset = 0
        for size in sizes {
            asr.append(full.subdata(in: offset..<(offset + size)))
            offset += size
        }
        asr.end()
        settle()
        try queuedTransport.event("task-started")
        settle()
        XCTAssertEqual(queuedTransport.sentAudioChunks.map(\.count), [16_000, 4_000])
        XCTAssertTrue(queuedTransport.sentAudioChunks.allSatisfy { $0.count % 2 == 0 && $0.count <= 16_000 })
        XCTAssertEqual(queuedTransport.sentAudioChunks.reduce(Data(), +), full)
        XCTAssertEqual(queuedTransport.sentEvents, ["run-task", "audio:16000", "audio:4000", "finish-task"])
    }
    func testLiveBacklogCoalescesAfterInFlightFrame() throws {
        let liveTransport = RecognitionTransport()
        let asr = BailianASR(workQueue: workQueue, transportFactory: { _ in liveTransport })
        asr.start(key: "sk-isolated-test", endpoint: ASRConfiguration.defaultEndpoint, model: ASRConfiguration.model)
        settle()
        try liveTransport.event("task-started")
        settle()
        liveTransport.deferSend = true
        let first = Data(repeating: 0x11, count: 3200)
        let second = Data(repeating: 0x22, count: 2000)
        let third = Data(repeating: 0x33, count: 2000)
        asr.append(first)
        settle()
        XCTAssertEqual(liveTransport.sentEvents, ["run-task", "audio:3200"])
        asr.append(second)
        asr.append(third)
        settle()
        XCTAssertEqual(liveTransport.sentEvents, ["run-task", "audio:3200"])
        liveTransport.deferSend = false
        liveTransport.flushNextSend()
        settle()
        XCTAssertEqual(liveTransport.sentEvents, ["run-task", "audio:3200", "audio:4000"])
        XCTAssertEqual(liveTransport.sentAudioChunks.reduce(Data(), +), first + second + third)
    }
    func testAppendQueuesAndDrainsAllAudioBeforeFinishTaskIsSent() throws {
        let queuedTransport = RecognitionTransport()
        queuedTransport.deferSend = true
        let asr = BailianASR(workQueue: workQueue, transportFactory: { _ in queuedTransport })
        var finalTranscript: String?
        asr.onFinal = { text, _ in finalTranscript = text }
        asr.start(key: "sk-isolated-test", endpoint: ASRConfiguration.defaultEndpoint, model: ASRConfiguration.model)
        settle()
        // Queue 4,000 bytes (> 3,200 chunk size) before run-task finishes and before task-started arrives.
        let pcm1 = Data(repeating: 0x11, count: 2000)
        let pcm2 = Data(repeating: 0x22, count: 2000)
        asr.append(pcm1)
        asr.append(pcm2)
        asr.end()
        settle()
        XCTAssertEqual(queuedTransport.sentEvents, ["run-task"])
        queuedTransport.flushNextSend() // Finish run-task send; still waiting for task-started.
        settle()
        XCTAssertEqual(queuedTransport.sentEvents, ["run-task"])
        try queuedTransport.event("task-started")
        settle()
        // Backlog is coalesced into one compliant 500ms-bound frame; finish-task must wait.
        XCTAssertEqual(queuedTransport.sentEvents, ["run-task", "audio:4000"])
        queuedTransport.flushNextSend()
        settle()
        // Now that the audio queue is drained, finish-task is sent.
        XCTAssertEqual(queuedTransport.sentEvents, ["run-task", "audio:4000", "finish-task"])
        XCTAssertEqual(queuedTransport.sentAudioChunks.reduce(Data(), +), pcm1 + pcm2)
        queuedTransport.flushNextSend()
        settle()
        try queuedTransport.sentence(1, "完整排队上传。", ended: true)
        settle()
        try queuedTransport.event("task-finished")
        settle()
        XCTAssertEqual(finalTranscript, "完整排队上传。")
    }
    func testAudioPipelineStaysOffMainThreadAndCallbacksReturnToMain() throws {
        XCTAssertFalse(transport.resumeOnMainThread.isEmpty)
        XCTAssertFalse(transport.sendOnMainThread.isEmpty)
        XCTAssertFalse(transport.receiveOnMainThread.isEmpty)
        XCTAssertFalse(transport.resumeOnMainThread.contains(true))
        XCTAssertFalse(transport.sendOnMainThread.contains(true))
        XCTAssertFalse(transport.receiveOnMainThread.contains(true))
        var callbackOnMain: [Bool] = []
        recognizer.onPreview = { _ in callbackOnMain.append(Thread.isMainThread) }
        recognizer.onConfirmed = { _ in callbackOnMain.append(Thread.isMainThread) }
        recognizer.onFinal = { _, _ in callbackOnMain.append(Thread.isMainThread) }
        try sentence(1, "实时预览", ended: false)
        try sentence(1, "实时预览完成。", ended: true)
        try finish()
        XCTAssertEqual(callbackOnMain.count, 4)
        XCTAssertTrue(callbackOnMain.allSatisfy { $0 })
    }
    func testTaskFinishedRejectsDiscontiguousSentenceGap() throws {
        try sentence(1, "第一句。", ended: true)
        try sentence(3, "第三句。", ended: true)
        XCTAssertEqual(confirmed, ["第一句。"])
        try finish()
        XCTAssertEqual(finals, [])
        XCTAssertEqual(failures.count, 1)
        XCTAssertEqual(recognizer.failureCode, "asr_early")
        XCTAssertNil(recognizer.onPartial)
        XCTAssertNil(recognizer.onFinal)
        XCTAssertNil(recognizer.onError)

        // Also reject when sentence_id=1 is missing (e.g. only sentence_id=2 arrived).
        let secondTransport = RecognitionTransport()
        let secondASR = BailianASR(workQueue: workQueue, transportFactory: { _ in secondTransport })
        var secondErrors: [String] = []
        secondASR.onError = { secondErrors.append($0) }
        secondASR.start(key: "sk-isolated-test", endpoint: ASRConfiguration.defaultEndpoint, model: ASRConfiguration.model)
        settle()
        try secondTransport.event("task-started")
        settle()
        try secondTransport.sentence(2, "缺了第一句。", ended: true)
        settle()
        secondASR.end()
        settle()
        try secondTransport.event("task-finished")
        settle()
        XCTAssertEqual(secondErrors.count, 1)
        XCTAssertEqual(secondASR.failureCode, "asr_early")
        XCTAssertNil(secondASR.onError)
    }

    // MARK: - 自定义词库

    private func makeRecognizer(vocabulary: [String: Int]) -> (RecognitionTransport, BailianASR) {
        let transport = RecognitionTransport()
        let asr = BailianASR(workQueue: workQueue, transportFactory: { _ in transport })
        asr.start(key: "sk-isolated-test", endpoint: ASRConfiguration.defaultEndpoint, model: ASRConfiguration.model, vocabulary: vocabulary)
        settle()
        return (transport, asr)
    }

    func testEmptyVocabularyKeepsRunTaskUnchanged() throws {
        let parameters = try XCTUnwrap(transport.runTasks.first?["parameters"] as? [String: Any])
        XCTAssertEqual(Set(parameters.keys), ["format", "sample_rate", "intermediate_result_enabled", "vad_model", "heartbeat"])
        XCTAssertEqual(parameters["intermediate_result_enabled"] as? Bool, true)
        XCTAssertNil(parameters["vocabulary"])
        XCTAssertEqual((transport.runTasks.first?["input"] as? [String: Any])?.isEmpty, true)
        let (other, _) = makeRecognizer(vocabulary: [:])
        XCTAssertNil((other.runTasks.first?["parameters"] as? [String: Any])?["vocabulary"])
    }

    func testVocabularyIsSentAsInstantHotwords() throws {
        let (other, _) = makeRecognizer(vocabulary: ["VoxChord": 4, "祺元": 5])
        let parameters = try XCTUnwrap(other.runTasks.first?["parameters"] as? [String: Any])
        XCTAssertEqual(parameters["vocabulary"] as? [String: Int], ["VoxChord": 4, "祺元": 5])
        XCTAssertEqual(parameters["format"] as? String, "pcm")
    }

    func testRejectedVocabularyRetriesOnceWithoutItAndKeepsAudio() throws {
        let (other, asr) = makeRecognizer(vocabulary: ["VoxChord": 4])
        var errors: [String] = [], finals: [String] = [], rejected = 0
        asr.onError = { errors.append($0) }
        asr.onFinal = { text, _ in finals.append(text) }
        asr.onVocabularyRejected = { rejected += 1 }
        let firstTask = other.taskID
        asr.append(Data(repeating: 1, count: 3200))
        settle()
        try other.serviceFailure("InvalidParameter")
        settle()
        XCTAssertTrue(errors.isEmpty, "词库被拒时不应直接报错")
        XCTAssertEqual(other.runTasks.count, 2)
        XCTAssertNotEqual(other.taskID, firstTask)
        XCTAssertNil((other.runTasks[1]["parameters"] as? [String: Any])?["vocabulary"])
        XCTAssertFalse(other.sentEvents.contains { $0.hasPrefix("audio:") }, "开始前不上传音频")
        // 旧任务迟到的事件被忽略。
        try other.event("task-started", task: firstTask)
        settle()
        XCTAssertEqual(rejected, 0)
        try other.event("task-started")
        settle()
        XCTAssertEqual(rejected, 1)
        XCTAssertEqual(other.sentAudioChunks.first?.count, 3200, "排队的音频在重试后完整上传")
        try other.sentence(1, "VoxChord。", ended: true)
        settle()
        asr.end()
        settle()
        try other.event("task-finished")
        settle()
        XCTAssertEqual(finals, ["VoxChord。"])
        XCTAssertTrue(errors.isEmpty)
    }

    func testRetryWithoutVocabularyHappensOnlyOnce() throws {
        let (other, asr) = makeRecognizer(vocabulary: ["VoxChord": 4])
        var errors: [String] = []
        asr.onError = { errors.append($0) }
        try other.serviceFailure("InvalidParameter")
        settle()
        try other.serviceFailure("InvalidParameter")
        settle()
        XCTAssertEqual(other.runTasks.count, 2)
        XCTAssertEqual(errors.count, 1)
    }

    func testFailureWithoutVocabularyDoesNotRetry() throws {
        let (other, asr) = makeRecognizer(vocabulary: [:])
        var errors: [String] = []
        asr.onError = { errors.append($0) }
        try other.serviceFailure("InvalidApiKey")
        settle()
        XCTAssertEqual(other.runTasks.count, 1)
        XCTAssertEqual(errors.count, 1)
    }

    func testFailureAfterStartWithVocabularyDoesNotRetry() throws {
        let (other, asr) = makeRecognizer(vocabulary: ["VoxChord": 4])
        var errors: [String] = []
        asr.onError = { errors.append($0) }
        try other.event("task-started")
        settle()
        try other.serviceFailure("InternalError")
        settle()
        XCTAssertEqual(other.runTasks.count, 1)
        XCTAssertEqual(errors.count, 1)
    }

    // MARK: - 诊断日志格式与代际保护

    func testDiagnosticErrorFormattingIncludesContextAndRedactsSecrets() {
        let underlying = NSError(domain: NSPOSIXErrorDomain, code: 57, userInfo: nil)
        let error = NSError(
            domain: NSURLErrorDomain,
            code: NSURLErrorNetworkConnectionLost,
            userInfo: [
                NSLocalizedDescriptionKey: "Socket closed for Bearer sk-secret-token-12345\nnext line",
                NSUnderlyingErrorKey: underlying
            ]
        )
        let snapshot = ASRTransportSnapshot(
            httpStatus: 101,
            closeCode: 1006,
            closeReason: "upstream drop sk-leaked-key",
            taskState: "completed",
            didOpen: true,
            negotiatedProtocol: nil
        )
        let formatted = ASRDiagnostics.formatError(
            error,
            phase: "audio_send",
            payloadBytes: 3200,
            snapshot: snapshot,
            state: "ready=true ended=false finishSent=false sending=false queued=53760 total=56960"
        )
        XCTAssertTrue(formatted.contains("phase=audio_send"))
        XCTAssertTrue(formatted.contains("bytes=3200"))
        XCTAssertTrue(formatted.contains("domain=NSURLErrorDomain"))
        XCTAssertTrue(formatted.contains("code=-1005"))
        XCTAssertTrue(formatted.contains("underlying=NSPOSIXErrorDomain:57"))
        XCTAssertTrue(formatted.contains("http=101"))
        XCTAssertTrue(formatted.contains("close_code=1006"))
        XCTAssertTrue(formatted.contains("task_state=completed"))
        XCTAssertTrue(formatted.contains("opened=true"))
        XCTAssertFalse(formatted.contains("sk-secret-token-12345"))
        XCTAssertFalse(formatted.contains("sk-leaked-key"))
        XCTAssertFalse(formatted.contains("\n"))

        let closeLine = ASRDiagnostics.formatClose(
            code: 1008,
            reason: "policy violation\r\nBearer sk-another-secret",
            state: "ready=true queued=3200"
        )
        XCTAssertTrue(closeLine.contains("socket close code=1008"))
        XCTAssertFalse(closeLine.contains("sk-another-secret"))
        XCTAssertFalse(closeLine.contains("\n"))
    }

    func testAudioSendFailureSetsAsrUploadCodeAndReportsError() throws {
        final class FailingAudioTransport: ASRMessageTransport {
            private var receiver: ((Result<Data, Error>) -> Void)?
            private(set) var taskID = ""
            var diagnosticsSnapshot = ASRTransportSnapshot(
                httpStatus: 101,
                closeCode: 1006,
                closeReason: "abnormal closure",
                taskState: "completed",
                didOpen: true
            )
            var onClose: ((Int, String?) -> Void)?
            func resume() {}
            func send(_ message: ASRWireMessage, completion: @escaping (Error?) -> Void) {
                switch message {
                case .text(let text):
                    if let data = text.data(using: .utf8),
                       let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let header = obj["header"] as? [String: Any],
                       let id = header["task_id"] as? String {
                        taskID = id
                    }
                    completion(nil)
                case .audio:
                    onClose?(1006, "abnormal closure")
                    completion(NSError(domain: NSPOSIXErrorDomain, code: 57, userInfo: [NSLocalizedDescriptionKey: "Socket is not connected"]))
                }
            }
            func receive(completion: @escaping (Result<Data, Error>) -> Void) { receiver = completion }
            func cancel() {}
            func emitTaskStarted() throws {
                let obj: [String: Any] = ["header": ["task_id": taskID, "event": "task-started"]]
                let data = try JSONSerialization.data(withJSONObject: obj)
                let cb = receiver; receiver = nil
                cb?(.success(data))
            }
        }

        let failing = FailingAudioTransport()
        let asr = BailianASR(workQueue: workQueue, transportFactory: { _ in failing })
        var receivedErrors: [String] = []
        asr.onError = { receivedErrors.append($0) }
        asr.start(key: "sk-isolated-test", endpoint: ASRConfiguration.defaultEndpoint, model: ASRConfiguration.model)
        settle()
        asr.append(Data(repeating: 0x01, count: 3200))
        settle()
        try failing.emitTaskStarted()
        settle()
        XCTAssertEqual(receivedErrors.count, 1)
        XCTAssertEqual(asr.failureCode, "asr_upload")
    }
}

let suite = XCTestSuite(forTestCaseClass: ASRStreamingTests.self)
suite.run()
guard let result = suite.testRun, result.executionCount > 0 else { fatalError("未发现识别流行为测试") }
exit(result.totalFailureCount == 0 ? 0 : 1)
