import Foundation
import SwiftUI
import UIKit

/// 一次「按住—说话—松开—回传」的完整状态机。
///
/// 关键行为：按下立即起振与采集；链路尚未就绪时把 20ms 帧缓存起来，
/// 连上后按顺序补发。这样用户不需要等连接动画结束再开口。
@MainActor
final class SessionModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case listening
        case transcribing
        case result
        case error
    }

    struct TextDeliveryOutcome: Equatable {
        let id: UInt64
        let pasted: Bool
        let sentReturn: Bool
        let target: String?
        let code: String?
        let message: String?
        let copiedOnMac: Bool
    }

    @Published private(set) var phase: Phase = .idle {
        didSet { if phase != oldValue { updateAudioStandby() } }
    }
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var transcript = ""
    @Published private(set) var liveTranscript = ""
    @Published private(set) var isUploading = false
    @Published private(set) var pasted = false
    @Published private(set) var lastResultCode: String?
    @Published private(set) var lastResultCopiedOnMac = false
    @Published private(set) var lastRecognitionResultID: UInt64 = 0
    @Published private(set) var isResending = false
    @Published private(set) var lastDeliveryOutcome: TextDeliveryOutcome?
    @Published private(set) var target: String?
    @Published private(set) var message: String?
    @Published private(set) var notice: String?
    @Published private(set) var micDenied = false
    @Published private(set) var copied = false
    @Published private(set) var clearGeneration = 0
    @Published private(set) var remoteFeatures = 0b1110
    let spectrumStore = SpectrumStore()
    let link: LinkClient
    private let audio = AudioCapture()
    private let analyzer = SpectrumAnalyzer()
    private let speechPreview = SpeechPreview()
    private let waveformTrace = WaveformTraceStore.shared
    private let isPreview: Bool
    private let previewMode: String?
    private let debugTTSText: String?
    private let debugBufferText: String?
    private var debugDidRun = false
    private var audioGeneration: UInt64 = 0
    private var audioStandbyTask: Task<Void, Never>?
    private var ownsAudioCapture = false
    private var audioColdStarting = false
    // Visual observation only; never delays capture, recognition or submission.
    @Published private var visualCaptureOffset: TimeInterval?
    var recordingVisualElapsed: TimeInterval? {
        guard phase == .listening else { return nil }
        if isPreview { return elapsed }
        guard link.phase.isReady else { return nil }
        if syntheticActive { return elapsed }
        guard let visualCaptureOffset else { return nil }
        return max(0, elapsed - visualCaptureOffset)
    }
    var recordingVisualEnding: PhosphorCollapse.Ending {
        let submitted = phase == .transcribing || phase == .result
        return submitted && (isPreview || link.phase.isReady) ? .sent : .cancelled
    }

    private var wantsRecording = false
    var isRecordingRequested: Bool { wantsRecording }
    private var session: UInt16 = 0
    private var activeSession: UInt16?
    private var activeSessionMacID: String?
    private var frames: UInt32 = 0
    private var samples = 0
    private var pending = Data()
    private var analysisWindow = Data()
    private var preRoll = Data()
    private var preRollSamplesAdded = 0
    private var buffered: [Data] = []
    /// 本次会话已发送/待补发的全部 20ms 音频块，用于 Mac 请求 audio.need 时重放。
    private var audioJournal: [Data] = []
    private var announcedSession = false
    private let maxBufferedChunks = IMicLink.sampleRate * IMicLink.maxSessionSeconds / IMicLink.frameSamples
    private var commitTimer: Timer?
    private var syntheticActive = false
    private var streaming = false
    private var pendingEnd = false
    private var timer: Timer?
    private var resultTimer: Timer?
    private var uploadTimer: Timer?
    private var submissionGeneration: UInt64 = 0
    private var endInFlight = false
    private var connectionTimer: Timer?
    private var previewTimer: Timer?
    private var previewSpectrumGeneration: UInt64 = 0
    private var syntheticTimer: Timer?
    private var syntheticData = Data()
    private var syntheticOffset = 0
    private var startedAt = Date()
    private var noticeTask: Task<Void, Never>?
    private var copiedTask: Task<Void, Never>?
    private var lastPreviewSent = Date.distantPast
    private var pendingLivePreview = ""
    private var lastLivePreviewSent = ""
    private var livePreviewGeneration: UInt64 = 0
    private var previewSendTask: Task<Void, Never>?
    private var activeResendSeq: Int?
    private var activeResendText = ""
    private var activeResendAction = "type"
    /// Remembers a timed-out or disconnected resend so a late `pasted=true` reply can still
    /// reconcile HELD state and an identical retry reuses `seq` for Mac-side idempotency.
    private var unconfirmedResend: (seq: Int, text: String, action: String)?
    private var deliveryOutcomeCounter: UInt64 = 0

    var shouldRetainUnpastedResult: Bool {
        guard !pasted,
              !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              link.resendSupported else {
            return false
        }
        return lastResultCode == "focus_lost" || lastResultCode == "permission_required"
    }

    init(link: LinkClient) {
        self.link = link
        #if DEBUG
        isPreview = ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("--ui-preview=") }
        previewMode = ProcessInfo.processInfo.arguments
            .first { $0.hasPrefix("--ui-preview=") }?
            .replacingOccurrences(of: "--ui-preview=", with: "")
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(where: { $0.hasPrefix("--debug-tts=") }) {
            var parts = [String(arguments[index].dropFirst("--debug-tts=".count))]
            var next = index + 1
            while next < arguments.count, !arguments[next].hasPrefix("--") {
                parts.append(arguments[next])
                next += 1
            }
            debugTTSText = parts.joined(separator: " ")
        } else {
            debugTTSText = nil
        }
        if let index = arguments.firstIndex(where: { $0.hasPrefix("--debug-buffer-tts=") }) {
            var parts = [String(arguments[index].dropFirst("--debug-buffer-tts=".count))]
            var next = index + 1
            while next < arguments.count, !arguments[next].hasPrefix("--") {
                parts.append(arguments[next])
                next += 1
            }
            debugBufferText = parts.joined(separator: " ")
        } else {
            debugBufferText = nil
        }
        #else
        isPreview = false
        previewMode = nil
        debugTTSText = nil
        debugBufferText = nil
        #endif

        link.onReady = { [weak self] _ in
            Task { @MainActor in
                self?.prepareHaptics()
                self?.handleLinkReady()
                self?.runDebugSpeechIfNeeded()
            }
        }
        link.onLost = { [weak self] in
            Task { @MainActor in self?.handleLinkLost() }
        }
        link.onResult = { [weak self] message in
            Task { @MainActor in self?.handle(message) }
        }
        link.onInputResult = { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                if result.status == "applied" {
                    self.transcript = ""
                    self.liveTranscript = ""
                    self.phase = .idle
                    self.clearGeneration += 1
                    self.showGestureNotice(L10n.text("Text field cleared"))
                } else {
                    self.showGestureNotice(LinkStatusText.text(code: result.code, message: result.message, fallback: L10n.text("This text field cannot be safely cleared")))
                    Haptics.shared.play(.error)
                }
            }
        }
        link.onTextDelivered = { [weak self] result in
            Task { @MainActor in self?.handleTextDelivered(result) }
        }
        link.onRemoteState = { phase in
            IMicLog.write("iphone.session", "remote state=\(phase)")
        }
        link.onAudioNeed = { [weak self] session, from in
            Task { @MainActor in self?.replayAudio(session: session, from: from) }
        }
        link.onSettings = { [weak self] features in
            Task { @MainActor in self?.applyRemoteFeatures(features) }
        }

        if isPreview {
            configurePreview()
        } else {
            prepareHaptics()
        }
    }

    // MARK: - Permissions / first press

    /// Prepare permission only. Foreground standby must not open the input device.
    func activateAudio() {
        guard !isPreview else { return }
        #if DEBUG
        // 模拟器联调用合成语音，不需要也不应该弹麦克风授权。
        if debugTTSText != nil || debugBufferText != nil { return }
        #endif
        // Foreground activation never requests permission. Only a real hold may do so.
        if AudioCapture.permissionGranted { micDenied = false }
    }

    func deactivateAudio() {
        audioStandbyTask?.cancel()
        audioStandbyTask = nil
        ownsAudioCapture = false
        audioColdStarting = false
        wantsRecording = false
        audioGeneration &+= 1
        audio.stop()
        preRoll.removeAll()
        stopVisualInput()
    }

    @discardableResult
    private func startAudioEngine() -> Bool {
        audioStandbyTask?.cancel()
        audioStandbyTask = nil
        if ownsAudioCapture, audio.isRunning, audio.matchesPreferredConfiguration { audio.setMonitoring(true); return true }
        // A Settings change or prior self-test invalidates the old capture, at the next hold.
        if audio.isRunning { audio.stop(); preRoll.removeAll() }
        ownsAudioCapture = true
        audioColdStarting = true
        audioGeneration &+= 1
        let generation = audioGeneration
        // Starts in the background: capture begins at once and PCM flows when the engine is up.
        audio.start(
            onVoiceProcessingRecovered: { [weak self] in
                guard let self, self.audioGeneration == generation else { return }
                self.showNotice(L10n.text("Voice processing was enabled automatically to restore recording."))
            },
            onChunk: { [weak self] data in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.audioGeneration == generation else { return }
                    self.handleLiveAudio(data)
                }
            },
            onBuffer: { [preview = speechPreview] buffer in
                preview.append(buffer)
            },
            onFailure: { [weak self] message in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.audioGeneration == generation else { return }
                    self.ownsAudioCapture = false
                    self.audioColdStarting = false
                    self.handleAudioFailure(message)
                }
            },
            completion: { [weak self] error in
                // AudioCapture delivers this on the main queue.
                MainActor.assumeIsolated {
                    guard let self, self.audioGeneration == generation else { return }
                    self.audioColdStarting = false
                    if let error {
                        self.ownsAudioCapture = false
                        self.audioGeneration &+= 1
                        self.handleAudioFailure(error is CaptureRouteError ? error.localizedDescription : L10n.text("Microphone failed to start"))
                        return
                    }
                    // 重启触感引擎，但不更改已运行的 playAndRecord 音频会话。
                    Haptics.shared.prepare(force: true)
                    if self.phase == .listening, self.wantsRecording {
                        self.visualCaptureOffset = Date().timeIntervalSince(self.startedAt)
                        Haptics.shared.play(.recordingStarted)
                    }
                }
            }
        )
        audio.setMonitoring(true)
        return true
    }

    /// MIC TEST uses the same serialized capture owner, so the previous lease
    /// must finish deactivating before self-test can activate the shared session.
    func microphoneTestCapture() -> AudioCapture {
        if phase == .listening { endListening(cancelled: true) }
        deactivateAudio()
        return audio
    }

    /// A short lease retains 150ms pre-roll for consecutive utterances; it never
    /// starts a cold engine and expires even while ASR/network work is pending.
    private func updateAudioStandby() {
        // An active MIC TEST must not arm the capture watchdog through phase changes.
        guard ownsAudioCapture else { return }
        if wantsRecording || phase == .listening {
            audio.setMonitoring(true)
            audioStandbyTask?.cancel()
            audioStandbyTask = nil
            return
        }
        audio.setMonitoring(false)
        guard !isPreview, audio.isRunning, audioStandbyTask == nil else { return }
        audioStandbyTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) }
            catch { return }
            guard let self, !Task.isCancelled, self.ownsAudioCapture, !self.wantsRecording,
                  self.phase != .listening else { return }
            self.audioStandbyTask = nil
            self.ownsAudioCapture = false
            self.audioColdStarting = false
            self.audioGeneration &+= 1
            self.audio.stop()
            self.preRoll.removeAll(keepingCapacity: true)
            IMicLog.write("iphone.power", "standby microphone stopped")
        }
    }

    #if DEBUG
    /// Runs only when explicitly launched for diagnostics. Never sends audio/input to Mac.
    func verifyStandbyAudio() async {
        guard !isPreview, AudioCapture.permissionGranted, phase == .idle else {
            IMicLog.write("iphone.power", "audio check skipped: requires idle and existing microphone permission")
            return
        }
        let cold = !audio.isRunning
        let began = Date()
        wantsRecording = true
        let started = startAudioEngine()
        let latency = Date().timeIntervalSince(began) * 1000
        IMicLog.write("iphone.power", "audio check cold=\(cold) started=\(started) startMs=\(Int(latency))")
        guard started else { wantsRecording = false; return }
        wantsRecording = false
        updateAudioStandby()
        do {
            try await Task.sleep(for: .seconds(1))
            wantsRecording = true
            _ = startAudioEngine() // Cancels the old lease, even for a running engine.
            try await Task.sleep(for: .seconds(5))
            guard audio.isRunning else {
                IMicLog.write("iphone.power", "audio check FAIL stale lease stopped active capture")
                deactivateAudio()
                return
            }
            wantsRecording = false
            updateAudioStandby()
            try await Task.sleep(for: .seconds(6))
            IMicLog.write("iphone.power", "audio check \(cold && !audio.isRunning ? "PASS" : "FAIL")")
        } catch { deactivateAudio() }
    }
    #endif

    private func handleAudioFailure(_ message: String) {
        wantsRecording = false
        if phase == .listening { endListening(cancelled: true) }
        deactivateAudio()
        // 热麦失败不能破坏已提交的识别或已完成的文字。
        if phase == .transcribing || phase == .result {
            showNotice(message)
            return
        }
        phase = .error
        self.message = message
        Haptics.shared.play(.error)
    }

    /// Within the short warm lease retain 150ms; cold standby receives no PCM.
    private func handleLiveAudio(_ data: Data) {
        guard !isPreview, !syntheticActive else { return }
        if phase == .listening {
            ingest(data)
        } else {
            preRoll.append(data)
            if preRoll.count > 4_800 {
                preRoll.removeFirst(preRoll.count - 4_800)
            }
            if preRoll.count % 2 == 1 { preRoll.removeFirst() }
        }
    }

    func beginListening() {
        guard !link.clearPending, !isResending, !spectrumStore.stringMotion.isClearing else { return }
        if isPreview {
            if phase == .listening {
                endListening(cancelled: false)
            } else {
                previewBegin()
            }
            return
        }
        guard phase != .listening, phase != .transcribing else { return }
        guard link.phase.isReady || link.hasPairedMac else {
            Haptics.shared.play(.pairingRequired)
            phase = .error
            message = L10n.text("Connect to your Mac before speaking")
            return
        }

        // 触觉确认必须发生在任何异步工作之前：按下即响应。
        Haptics.shared.play(.press)
        wantsRecording = true
        notice = nil

        if AudioCapture.permissionGranted {
            guard startAudioEngine() else {
                wantsRecording = false
                phase = .error
                message = L10n.text("Microphone failed to start")
                Haptics.shared.play(.error)
                return
            }
            startCapture()
        } else {
            Task {
                let granted = await AudioCapture.requestPermission()
                micDenied = !granted
                guard wantsRecording, UIApplication.shared.applicationState == .active else {
                    wantsRecording = false
                    return
                }
                guard granted else {
                    wantsRecording = false
                    phase = .error
                    message = L10n.text("Microphone access is off")
                    Haptics.shared.play(.error)
                    return
                }
                guard startAudioEngine() else {
                    wantsRecording = false
                    phase = .error
                    message = L10n.text("Microphone failed to start")
                    Haptics.shared.play(.error)
                    return
                }
                startCapture()
            }
        }
    }

    var livePreviewEnabled: Bool { remoteFeatures & 0b0001 != 0 }
    var snapReturnEnabled: Bool { remoteFeatures & 0b0010 != 0 }
    var pullDeleteEnabled: Bool { remoteFeatures & 0b0100 != 0 }
    var swipeCursorEnabled: Bool { remoteFeatures & 0b1000 != 0 }

    private func applyRemoteFeatures(_ features: Int) {
        remoteFeatures = features
        if !livePreviewEnabled {
            previewSendTask?.cancel()
            previewSendTask = nil
            pendingLivePreview = ""
            lastLivePreviewSent = ""
        } else if phase == .listening || phase == .transcribing {
            queueLivePreview(liveTranscript)
        }
    }

    private func startLivePreview() {
        guard phase == .listening, let session = activeSession else { return }
        livePreviewGeneration &+= 1
        let generation = livePreviewGeneration
        speechPreview.start { [weak self] text in
            guard let self = self,
                  self.livePreviewGeneration == generation,
                  self.session == session,
                  self.phase == .listening || self.phase == .transcribing || self.phase == .result else { return }
            self.liveTranscript = text
            self.queueLivePreview(text)
        }
    }

    private func queueLivePreview(_ text: String) {
        guard phase == .listening || phase == .transcribing,
              livePreviewEnabled, activeSession != nil else { return }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean != pendingLivePreview else { return }
        pendingLivePreview = clean
        let now = Date()
        let interval = now.timeIntervalSince(lastPreviewSent)
        if interval >= 0.20 {
            sendPendingLivePreview()
        } else if previewSendTask == nil {
            let generation = livePreviewGeneration
            previewSendTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard !Task.isCancelled, let self = self,
                      self.livePreviewGeneration == generation else { return }
                self.sendPendingLivePreview()
            }
        }
    }

    private func sendPendingLivePreview() {
        previewSendTask?.cancel()
        previewSendTask = nil
        guard phase == .listening || phase == .transcribing,
              livePreviewEnabled, activeSession != nil,
              announcedSession, link.phase.isReady else { return }
        let text = pendingLivePreview
        guard !text.isEmpty else { return }
        pendingLivePreview = ""
        guard text != lastLivePreviewSent else { return }
        lastLivePreviewSent = text
        lastPreviewSent = Date()
        IMicLog.write("iphone.preview", "send session=\(session) phase=\(phase) chars=\(text.count)")
        link.sendPreview(text)
    }

    /// 松手只结束 Speech 音频输入，不清空最后文字；Mac 最终识别立即并行进行。
    private func finishLivePreview() {
        speechPreview.finish()
        sendPendingLivePreview()
    }

    private func stopLivePreview() {
        livePreviewGeneration &+= 1
        speechPreview.stop()
        previewSendTask?.cancel()
        previewSendTask = nil
        pendingLivePreview = ""
        lastLivePreviewSent = ""
        lastPreviewSent = .distantPast
    }

    private func startCapture() {
        guard wantsRecording else { return }
        session = UInt16.random(in: 1...65535)
        activeSession = session
        activeSessionMacID = link.selectedMacID
        submissionGeneration &+= 1
        endInFlight = false
        isUploading = false
        uploadTimer?.invalidate()
        uploadTimer = nil
        frames = 0
        samples = 0
        pending.removeAll(keepingCapacity: true)
        analysisWindow.removeAll(keepingCapacity: true)
        buffered.removeAll(keepingCapacity: true)
        stopLivePreview()
        audioJournal.removeAll(keepingCapacity: true)
        announcedSession = false
        streaming = false
        pendingEnd = false
        connectionTimer?.invalidate()
        connectionTimer = nil
        transcript = ""
        liveTranscript = ""
        pasted = false
        lastResultCode = nil
        lastResultCopiedOnMac = false
        target = nil
        message = nil
        copied = false
        elapsed = 0
        startedAt = Date()
        visualCaptureOffset = audioColdStarting ? nil : 0
        phase = .listening
        syntheticActive = false
        waveformTrace.begin(source: .microphone)

        // 链路已就绪就立即宣告会话，让 Mac 立刻显示“正在听”。
        // 音频仍由 0.5 秒短按门限决定是否发送；短按会补发 audio.cancel。
        if link.phase.isReady {
            link.beginSession(session)
            announcedSession = true
        }
        IMicLog.write("iphone.session", "capture start session=\(session) ready=\(link.phase.isReady) preRollSamples=\(preRoll.count / 2) samples=\(samples)")

        // 预录 + 本地 0.5 秒：短按完全不会建立链接会话；按下瞬间已在采集。
        preRollSamplesAdded = preRoll.count / 2
        pending = preRoll
        preRoll.removeAll(keepingCapacity: true)
        if pending.count % 2 == 1 { pending.removeLast() }
        processPending()
        scheduleCommit()
        startTicker()

        startLivePreview()

        // 真正开始采集后才给“可以说话”的强触觉；冷启动由音频完成回调触发。
        if !audioColdStarting {
            Haptics.shared.play(.recordingStarted)
        }
    }

    private func processPending() {
        while pending.count >= 640 {
            let chunk = pending.prefix(640)
            pending.removeFirst(640)
            captureChunk(Data(chunk))
        }
    }

    /// 只有按住超过 0.5 秒才建立链路会话；短按在本地就被丢弃，不发送任何音频。
    /// 注意：音频引擎刚启动时 0.5 秒内可能还没攒够 8000 个样本，因此不能只检查一次；
    /// 后续每个音频回调都会再次尝试提交，否则整段音频会永远留在本地缓冲。
    private func scheduleCommit() {
        commitTimer?.invalidate()
        let timer = Timer(timeInterval: 0.5, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                if !self.streaming && self.samples - self.preRollSamplesAdded < IMicLink.minimumSamples {
                    IMicLog.write("iphone.session", "commit deferred session=\(self.session) samples=\(self.samples) preRoll=\(self.preRollSamplesAdded)")
                }
                self.maybeBeginStreaming()
            }
        }
        commitTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func maybeBeginStreaming() {
        guard phase == .listening, !streaming, activeSession != nil else { return }
        guard samples - preRollSamplesAdded >= IMicLink.minimumSamples else { return }
        guard link.phase.isReady else {
            armConnectionTimeout()
            return
        }
        beginStreaming()
        if !streaming { armConnectionTimeout() }
    }

    private func startTicker() {
        timer?.invalidate()
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func endListening(cancelled: Bool) {
        wantsRecording = false
        guard phase == .listening else { return }
        #if DEBUG
        if !cancelled, finishDemoUtterance() { return }
        #endif
        defer {
            if !isPreview {
                Task {
                    guard !wantsRecording else { return }
                    await speechPreview.prepareAuthorization()
                }
            }
        }
        timer?.invalidate()
        timer = nil
        commitTimer?.invalidate()
        commitTimer = nil
        syntheticTimer?.invalidate()
        syntheticTimer = nil
        syntheticActive = false
        syntheticData.removeAll()
        flushPending()
        elapsed = max(elapsed, Double(max(0, samples - preRollSamplesAdded)) / 16_000)

        if cancelled || samples - preRollSamplesAdded < IMicLink.minimumSamples {
            if !liveTranscript.isEmpty { transcript = liveTranscript }
            submissionGeneration &+= 1
            isUploading = false
            waveformTrace.cancel()
            connectionTimer?.invalidate()
            connectionTimer = nil
            if streaming || announcedSession { link.cancelSession(session) }
            IMicLog.write("iphone.session", "discard session=\(session) cancelled=\(cancelled) samples=\(samples) frames=\(frames) streamed=\(streaming) announced=\(announcedSession)")
            streaming = false
            announcedSession = false
            pendingEnd = false
            activeSession = nil
            activeSessionMacID = nil
            buffered.removeAll()
            pending.removeAll()
            audioJournal.removeAll(keepingCapacity: true)
            phase = .idle
            stopVisualInput(reset: true)
            preRoll.removeAll()
            stopLivePreview()
            showNotice(cancelled ? L10n.text("Canceled") : L10n.text("Recording too short. Please try again."))
            Haptics.shared.play(cancelled ? .cancelled : .tooShort)
            return
        }

        pendingEnd = true
        phase = .transcribing
        isUploading = true
        message = link.transport == .bluetooth
            ? L10n.text("Finishing audio upload over Bluetooth. The same Wi-Fi is faster…")
            : L10n.text("Sending remaining audio…")
        stopVisualInput()
        waveformTrace.finish()
        finishLivePreview()
        IMicLog.write("iphone.session", "release session=\(session) samples=\(samples) frames=\(frames) streaming=\(streaming) announced=\(announcedSession) buffered=\(buffered.count)")
        Haptics.shared.play(.release)
        beginStreaming()
        if streaming && pendingEnd {
            finishStreaming()
        } else if !streaming {
            // 还没连上：保留缓存，连接成功后立刻补发并结束。
            armConnectionTimeout()
        }
    }

    private func tick() {
        guard phase == .listening else { return }
        elapsed = Date().timeIntervalSince(startedAt)
        if samples >= IMicLink.sampleRate * IMicLink.maxSessionSeconds ||
            elapsed >= Double(IMicLink.maxSessionSeconds) {
            submitAtRecordingLimit()
        }
    }

    private func ingest(_ data: Data) {
        guard phase == .listening else { return }
        analyzeVisuals(data)
        let remainingBytes = max(0, (IMicLink.sampleRate * IMicLink.maxSessionSeconds - samples) * 2 - pending.count)
        pending.append(data.prefix(remainingBytes))
        processPending()
        if !streaming {
            maybeBeginStreaming()
        }
        if samples >= IMicLink.sampleRate * IMicLink.maxSessionSeconds {
            submitAtRecordingLimit()
        }
    }

    private func submitAtRecordingLimit() {
        guard phase == .listening else { return }
        endListening(cancelled: false)
        notice = L10n.text("The %@-minute recording limit was reached. Audio submitted automatically.", L10n.argument(IMicLink.maxSessionSeconds / 60))
        IMicLog.write("iphone.session", "recording limit auto-submit session=\(session) samples=\(samples)")
    }

    private func flushPending() {
        processPending()
        guard pending.count >= 2 else {
            pending.removeAll()
            return
        }
        let length = pending.count - pending.count % 2
        captureChunk(Data(pending.prefix(length)))
        pending.removeAll()
    }

    /// 缓存或发送一帧；FFT 独立按麦克风回调更新。samples 表示已采集，frames 表示已发送。
    private func captureChunk(_ chunk: Data) {
        guard phase == .listening, !chunk.isEmpty, chunk.count % 2 == 0 else { return }
        let remaining = IMicLink.sampleRate * IMicLink.maxSessionSeconds - samples
        guard remaining > 0 else { return }
        let chunk = chunk.count / 2 > remaining ? Data(chunk.prefix(remaining * 2)) : chunk
        samples += chunk.count / 2
        if streaming {
            sendChunk(chunk)
            return
        }
        buffered.append(chunk)
        // 缓存与整段硬上限一致；不能丢弃开头来让计数看似仍在范围内。
        if buffered.count > maxBufferedChunks {
            failActiveSession(L10n.text("Recording buffer full. This input has stopped."))
        }
    }

    /// 每次麦克风回调都更新频谱，而不是等 20ms 网络帧；滚动窗口保证频率分辨率。
    private func analyzeVisuals(_ data: Data) {
        guard phase == .listening else { return }
        analysisWindow.append(data)
        if analysisWindow.count > 2_048 {
            analysisWindow.removeFirst(analysisWindow.count - 2_048)
        }
        // Data 的单位是字节：1024 字节 = 512 个 16-bit 采样，填满 512 点 FFT。
        // 之前误传 512 字节，实际只有 256 个采样，低频被零填充糊掉。
        let length = min(1024, analysisWindow.count)
        guard length >= 320 else { return }
        let pcm = Data(analysisWindow.suffix(length))
        let analysis = analyzer.analyze(pcm)
        spectrumStore.update(analysis.bands, level: analysis.level)
        waveformTrace.append(bands: analysis.bands, level: analysis.level, rmsDB: analysis.rmsDB)
    }

    /// 停止视觉输入后只把目标归零，让现有惯性自然收回；不向原始波形缓存追加假静音。
    /// Speech 尾字排空和网络音频补发与视觉生命周期独立。
    private func stopVisualInput(reset: Bool = false) {
        previewSpectrumGeneration &+= 1
        previewTimer?.invalidate()
        previewTimer = nil
        analysisWindow.removeAll(keepingCapacity: true)
        if reset {
            spectrumStore.reset()
        } else {
            spectrumStore.update([CGFloat](repeating: 0, count: 44), level: 0)
        }
    }

    private func sendChunk(_ chunk: Data) {
        guard !chunk.isEmpty, chunk.count % 2 == 0 else { return }
        let seq = frames
        if audioJournal.count == Int(seq) {
            audioJournal.append(chunk)
        } else if Int(seq) < audioJournal.count {
            audioJournal[Int(seq)] = chunk
        } else {
            // 正常情况下不会发生；保持日志便于定位序号与日志长度脱节。
            IMicLog.write("iphone.session", "journal gap session=\(session) seq=\(seq) journal=\(audioJournal.count)")
            while audioJournal.count < Int(seq) { audioJournal.append(Data()) }
            audioJournal.append(chunk)
        }
        link.sendAudio(chunk, session: session, seq: seq)
        frames += 1
        if seq % 25 == 0 {
            IMicLog.write("iphone.session", "sent seq=\(seq) frames=\(frames) samples=\(samples) journal=\(audioJournal.count)")
        }
    }

    private func replayAudio(session requested: UInt16, from: UInt32) {
        guard requested == session || requested == activeSession,
              activeSession != nil,
              Int(from) < audioJournal.count else {
            IMicLog.write("iphone.session", "replay ignored session=\(requested) from=\(from) active=\(activeSession.map(String.init) ?? "nil") journal=\(audioJournal.count)")
            return
        }
        let start = Int(from)
        let end = audioJournal.count
        IMicLog.write("iphone.session", "replay session=\(requested) from=\(start) count=\(end - start) frames=\(frames)")
        for index in start..<end {
            link.sendAudio(audioJournal[index], session: requested, seq: UInt32(index))
        }
    }

    private func beginStreaming() {
        guard !streaming, activeSession != nil, link.phase.isReady else {
            IMicLog.write("iphone.session", "beginStreaming blocked session=\(session) active=\(activeSession != nil) ready=\(link.phase.isReady) buffered=\(buffered.count)")
            return
        }
        if let targetMacID = activeSessionMacID, targetMacID != link.selectedMacID {
            cancelForDeviceSwitch()
            return
        }
        streaming = true
        if !announcedSession {
            link.beginSession(session)
            announcedSession = true
        }
        IMicLog.write("iphone.session", "streaming session=\(session) buffered=\(buffered.count) samples=\(samples) frames=\(frames)")
        for chunk in buffered {
            sendChunk(chunk)
        }
        buffered.removeAll(keepingCapacity: true)
        connectionTimer?.invalidate()
        connectionTimer = nil
        // 连接前缓存的最后预览也须先于 audio.end 发出；不等待 Speech 收尾。
        sendPendingLivePreview()
        if pendingEnd { finishStreaming() }
    }

    private func finishStreaming() {
        guard pendingEnd, let active = activeSession, streaming, !endInFlight else { return }
        pendingEnd = false
        endInFlight = true
        let generation = submissionGeneration
        let uploadWait = max(30, Double(samples) / Double(IMicLink.sampleRate) * 2 + 15)
        uploadTimer?.invalidate()
        let timer = Timer(timeInterval: uploadWait, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.submissionGeneration == generation,
                      self.activeSession == active, self.endInFlight else { return }
                self.failActiveSession(L10n.text("Audio upload timed out. Local recognition text is kept. Copy it and retry."))
            }
        }
        uploadTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        link.endSession(active, samples: samples, frames: Int(frames)) { [weak self] sent in
            guard let self, self.submissionGeneration == generation,
                  self.activeSession == active, self.phase == .transcribing,
                  self.endInFlight else { return }
            self.endInFlight = false
            self.isUploading = false
            self.uploadTimer?.invalidate()
            self.uploadTimer = nil
            guard sent else {
                self.failActiveSession(L10n.text("Audio did not fully reach your Mac. Local recognition text is kept."))
                return
            }
            IMicLog.write("iphone.session", "audio.end drained session=\(active) samples=\(self.samples) frames=\(self.frames)")
            self.message = L10n.text("Recognizing…")
            self.startResultTimeout()
        }
    }

    private func armConnectionTimeout() {
        guard connectionTimer == nil else { return }
        let timer = Timer(timeInterval: 6, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                guard self.phase == .listening || self.phase == .transcribing, !self.streaming else {
                    return
                }
                self.abortForConnection()
            }
        }
        connectionTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func abortForConnection() {
        failActiveSession(L10n.text("Cannot connect to your Mac. Make sure VoxChord is open on your Mac."))
    }

    /// 失败只保留可复制文字，绝不把本机临时识别自动投递到其它设备。
    private func failActiveSession(_ reason: String, cancelRemote: Bool = true) {
        if cancelRemote, let activeSession, announcedSession { link.cancelSession(activeSession) }
        if !liveTranscript.isEmpty { transcript = liveTranscript }
        submissionGeneration &+= 1
        wantsRecording = false
        waveformTrace.cancel()
        timer?.invalidate(); timer = nil
        commitTimer?.invalidate(); commitTimer = nil
        connectionTimer?.invalidate(); connectionTimer = nil
        uploadTimer?.invalidate(); uploadTimer = nil
        resultTimer?.invalidate(); resultTimer = nil
        syntheticTimer?.invalidate(); syntheticTimer = nil
        preRoll.removeAll()
        buffered.removeAll()
        pending.removeAll()
        syntheticData.removeAll()
        audioJournal.removeAll(keepingCapacity: true)
        streaming = false
        pendingEnd = false
        endInFlight = false
        isUploading = false
        activeSession = nil
        activeSessionMacID = nil
        syntheticActive = false
        announcedSession = false
        stopLivePreview()
        phase = .error
        message = reason
        stopVisualInput()
        Haptics.shared.play(.error)
    }

    private func startResultTimeout() {
        resultTimer?.invalidate()
        // audio.end 在链路排空后，Mac 仍可能在向百炼上传真实积压音频。
        // 分别留出上传、最终识别及润色余量；不把 BLE 本地积压算成模型等待。
        let wait = max(30, Double(samples) / Double(IMicLink.sampleRate) * 2 + 15) + 90
        let generation = submissionGeneration
        let timer = Timer(timeInterval: wait, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.submissionGeneration == generation else { return }
                self.timeout()
            }
        }
        resultTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    // MARK: - FFT waveform history

    // MARK: - Debug speech (simulator without an input device)

    private func runDebugSpeechIfNeeded() {
        #if DEBUG
        guard let text = debugTTSText, !isPreview, !debugDidRun else { return }
        debugDidRun = true
        DebugSpeech.shared.synthesize(text) { [weak self] data in
            guard let self = self else { return }
            guard let data = data else {
                self.phase = .error
                self.message = L10n.text("Test speech generation failed")
                return
            }
            self.beginSynthetic(data)
        }
        #endif
    }

    #if DEBUG
    /// 仅 DEBUG：用确定性音调验证「先缓存、连上补发」，不依赖系统 TTS 冷启动。
    func startDebugBufferTone() {
        guard !debugDidRun else { return }
        debugDidRun = true
        var data = Data(capacity: 320_000)
        for index in 0..<160_000 {
            let value = sin(2 * Double.pi * 440 * Double(index) / 16_000) * 0.22
            var sample = Int16(max(-1, min(1, value)) * 32767).littleEndian
            withUnsafeBytes(of: &sample) { data.append(contentsOf: $0) }
        }
        beginSynthetic(data, requireReady: false)
    }
    #endif

    /// 仅 DEBUG：在链路未就绪时开始合成语音，用来验证「先缓存、连上补发」。
    func startDebugBufferTest() {
        #if DEBUG
        guard let text = debugBufferText, !debugDidRun else { return }
        debugDidRun = true
        DebugSpeech.shared.synthesize(text) { [weak self] data in
            guard let self = self else { return }
            guard let data = data else {
                self.phase = .error
                self.message = L10n.text("Test speech generation failed")
                return
            }
            self.beginSynthetic(data, requireReady: false)
        }
        #endif
    }

    private func beginSynthetic(_ data: Data, requireReady: Bool = true) {
        if requireReady, !link.phase.isReady { return }
        commitTimer?.invalidate()
        commitTimer = nil
        preRoll.removeAll()
        syntheticActive = true
        waveformTrace.begin(source: .synthetic)
        syntheticData = data
        syntheticOffset = 0
        session = UInt16.random(in: 1...65535)
        activeSession = session
        activeSessionMacID = link.selectedMacID
        submissionGeneration &+= 1
        endInFlight = false
        isUploading = false
        uploadTimer?.invalidate()
        uploadTimer = nil
        preRollSamplesAdded = 0
        frames = 0
        samples = 0
        pending.removeAll()
        analysisWindow.removeAll()
        buffered.removeAll()
        stopLivePreview()
        audioJournal.removeAll(keepingCapacity: true)
        announcedSession = false
        streaming = false
        pendingEnd = false
        transcript = ""
        liveTranscript = ""
        pasted = false
        lastResultCode = nil
        lastResultCopiedOnMac = false
        target = nil
        message = nil
        copied = false
        elapsed = 0
        startedAt = Date()
        phase = .listening
        spectrumStore.reset()
        if link.phase.isReady {
            beginStreaming()
        } else {
            armConnectionTimeout()
        }
        Haptics.shared.play(.recordingStarted)

        let timer = Timer(timeInterval: 0.02, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pumpSynthetic() }
        }
        syntheticTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func pumpSynthetic() {
        guard syntheticActive, phase == .listening else {
            syntheticTimer?.invalidate()
            syntheticTimer = nil
            return
        }
        if syntheticOffset >= syntheticData.count {
            syntheticTimer?.invalidate()
            syntheticTimer = nil
            elapsed = max(elapsed, Double(samples) / 16_000)
            syntheticActive = false
            pendingEnd = true
            phase = .transcribing
            isUploading = true
            message = L10n.text("Uploading audio…")
            stopVisualInput()
            waveformTrace.finish()
            if streaming {
                finishStreaming()
            } else {
                armConnectionTimeout()
            }
            Haptics.shared.play(.release)
            return
        }
        let end = min(syntheticOffset + 640, syntheticData.count)
        var chunk = syntheticData.subdata(in: syntheticOffset..<end)
        if chunk.count % 2 == 1 { chunk.removeLast() }
        guard !chunk.isEmpty else {
            syntheticOffset = syntheticData.count
            return
        }
        syntheticOffset += chunk.count
        analyzeVisuals(chunk)
        captureChunk(chunk)
        elapsed = Double(samples) / 16_000
        if samples >= IMicLink.sampleRate * IMicLink.maxSessionSeconds {
            submitAtRecordingLimit()
        }
    }

    // MARK: - Link events

    private func handleLinkReady() {
        IMicLog.write("iphone.session", "link ready phase=\(phase) session=\(session) announced=\(announcedSession) samples=\(samples) frames=\(frames) buffered=\(buffered.count)")
        guard phase == .listening || phase == .transcribing else { return }
        guard activeSession != nil else { return }
        if let targetMacID = activeSessionMacID, targetMacID != link.selectedMacID {
            cancelForDeviceSwitch()
            return
        }
        // 链路在按住的前 0.5 秒就绪时也不提前发送，等本地短按判定通过。
        guard pendingEnd || samples - preRollSamplesAdded >= IMicLink.minimumSamples else { return }
        beginStreaming()
    }

    private func handle(_ message: LinkMessage) {
        let isSourceBusy = message.t == "failure" && message.code == "source_busy"
        guard let active = activeSession ?? (isSourceBusy && (phase == .listening || phase == .transcribing) ? session : nil) else {
            IMicLog.write("iphone.session", "\(message.t) ignored no active session session=\(message.session ?? -1)")
            return
        }
        IMicLog.write("iphone.session", "receive \(message.t) session=\(message.session ?? -1) active=\(active) frames=\(frames) samples=\(samples)")
        if !isSourceBusy, let sid = message.session, sid != Int(active) { return }
        if isSourceBusy, let sid = message.session, sid != 0, sid != Int(active) { return }
        let wasListening = phase == .listening
        wantsRecording = false
        timer?.invalidate()
        timer = nil
        syntheticTimer?.invalidate()
        syntheticTimer = nil
        uploadTimer?.invalidate()
        uploadTimer = nil
        submissionGeneration &+= 1
        endInFlight = false
        isUploading = false
        buffered.removeAll()
        pending.removeAll()
        syntheticData.removeAll()
        if isSourceBusy {
            audio.setMonitoring(false)
            preRoll.removeAll()
            waveformTrace.cancel()
        }
        stopVisualInput(reset: isSourceBusy)
        activeSession = nil
        activeSessionMacID = nil
        streaming = false
        pendingEnd = false
        syntheticActive = false
        commitTimer?.invalidate()
        commitTimer = nil
        resultTimer?.invalidate()
        resultTimer = nil
        connectionTimer?.invalidate()
        connectionTimer = nil
        audioJournal.removeAll(keepingCapacity: true)
        announcedSession = false
        if message.t == "failure" {
            stopLivePreview()
            lastResultCode = message.code
            if isSourceBusy {
                let busyText = LinkStatusText.text(code: "source_busy", message: message.message, fallback: L10n.text("Another device is recording"))
                phase = .error
                self.message = busyText
                showNotice(busyText)
                if wasListening { updateAudioStandby() }
                Haptics.shared.play(.tap)
                return
            }
            phase = .error
            if !liveTranscript.isEmpty { transcript = liveTranscript }
            self.message = LinkStatusText.text(code: message.code, message: message.message, fallback: L10n.text("Recognition failed. Please retry."))
            Haptics.shared.play(.error)
            return
        }
        let text = (message.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            stopLivePreview()
            phase = .error
            if !liveTranscript.isEmpty { transcript = liveTranscript }
            self.message = L10n.text("Couldn't hear clearly. Please try again.")
            Haptics.shared.play(.warning)
            return
        }
        transcript = text
        self.message = nil
        pasted = message.pasted == true
        lastResultCode = message.code
        lastResultCopiedOnMac = message.copied == true
        target = message.target
        phase = .result
        lastRecognitionResultID &+= 1
        copied = false
        Haptics.shared.play(pasted ? .result : .warning)
    }

    @discardableResult
    func deliverRetainedText(_ text: String, sendReturn: Bool) -> Bool {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !isResending, phase != .listening, phase != .transcribing, !isUploading else {
            return false
        }
        guard clean.utf8.count <= IMicLink.maxDeliverTextBytes else {
            showNotice(LinkStatusText.text(code: "text_too_long", message: nil, fallback: L10n.text("Held text is too long to resend at once. Copy it from View result.")))
            Haptics.shared.play(.warning)
            return false
        }
        guard link.phase.isReady else {
            showNotice(L10n.text("Connect to your Mac before resending"))
            Haptics.shared.play(.warning)
            return false
        }
        guard link.resendSupported else {
            showNotice(LinkStatusText.text(code: "resend_unsupported", message: nil, fallback: L10n.text("Update VoxChord on your Mac to resend held text.")))
            Haptics.shared.play(.warning)
            return false
        }
        let action = sendReturn ? "type_and_return" : "type"
        let reuseSeq: Int?
        if let unconfirmed = unconfirmedResend, unconfirmed.text == clean, unconfirmed.action == action {
            reuseSeq = unconfirmed.seq
        } else {
            reuseSeq = nil
        }
        guard let seq = link.deliverText(clean, sendReturn: sendReturn, seq: reuseSeq) else { return false }
        isResending = true
        activeResendSeq = seq
        activeResendText = clean
        activeResendAction = action
        Haptics.shared.play(.tap)
        return true
    }

    private func handleTextDelivered(_ result: LinkMessage) {
        let delivered = result.pasted == true
        let sentReturn = delivered && result.status == "applied" && result.action == "type_and_return"
        let copiedOnMac = result.copied == true

        if isResending, let expectedSeq = activeResendSeq, result.seq == expectedSeq {
            isResending = false
            activeResendSeq = nil
            if delivered {
                unconfirmedResend = nil
                applySuccessfulDelivery(result, text: activeResendText, sentReturn: sentReturn, copiedOnMac: copiedOnMac)
            } else {
                let ambiguous = result.code == "timeout"
                    || result.code == "disconnected"
                    || result.code == "protocol_send"
                    || result.code == "cancelled"
                if ambiguous {
                    unconfirmedResend = (seq: expectedSeq, text: activeResendText, action: activeResendAction)
                } else {
                    unconfirmedResend = nil
                }
                pasted = false
                target = result.target ?? target
                lastResultCode = result.code
                lastResultCopiedOnMac = copiedOnMac
                if transcript.isEmpty { transcript = activeResendText }
                phase = .result
                if result.code == "focus_lost" {
                    showNotice(copiedOnMac
                        ? L10n.text("Still no text field · Copied to Mac clipboard & kept on string")
                        : L10n.text("Still no text field · Text kept on string"))
                } else if result.code == "timeout" {
                    showNotice(L10n.text("Resend timed out. Text is still held on the string."))
                } else {
                    showNotice(LinkStatusText.text(code: result.code, message: result.message, fallback: L10n.text("Could not type into your Mac. Text kept on string.")))
                }
                Haptics.shared.play(.error)
                deliveryOutcomeCounter &+= 1
                lastDeliveryOutcome = TextDeliveryOutcome(
                    id: deliveryOutcomeCounter,
                    pasted: false,
                    sentReturn: false,
                    target: result.target,
                    code: result.code,
                    message: result.message,
                    copiedOnMac: copiedOnMac
                )
            }
            return
        }

        // Late confirmation arriving after a timeout: reconcile HELD state so the user
        // cannot accidentally resend and double-paste text that Mac already typed.
        if !isResending, let unconfirmed = unconfirmedResend, result.seq == unconfirmed.seq {
            unconfirmedResend = nil
            if delivered {
                applySuccessfulDelivery(result, text: unconfirmed.text, sentReturn: sentReturn, copiedOnMac: copiedOnMac)
            }
        }
    }

    private func applySuccessfulDelivery(_ result: LinkMessage, text: String, sentReturn: Bool, copiedOnMac: Bool) {
        pasted = true
        target = result.target ?? target
        lastResultCode = result.code
        lastResultCopiedOnMac = copiedOnMac
        if sentReturn {
            transcript = ""
            liveTranscript = ""
            phase = .idle
            showGestureNotice(result.target.map { L10n.text("Sent to %@", L10n.argument($0)) } ?? L10n.text("Launch text"))
            Haptics.shared.play(.result)
        } else {
            transcript = text
            phase = .result
            if result.code == "return_disabled" {
                showNotice(LinkStatusText.text(code: result.code, message: result.message, fallback: L10n.text("Text typed into your Mac. Return launch is turned off in Mac settings.")))
            } else if result.code == "focus_lost" {
                showNotice(L10n.text("Text typed, but focus changed before pressing Return."))
            } else {
                showGestureNotice(result.target.map { L10n.text("Typed into %@", L10n.argument($0)) } ?? L10n.text("Typed into your Mac"))
            }
            Haptics.shared.play(.result)
        }
        deliveryOutcomeCounter &+= 1
        lastDeliveryOutcome = TextDeliveryOutcome(
            id: deliveryOutcomeCounter,
            pasted: true,
            sentReturn: sentReturn,
            target: result.target,
            code: result.code,
            message: result.message,
            copiedOnMac: copiedOnMac
        )
    }

    func clearHeldState() {
        if !pasted && phase == .result {
            transcript = ""
            liveTranscript = ""
            phase = .idle
        }
        lastResultCode = nil
        lastResultCopiedOnMac = false
        unconfirmedResend = nil
    }

    private func handleLinkLost() {
        if isResending {
            if let seq = activeResendSeq {
                unconfirmedResend = (seq: seq, text: activeResendText, action: activeResendAction)
            }
            isResending = false
            activeResendSeq = nil
            showNotice(L10n.text("Disconnected from your Mac. Held text is still on the string."))
        }
        guard phase == .listening || phase == .transcribing else { return }
        failActiveSession(L10n.text("Disconnected from your Mac. Local recognition text is kept."), cancelRemote: false)
    }

    private func timeout() {
        guard phase == .transcribing else { return }
        failActiveSession(L10n.text("Recognition timed out. Local text is kept. Copy it and retry."))
    }

    func cancelForDeviceSwitch() {
        wantsRecording = false
        guard phase == .listening || phase == .transcribing else {
            stopLivePreview()
            return
        }
        failActiveSession(L10n.text("Canceled the voice session on your previous Mac"))
        phase = .idle
        message = nil
        notice = L10n.text("Local recognition text is kept")
    }

    // MARK: - Actions

    func reset() {
        guard phase != .listening else { return }
        waveformTrace.cancel()
        submissionGeneration &+= 1
        wantsRecording = false
        endInFlight = false
        isUploading = false
        uploadTimer?.invalidate()
        uploadTimer = nil
        syntheticTimer?.invalidate()
        syntheticTimer = nil
        syntheticData.removeAll()
        if streaming { link.cancelSession(session) }
        timer?.invalidate()
        timer = nil
        commitTimer?.invalidate()
        commitTimer = nil
        resultTimer?.invalidate()
        resultTimer = nil
        connectionTimer?.invalidate()
        connectionTimer = nil
        preRoll.removeAll()
        syntheticActive = false
        buffered.removeAll()
        pending.removeAll()
        stopLivePreview()
        audioJournal.removeAll(keepingCapacity: true)
        announcedSession = false
        streaming = false
        pendingEnd = false
        activeSession = nil
        activeSessionMacID = nil
        phase = .idle
        message = nil
        notice = nil
        transcript = ""
        liveTranscript = ""
        pasted = false
        lastResultCode = nil
        lastResultCopiedOnMac = false
        target = nil
        stopVisualInput(reset: true)
    }

    /// 中心弦手势：回车 / 删除 / 左右移动光标。Mac 端设置关闭时会忽略。
    @discardableResult
    func sendInput(_ action: String) -> Bool {
        guard link.phase.isReady, phase != .listening, phase != .transcribing, !isUploading, !isResending,
              link.gestureReady, !link.clearPending else { return false }
        return link.sendInput(action)
    }

    func showGestureNotice(_ text: String?) {
        notice = text
        noticeTask?.cancel()
        guard let text else { return }
        noticeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            if self?.notice == text { self?.notice = nil }
        }
    }

    func copyTranscript(_ explicitText: String? = nil) {
        let value = explicitText ?? transcript
        guard !value.isEmpty else { return }
        UIPasteboard.general.string = value
        copied = true
        Haptics.shared.play(.copy)
        copiedTask?.cancel()
        copiedTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            guard !Task.isCancelled else { return }
            self?.copied = false
        }
    }

    func openMicrophoneSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    func prepareHaptics() {
        Haptics.shared.prepare()
    }

    func handleForeground() {
        Haptics.shared.prepare(force: true)
        link.activate()
        if AudioCapture.permissionGranted { micDenied = false }
        activateAudio()
    }

    func handleBackground() {
        if phase == .listening { endListening(cancelled: true) }
        link.enterBackground()
        deactivateAudio()
        Haptics.shared.stop()
    }

    private func showNotice(_ text: String) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }

    // MARK: - Preview

    private func configurePreview() {
        switch previewMode {
        #if DEBUG
        case "devices-manage-recording":
            phase = .listening
            elapsed = 2.8
        #endif
        case "listening":
            phase = .listening
            elapsed = 2.8
            spectrumStore.reset()
            startPreviewSpectrum()
        case "transcribing":
            phase = .transcribing
            elapsed = 3.4
            spectrumStore.reset()
        case "held":
            phase = .result
            transcript = L10n.text("Turn today's discussion about interaction details into a one-page brief. Keep the rhythm of hold to speak, release to type.##b37bdbc1")
            pasted = false
            lastResultCode = "focus_lost"
            lastResultCopiedOnMac = true
            target = "Finder"
            elapsed = 2.1
            spectrumStore.reset()
        case "result":
            phase = .result
            transcript = L10n.text("Turn today's discussion about interaction details into a one-page brief. Keep the rhythm of hold to speak, release to type.##b37bdbc1")
            pasted = true
            target = "Craft"
            elapsed = 2.3
            spectrumStore.reset()
        case "error-network":
            phase = .error
            message = LinkStatusText.text(code: "cloud_network", message: "remote fallback", fallback: "")
        case "error":
            phase = .error
            message = L10n.text("Couldn't hear clearly. Please try again.")
        default:
            phase = .idle
        }
    }

    private func previewBegin() {
        phase = .listening
        elapsed = 0
        transcript = ""
        message = nil
        spectrumStore.reset()
        #if DEBUG
        if DemoScript.shared.active { startDemoLiveText() } else { startPreviewSpectrum() }
        #else
        startPreviewSpectrum()
        #endif
    }

    #if DEBUG
    private var demoLiveTimer: Timer?

    /// Demo recordings only: play the utterance's synthesized speech through the same
    /// analyzer as the microphone (real waveform), revealing the words in step with it.
    private func startDemoLiveText() {
        guard DemoScript.shared.active else { return }
        let index = DemoScript.shared.currentIndex
        let words = Array(DemoScript.shared.beginUtterance().live)
        liveTranscript = ""
        demoLiveTimer?.invalidate()
        if let pcm = DemoScript.shared.speech[index], pcm.count > 640 {
            var offset = 0
            let total = pcm.count
            let timer = Timer(timeInterval: 0.02, repeats: true) { [weak self] timer in
                Task { @MainActor in
                    guard let self, self.phase == .listening, offset < total else { timer.invalidate(); return }
                    let end = min(offset + 640, total)      // 20 ms of 16-bit 16 kHz audio
                    self.analyzeVisuals(pcm.subdata(in: offset..<end))
                    self.elapsed = Double(end) / 32_000
                    offset = end
                    let shown = min(words.count, Int((Double(end) / Double(total) * Double(words.count)).rounded(.up)))
                    if shown != self.liveTranscript.count {
                        self.liveTranscript = String(words.prefix(shown))
                        DemoScript.shared.record("live", ["text": self.liveTranscript])
                    }
                }
            }
            demoLiveTimer = timer
            RunLoop.main.add(timer, forMode: .common)
            return
        }
        startPreviewSpectrum()   // speech not synthesized yet: keep the preview animation
        var shown = 0
        let pace = max(0.055, min(0.13, 2.0 / Double(max(1, words.count))))
        let timer = Timer(timeInterval: pace, repeats: true) { [weak self] timer in
            Task { @MainActor in
                guard let self, self.phase == .listening, shown < words.count else { timer.invalidate(); return }
                shown += 1
                self.liveTranscript = String(words.prefix(shown))
                DemoScript.shared.record("live", ["text": self.liveTranscript])
            }
        }
        demoLiveTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Demo recordings only: a release lands the scripted text as if the Mac typed it.
    private func finishDemoUtterance() -> Bool {
        guard isPreview, DemoScript.shared.active else { return false }
        demoLiveTimer?.invalidate(); demoLiveTimer = nil
        stopVisualInput()        // as on a real release: stop feeding, let the waveform settle
        let item = DemoScript.shared.finishUtterance()
        DemoScript.shared.record("release", ["live": liveTranscript])
        Haptics.shared.play(.release)      // as on a real release that is sent
        phase = .transcribing
        let polishes = DemoScript.shared.polishes
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(380))
            if polishes {
                DemoScript.shared.record("polish.start", ["raw": item.live])
                try? await Task.sleep(for: .milliseconds(1700))
            }
            guard let self, self.phase == .transcribing else { return }
            self.transcript = item.final
            self.pasted = true
            self.target = "Messages"
            self.phase = .result
            self.lastRecognitionResultID &+= 1
            Haptics.shared.play(.result)   // as when a real result arrives from the Mac
            DemoScript.shared.record("typed", ["raw": item.live, "final": item.final])
        }
        return true
    }
    #endif

    private func startPreviewSpectrum() {
        previewTimer?.invalidate()
        previewSpectrumGeneration &+= 1
        let generation = previewSpectrumGeneration
        let timer = Timer(timeInterval: 0.04, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                guard self.phase == .listening,
                      self.previewSpectrumGeneration == generation else { return }
                let t = Date().timeIntervalSinceReferenceDate
                var next = [CGFloat](repeating: 0, count: 44)
                for index in 0..<44 {
                    let x = CGFloat(index) / 43
                    let first = 0.70 * exp(-pow((x - (0.24 + 0.07 * CGFloat(sin(t * 0.72)))) / 0.07, 2))
                    let second = 0.52 * exp(-pow((x - (0.62 + 0.09 * CGFloat(sin(t * 0.51)))) / 0.09, 2))
                    let base = 0.05 + 0.035 * sin(t * 0.9 + Double(index) * 0.17)
                    next[index] = CGFloat(min(1, max(0, Double(first + second) + base)))
                }
                let level = CGFloat(0.45 + 0.28 * (0.5 + 0.5 * sin(t * 0.9)))
                self.spectrumStore.set(next, level: level)
                if self.phase == .listening { self.elapsed += 0.04 }
            }
        }
        previewTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
}
