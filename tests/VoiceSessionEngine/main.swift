import AppKit
import Carbon.HIToolbox
import Foundation

// MARK: - Minimal Test Harness

private var totalChecks = 0
private var failedChecks = 0

func expect(_ condition: Bool, _ message: String, file: StaticString = #file, line: UInt = #line) {
    totalChecks += 1
    if condition {
        print("PASS \(message)")
    } else {
        failedChecks += 1
        print("FAIL [\(file):\(line)] \(message)")
    }
}

private func makePCM(samples: Int, amplitude: Int16 = 2500) -> Data {
    var data = Data(capacity: samples * 2)
    for idx in 0..<samples {
        let value: Int16 = (idx % 2 == 0) ? amplitude : -amplitude
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
    return data
}

// MARK: - Deterministic Pipeline Mocks

private final class MockAdapter: VoiceAudioInputAdapter {
    let source: VoiceSource
    var forceStopReasons: [VoiceSessionRejectionReason] = []

    init(_ source: VoiceSource) { self.source = source }

    func forceStop(reason: VoiceSessionRejectionReason) {
        forceStopReasons.append(reason)
    }
}

private final class MockASRSession: VoiceASRSession {
    var previewEnabled = false
    var failureCode = "asr"
    var completionDeadline: Date?
    var onPreview: ((String) -> Void)?
    var onConfirmed: ((String) -> Void)?
    var onFinal: ((String, Double) -> Void)?
    var onFailure: ((CloudFailure) -> Void)?
    var onError: ((String) -> Void)?
    var onVocabularyRejected: (() -> Void)?

    var started = false
    var ended = false
    var cancelled = false
    var appendedBytes = 0
    var receivedHotwords: [String: Int] = [:]

    func start(key: String, endpoint: String, model: String, vocabulary: [String: Int]) {
        started = true
        receivedHotwords = vocabulary
    }

    func append(_ pcm: Data) {
        appendedBytes += pcm.count
    }

    func end() {
        ended = true
    }

    func cancel() {
        cancelled = true
    }
}

private final class MockPolishHandle: VoicePolishHandle {
    var cancelled = false
    func cancel() { cancelled = true }
}

private final class MockPolishEngine: VoicePolishEngine {
    var validationResult: VoicePolishValidation = .valid
    var nextHandle = MockPolishHandle()
    var lastInputText: String?
    var pendingCompletion: ((String?) -> Void)?
    var pendingFailure: ((CloudFailure) -> Void)?
    var autoResponse: String?? = nil

    func validate(_ config: VoicePolishRequestConfig) -> VoicePolishValidation {
        validationResult
    }

    func hardDeadline(for text: String, config: VoicePolishRequestConfig) -> TimeInterval {
        config.hardDeadlineSeconds
    }

    func polish(
        text: String,
        config: VoicePolishRequestConfig,
        onFailure: @escaping (CloudFailure) -> Void,
        completion: @escaping (String?) -> Void
    ) -> VoicePolishHandle? {
        lastInputText = text
        nextHandle = MockPolishHandle()
        pendingFailure = onFailure
        pendingCompletion = completion
        if let auto = autoResponse {
            completion(auto)
        }
        return nextHandle
    }
}

private final class MockVisualEngine: VoicePolishVisualEngine {
    var beginCount = 0
    var prepareCount = 0
    var sweepDeliveredCount = 0
    var finishOutcomes: [(Bool, String, Bool)] = []
    var cancelCount = 0
    var interrupt: (() -> Void)?

    func beginSession() { beginCount += 1 }

    func prepareForDelivery(
        sessionID: Int,
        committedText: String,
        allowed: @escaping () -> Bool,
        interrupted: @escaping () -> Void
    ) {
        prepareCount += 1
        interrupt = interrupted
        _ = allowed()
    }

    func deliverAfterSweep(_ action: @escaping () -> Void) {
        sweepDeliveredCount += 1
        action()
    }

    func finishDelivery(succeeded: Bool, finalText: String, verified: Bool) {
        finishOutcomes.append((succeeded, finalText, verified))
    }

    func cancel() { cancelCount += 1 }
}

private final class MockDeliveryEngine: VoiceInputDeliveryEngine {
    var committedInputText = ""
    var targetAppName: String? = "Notes"
    var targetBundleID: String? = "com.apple.Notes"
    var allowsStreamingPreview = true
    var hasFocusedInput = true

    var capturedSources: [(VoiceSource, Bool)] = []
    var livePreviews: [String] = []
    var discardedWithConfirmed: [String] = []
    var voiceSendCount = 0
    var deliveredFinalTexts: [String] = []
    var nextOutcome = VoiceDeliveryOutcome(
        pasted: true,
        targetAppName: "Notes",
        targetBundleID: "com.apple.Notes",
        failureCode: nil,
        failureMessage: nil,
        copiedToClipboard: nil,
        verified: true
    )
    var deferFinalDelivery = false
    var pendingFinalCompletion: ((VoiceDeliveryOutcome) -> Void)?
    var releaseCount = 0

    func captureTarget(source: VoiceSource, canCaptureTarget: Bool) {
        committedInputText = ""
        capturedSources.append((source, canCaptureTarget))
    }

    func deliverLivePreview(_ text: String) {
        livePreviews.append(text)
        committedInputText = text
    }

    func cancelPendingInputWork() {}

    func discardUnconfirmedInput(confirmedTranscript: String) {
        discardedWithConfirmed.append(confirmedTranscript)
    }

    func deliverVoiceSendReturn(completion: @escaping (Bool, String?) -> Void) {
        voiceSendCount += 1
        completion(true, targetAppName)
    }

    func deliverFinalText(_ text: String, completion: @escaping (VoiceDeliveryOutcome) -> Void) {
        deliveredFinalTexts.append(text)
        if deferFinalDelivery {
            pendingFinalCompletion = completion
        } else {
            completion(nextOutcome)
        }
    }

    func markLiveInputBlocked() {}

    func releaseTarget() {
        releaseCount += 1
    }
}

private final class ManualScheduler {
    var now = Date(timeIntervalSince1970: 1_750_000_000)
    var scheduled: [(TimeInterval, DispatchWorkItem)] = []

    func schedule(delay: TimeInterval, work: DispatchWorkItem) {
        scheduled.append((delay, work))
    }

    func runAll() {
        let items = scheduled
        scheduled.removeAll()
        for (_, item) in items where !item.isCancelled {
            item.perform()
        }
    }
}

private final class EnvBox {
    let coordinator: VoiceSessionCoordinator
    let polishEngine = MockPolishEngine()
    let visualEngine = MockVisualEngine()
    let deliveryEngine = MockDeliveryEngine()
    let historyDir: URL
    let historyStore: TextHistoryStore
    let scheduler = ManualScheduler()
    let keyAdapter = MockAdapter(.voxchordKey)
    let phoneAdapter = MockAdapter(.iphone)
    let macAdapter = MockAdapter(.macBuiltIn)

    var asrs: [MockASRSession] = []
    var phases: [VoiceSessionPhase] = []
    var audioLevels: [(VoiceSource, Double, Int)] = []
    var rejections: [(VoiceSessionRejectionReason, Int?)] = []
    var completions: [VoiceSessionCompletion] = []
    var aborts: [(VoiceSessionToken, VoiceSessionRejectionReason, Bool, String)] = []
    var audioNeeds: [(VoiceSessionToken, Int)] = []

    init(
        apiKey: String = "sk-test-valid-key-12345",
        polishEnabled: Bool = true,
        polishMode: PolishMode = .agent,
        livePreview: Bool = true
    ) {
        historyDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("voxchord-voice-test-\(UUID().uuidString)")
        historyStore = TextHistoryStore(directory: historyDir)
        let config = VoiceSessionConfiguration(
            apiKey: apiKey,
            asrEndpoint: ASRConfiguration.defaultEndpoint,
            asrModel: ASRConfiguration.model,
            recognitionHotwords: ["VoxChord": 4],
            livePreviewEnabled: livePreview,
            voiceSendCommandEnabled: true,
            polish: VoicePolishRequestConfig(
                enabled: polishEnabled,
                provider: .bailian,
                key: "sk-test-polish-key-12345",
                model: "deepseek-v4.1-flash-1214",
                endpoint: PolishProvider.bailian.defaultEndpoint,
                options: PolishOptions(output: .chinese, mode: polishMode, tone: .normal),
                glossary: ["VoxChord"],
                hardDeadlineSeconds: 10
            ),
            previewThrottleInterval: 0.22
        )

        var created: ((MockASRSession) -> Void)?
        coordinator = VoiceSessionCoordinator(
            configProvider: { config },
            asrFactory: {
                let session = MockASRSession()
                created?(session)
                return session
            },
            polishEngine: polishEngine,
            visualEngine: visualEngine,
            deliveryEngine: deliveryEngine,
            historyStoreProvider: { [historyStore] in historyStore },
            nowProvider: { [scheduler] in scheduler.now },
            scheduleAfter: { [scheduler] delay, item in scheduler.schedule(delay: delay, work: item) }
        )
        created = { [weak self] session in self?.asrs.append(session) }

        coordinator.registerAdapter(keyAdapter)
        coordinator.registerAdapter(phoneAdapter)
        coordinator.registerAdapter(macAdapter)
        coordinator.onPhaseChanged = { [weak self] phase, _ in self?.phases.append(phase) }
        coordinator.onAudioLevel = { [weak self] src, level, _, samples in
            self?.audioLevels.append((src, level, samples))
        }
        coordinator.onSourceRejected = { [weak self] reason, ext in
            self?.rejections.append((reason, ext))
        }
        coordinator.onSessionCompleted = { [weak self] summary in
            self?.completions.append(summary)
        }
        coordinator.onSessionAborted = { [weak self] token, reason, notify, recovered in
            self?.aborts.append((token, reason, notify, recovered))
        }
        coordinator.onAudioNeed = { [weak self] token, seq in
            self?.audioNeeds.append((token, seq))
        }
    }

    deinit {
        try? FileManager.default.removeItem(at: historyDir)
    }
}

// MARK: - 1. Strict Arbitration Tests (First-Come Lock + source_busy)

do {
    let env = EnvBox(polishEnabled: true)
    let first = env.coordinator.beginSession(source: .voxchordKey)
    guard case .started(let keyToken) = first else {
        expect(false, "voxchordKey starts when idle")
        exit(1)
    }
    expect(env.coordinator.activeSource == .voxchordKey, "voxchordKey holds active lock")

    // Competing Mac built-in mic must be rejected with source_busy and force-stopped immediately.
    let second = env.coordinator.beginSession(source: .macBuiltIn)
    expect(
        second == .rejected(.sourceBusy(activeSource: .voxchordKey, requestedSource: .macBuiltIn)),
        "macBuiltIn rejected with source_busy while voxchordKey is listening"
    )
    expect(env.macAdapter.forceStopReasons.count == 1 && env.macAdapter.forceStopReasons[0].code == "source_busy",
           "macBuiltIn adapter forceStop called on source_busy")
    expect(env.keyAdapter.forceStopReasons.isEmpty, "active voxchordKey adapter was NOT stopped")

    // Competing iPhone session must also be rejected with source_busy and carry externalSessionID.
    let third = env.coordinator.beginSession(source: .iphone, externalSessionID: 99)
    expect(
        third == .rejected(.sourceBusy(activeSource: .voxchordKey, requestedSource: .iphone)),
        "iphone rejected with source_busy while voxchordKey is listening"
    )
    expect(env.phoneAdapter.forceStopReasons.count == 1, "iphone adapter forceStop called on source_busy")
    expect(env.rejections.last?.1 == 99 && env.rejections.last?.0.code == "source_busy",
           "onSourceRejected receives source_busy and externalSessionID 99")

    // Active voxchordKey session continues unaffected through gate -> ASR -> polish -> delivery.
    env.coordinator.appendPCM(makePCM(samples: 8_000), token: keyToken)
    expect(env.asrs.count == 1 && env.asrs[0].started, "voxchordKey ASR started cleanly")
    env.coordinator.endSession(token: keyToken)
    expect(env.coordinator.phase == .transcribing(source: .voxchordKey), "voxchordKey transitioned to transcribing")

    // Competing Mac start during transcribing must still be strictly rejected!
    let duringTranscribe = env.coordinator.beginSession(source: .macBuiltIn)
    expect(
        duringTranscribe == .rejected(.sourceBusy(activeSource: .voxchordKey, requestedSource: .macBuiltIn)),
        "macBuiltIn rejected during transcribing phase"
    )

    // ASR final -> polishing phase
    env.asrs[0].onFinal?("原始口述内容", 180)
    expect(env.coordinator.phase == .polishing(source: .voxchordKey), "voxchordKey transitioned to polishing")

    // Competing iPhone start during polishing must still be strictly rejected!
    let duringPolish = env.coordinator.beginSession(source: .iphone, externalSessionID: 100)
    expect(
        duringPolish == .rejected(.sourceBusy(activeSource: .voxchordKey, requestedSource: .iphone)),
        "iphone rejected during polishing phase"
    )

    // Polish finishes -> delivers -> releases lock
    env.polishEngine.pendingCompletion?("整理后的最终文本。")
    expect(env.coordinator.phase == .idle && !env.coordinator.isActive, "lock released after completion")
    expect(env.completions.count == 1 && env.completions[0].finalText == "整理后的最终文本。",
           "voxchordKey session completed with polished text")
    expect(env.visualEngine.prepareCount == 1 && env.visualEngine.sweepDeliveredCount == 1 && env.visualEngine.finishOutcomes.count == 1,
           "TextPolishEffect prepare -> deliverAfterSweep -> finishDelivery executed")
    let entries = env.historyStore.entries()
    expect(entries.count == 1 && entries[0].source == VoiceSource.voxchordKey.rawValue && entries[0].final == "整理后的最终文本。",
           "TextHistoryStore recorded entry with source=voxchord_key")

    // Now Mac built-in mic can acquire the lock immediately!
    let afterRelease = env.coordinator.beginSession(source: .macBuiltIn)
    if case .started(let macToken) = afterRelease {
        expect(macToken.source == .macBuiltIn, "macBuiltIn acquired lock after voxchordKey finished")
        env.coordinator.cancelSession(token: macToken)
    } else {
        expect(false, "macBuiltIn should start after lock release")
    }
}

// Implicit remote packet conflict while Mac built-in mic is recording
do {
    let env = EnvBox(polishEnabled: false)
    guard case .started(let macToken) = env.coordinator.beginSession(source: .macBuiltIn) else {
        expect(false, "macBuiltIn starts")
        exit(1)
    }
    env.coordinator.appendPCM(makePCM(samples: 320), token: macToken)
    expect(env.coordinator.activeFrames == 1 && env.coordinator.activeSamples == 320, "macBuiltIn received 1 frame")

    // iPhone sends implicit AudioPacket while Mac is recording
    env.coordinator.appendSequencedPacket(
        source: .iphone,
        externalSessionID: 7,
        seq: 0,
        pcm: makePCM(samples: 320),
        canCaptureTarget: true
    )
    expect(env.phoneAdapter.forceStopReasons.count == 1 && env.phoneAdapter.forceStopReasons[0].code == "source_busy",
           "implicit iphone packet rejected with source_busy while macBuiltIn active")
    expect(env.coordinator.activeSource == .macBuiltIn && env.coordinator.activeFrames == 1,
           "macBuiltIn session untouched by competing implicit packet")

    // Idempotent duplicate start for same source + same externalSessionID after Mac ends
    env.coordinator.cancelSession(token: macToken)
    let phoneStart = env.coordinator.beginSession(source: .iphone, externalSessionID: 12)
    let phoneDup = env.coordinator.beginSession(source: .iphone, externalSessionID: 12)
    if case .started(let t1) = phoneStart, case .alreadyActive(let t2) = phoneDup {
        expect(t1 == t2, "duplicate audio.start with same source & externalSessionID is idempotent")
    } else {
        expect(false, "duplicate audio.start should return alreadyActive")
    }
    env.coordinator.cancelSession(for: .iphone, externalSessionID: 12)
}

// Missing key & clear_in_progress rejections
do {
    let noKeyEnv = EnvBox(apiKey: "")
    let res = noKeyEnv.coordinator.beginSession(source: .macBuiltIn)
    expect(res == .rejected(.missingAPIKey), "missing API key rejects session start")
    expect(noKeyEnv.macAdapter.forceStopReasons == [.missingAPIKey], "adapter forceStop called on missing key")

    let clearEnv = EnvBox()
    clearEnv.coordinator.isClearingInput = { true }
    let clearRes = clearEnv.coordinator.beginSession(source: .iphone, externalSessionID: 5)
    expect(clearRes == .rejected(.clearInProgress), "clearInProgress rejects session start")
}

// MARK: - 2. ShortClipGate, Live Preview Precedence, Polish Fallback, Sequenced Replay, Voice Send

do {
    // Short clip ignored
    let env = EnvBox(polishEnabled: false)
    guard case .started(let token) = env.coordinator.beginSession(source: .macBuiltIn) else { exit(1) }
    env.coordinator.appendPCM(makePCM(samples: 4_000), token: token)
    env.coordinator.endSession(token: token)
    expect(env.asrs.isEmpty, "short clip (<8000 samples) never starts ASR")
    expect(env.completions.count == 1 && env.completions[0].isShortClip, "short clip completes with isShortClip=true")
    expect(!env.coordinator.isActive, "lock released after short clip")
    expect(env.historyStore.entries().isEmpty, "short clip not recorded to history")

    // Invalid odd-byte PCM chunk aborts with audio_incomplete
    guard case .started(let oddToken) = env.coordinator.beginSession(source: .macBuiltIn) else { exit(1) }
    env.coordinator.appendPCM(Data([0x01, 0x02, 0x03]), token: oddToken)
    expect(env.aborts.count == 1 && env.aborts[0].1 == .audioIncomplete, "odd PCM byte count aborts with audio_incomplete")
    expect(!env.coordinator.isActive, "lock released after audio_incomplete abort")
}

do {
    // Device preview takes precedence over ASR interim preview; polish hard-deadline fallback in command mode
    let env = EnvBox(polishEnabled: true, polishMode: .terminal, livePreview: true)
    guard case .started(let token) = env.coordinator.beginSession(source: .iphone, externalSessionID: 21) else { exit(1) }
    env.coordinator.appendSequencedPacket(source: .iphone, externalSessionID: 21, seq: 0, pcm: makePCM(samples: 8_000), canCaptureTarget: true)
    env.coordinator.submitDevicePreview(source: .iphone, text: "list files")
    expect(env.deliveryEngine.livePreviews == ["list files"], "device preview delivered to InputTarget")
    env.asrs[0].onPreview?("asr hypothesis should be ignored")
    expect(env.deliveryEngine.livePreviews == ["list files"], "ASR interim preview ignored once device preview active")

    env.coordinator.endSequencedSession(source: .iphone, externalSessionID: 21, expectedFrames: 1, expectedSamples: 8_000)
    env.asrs[0].onFinal?("list all files", 95)
    expect(env.coordinator.phase == .polishing(source: .iphone), "entered polishing phase")

    // Trigger hard deadline instead of polish returning
    env.scheduler.runAll()
    expect(env.polishEngine.nextHandle.cancelled, "polish task cancelled when hard deadline fires")
    expect(env.completions.count == 1 && env.completions[0].polishFallback && env.completions[0].polishFallbackIsCommand,
           "hard deadline triggers safe command-mode fallback")
    expect(env.completions[0].finalText.hasPrefix("# "), "command fallback produces safe comment prefix")
    expect(env.historyStore.entries().first?.polish?.fallback == true, "history records polish fallback=true")
    _ = token
}

do {
    // Sequenced gap detection -> audio.need -> replay fills gap -> pendingEnd completes
    let env = EnvBox(polishEnabled: false)
    env.coordinator.appendSequencedPacket(source: .iphone, externalSessionID: 33, seq: 0, pcm: makePCM(samples: 4_000), canCaptureTarget: true)
    env.coordinator.appendSequencedPacket(source: .iphone, externalSessionID: 33, seq: 2, pcm: makePCM(samples: 4_000), canCaptureTarget: true)
    expect(env.audioNeeds.count == 1 && env.audioNeeds[0].1 == 1, "gap at seq=1 requests audio.need from=1")

    env.coordinator.endSequencedSession(source: .iphone, externalSessionID: 33, expectedFrames: 3, expectedSamples: 12_000)
    expect(env.coordinator.phase == .listening(source: .iphone), "end waits for replayed frames")

    env.coordinator.appendSequencedPacket(source: .iphone, externalSessionID: 33, seq: 1, pcm: makePCM(samples: 4_000), canCaptureTarget: true)
    env.coordinator.appendSequencedPacket(source: .iphone, externalSessionID: 33, seq: 2, pcm: makePCM(samples: 4_000), canCaptureTarget: true)
    expect(env.coordinator.phase == .transcribing(source: .iphone), "replay completion triggers end -> transcribing")
    env.asrs[0].onFinal?("发送", 60)
    expect(env.deliveryEngine.voiceSendCount == 1 && env.completions.last?.isVoiceSendCommand == true,
           "voice send command triggers Return delivery")
}

// MARK: - 2b. Late-Packet Tombstone Protection (Post-Abort & Post-Completion)

do {
    // Reproduce the UTC 11:09 late-packet avalanche:
    // Session 49484 fails on ASR upload -> late in-flight packets (seq=89..91) arrive after abort ->
    // MUST be silently discarded (never recreate a zombie session, never trigger audio.need,
    // never reject the next utterance 58970 with same-source source_busy).
    let env = EnvBox(polishEnabled: false)
    guard case .started(let firstToken) = env.coordinator.beginSession(
        source: .voxchordKey,
        externalSessionID: 49484
    ) else {
        expect(false, "initial voxchordKey session 49484 starts")
        exit(1)
    }
    env.coordinator.appendSequencedPacket(
        source: .voxchordKey,
        externalSessionID: 49484,
        seq: 0,
        pcm: makePCM(samples: 8_000),
        canCaptureTarget: true
    )
    expect(env.asrs.count == 1 && env.asrs[0].started, "session 49484 started ASR")

    // Simulate ASR binary upload failure aborting session 49484
    env.asrs[0].failureCode = "asr_upload"
    env.asrs[0].onError?("Model Studio audio upload failed")
    expect(!env.coordinator.isActive && env.coordinator.phase == .idle,
           "coordinator returns to idle immediately after ASR upload failure")
    expect(env.aborts.count == 1 && env.aborts[0].0 == firstToken && env.aborts[0].1.code == "asr_upload",
           "abort callback emitted once for session 49484")
    expect(env.coordinator.isTerminatedSequencedSession(source: .voxchordKey, externalSessionID: 49484),
           "aborted session 49484 is tombstoned")

    // Late in-flight packets from the already-aborted session 49484 arrive 60ms later
    env.scheduler.now = env.scheduler.now.addingTimeInterval(0.06)
    for lateSeq in 89...92 {
        env.coordinator.appendSequencedPacket(
            source: .voxchordKey,
            externalSessionID: 49484,
            seq: lateSeq,
            pcm: makePCM(samples: 320),
            canCaptureTarget: true
        )
    }
    env.coordinator.endSequencedSession(
        source: .voxchordKey,
        externalSessionID: 49484,
        expectedFrames: 93,
        expectedSamples: 8_000 + 4 * 320
    )
    expect(!env.coordinator.isActive && env.coordinator.phase == .idle,
           "late packets after ASR failure do NOT implicitly recreate a zombie session")
    expect(env.audioNeeds.isEmpty,
           "late packets after ASR failure do NOT trigger seq gap / audio.need")
    expect(env.rejections.isEmpty,
           "late packets after ASR failure do NOT trigger source_busy rejections")
    expect(env.asrs.count == 1,
           "late packets after ASR failure do NOT start a new ASR instance")

    // Next genuine utterance (58970) from the same hardware key starts immediately without source_busy
    env.scheduler.now = env.scheduler.now.addingTimeInterval(1.0)
    let nextStart = env.coordinator.beginSession(source: .voxchordKey, externalSessionID: 58970)
    if case .started(let nextToken) = nextStart {
        expect(nextToken.externalSessionID == 58970 && env.coordinator.activeSource == .voxchordKey,
               "genuine new session 58970 starts immediately without same-source source_busy")
    } else {
        expect(false, "genuine new session 58970 must not be rejected")
    }
    expect(env.rejections.isEmpty, "no source_busy emitted when starting genuine new session 58970")

    // Even if another late packet of tombstoned 49484 arrives while a DIFFERENT source (.iphone) is active,
    // it is silently discarded and does NOT trigger cross-source source_busy.
    env.coordinator.cancelSession(for: .voxchordKey, externalSessionID: 58970)
    guard case .started = env.coordinator.beginSession(source: .iphone, externalSessionID: 777) else {
        expect(false, "iphone session 777 starts")
        exit(1)
    }
    let priorKeyForceStops = env.keyAdapter.forceStopReasons.count
    env.coordinator.appendSequencedPacket(
        source: .voxchordKey,
        externalSessionID: 49484,
        seq: 95,
        pcm: makePCM(samples: 320),
        canCaptureTarget: true
    )
    expect(env.rejections.isEmpty && env.keyAdapter.forceStopReasons.count == priorKeyForceStops,
           "tombstoned late packet does not trigger spurious cross-source source_busy")
    env.coordinator.cancelSession(for: .iphone, externalSessionID: 777)

    // Tombstone expires cleanly after retention window
    env.scheduler.now = env.scheduler.now.addingTimeInterval(VoiceSessionCoordinator.terminatedSessionRetention + 1)
    expect(!env.coordinator.isTerminatedSequencedSession(source: .voxchordKey, externalSessionID: 49484),
           "tombstone expires after retention window")
}

// MARK: - 3. PCMFrameChunker, Audio Meter & LocalMicPreferences Tests

do {
    var chunker = PCMFrameChunker(frameSamples: 320) // 640 bytes per 20ms frame
    let f1 = chunker.append(Data(repeating: 0x11, count: 500))
    expect(f1.isEmpty && chunker.bufferedByteCount == 500, "chunker buffers partial frame")
    let f2 = chunker.append(Data(repeating: 0x22, count: 900)) // total 1400 -> 2 frames (1280) + 120 remainder
    expect(f2.count == 2 && f2[0].count == 640 && f2[1].count == 640 && chunker.bufferedByteCount == 120,
           "chunker emits exact 640-byte frames and keeps remainder")
    // Regression test for v1.7.1 MacBook EXC_BREAKPOINT crash:
    // After a non-empty remainder (`removeFirst`), subsequent non-aligned 48k->16k buffers (e.g. 682 bytes)
    // must slice cleanly without tripping Data non-zero startIndex traps and preserve exact byte stream.
    let f3 = chunker.append(Data(repeating: 0x22, count: 682))
    expect(f3.count == 1 && f3[0].count == 640 && chunker.bufferedByteCount == 162,
           "chunker survives post-removeFirst append with non-aligned 682-byte 48k->16k buffer")
    var streamChunker = PCMFrameChunker(frameSamples: 320)
    var expectedBytes = Data()
    var actualBytes = Data()
    for step in 0..<25 {
        let len = (step % 3 == 0) ? 682 : ((step % 3 == 1) ? 1026 : 318)
        let piece = Data((0..<len).map { UInt8((step * 17 + $0) & 0xFF) })
        expectedBytes.append(piece)
        for frame in streamChunker.append(piece) {
            expect(frame.count == 640, "streamed frame \(step) is exact 640 bytes")
            actualBytes.append(frame)
        }
    }
    if let tail = streamChunker.flush() {
        actualBytes.append(tail)
    }
    expect(actualBytes == expectedBytes,
           "multi-chunk non-aligned streaming preserves exact PCM byte sequence across 25 buffers")
    chunker.reset()
    _ = chunker.append(Data(repeating: 0x33, count: 120))
    _ = chunker.append(Data([0xAA])) // odd byte -> 121 bytes
    let flushed = chunker.flush()
    expect(flushed?.count == 120 && chunker.bufferedByteCount == 0, "flush emits even-byte tail and resets buffer")

    expect(VoiceAudioMeter.normalizedLevel(pcm16: makePCM(samples: 320, amplitude: 0)) == 0, "silence RMS level is 0")
    expect(VoiceAudioMeter.normalizedLevel(pcm16: makePCM(samples: 320, amplitude: 7000)) == 1.0, "loud PCM clamps to 1.0")

    let suiteName = "voxchord.localmic.test.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }
    expect(LocalMicPreferences.selectedDeviceUID(in: defaults) == nil, "default selected input device is System Default (nil)")
    LocalMicPreferences.setSelectedDeviceUID("BuiltInMicrophoneDevice", in: defaults)
    expect(LocalMicPreferences.selectedDeviceUID(in: defaults) == "BuiltInMicrophoneDevice", "selected device UID persists")
    LocalMicPreferences.setSelectedDeviceUID("   ", in: defaults)
    expect(LocalMicPreferences.selectedDeviceUID(in: defaults) == nil, "blank device UID resets to System Default")

    // Verify CoreAudio enumeration runs safely in test environment
    _ = LocalMicCapture.availableInputDevices()
    expect(true, "CoreAudio input device enumeration completed without error")

    let mic = LocalMicCapture()
    var reads = 0
    func readInputs() -> MicInputSnapshot {
        reads += 1
        return MicInputSnapshot(permission: .denied, devices: [], defaultID: nil)
    }
    for _ in 0..<12 { _ = mic.inputSnapshot(load: readInputs) }
    expect(reads == 1, "Missing default device is cached across heartbeats")
    let device = MacAudioInputDevice(id: "uid", deviceID: 12, name: "Mic", isSystemDefault: true, inputChannels: 1)
    _ = mic.inputSnapshot(refresh: true) {
        MicInputSnapshot(permission: .authorized, devices: [device], defaultID: 12)
    }
    let refreshed = mic.inputSnapshot(load: readInputs)
    expect(reads == 1 && refreshed.permission == .authorized && refreshed.devices == [device] &&
           LocalMicCapture.resolveInputDevice(forUID: nil, inputs: refreshed)?.deviceID == 12,
           "Route change replaces cached devices, permission and default together")

    let metadata = HardwareKeyMetadataStore(persist: false)
    var changes = 0
    metadata.onChange = { changes += 1 }
    metadata.updateLiveTelemetry(hotLinked: true, batteryPercent: 70)
    metadata.updateLiveTelemetry(hotLinked: true, batteryPercent: 70)
    metadata.updateLiveTelemetry(hotLinked: true, batteryPercent: 69)
    expect(changes == 2, "Identical pong does not rebuild UI, battery change still does")

    // Verify LocalMicConfigChangePolicy handles startup / format negotiation smoothly
    // and only aborts when the input device is genuinely gone or recovery retries are exhausted.
    let builtInMic = MacAudioInputDevice(id: "BuiltInMic-UID", deviceID: 42, name: "MacBook Pro Mic", isSystemDefault: true, inputChannels: 1)
    let airPodsMic = MacAudioInputDevice(id: "AirPods-HFP-UID", deviceID: 77, name: "AirPods Pro", isSystemDefault: true, inputChannels: 1)
    let fmt48k = LocalMicAudioFormatDescriptor(sampleRate: 48_000, channelCount: 1)
    let fmt16k = LocalMicAudioFormatDescriptor(sampleRate: 16_000, channelCount: 1)

    // 1. Spurious startup notification: same UID, engine still running, format unchanged -> ignore!
    let spurious = LocalMicConfigChangePolicy.decide(
        pinnedDeviceUID: nil,
        activeDeviceUID: builtInMic.id,
        activeDeviceID: builtInMic.deviceID,
        activeFormat: fmt48k,
        availableDevices: [builtInMic],
        defaultDeviceID: builtInMic.deviceID,
        engineRunning: true,
        currentFormat: fmt48k,
        elapsedSinceStart: 0.05,
        recoveryAttempts: 0
    )
    expect(spurious == .ignore, "spurious AVAudioEngineConfigurationChange on same device & format is ignored")

    // 2. Sample-rate negotiation (48kHz -> 16kHz HFP) on same device -> recoverInPlace!
    let rateShift = LocalMicConfigChangePolicy.decide(
        pinnedDeviceUID: airPodsMic.id,
        activeDeviceUID: airPodsMic.id,
        activeDeviceID: airPodsMic.deviceID,
        activeFormat: fmt48k,
        availableDevices: [airPodsMic],
        defaultDeviceID: airPodsMic.deviceID,
        engineRunning: false,
        currentFormat: fmt16k,
        elapsedSinceStart: 0.25,
        recoveryAttempts: 0
    )
    expect(rateShift == .recoverInPlace(deviceID: airPodsMic.deviceID, deviceUID: airPodsMic.id),
           "same-device sample rate negotiation recovers in place without canceling recording")

    // 3. Startup grace window default-device activation (e.g. Bluetooth HFP route settling) -> recoverInPlace!
    let startupRoute = LocalMicConfigChangePolicy.decide(
        pinnedDeviceUID: nil,
        activeDeviceUID: builtInMic.id,
        activeDeviceID: builtInMic.deviceID,
        activeFormat: fmt48k,
        availableDevices: [builtInMic, airPodsMic],
        defaultDeviceID: airPodsMic.deviceID,
        engineRunning: false,
        currentFormat: fmt16k,
        elapsedSinceStart: 0.4,
        recoveryAttempts: 0
    )
    expect(startupRoute == .recoverInPlace(deviceID: airPodsMic.deviceID, deviceUID: airPodsMic.id),
           "startup grace route settling recovers in place onto active default input")

    // 4. Pinned external microphone physically unplugged -> abort!
    let pinnedUnplugged = LocalMicConfigChangePolicy.decide(
        pinnedDeviceUID: airPodsMic.id,
        activeDeviceUID: airPodsMic.id,
        activeDeviceID: airPodsMic.deviceID,
        activeFormat: fmt48k,
        availableDevices: [builtInMic],
        defaultDeviceID: builtInMic.deviceID,
        engineRunning: false,
        currentFormat: nil,
        elapsedSinceStart: 3.0,
        recoveryAttempts: 0
    )
    expect(pinnedUnplugged == .abort, "unplugging pinned microphone aborts capture cleanly")

    // 5. All input devices unavailable -> abort!
    let noDevicesLeft = LocalMicConfigChangePolicy.decide(
        pinnedDeviceUID: nil,
        activeDeviceUID: builtInMic.id,
        activeDeviceID: builtInMic.deviceID,
        activeFormat: fmt48k,
        availableDevices: [],
        defaultDeviceID: nil,
        engineRunning: false,
        currentFormat: nil,
        elapsedSinceStart: 2.0,
        recoveryAttempts: 0
    )
    expect(noDevicesLeft == .abort, "no available input devices aborts capture cleanly")

    // 6. Recovery retries exhausted -> abort!
    let retriesExhausted = LocalMicConfigChangePolicy.decide(
        pinnedDeviceUID: builtInMic.id,
        activeDeviceUID: builtInMic.id,
        activeDeviceID: builtInMic.deviceID,
        activeFormat: fmt48k,
        availableDevices: [builtInMic],
        defaultDeviceID: builtInMic.deviceID,
        engineRunning: false,
        currentFormat: fmt16k,
        elapsedSinceStart: 2.0,
        recoveryAttempts: LocalMicConfigChangePolicy.maxRecoveryAttempts
    )
    expect(retriesExhausted == .abort, "exhausted recovery retries abort instead of looping forever")
}

// MARK: - 4. GlobalHotkeyStateMachine & Config Persistence Tests

do {
    // Default config: Right Option Hold-to-Talk
    var sm = GlobalHotkeyStateMachine(config: .default)
    expect(sm.config.binding == .defaultRightOption && sm.config.mode == .holdToTalk,
           "default hotkey is Right Option Hold-to-Talk")

    // Left Option must NOT trigger Right Option
    let leftOpt = sm.handle(.flagsChanged(keyCode: UInt16(kVK_Option), modifiers: [.option], timestamp: 1.0))
    expect(leftOpt == .none, "Left Option does not trigger Right Option binding")

    // Cmd + Right Option must NOT trigger solo Right Option
    let cmdRightOpt = sm.handle(.flagsChanged(keyCode: UInt16(kVK_RightOption), modifiers: [.command, .option], timestamp: 1.5))
    expect(cmdRightOpt == .none, "Cmd + Right Option does not trigger solo Right Option")

    // Clean Right Option press & release
    expect(sm.handle(.flagsChanged(keyCode: UInt16(kVK_RightOption), modifiers: [.option], timestamp: 2.0)) == .startRecording,
           "Right Option down starts recording")
    expect(sm.handle(.flagsChanged(keyCode: UInt16(kVK_RightOption), modifiers: [], timestamp: 3.2)) == .stopRecording,
           "Right Option up stops recording")

    // Right Option + key within 250ms cancels as shortcut chord
    expect(sm.handle(.flagsChanged(keyCode: UInt16(kVK_RightOption), modifiers: [.option], timestamp: 4.0)) == .startRecording,
           "Right Option down starts before chord check")
    expect(sm.handle(.keyDown(keyCode: UInt16(kVK_Delete), modifiers: [.option], isRepeat: false, timestamp: 4.1)) == .cancelRecording,
           "keyDown within 250ms cancels accidental Right Option chord")
    expect(sm.handle(.flagsChanged(keyCode: UInt16(kVK_RightOption), modifiers: [], timestamp: 4.2)) == .none,
           "release after cancelled chord emits none")

    // Right Option held > 250ms + Escape cancels cleanly
    expect(sm.handle(.flagsChanged(keyCode: UInt16(kVK_RightOption), modifiers: [.option], timestamp: 5.0)) == .startRecording,
           "Right Option hold starts")
    expect(sm.handle(.keyDown(keyCode: UInt16(kVK_ANSI_A), modifiers: [.option], isRepeat: false, timestamp: 5.8)) == .none,
           "stray key after 250ms does not cancel active speech")
    expect(sm.handle(.keyDown(keyCode: UInt16(kVK_Escape), modifiers: [], isRepeat: false, timestamp: 6.0)) == .cancelRecording,
           "Escape cancels active recording")

    // Right Option Toggle mode
    sm.config = GlobalHotkeyConfig(enabled: true, mode: .toggle, binding: .defaultRightOption)
    expect(sm.handle(.flagsChanged(keyCode: UInt16(kVK_RightOption), modifiers: [.option], timestamp: 7.0)) == .none,
           "toggle mode arms on modifier down")
    expect(sm.handle(.flagsChanged(keyCode: UInt16(kVK_RightOption), modifiers: [], timestamp: 7.1)) == .startRecording,
           "toggle mode starts on clean modifier release")
    // Chord while recording in toggle mode must not toggle off
    expect(sm.handle(.flagsChanged(keyCode: UInt16(kVK_RightOption), modifiers: [.option], timestamp: 8.0)) == .none,
           "toggle arms second press")
    expect(sm.handle(.keyDown(keyCode: UInt16(kVK_ANSI_C), modifiers: [.option], isRepeat: false, timestamp: 8.05)) == .none,
           "keyDown disarms modifier toggle")
    expect(sm.handle(.flagsChanged(keyCode: UInt16(kVK_RightOption), modifiers: [], timestamp: 8.1)) == .none,
           "release after chord does not stop toggle session")
    // Clean second tap stops recording
    expect(sm.handle(.flagsChanged(keyCode: UInt16(kVK_RightOption), modifiers: [.option], timestamp: 9.0)) == .none,
           "clean second tap arms")
    expect(sm.handle(.flagsChanged(keyCode: UInt16(kVK_RightOption), modifiers: [], timestamp: 9.1)) == .stopRecording,
           "clean second tap stops toggle recording")

    // Custom key combo (Option + Space) in Hold-to-Talk mode
    sm.config = GlobalHotkeyConfig(enabled: true, mode: .holdToTalk, binding: .optionSpace)
    expect(sm.handle(.keyDown(keyCode: UInt16(kVK_Space), modifiers: [.option], isRepeat: false, timestamp: 10.0)) == .startRecording,
           "Option+Space down starts hold recording")
    expect(sm.handle(.keyDown(keyCode: UInt16(kVK_Space), modifiers: [.option], isRepeat: true, timestamp: 10.2)) == .none,
           "key repeat ignored")
    expect(sm.handle(.keyUp(keyCode: UInt16(kVK_Space), modifiers: [.option], timestamp: 11.0)) == .stopRecording,
           "Space up stops hold recording")

    // Custom key combo in Toggle mode
    sm.config = GlobalHotkeyConfig(enabled: true, mode: .toggle, binding: .optionSpace)
    expect(sm.handle(.keyDown(keyCode: UInt16(kVK_Space), modifiers: [.option], isRepeat: false, timestamp: 12.0)) == .startRecording,
           "Option+Space toggle starts")
    expect(sm.handle(.keyDown(keyCode: UInt16(kVK_Space), modifiers: [.option], isRepeat: false, timestamp: 13.0)) == .stopRecording,
           "Option+Space toggle stops")

    // Config persistence round-trip
    let suiteName = "voxchord.hotkey.test.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let custom = GlobalHotkeyConfig(enabled: true, mode: .toggle, binding: .optionSpace)
    custom.save(to: defaults)
    expect(GlobalHotkeyConfig.load(from: defaults) == custom, "GlobalHotkeyConfig persists and reloads accurately")
}

do {
    let watchdog = InputWatchdog()
    let granted = InputPermissionPresentation(state: .init(accessibility: true, posting: true),
                                              keyMissing: false, automatic: true, screenCapture: false)
    expect(watchdog.update(granted) && !watchdog.update(granted), "Unchanged permissions skip rendering")
    expect(watchdog.update(.init(state: granted.state, keyMissing: true, automatic: true, screenCapture: false)),
           "Changing only the key still refreshes permission row")
    watchdog.reconcile(sessionActive: false, checkPermissions: false) {}
    expect(watchdog.timer == nil, "No idle watchdog")
    watchdog.reconcile(sessionActive: true, checkPermissions: false) {}
    let active = watchdog.timer
    watchdog.reconcile(sessionActive: false, checkPermissions: true) {}
    expect(active?.isValid == true && active === watchdog.timer, "Session and permission checks share one timer")
    watchdog.reconcile(sessionActive: false, checkPermissions: false) {}
    expect(active?.isValid == false && watchdog.timer == nil, "Last watchdog task stops immediately")

    let pending = PendingUpdates()
    for mode in ["start", "check", "presentation", "message", "relaunch"] {
        pending.check = mode == "check"
        pending.presentation = mode == "presentation"
        pending.message = mode == "message" ? "pending" : nil
        pending.relaunch = mode == "relaunch" ? {} : nil
        pending.reconcile(needsStart: mode == "start") {}
        let retry = pending.timer
        pending.reconcile(needsStart: mode == "start") {}
        expect(retry?.isValid == true && pending.timer === retry, "One update retry while waiting for " + mode)
        pending.check = false; pending.presentation = false; pending.message = nil; pending.relaunch = nil
        pending.reconcile(needsStart: false) {}
        expect(retry?.isValid == false && pending.timer == nil, "Update queue drained after " + mode)
    }
}

// MARK: - 5. VoiceHUDStateMachine, Positioning & Bilingual Strings Parity Tests

do {
    var hud = VoiceHUDStateMachine()
    expect(hud.state == .hidden, "HUD starts hidden")

    hud.showListening(source: .iphone)
    expect(hud.state == .listening(source: .iphone) && hud.state.statusWord == .listening,
           "HUD shows LISTENING for iPhone")

    // Conflict while iPhone is listening -> flash BUSY -> restore LISTENING for iPhone
    hud.showBusy(activeSource: .iphone, requestedSource: .macBuiltIn)
    expect(hud.state == .busy(activeSource: .iphone, requestedSource: .macBuiltIn) && hud.state.statusWord == .busy,
           "HUD shows BUSY on source_busy conflict")
    hud.finishBusyFlash()
    expect(hud.state == .listening(source: .iphone), "HUD restores active iPhone listening state after BUSY flash")

    // Transition to Polishing -> conflict -> active session ends during busy -> auto-hides after busy flash
    hud.showPolishing(source: .iphone)
    expect(hud.state.statusWord == .polishing, "HUD shows POLISHING")
    hud.showBusy(activeSource: .iphone, requestedSource: .voxchordKey)
    hud.clearActiveSessionDuringBusy()
    expect(hud.state.statusWord == .busy, "HUD keeps BUSY banner visible until timer ends")
    hud.finishBusyFlash()
    expect(hud.state == .hidden, "HUD auto-hides after BUSY flash when active session already finished")

    // Done & Sent auto-hide and place checkmark flush to the right edge (not centered)
    hud.showDone(source: .macBuiltIn, pasted: true)
    expect(hud.state.statusWord == .done, "HUD shows DONE")
    hud.finishDoneFlash()
    expect(hud.state == .hidden, "HUD auto-hides after DONE flash")

    hud.showSent(source: .voxchordKey)
    expect(hud.state.statusWord == .sent, "HUD shows SENT")
    hud.finishDoneFlash()
    expect(hud.state == .hidden, "HUD auto-hides after SENT flash")

    // Verify default-off persistence, immediate hide on disable, and right-aligned checkmark on Done & Sent
    _ = NSApplication.shared
    MacPreferences.defaults.removeObject(forKey: VoiceHUDPanel.enabledDefaultsKey)
    defer { MacPreferences.defaults.removeObject(forKey: VoiceHUDPanel.enabledDefaultsKey) }
    let renderedHUD = VoiceHUDPanel(headless: false)
    expect(!VoiceHUDPanel.defaultEnabled && !renderedHUD.isEnabled,
           "Floating Voice HUD defaults to disabled")
    renderedHUD.showListening(source: .voxchordKey)
    expect(renderedHUD.state == .hidden && !renderedHUD.debugIsPanelVisible,
           "Disabled Voice HUD stays hidden on showListening")

    renderedHUD.isEnabled = true
    expect(MacPreferences.defaults.bool(forKey: VoiceHUDPanel.enabledDefaultsKey),
           "Enabling Voice HUD persists to UserDefaults")
    renderedHUD.showDone(source: .voxchordKey, pasted: true, autoHideDelay: 60)
    renderedHUD.debugPrepareForSnapshot()
    if let iconFrame = renderedHUD.debugDoneIconFrame, let rootBounds = renderedHUD.debugPanelView?.bounds {
        expect(iconFrame.maxX >= rootBounds.width - 15 && iconFrame.maxX <= rootBounds.width - 13,
               "HUD Done checkmark is flush to right margin (maxX=\(Int(iconFrame.maxX)), width=\(Int(rootBounds.width)))")
        expect(iconFrame.midX > rootBounds.midX + 60,
               "HUD Done checkmark is right-aligned rather than centered")
    } else {
        expect(false, "HUD Done checkmark frame should be visible")
    }
    renderedHUD.showSent(source: .voxchordKey, autoHideDelay: 60)
    renderedHUD.debugPrepareForSnapshot()
    if let iconFrame = renderedHUD.debugDoneIconFrame, let rootBounds = renderedHUD.debugPanelView?.bounds {
        expect(iconFrame.maxX >= rootBounds.width - 15 && iconFrame.maxX <= rootBounds.width - 13,
               "HUD Sent checkmark is flush to right margin (maxX=\(Int(iconFrame.maxX)), width=\(Int(rootBounds.width)))")
    } else {
        expect(false, "HUD Sent checkmark frame should be visible")
    }
    renderedHUD.showPolishing(source: .iphone)
    let shimmer = renderedHUD.debugShimmerTimer
    expect(shimmer?.isValid == true, "Polishing starts shimmer")
    renderedHUD.handleSessionCleared()
    expect(shimmer?.isValid == false && renderedHUD.debugShimmerTimer == nil, "Cancellation stops shimmer")
    renderedHUD.showPolishing(source: .iphone)
    renderedHUD.hide()
    expect(renderedHUD.debugShimmerTimer == nil, "Overlay suppression stops shimmer")

    let panel = CursorOverlayPanel()
    panel.record(previous: "")
    panel.preview("Example")
    panel.pasted("Target")
    let transition = panel.debugSizeTimer
    panel.hide()
    expect(transition?.isValid == false && panel.debugSizeTimer == nil, "Hide invalidates pasted transition")

    // Disabling while active hides the HUD immediately
    renderedHUD.isEnabled = false
    expect(renderedHUD.state == .hidden && !MacPreferences.defaults.bool(forKey: VoiceHUDPanel.enabledDefaultsKey),
           "Disabling Voice HUD while active immediately hides it and persists false")
    renderedHUD.hide()

    // Bottom-center positioning
    let frame = VoiceHUDPanel.targetFrame(for: VoiceHUDPanel.normalSize, on: nil)
    expect(frame.midX == 720 && frame.minY == VoiceHUDPanel.bottomMargin,
           "HUD frame centers horizontally at bottom margin")
}

// MARK: - Cursor overlay

runOverlayGeometryTests()

do {
    var config = GlobalHotkeyConfig.default
    expect(CursorPrefix.canAppend(config), "Only enabled Hold can append a READY draft")
    config.enabled = false
    expect(!CursorPrefix.canAppend(config), "Disabled local microphone cannot append")
    config.enabled = true
    config.mode = .toggle
    expect(!CursorPrefix.canAppend(config), "Toggle cannot append or start recording from a READY tap")

    var click = CursorClick()
    let start = CGPoint.zero
    for (count, modified, x, duration, valid) in [(1, false, 4.0, 0.5, true), (2, false, 0, 0.1, false),
        (1, true, 0, 0.1, false), (1, false, 4.1, 0.1, false), (1, false, 0, 0.501, false)] {
        click.begin(start, at: 0, count: count, modified: modified)
        let accepted = click.end(CGPoint(x: x, y: 0), at: duration, count: 1, modified: false)
        expect(accepted == valid, "Click down filtering count=\(count), modifiers=\(modified), x=\(x), t=\(duration)")
    }
    click.begin(start, at: 0, count: 1, modified: false)
    click.drag(CGPoint(x: 3, y: 4))
    expect(!click.end(start, at: 0.1, count: 1, modified: false), "Drag returning to origin remains rejected")
    for (count, modified) in [(2, false), (1, true)] {
        click.begin(start, at: 0, count: 1, modified: false)
        expect(!click.end(start, at: 0.1, count: count, modified: modified), "Reject modified or multiple mouse-up")
    }
    let id = click.generation
    expect(!click.accept(generation: id, editable: true, elapsed: 0.04) &&
           !click.accept(generation: id, editable: true, elapsed: 0.15), "Stable focus waits for double-click guard")
    click.begin(start, at: 0.17, count: 2, modified: false)
    expect(!click.accept(generation: id, editable: true, elapsed: 0.18), "Second mouse down cancels pending click")
    let next = click.generation
    expect(!click.accept(generation: next, editable: true, elapsed: 0.18) &&
           click.accept(generation: next, editable: true, elapsed: 0.22) &&
           !click.accept(generation: next, editable: true, elapsed: 0.3), "Wait for stable samples, then fire once")
    let fast = click.generation
    _ = click.accept(generation: fast, editable: true, elapsed: 0.09)
    expect(click.accept(generation: fast, editable: true, elapsed: 0.18), "Stable click fires at 180 ms")
    var tap = CursorPress(start: 0, appending: true)
    expect(tap.action(at: 0.299) == .confirm && tap.action(at: 0.301) == .append, "Tap vs long hold append")
    tap.interrupted = true
    expect(tap.action(at: 0.1) == .ignore, "Keyboard or pointer activity invalidates tap")
    let polishing = CursorPress(start: 0, appending: false)
    expect(polishing.action(at: 0.1) == .confirm && polishing.action(at: 0.4) == .ignore,
           "Polishing tap latches, long press does not start a recording")
    expect(CursorLatch.allows(.editable, explicit: false) && !CursorLatch.allows(.unknown("weak"), explicit: false)
           && CursorLatch.allows(.unknown("weak"), explicit: true), "Weak AX requires explicit confirmation")
    for reason in ["user_intervened", "window_changed", "element_changed", "active_app_changed", "secure"] {
        expect(!CursorLatch.allows(.focusLost(reason), explicit: true), "Revoke latch for \(reason)")
    }
    let rex = TypedTextSafety.isTerminal(bundleIdentifier: "com.superlogical.rex", labels: [])
    expect(rex && TypedTextSafety.sanitize("abc\ndef\tghi", terminal: rex) == "abc def ghi", "Rex terminal sanitization")
}

do {
    let env = EnvBox(livePreview: false)
    var previews: [String] = []
    env.coordinator.onTranscriptChanged = { text, _ in previews.append(text) }
    env.coordinator.cursorOverlayEnabled = { true }
    let prefix = CursorPrefix(original: "旧", text: "旧。")
    guard case .started(let token) = env.coordinator.beginSession(source: .macBuiltIn, cursorPrefix: prefix) else { exit(1) }
    env.coordinator.appendPCM(makePCM(samples: 8000), token: token)
    env.coordinator.submitDevicePreview(source: .macBuiltIn, text: "草稿")
    expect(previews == ["草稿"] && env.deliveryEngine.livePreviews.isEmpty && env.deliveryEngine.capturedSources.isEmpty,
           "Card preview independent of live typing preference")
    env.coordinator.endSession(token: token)
    env.asrs[0].onFinal?("发送", 90)
    expect(env.deliveryEngine.voiceSendCount == 0 && env.polishEngine.lastInputText == "发送",
           "Only new segment polished and voice send disabled")
    env.polishEngine.pendingCompletion?("发送。")
    guard let entry = env.completions.last?.pendingEntry else { exit(1) }
    expect(entry.original == "旧发送" && entry.final == "旧。发送。" && entry.outcome == .kept &&
           env.historyStore.entries().map(\.id) == [entry.id] && env.historyStore.entries().first?.outcome == .kept &&
           !env.coordinator.isActive, "Combined draft kept and lease released")
    expect(env.deliveryEngine.deliveredFinalTexts.isEmpty && env.visualEngine.beginCount == 0 &&
           env.visualEngine.prepareCount == 0 && env.visualEngine.sweepDeliveredCount == 0, "No external typing or sweep")
    let draft = CursorDraft(entry: entry, readyAt: 5)
    expect(!draft.shouldDismiss(now: 64.99) && draft.shouldDismiss(now: 65), "60 second draft TTL")
    for source in [VoiceSource.iphone, .voxchordKey] {
        expect(draft.shouldDismiss(now: 6, incoming: source), "Draft yields to \(source)")
        guard case .started(let next) = env.coordinator.beginSession(source: source, cursorPrefix: prefix) else { exit(1) }
        expect(!env.coordinator.usesCursorOverlay && env.deliveryEngine.capturedSources.last?.0 == source,
               "Focused remote sessions capture a fresh target and never append")
        env.coordinator.cancelSession(token: next)
    }
    var other = entry
    other.id = UUID()
    env.historyStore.append(other)
    expect(env.historyStore.markTyped(id: entry.id, appName: "Notes", bundleID: "com.apple.Notes"), "Mark typed by ID")
    let disk = TextHistoryStore(directory: env.historyDir).entries()
    expect(disk.count == 2 && disk.first?.outcome == .kept && disk.last?.id == entry.id &&
           disk.last?.outcome == .typed && disk.last?.appName == "Notes" && disk.last?.bundleID == "com.apple.Notes" &&
           disk.last?.original == entry.original && disk.last?.final == entry.final, "Update in place preserves both variants")
}

do {
    let env = EnvBox(polishMode: .terminal)
    env.coordinator.cursorOverlayEnabled = { true }
    guard case .started(let token) = env.coordinator.beginSession(source: .macBuiltIn, cursorPrefix: CursorPrefix()) else { exit(1) }
    env.coordinator.appendPCM(makePCM(samples: 8000), token: token)
    env.coordinator.endSession(token: token)
    env.asrs[0].onFinal?("保留原文", 90)
    env.scheduler.runAll()
    guard let entry = env.completions.last?.pendingEntry else { exit(1) }
    expect(entry.final == "保留原文" && entry.polish?.fallback == true, "Overlay polish timeout retains original")

    // Use in-process event objects only. No keyboard events are posted to other apps.
    let overlay = CursorOverlay()
    var actions: [GlobalHotkeyAction] = []
    overlay.hotkey = { action in
        actions.append(action)
        if action == .startRecording { overlay.begin() }
        if action == .cancelRecording { overlay.finish(nil) }
    }
    func key(_ type: NSEvent.EventType, _ code: Int, _ flags: NSEvent.ModifierFlags, _ time: Double) -> NSEvent {
        NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: time,
                         windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                         isARepeat: false, keyCode: UInt16(code))!
    }
    overlay.begin()
    let tracking = overlay.debugTrackingTimer
    expect(tracking?.isValid == true, "Cursor tracking starts on begin")
    overlay.preview("实时文字")
    overlay.released()
    _ = overlay.keyboard(key(.flagsChanged, kVK_RightOption, .option, 1))
    _ = overlay.keyboard(key(.flagsChanged, kVK_RightOption, [], 1.1))
    expect(actions.isEmpty, "Tap while polishing never opens microphone")
    overlay.finish(entry)
    _ = overlay.keyboard(key(.flagsChanged, kVK_RightOption, .option, 1.2))
    _ = overlay.keyboard(key(.flagsChanged, kVK_RightOption, [], 1.6))
    expect(actions.isEmpty && overlay.ready, "Long press cannot open a disabled or Toggle mic")
    overlay.canAppend = { true }
    _ = overlay.keyboard(key(.flagsChanged, kVK_RightOption, .option, 2))
    _ = overlay.keyboard(key(.keyDown, kVK_Escape, .option, 2.5))
    expect(actions == [.startRecording, .cancelRecording] && overlay.ready && overlay.draft?.entry.id == entry.id,
           "Escape during append restores old draft")
    _ = overlay.keyboard(key(.keyDown, kVK_Escape, [], 3))
    expect(!overlay.ready && env.historyStore.entries().first?.outcome == .kept, "Escape at READY keeps history only")
    expect(tracking?.isValid == false && overlay.debugTrackingTimer == nil, "Dismiss stops cursor tracking")
    overlay.hotkey = nil
}

