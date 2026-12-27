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
    func resume() {}
    func send(_ message: ASRWireMessage, completion: @escaping (Error?) -> Void) {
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
    func receive(completion: @escaping (Result<Data, Error>) -> Void) { receiver = completion }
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
    private var transport: RecognitionTransport!
    private var recognizer: BailianASR!
    private var confirmed: [String] = []
    private var previews: [String] = []
    private var finals: [String] = []
    private var failures: [String] = []

    override func setUpWithError() throws {
        transport = RecognitionTransport()
        recognizer = BailianASR(transportFactory: { [transport = transport!] _ in transport })
        recognizer.previewEnabled = true
        recognizer.onConfirmed = { [weak self] in self?.confirmed.append($0) }
        recognizer.onPreview = { [weak self] in self?.previews.append($0) }
        recognizer.onFinal = { [weak self] text, _ in self?.finals.append(text) }
        recognizer.onError = { [weak self] in self?.failures.append($0) }
        recognizer.start(key: "sk-isolated-test", endpoint: "wss://dashscope.aliyuncs.com/api-ws/v1/inference", model: ASRConfiguration.model)
        try transport.event("task-started")
        guard failures.isEmpty else {
            throw NSError(domain: "ASRStreamingFixture", code: 1, userInfo: [NSLocalizedDescriptionKey: failures.joined(separator: "; ")])
        }
    }
    override func tearDown() { recognizer.cancel() }
    private func finish() throws {
        recognizer.end()
        try transport.event("task-finished")
    }

    func testTransportFailuresCarryActionableReasonsWithoutServiceBody() throws {
        var issue: CloudFailure?
        recognizer.onFailure = { issue = $0 }
        transport.fail(NSError(domain: "iMic.ASR.HTTP", code: 401))
        XCTAssertEqual(issue, .key)
        XCTAssertEqual(failures, [BailianIssue.invalidKey.message])
        XCTAssertTrue(finals.isEmpty)
    }
    func testNetworkFailureIsRetryableWithoutRetainingAudio() throws {
        var issue: CloudFailure?
        recognizer.onFailure = { issue = $0 }
        transport.fail(URLError(.notConnectedToInternet))
        XCTAssertEqual(issue, .network)
        XCTAssertEqual(failures, [BailianIssue.network.message])
        XCTAssertTrue(finals.isEmpty)
    }
    func testRegionOrModelFailureOffersAddressCheckAndRedactsBody() throws {
        var issue: CloudFailure?
        recognizer.onFailure = { issue = $0 }
        try transport.serviceFailure("ModelNotFound")
        XCTAssertEqual(issue, .bailian(.permission))
        XCTAssertFalse(failures.joined().contains("sensitive"))
    }
    func testRuntimeCodesShareOnboardingMessages() throws {
        // Each test fixture owns an injected transport; these never open a socket.
        for (code, expected) in [("Arrearage", BailianIssue.billing), ("AccessDenied.IPRestriction", .ip),
                                 ("Model.AccessDenied", .permission), ("AllocationQuota.FreeTierOnly", .billing),
                                 ("Workspace.AccessDenied", .workspace)] {
            let fake = RecognitionTransport()
            let asr = BailianASR(transportFactory: { _ in fake })
            var reason = ""
            asr.onError = { reason = $0 }
            asr.start(key: "sk-isolated-test", endpoint: ASRConfiguration.defaultEndpoint, model: ASRConfiguration.model)
            try fake.serviceFailure(code)
            XCTAssertEqual(reason, expected.message)
        }
    }
    func testUnsafeRecognitionEndpointsNeverCreateTransport() {
        for endpoint in ["wss://evil.example/api-ws/v1/inference", "wss://token-plan.cn-beijing.maas.aliyuncs.com/api-ws/v1/inference", "wss://dashscope.aliyuncs.com:444/api-ws/v1/inference", "wss://user@dashscope.aliyuncs.com/api-ws/v1/inference"] {
            let asr = BailianASR(transportFactory: { _ in XCTFail("Must not send Key to unsafe host"); return RecognitionTransport() })
            asr.start(key: "sk-isolated-test", endpoint: endpoint, model: ASRConfiguration.model)
        }
    }
    func testInterimCorrectionsStayDisplayOnlyUntilSentenceEnds() throws {
        try transport.sentence(1, "明天上午", ended: false)
        try transport.sentence(1, "明天下午三点开会", ended: false)
        XCTAssertEqual(previews, ["明天上午", "明天下午三点开会"])
        XCTAssertEqual(confirmed, [])
        XCTAssertEqual(finals, [])
        try transport.sentence(1, "明天下午三点开会。", ended: true)
        XCTAssertEqual(confirmed, ["明天下午三点开会。"])
        XCTAssertEqual(finals, [])
        try finish()
        XCTAssertEqual(finals, ["明天下午三点开会。"])
    }
    func testMissingSentenceHoldsLaterCompletionAndFlushesInOrder() throws {
        try transport.sentence(3, "第三句。", ended: true)
        XCTAssertEqual(confirmed, [])
        try transport.sentence(1, "第一句。", ended: true)
        try transport.sentence(3, "迟到临时第三句", ended: false)
        XCTAssertEqual(confirmed, ["第一句。"])
        XCTAssertEqual(previews.last, "第一句。")
        try transport.sentence(2, "第二句。", ended: true)
        try transport.sentence(2, "第二句。", ended: true)
        XCTAssertEqual(confirmed, ["第一句。", "第一句。第二句。第三句。"])
        try finish()
        XCTAssertEqual(finals, ["第一句。第二句。第三句。"])
    }
    func testCompletedCorrectionRebuildsPrefixWithoutReplayingOldInterim() throws {
        try transport.sentence(1, "明天上午，", ended: true)
        try transport.sentence(2, "三点开会。", ended: true)
        try transport.sentence(1, "已经过期的临时文字", ended: false)
        try transport.sentence(1, "明天下午，", ended: true)
        XCTAssertEqual(confirmed, ["明天上午，", "明天上午，三点开会。", "明天下午，三点开会。"])
        XCTAssertEqual(previews.last, "明天下午，三点开会。")
        try finish()
        XCTAssertEqual(finals, ["明天下午，三点开会。"])
    }
    func testOtherTasksAndHeartbeatsNeverReachCurrentTranscript() throws {
        try transport.sentence(1, "别的会话", ended: true, task: "obsolete-task")
        try transport.sentence(1, "心跳内容", ended: true, heartbeat: true)
        try transport.sentence(1, "当前会话。", ended: true)
        XCTAssertEqual(confirmed, ["当前会话。"])
        try finish()
        XCTAssertEqual(finals, ["当前会话。"])
    }
    func testCancellationRejectsQueuedCompletion() throws {
        try transport.sentence(1, "未完成文字", ended: false)
        recognizer.cancel()
        try transport.sentence(1, "取消后的迟到句子。", ended: true)
        XCTAssertEqual(previews, ["未完成文字"])
        XCTAssertEqual(confirmed, [])
        XCTAssertEqual(finals, [])
        XCTAssertEqual(failures, [])
    }
    func testOversizedCompletionFailsBeforeAnyTextCanBeCommitted() throws {
        try transport.sentence(1, String(repeating: "字", count: 24_001), ended: true)
        XCTAssertEqual(failures.count, 1)
        XCTAssertEqual(confirmed, [])
        XCTAssertEqual(finals, [])
    }
    func testAppendQueuesAndDrainsAllAudioBeforeFinishTaskIsSent() throws {
        let queuedTransport = RecognitionTransport()
        queuedTransport.deferSend = true
        let asr = BailianASR(transportFactory: { _ in queuedTransport })
        var finalTranscript: String?
        asr.onFinal = { text, _ in finalTranscript = text }
        asr.start(key: "sk-isolated-test", endpoint: ASRConfiguration.defaultEndpoint, model: ASRConfiguration.model)
        // Queue 4,000 bytes (> 3,200 chunk size) before run-task finishes and before task-started arrives.
        let pcm1 = Data(repeating: 0x11, count: 2000)
        let pcm2 = Data(repeating: 0x22, count: 2000)
        asr.append(pcm1)
        asr.append(pcm2)
        asr.end()
        XCTAssertEqual(queuedTransport.sentEvents, ["run-task"])
        queuedTransport.flushNextSend() // Finish run-task send; still waiting for task-started.
        XCTAssertEqual(queuedTransport.sentEvents, ["run-task"])
        try queuedTransport.event("task-started")
        // First 3,200-byte chunk is sent immediately upon task-started; finish-task must wait.
        XCTAssertEqual(queuedTransport.sentEvents, ["run-task", "audio:3200"])
        queuedTransport.flushNextSend()
        // Remaining 800-byte chunk is sent next; finish-task still not sent until audio finishes.
        XCTAssertEqual(queuedTransport.sentEvents, ["run-task", "audio:3200", "audio:800"])
        queuedTransport.flushNextSend()
        // Now that the audio queue is drained, finish-task is sent.
        XCTAssertEqual(queuedTransport.sentEvents, ["run-task", "audio:3200", "audio:800", "finish-task"])
        XCTAssertEqual(queuedTransport.sentAudioChunks.reduce(Data(), +), pcm1 + pcm2)
        queuedTransport.flushNextSend()
        try queuedTransport.sentence(1, "完整排队上传。", ended: true)
        try queuedTransport.event("task-finished")
        XCTAssertEqual(finalTranscript, "完整排队上传。")
    }
    func testTaskFinishedRejectsDiscontiguousSentenceGap() throws {
        try transport.sentence(1, "第一句。", ended: true)
        try transport.sentence(3, "第三句。", ended: true)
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
        let secondASR = BailianASR(transportFactory: { _ in secondTransport })
        var secondErrors: [String] = []
        secondASR.onError = { secondErrors.append($0) }
        secondASR.start(key: "sk-isolated-test", endpoint: ASRConfiguration.defaultEndpoint, model: ASRConfiguration.model)
        try secondTransport.event("task-started")
        try secondTransport.sentence(2, "缺了第一句。", ended: true)
        secondASR.end()
        try secondTransport.event("task-finished")
        XCTAssertEqual(secondErrors.count, 1)
        XCTAssertEqual(secondASR.failureCode, "asr_early")
        XCTAssertNil(secondASR.onError)
    }

    // MARK: - 自定义词库

    private func makeRecognizer(vocabulary: [String: Int]) -> (RecognitionTransport, BailianASR) {
        let transport = RecognitionTransport()
        let asr = BailianASR(transportFactory: { _ in transport })
        asr.start(key: "sk-isolated-test", endpoint: ASRConfiguration.defaultEndpoint, model: ASRConfiguration.model, vocabulary: vocabulary)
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
        try other.serviceFailure("InvalidParameter")
        XCTAssertTrue(errors.isEmpty, "词库被拒时不应直接报错")
        XCTAssertEqual(other.runTasks.count, 2)
        XCTAssertNotEqual(other.taskID, firstTask)
        XCTAssertNil((other.runTasks[1]["parameters"] as? [String: Any])?["vocabulary"])
        XCTAssertFalse(other.sentEvents.contains { $0.hasPrefix("audio:") }, "开始前不上传音频")
        // 旧任务迟到的事件被忽略。
        try other.event("task-started", task: firstTask)
        XCTAssertEqual(rejected, 0)
        try other.event("task-started")
        XCTAssertEqual(rejected, 1)
        XCTAssertEqual(other.sentAudioChunks.first?.count, 3200, "排队的音频在重试后完整上传")
        try other.sentence(1, "VoxChord。", ended: true)
        asr.end()
        try other.event("task-finished")
        XCTAssertEqual(finals, ["VoxChord。"])
        XCTAssertTrue(errors.isEmpty)
    }

    func testRetryWithoutVocabularyHappensOnlyOnce() throws {
        let (other, asr) = makeRecognizer(vocabulary: ["VoxChord": 4])
        var errors: [String] = []
        asr.onError = { errors.append($0) }
        try other.serviceFailure("InvalidParameter")
        try other.serviceFailure("InvalidParameter")
        XCTAssertEqual(other.runTasks.count, 2)
        XCTAssertEqual(errors.count, 1)
    }

    func testFailureWithoutVocabularyDoesNotRetry() throws {
        let (other, asr) = makeRecognizer(vocabulary: [:])
        var errors: [String] = []
        asr.onError = { errors.append($0) }
        try other.serviceFailure("InvalidApiKey")
        XCTAssertEqual(other.runTasks.count, 1)
        XCTAssertEqual(errors.count, 1)
    }

    func testFailureAfterStartWithVocabularyDoesNotRetry() throws {
        let (other, asr) = makeRecognizer(vocabulary: ["VoxChord": 4])
        var errors: [String] = []
        asr.onError = { errors.append($0) }
        try other.event("task-started")
        try other.serviceFailure("InternalError")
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
        let asr = BailianASR(transportFactory: { _ in failing })
        var receivedErrors: [String] = []
        asr.onError = { receivedErrors.append($0) }
        asr.start(key: "sk-isolated-test", endpoint: ASRConfiguration.defaultEndpoint, model: ASRConfiguration.model)
        asr.append(Data(repeating: 0x01, count: 3200))
        try failing.emitTaskStarted()
        XCTAssertEqual(receivedErrors.count, 1)
        XCTAssertEqual(asr.failureCode, "asr_upload")
    }
}

let suite = XCTestSuite(forTestCaseClass: ASRStreamingTests.self)
suite.run()
guard let result = suite.testRun, result.executionCount > 0 else { fatalError("未发现识别流行为测试") }
exit(result.totalFailureCount == 0 ? 0 : 1)