// MARK: - Focus-first routing and one-way handoff

// Hold and Toggle share the local start/end path. Sequenced sources can also
// acquire the lease implicitly, when the first packet beats audio.start.
for (label, source, mode) in [("Hold", VoiceSource.macBuiltIn, GlobalHotkeyConfig.default.mode),
                              ("Toggle", .macBuiltIn, .toggle), ("iPhone", .iphone, .toggle),
                              ("Key", .voxchordKey, .toggle)] {
    for (enabled, focused) in [(true, true), (true, false), (false, false)] {
        let env = EnvBox()
        let coordinator = env.coordinator
        coordinator.cursorOverlayEnabled = { enabled }
        let overlay = CursorOverlay()
        var phases: [VoiceSessionPhase] = []
        coordinator.onCursorOverlayPhase = { phase, text in
            phases.append(phase)
            overlay.followSession(phase, text: text)
        }
        env.deliveryEngine.hasFocusedInput = focused
        let pcm = makePCM(samples: 8000)
        let remote = source != .macBuiltIn
        var hotkey = GlobalHotkeyStateMachine()
        hotkey.config.mode = mode
        func option(_ down: Bool, at time: Double) -> GlobalHotkeyAction {
            hotkey.handle(.flagsChanged(keyCode: UInt16(kVK_RightOption), modifiers: down ? .option : [], timestamp: time))
        }
        if remote {
            coordinator.appendSequencedPacket(source: source, externalSessionID: 73, seq: 0, pcm: pcm, canCaptureTarget: true)
        } else {
            let down = option(true, at: 1)
            let start = mode == .toggle ? option(false, at: 1.1) : down
            expect(start == .startRecording, "\(label) starts through the actual hotkey state machine")
            guard case .started(let token) = coordinator.beginSession(source: source) else { exit(1) }
            coordinator.appendPCM(pcm, token: token)
        }
        let card = enabled && !focused
        expect(coordinator.usesCursorOverlay == card && overlay.listening == card &&
               env.deliveryEngine.capturedSources.count == 1, "\(label) routes once, focused=\(focused) enabled=\(enabled)")
        coordinator.submitDevicePreview(source: source, text: "预览")
        expect(env.deliveryEngine.livePreviews == (card ? [] : ["预览"]), "\(label) preview respects route")
        if remote {
            coordinator.endSequencedSession(source: source, externalSessionID: 73, expectedFrames: 1, expectedSamples: 8000)
        } else {
            if mode == .toggle { _ = option(true, at: 2) }
            expect(option(false, at: 2.1) == .stopRecording, "\(label) stops via hotkey")
            coordinator.endSession(for: source)
        }
        expect(!overlay.listening && overlay.active == card && phases == (card ? [.listening(source: source), .transcribing(source: source)] : []),
               "\(label) enters POLISHING on release, including remote audio.end")
        env.asrs[0].onFinal?("原句", 42)
        env.polishEngine.pendingCompletion?("完整句。")
        guard let summary = env.completions.last else { exit(1) }
        if card {
            overlay.finish(summary.pendingEntry)
            expect(overlay.ready && overlay.draft?.text == "完整句。" && env.deliveryEngine.deliveredFinalTexts.isEmpty,
                   "\(label) ends in READY without writing")
            let result = summary.overlayResult(pasted: false, target: "Old target")
            if remote {
                expect(result?.t == "result" && result?.session == 73 && result?.text == "完整句。" &&
                       result?.pasted == false && result?.target == nil && result?.code == nil && result?.latency == 42,
                       "\(label) returns a complete retained result without an error")
            } else { expect(result == nil, "Local READY has no remote receipt") }
            overlay.dismiss()
        } else {
            expect(summary.pasted && summary.pendingEntry == nil && phases.isEmpty, "\(label) direct path stays free of cards")
        }
    }
}

for reason in ["no_focused_window", "non_editable_web_area", "navigation", "disabled", "secure", "window_changed",
               "active_app_changed", "element_changed", "user_intervened"] {
    let lost = InputFocusDecision.focusLost(reason)
    expect(!lost.acceptsDirectInput(isTerminal: true) && !lost.acceptsDirectInput(isTerminal: false),
           "Even a terminal must hand off on \(reason)")
}

do {
    let env = EnvBox()
    let coordinator = env.coordinator
    coordinator.cursorOverlayEnabled = { true }
    var handoffs: [(VoiceSessionPhase, String)] = []
    coordinator.onCursorOverlayPhase = { handoffs.append(($0, $1)) }
    let weakAX = InputFocusDecision.unknown("no_focused_element")
    env.deliveryEngine.hasFocusedInput = weakAX.acceptsDirectInput(isTerminal: true)
    guard case .started(let token) = coordinator.beginSession(source: .macBuiltIn) else { exit(1) }
    coordinator.appendPCM(makePCM(samples: 8000), token: token)
    coordinator.submitDevicePreview(source: .macBuiltIn, text: "已经输入")
    coordinator.submitDevicePreview(source: .macBuiltIn, text: "已经输入还有新词")
    coordinator.checkInputFocus()
    expect(handoffs.isEmpty && !weakAX.acceptsDirectInput(isTerminal: false), "Rex keeps its weak AX focus while ambiguous non-terminals use overlay")
    env.deliveryEngine.hasFocusedInput = InputFocusDecision.focusLost("window_changed").acceptsDirectInput(isTerminal: true)
    RunLoop.main.run(until: Date().addingTimeInterval(0.35))
    expect(handoffs.count == 1 && handoffs.first?.0 == .listening(source: .macBuiltIn) && handoffs.first?.1 == "已经输入还有新词",
           "150 ms focus monitor hands off REC with latest throttled preview")
    env.deliveryEngine.hasFocusedInput = true
    coordinator.submitDevicePreview(source: .macBuiltIn, text: "后续文字")
    env.scheduler.runAll()
    coordinator.endSession(token: token)
    expect(handoffs.last?.0 == .transcribing(source: .macBuiltIn) && handoffs.last?.1 == "后续文字", "REC continues streaming into POLISHING after takeover")
    env.asrs[0].onFinal?("完整原文", 53)
    env.polishEngine.pendingCompletion?("已经输入，还有新词和后续文字。")
    expect(env.deliveryEngine.livePreviews == ["已经输入"] && env.deliveryEngine.deliveredFinalTexts.isEmpty &&
           env.deliveryEngine.discardedWithConfirmed.isEmpty && env.completions.first?.pendingEntry?.final == "已经输入，还有新词和后续文字。",
           "Returning focus never edits the old preview, READY keeps the entire sentence")
}

for stage in ["transcribing", "polishing", "interrupt"] {
    let env = EnvBox(livePreview: false)
    let coordinator = env.coordinator
    coordinator.cursorOverlayEnabled = { true }
    let overlay = CursorOverlay()
    var received: [(VoiceSessionPhase, String)] = []
    coordinator.onCursorOverlayPhase = { phase, text in
        received.append((phase, text))
        overlay.followSession(phase, text: text)
    }
    guard case .started(let token) = coordinator.beginSession(source: .iphone, externalSessionID: 42) else { exit(1) }
    coordinator.appendPCM(makePCM(samples: 8000), token: token)
    env.asrs[0].onPreview?("转写中")
    coordinator.endSession(token: token)
    if stage == "transcribing" {
        env.deliveryEngine.hasFocusedInput = false
        coordinator.checkInputFocus()
    }
    env.asrs[0].onFinal?("本句完整原文", 57)
    if stage == "interrupt" { env.visualEngine.interrupt?() }
    if stage == "polishing" {
        env.deliveryEngine.hasFocusedInput = false
        coordinator.checkInputFocus()
    }
    let firstPhase: VoiceSessionPhase = stage == "transcribing" ? .transcribing(source: .iphone) : .polishing(source: .iphone)
    expect(received.first?.0 == firstPhase && received.first?.1 == (stage == "transcribing" ? "转写中" : "本句完整原文") &&
           overlay.active && !overlay.listening && env.visualEngine.cancelCount == 1, "\(stage) immediately presents POLISHING with the current text")
    // The target never posts events. Substitute the AX decision and delivery only.
    overlay.focusDecision = { _ in .editable }
    overlay.canType = { true }
    var delivered: [UUID] = []
    overlay.deliver = { _, draft in
        delivered.append(draft.entry.id)
        return env.historyStore.markTyped(id: draft.entry.id, appName: "Notes", bundleID: "com.apple.Notes")
    }
    overlay.select(InputTarget.capture(pid: getpid()), explicit: false)
    expect(delivered.isEmpty, "Preselection during \(stage) waits for final text")
    env.polishEngine.pendingCompletion?("本句完整定稿。")
    guard let summary = env.completions.first, let entry = summary.pendingEntry else { exit(1) }
    overlay.finish(entry)
    let receipt = summary.overlayResult(pasted: !overlay.ready, target: "Notes")
    expect(delivered == [entry.id] && !overlay.ready && env.historyStore.entries().map(\.id) == [entry.id] &&
           env.historyStore.entries().first?.outcome == .typed && receipt?.pasted == true && receipt?.target == "Notes" &&
           receipt?.text == "本句完整定稿。", "\(stage) preselection auto-delivers once, updates history in place and reports success")
}

for code in ["focus_lost", "partial_typed", "input_unverified", "permission_required", "waiting"] {
    let env = EnvBox(polishEnabled: false)
    let coordinator = env.coordinator
    coordinator.cursorOverlayEnabled = { true }
    var phases: [VoiceSessionPhase] = []
    coordinator.onCursorOverlayPhase = { phase, _ in phases.append(phase) }
    guard case .started(let token) = coordinator.beginSession(source: .voxchordKey, externalSessionID: 77) else { exit(1) }
    coordinator.appendPCM(makePCM(samples: 8000), token: token)
    coordinator.submitDevicePreview(source: .voxchordKey, text: "前半段")
    coordinator.endSession(token: token)
    env.deliveryEngine.deferFinalDelivery = true
    env.asrs[0].onFinal?("前半段和后半段", 74)
    if code == "waiting" {
        env.deliveryEngine.hasFocusedInput = false
        coordinator.checkInputFocus()
    } else {
        env.deliveryEngine.pendingFinalCompletion?(VoiceDeliveryOutcome(pasted: false, targetAppName: "Rex", targetBundleID: nil,
            failureCode: code, failureMessage: nil, copiedToClipboard: false, verified: false))
    }
    env.deliveryEngine.pendingFinalCompletion?(env.deliveryEngine.nextOutcome)
    guard let entry = env.completions.first?.pendingEntry else { exit(1) }
    expect(phases == [.delivering(source: .voxchordKey)] && env.completions.count == 1 && !coordinator.isActive &&
           entry.final == "前半段和后半段" && entry.outcome == .kept && env.historyStore.entries().map(\.id) == [entry.id],
           "\(code) during delivery retains one full READY entry even after a late success")
}

do {
    let env = EnvBox()
    env.coordinator.cursorOverlayEnabled = { true }
    guard case .started(let token) = env.coordinator.beginSession(source: .voxchordKey, externalSessionID: 91, canCaptureTarget: false) else { exit(1) }
    expect(env.coordinator.usesCursorOverlay, "Key reconnect guard routes unavailable target to overlay")
    env.coordinator.cancelSession(token: token, notifySource: true)
    expect(!env.coordinator.isActive && env.deliveryEngine.discardedWithConfirmed.isEmpty && env.aborts.last?.2 == true,
           "Remote cancel stops the source without deleting old text")
}

// Verify en & zh-Hans VoiceEngine.strings parity and busy/done/sent translations
do {
    let args = CommandLine.arguments
    if let resourcesFlagIndex = args.firstIndex(of: "--resources"),
       args.indices.contains(resourcesFlagIndex + 1) {
        let resourcesURL = URL(fileURLWithPath: args[resourcesFlagIndex + 1])
        let enPath = resourcesURL.appendingPathComponent("en.lproj/VoiceEngine.strings")
        let zhPath = resourcesURL.appendingPathComponent("zh-Hans.lproj/VoiceEngine.strings")
        let enDict = NSDictionary(contentsOf: enPath) as? [String: String] ?? [:]
        let zhDict = NSDictionary(contentsOf: zhPath) as? [String: String] ?? [:]
        expect(!enDict.isEmpty && Set(enDict.keys) == Set(zhDict.keys),
               "VoiceEngine.strings en and zh-Hans key sets match (\(enDict.count) keys)")
        expect(enDict["Other device is recording"] == "Other device is recording",
               "en VoiceEngine.strings has busy copy")
        expect(zhDict["Other device is recording"] == "其他设备正在录音",
               "zh-Hans VoiceEngine.strings has Chinese busy copy")
        expect(enDict["Done"] == "Done" && zhDict["Done"] == "已完成",
               "VoiceEngine.strings has bilingual Done copy")
        expect(enDict["Sent"] == "Sent" && zhDict["Sent"] == "已发送",
               "VoiceEngine.strings has bilingual Sent copy")
    }
}

print("\nSummary: \(totalChecks - failedChecks)/\(totalChecks) checks passed.")
exit(failedChecks == 0 ? 0 : 1)
