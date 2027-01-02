import Foundation

/// Bilingual lookup for Mac 3-source voice engine, local mic, hotkey, and floating HUD.
/// Uses `mac/Resources/{en,zh-Hans}.lproj/VoiceEngine.strings` following the repo's `L10n.language` policy.
enum VoiceStrings {
    static func text(_ key: String, _ arguments: CVarArg...) -> String {
        localized(key, arguments: arguments, bundle: .main, language: L10n.language)
    }

    static func localized(
        _ key: String,
        arguments: [CVarArg] = [],
        bundle: Bundle = .main,
        language: String = L10n.language
    ) -> String {
        let english = bundle.path(forResource: "en", ofType: "lproj").flatMap(Bundle.init(path:))
        let selected = bundle.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:)) ?? english ?? bundle
        let englishText = english?.localizedString(forKey: key, value: key, table: "VoiceEngine") ?? key
        let value = selected.localizedString(forKey: key, value: englishText, table: "VoiceEngine")
        return arguments.isEmpty
            ? value
            : String(format: value, locale: Locale(identifier: language), arguments: arguments)
    }
}

/// Source-agnostic audio input origin for the Mac 3-source engine.
enum VoiceSource: String, Codable, Equatable, Hashable, CaseIterable {
    case voxchordKey = "voxchord_key"
    case iphone = "iphone"
    case macBuiltIn = "mac_built_in"

    /// Short uppercase English technical tag per AGENTS.md.
    var technicalLabel: String {
        switch self {
        case .voxchordKey: return "KEY"
        case .iphone: return "IPHONE"
        case .macBuiltIn: return "MAC"
        }
    }

    /// Localized user-facing source name.
    var displayName: String {
        switch self {
        case .voxchordKey: return VoiceStrings.text("VoxChord Key")
        case .iphone: return VoiceStrings.text("iPhone")
        case .macBuiltIn: return VoiceStrings.text("Mac")
        }
    }

    /// SF Symbol name representing this source.
    var symbolName: String {
        switch self {
        case .voxchordKey: return "key.radiowaves.forward"
        case .iphone: return "iphone"
        case .macBuiltIn: return "mic.fill"
        }
    }
}

/// Unified lifecycle phase for the active voice session.
enum VoiceSessionPhase: Equatable {
    case idle
    case listening(source: VoiceSource)
    case transcribing(source: VoiceSource)
    case polishing(source: VoiceSource)
    case delivering(source: VoiceSource)

    var source: VoiceSource? {
        switch self {
        case .idle: return nil
        case .listening(let source), .transcribing(let source), .polishing(let source), .delivering(let source):
            return source
        }
    }

    var isActive: Bool { source != nil }
}

/// Opaque session lease token issued by `VoiceSessionCoordinator` when a source acquires the lock.
struct VoiceSessionToken: Equatable, Hashable {
    let id: Int
    let source: VoiceSource
    let externalSessionID: Int?
}

/// Structured rejection / abort reasons, including the strict `source_busy` conflict code.
enum VoiceSessionRejectionReason: Equatable {
    case sourceBusy(activeSource: VoiceSource, requestedSource: VoiceSource)
    case clearInProgress
    case externalBusy
    case missingAPIKey
    case audioIncomplete
    case recordingLimit
    case timeout(code: String, message: String)
    case captureFailed(code: String, message: String)
    case asrFailed(code: String, message: String)

    var code: String {
        switch self {
        case .sourceBusy: return "source_busy"
        case .clearInProgress: return "clear_in_progress"
        case .externalBusy: return "busy"
        case .missingAPIKey: return "key"
        case .audioIncomplete: return "audio_incomplete"
        case .recordingLimit: return "recording_limit"
        case .timeout(let code, _): return code
        case .captureFailed(let code, _): return code
        case .asrFailed(let code, _): return code
        }
    }

    var localizedMessage: String {
        switch self {
        case .sourceBusy(let activeSource, _):
            return VoiceStrings.text("Other device is recording · %@", L10n.argument(activeSource.displayName))
        case .clearInProgress:
            return L10n.text("Clearing the text field. Please retry shortly.")
        case .externalBusy:
            return L10n.text("Your Mac is still processing. Please retry shortly.")
        case .missingAPIKey:
            return L10n.text("No Model Studio API Key configured on your Mac")
        case .audioIncomplete:
            return L10n.text("Audio data incomplete. This input was canceled.")
        case .recordingLimit:
            return L10n.text("Recordings can be up to %@ minutes", L10n.argument(IMicLink.maxSessionSeconds / 60))
        case .timeout(_, let message):
            return message
        case .captureFailed(_, let message):
            return message
        case .asrFailed(_, let message):
            return message
        }
    }
}

enum VoiceSessionStartResult: Equatable {
    case started(VoiceSessionToken)
    case alreadyActive(VoiceSessionToken)
    case rejected(VoiceSessionRejectionReason)
}

/// Any audio producer (Mac local mic, direct USB/BLE VoxChord Key driver, or remote iPhone adapter)
/// conforms to this protocol so the coordinator can immediately stop a conflicting or aborted source.
protocol VoiceAudioInputAdapter: AnyObject {
    var source: VoiceSource { get }
    func forceStop(reason: VoiceSessionRejectionReason)
}

// MARK: - Injectable Pipeline Contracts (Production + Unit Testing)

/// Streaming ASR engine abstraction (backed by `BailianASR` in production).
protocol VoiceASRSession: AnyObject {
    var previewEnabled: Bool { get set }
    var failureCode: String { get }
    var completionDeadline: Date? { get }
    var onPreview: ((String) -> Void)? { get set }
    var onConfirmed: ((String) -> Void)? { get set }
    var onFinal: ((String, Double) -> Void)? { get set }
    var onFailure: ((CloudFailure) -> Void)? { get set }
    var onError: ((String) -> Void)? { get set }
    var onVocabularyRejected: (() -> Void)? { get set }

    func start(key: String, endpoint: String, model: String, vocabulary: [String: Int])
    func append(_ pcm: Data)
    func end()
    func cancel()
}

/// Cancellable polish handle abstraction.
protocol VoicePolishHandle: AnyObject {
    func cancel()
}

struct VoicePolishRequestConfig {
    let enabled: Bool
    let provider: PolishProvider
    let key: String
    let model: String
    let endpoint: String
    let options: PolishOptions
    let glossary: [String]
    let hardDeadlineSeconds: TimeInterval
}

enum VoicePolishValidation {
    case valid
    case invalid(failure: CloudFailure, errorDescription: String)
}

/// Polish engine abstraction (backed by `DeepSeekClient` in production).
protocol VoicePolishEngine: AnyObject {
    func validate(_ config: VoicePolishRequestConfig) -> VoicePolishValidation
    func hardDeadline(for text: String, config: VoicePolishRequestConfig) -> TimeInterval
    func polish(
        text: String,
        config: VoicePolishRequestConfig,
        onFailure: @escaping (CloudFailure) -> Void,
        completion: @escaping (String?) -> Void
    ) -> VoicePolishHandle?
}

/// Visual polish highlight abstraction (backed by `TextPolishEffect` in production).
protocol VoicePolishVisualEngine: AnyObject {
    func beginSession()
    func prepareForDelivery(
        sessionID: Int,
        committedText: String,
        allowed: @escaping () -> Bool,
        interrupted: @escaping () -> Void
    )
    func deliverAfterSweep(_ action: @escaping () -> Void)
    func finishDelivery(succeeded: Bool, finalText: String, verified: Bool)
    func cancel()
}

struct VoiceDeliveryOutcome: Equatable {
    let pasted: Bool
    let targetAppName: String?
    let targetBundleID: String?
    let failureCode: String?
    let failureMessage: String?
    let copiedToClipboard: Bool?
    let verified: Bool
}

/// Target capture, streaming preview typing, voice-send command, and final delivery abstraction
/// (backed by `InputTarget` + `AppDelegate` delivery logic in production).
protocol VoiceInputDeliveryEngine: AnyObject {
    var committedInputText: String { get }
    var targetAppName: String? { get }
    var targetBundleID: String? { get }
    var allowsStreamingPreview: Bool { get }
    var hasFocusedInput: Bool { get }

    func captureTarget(source: VoiceSource, canCaptureTarget: Bool)
    func deliverLivePreview(_ text: String)
    func cancelPendingInputWork()
    func discardUnconfirmedInput(confirmedTranscript: String)
    func deliverVoiceSendReturn(completion: @escaping (Bool, String?) -> Void)
    func deliverFinalText(_ text: String, completion: @escaping (VoiceDeliveryOutcome) -> Void)
    func markLiveInputBlocked()
    func releaseTarget()
}

struct VoiceSessionConfiguration {
    var apiKey: String
    var asrEndpoint: String
    var asrModel: String
    var recognitionHotwords: [String: Int]
    var livePreviewEnabled: Bool
    var voiceSendCommandEnabled: Bool
    var polish: VoicePolishRequestConfig
    var minimumClipSamples: Int
    var maxSessionSeconds: Int
    var previewThrottleInterval: TimeInterval
    var audioResendInterval: TimeInterval
    var audioResendTimeout: TimeInterval
    var audioTransferTimeout: TimeInterval

    init(
        apiKey: String,
        asrEndpoint: String = ASRConfiguration.defaultEndpoint,
        asrModel: String = ASRConfiguration.model,
        recognitionHotwords: [String: Int] = [:],
        livePreviewEnabled: Bool = true,
        voiceSendCommandEnabled: Bool = true,
        polish: VoicePolishRequestConfig,
        minimumClipSamples: Int = IMicLink.minimumSamples,
        maxSessionSeconds: Int = IMicLink.maxSessionSeconds,
        previewThrottleInterval: TimeInterval = 0.22,
        audioResendInterval: TimeInterval = 0.8,
        audioResendTimeout: TimeInterval = 12,
        audioTransferTimeout: TimeInterval = 6
    ) {
        self.apiKey = apiKey
        self.asrEndpoint = asrEndpoint
        self.asrModel = asrModel
        self.recognitionHotwords = recognitionHotwords
        self.livePreviewEnabled = livePreviewEnabled
        self.voiceSendCommandEnabled = voiceSendCommandEnabled
        self.polish = polish
        self.minimumClipSamples = minimumClipSamples
        self.maxSessionSeconds = maxSessionSeconds
        self.previewThrottleInterval = previewThrottleInterval
        self.audioResendInterval = audioResendInterval
        self.audioResendTimeout = audioResendTimeout
        self.audioTransferTimeout = audioTransferTimeout
    }
}

struct VoiceSessionCompletion: Equatable {
    var pendingEntry: TextHistoryEntry? = nil
    let token: VoiceSessionToken
    let originalText: String
    let finalText: String
    let latencyMS: Double
    let pasted: Bool
    let targetAppName: String?
    let failureCode: String?
    let failureMessage: String?
    let copiedToClipboard: Bool?
    let polish: TextHistoryEntry.Polish?
    let polishFallback: Bool
    let polishFallbackIsCommand: Bool
    let isShortClip: Bool
    let isVoiceSendCommand: Bool
    let frames: Int
    let samples: Int

    // A preselected field may accept the draft synchronously as READY appears.
    // Otherwise the peer keeps the complete text, without a spurious failure.
    func overlayResult(pasted: Bool, target: String?) -> LinkMessage? {
        guard let session = token.externalSessionID else { return nil }
        return .result(session: session, text: finalText, latency: latencyMS,
                       pasted: pasted, target: pasted ? target : nil)
    }
}

/// Pure audio utility for computing normalized RMS energy from 16kHz Mono PCM16 frames.
enum VoiceAudioMeter {
    static func normalizedLevel(pcm16: Data) -> Double {
        guard pcm16.count >= 2 else { return 0 }
        var energy = 0.0
        let sampleCount = pcm16.count / 2
        pcm16.withUnsafeBytes { bytes in
            for index in stride(from: 0, to: sampleCount * 2, by: 2) {
                let value = Double(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: index, as: Int16.self)))
                energy += value * value
            }
        }
        return min(1.0, sqrt(energy / Double(max(1, sampleCount))) / 7000.0)
    }
}

// MARK: - Unified 3-Source Voice Session Coordinator

/// Source-agnostic single-session audio engine with strict first-come lock arbitration.
///
/// Pipeline:
/// `VoiceSource (Key / iPhone / Mac) -> 16kHz Mono PCM16 -> ShortClipGate ->
///  Device Preview + Bailian Streaming ASR -> DeepSeek Polish ->
///  TextPolishEffect -> InputTarget -> TextHistoryStore`
///
/// Arbitration invariant:
/// Once a source acquires the session lock, it stays protected until completion, explicit
/// cancellation, or fatal abort. Any competing source attempting to start or stream audio
/// is immediately rejected with `source_busy`, its registered input adapter is force-stopped,
/// and the active session continues uninterrupted.
final class VoiceSessionCoordinator {
    static let stateDidChangeNotification = Notification.Name("VoxChordVoiceSessionStateDidChange")
    static let sourceBusyNotification = Notification.Name("VoxChordVoiceSourceBusy")

    private struct PendingSequencedEnd {
        let externalSessionID: Int
        let frames: Int?
        let samples: Int?
    }

    static let terminatedSessionRetention: TimeInterval = 60
    private static let maxTerminatedSessions = 64

    private struct TerminatedSessionKey: Hashable {
        let source: VoiceSource
        let externalSessionID: Int
    }

    private struct TerminatedSessionRecord {
        let terminatedAt: Date
        var loggedLateDrop: Bool
    }

    private final class ActiveSession {
        let token: VoiceSessionToken
        let config: VoiceSessionConfiguration
        var cursorPrefix: CursorPrefix?
        var focusTimer: Timer?
        var pendingDelivery: (() -> Void)?
        var gate: ShortClipGate
        var phase: VoiceSessionPhase
        var frames = 0
        var samples = 0
        var receivedPackets = 0
        var broken = false
        var waitingForSeq: Int?
        var pendingEnd: PendingSequencedEnd?
        var lastAudioNeedAt = Date.distantPast
        var audioNeedCount = 0
        var startAt: Date
        var lastPacketAt: Date
        var stopAt: Date?
        var asr: VoiceASRSession?
        var polishTask: VoicePolishHandle?
        var polishDeadlineWork: DispatchWorkItem?
        var polishFinalChoice = PolishFinalChoice()
        var polishFallback = false
        var polishFallbackIsCommand = false
        var sessionPolish: TextHistoryEntry.Polish?
        var recognitionFinalReceived = false
        var asrPreviewActive = false
        var devicePreviewActive = false
        var confirmedTranscript = ""
        var transcriptText = ""
        var pendingPreview = ""
        var previewWork: DispatchWorkItem?
        var lastPreviewApplied = Date.distantPast
        var isSequenced = false

        init(token: VoiceSessionToken, config: VoiceSessionConfiguration, now: Date) {
            self.token = token
            self.config = config
            self.gate = ShortClipGate(minimumSamples: config.minimumClipSamples)
            self.phase = .listening(source: token.source)
            self.startAt = now
            self.lastPacketAt = now
        }
    }

    private let configProvider: () -> VoiceSessionConfiguration
    private let asrFactory: () -> VoiceASRSession
    private let polishEngine: VoicePolishEngine
    private let visualEngine: VoicePolishVisualEngine
    private let deliveryEngine: VoiceInputDeliveryEngine
    private let historyStoreProvider: () -> TextHistoryStore?
    private let nowProvider: () -> Date
    private let scheduleAfter: (TimeInterval, DispatchWorkItem) -> Void

    private var adapters: [VoiceSource: VoiceAudioInputAdapter] = [:]
    private var active: ActiveSession?
    private var nextInternalSessionID = 1
    /// Deduplicates rapid `source_busy` notifications from consecutive packets of the same rejected session.
    private var lastBusyNoticeKey: String?
    private var lastBusyNoticeAt = Date.distantPast
    /// Tombstones for recently failed, aborted, or completed sequenced sessions so late in-flight
    /// audio packets are silently discarded instead of implicitly creating a zombie session.
    private var terminatedSessions: [TerminatedSessionKey: TerminatedSessionRecord] = [:]

    var isClearingInput: () -> Bool = { false }
    var isExternalTextBusy: () -> Bool = { false }

    // MARK: - Observers / Integration Callbacks
    var cursorOverlayEnabled: () -> Bool = { false }
    var onNewRecording: ((VoiceSource) -> Void)?
    var onCursorOverlayPhase: ((VoiceSessionPhase, String) -> Void)?
    var onPhaseChanged: ((VoiceSessionPhase, VoiceSource?) -> Void)?
    var onAudioLevel: ((VoiceSource, Double, TimeInterval, Int) -> Void)?
    var onTranscriptChanged: ((String, Bool) -> Void)?
    var onSourceRejected: ((VoiceSessionRejectionReason, Int?) -> Void)?
    var onSessionCompleted: ((VoiceSessionCompletion) -> Void)?
    var onSessionAborted: ((VoiceSessionToken, VoiceSessionRejectionReason, Bool, String) -> Void)?
    var onAudioNeed: ((VoiceSessionToken, Int) -> Void)?
    var onCloudFailure: ((CloudFailure, PolishProvider, Bool) -> Void)?
    var onPolishConfigError: ((String) -> Void)?
    var onVocabularyRejected: (() -> Void)?
    var onRawASR: ((String) -> Void)?

    init(
        configProvider: @escaping () -> VoiceSessionConfiguration,
        asrFactory: @escaping () -> VoiceASRSession,
        polishEngine: VoicePolishEngine,
        visualEngine: VoicePolishVisualEngine,
        deliveryEngine: VoiceInputDeliveryEngine,
        historyStoreProvider: @escaping () -> TextHistoryStore?,
        nowProvider: @escaping () -> Date = Date.init,
        scheduleAfter: @escaping (TimeInterval, DispatchWorkItem) -> Void = { delay, item in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        }
    ) {
        self.configProvider = configProvider
        self.asrFactory = asrFactory
        self.polishEngine = polishEngine
        self.visualEngine = visualEngine
        self.deliveryEngine = deliveryEngine
        self.historyStoreProvider = historyStoreProvider
        self.nowProvider = nowProvider
        self.scheduleAfter = scheduleAfter
    }

    // MARK: - Live State Inspection

    var activeToken: VoiceSessionToken? { active?.token }
    var usesCursorOverlay: Bool { active?.cursorPrefix != nil }
    var activeSource: VoiceSource? { active?.token.source }
    var phase: VoiceSessionPhase { active?.phase ?? .idle }
    var isActive: Bool { active != nil }
    var activeFrames: Int { active?.frames ?? 0 }
    var activeSamples: Int { active?.samples ?? 0 }
    var activeStopAt: Date? { active?.stopAt }
    var activeTranscript: String { active?.transcriptText ?? "" }

    // MARK: - Adapter Registration

    func registerAdapter(_ adapter: VoiceAudioInputAdapter) {
        adapters[adapter.source] = adapter
    }

    func unregisterAdapter(for source: VoiceSource) {
        adapters.removeValue(forKey: source)
    }

    // MARK: - Strict First-Come Lock Acquisition

    @discardableResult
    func beginSession(
        source: VoiceSource,
        externalSessionID: Int? = nil,
        canCaptureTarget: Bool = true,
        cursorPrefix: CursorPrefix? = nil
    ) -> VoiceSessionStartResult {
        if isClearingInput() {
            let reason = VoiceSessionRejectionReason.clearInProgress
            rejectIncoming(source: source, externalSessionID: externalSessionID, reason: reason)
            return .rejected(reason)
        }
        if isExternalTextBusy() {
            let reason = VoiceSessionRejectionReason.externalBusy
            rejectIncoming(source: source, externalSessionID: externalSessionID, reason: reason)
            return .rejected(reason)
        }

        if let existing = active {
            if existing.token.source == source,
               let externalSessionID,
               existing.token.externalSessionID == externalSessionID {
                IMicLog.write("mac.voice", "duplicate start source=\(source.rawValue) ext=\(externalSessionID)")
                return .alreadyActive(existing.token)
            }
            // Strict first-come lock: reject the newcomer, force-stop it, keep the active session intact.
            let reason = VoiceSessionRejectionReason.sourceBusy(
                activeSource: existing.token.source,
                requestedSource: source
            )
            IMicLog.write(
                "mac.voice",
                "source_busy active=\(existing.token.source.rawValue) requested=\(source.rawValue) ext=\(externalSessionID ?? -1)"
            )
            rejectIncoming(source: source, externalSessionID: externalSessionID, reason: reason)
            return .rejected(reason)
        }

        let config = configProvider()
        guard !config.apiKey.isEmpty else {
            let reason = VoiceSessionRejectionReason.missingAPIKey
            IMicLog.write("mac.voice", "start rejected missing key source=\(source.rawValue)")
            rejectIncoming(source: source, externalSessionID: externalSessionID, reason: reason)
            return .rejected(reason)
        }

        let token = VoiceSessionToken(
            id: nextInternalSessionID,
            source: source,
            externalSessionID: externalSessionID
        )
        nextInternalSessionID += 1
        if let externalSessionID {
            terminatedSessions.removeValue(
                forKey: TerminatedSessionKey(source: source, externalSessionID: externalSessionID)
            )
        }

        let session = ActiveSession(token: token, config: config, now: nowProvider())
        let overlayEnabled = cursorOverlayEnabled()
        session.cursorPrefix = overlayEnabled && source == .macBuiltIn ? cursorPrefix : nil
        session.isSequenced = externalSessionID != nil
        active = session
        lastBusyNoticeKey = nil

        if session.cursorPrefix == nil {
            onNewRecording?(source)
            deliveryEngine.captureTarget(source: source, canCaptureTarget: canCaptureTarget)
            if overlayEnabled && (!canCaptureTarget || !deliveryEngine.hasFocusedInput) {
                session.cursorPrefix = CursorPrefix()
                deliveryEngine.releaseTarget()
            } else {
                visualEngine.beginSession()
                if overlayEnabled {
                    let timer = Timer(timeInterval: 0.15, repeats: true) { [weak self] timer in
                        guard let self, self.activeToken == token else { timer.invalidate(); return }
                        self.checkInputFocus()
                    }
                    session.focusTimer = timer
                    RunLoop.main.add(timer, forMode: .common)
                }
            }
        }

        IMicLog.write("mac.voice", "start id=\(token.id) source=\(source.rawValue) ext=\(externalSessionID ?? -1)")
        emitPhaseChange(.listening(source: source), source: source)
        return .started(token)
    }

    // A handoff keeps the same ASR, polish task and lease. Never roll back a preview
    // in a field the user has left, even if the session is subsequently cancelled.
    func checkInputFocus() {
        guard let session = active, session.cursorPrefix == nil, cursorOverlayEnabled(),
              !deliveryEngine.hasFocusedInput else { return }
        handoffToCursorOverlay(session)
    }

    private func handoffToCursorOverlay(_ session: ActiveSession) {
        guard active === session, session.cursorPrefix == nil, cursorOverlayEnabled() else { return }
        session.cursorPrefix = CursorPrefix()
        session.focusTimer?.invalidate()
        session.focusTimer = nil
        deliveryEngine.cancelPendingInputWork()
        deliveryEngine.releaseTarget()
        visualEngine.cancel()
        showOverlay(session)
        // AX verification can still be waiting on a scheduled retry. Settle it now
        // using the full final text captured before any keyboard revisions.
        session.pendingDelivery?()
    }

    private func showOverlay(_ session: ActiveSession) {
        let text = session.recognitionFinalReceived ? session.confirmedTranscript :
            (session.pendingPreview.isEmpty ? session.transcriptText : session.pendingPreview)
        onCursorOverlayPhase?(session.phase, text)
    }

    private func rejectIncoming(
        source: VoiceSource,
        externalSessionID: Int?,
        reason: VoiceSessionRejectionReason
    ) {
        adapters[source]?.forceStop(reason: reason)
        onSourceRejected?(reason, externalSessionID)
        if case .sourceBusy(let activeSource, let requestedSource) = reason {
            NotificationCenter.default.post(
                name: Self.sourceBusyNotification,
                object: self,
                userInfo: [
                    "activeSource": activeSource.rawValue,
                    "requestedSource": requestedSource.rawValue
                ]
            )
        }
    }

    // MARK: - Direct PCM Streaming (Mac Built-In Mic / Direct Hardware Key)

    func appendPCM(_ pcm: Data, token: VoiceSessionToken) {
        guard let session = active, session.token == token, !session.broken, session.stopAt == nil else {
            return
        }
        ingestPCM(pcm, into: session)
    }

    func endSession(token: VoiceSessionToken) {
        guard let session = active, session.token == token, session.stopAt == nil else { return }
        completeEnd(session)
    }

    func endSession(for source: VoiceSource) {
        guard let session = active, session.token.source == source, session.stopAt == nil else { return }
        completeEnd(session)
    }

    func cancelSession(token: VoiceSessionToken, notifySource: Bool = false, message: String? = nil) {
        guard let session = active, session.token == token else { return }
        let msg = message ?? L10n.text("This input was canceled")
        abortActive(
            notifySource: notifySource,
            reason: .captureFailed(code: "cancelled", message: msg)
        )
    }

    func cancelSession(for source: VoiceSource, externalSessionID: Int? = nil, notifySource: Bool = false, message: String? = nil) {
        guard let session = active, session.token.source == source else { return }
        if let externalSessionID, session.token.externalSessionID != externalSessionID { return }
        let msg = message ?? L10n.text("This input was canceled")
        abortActive(
            notifySource: notifySource,
            reason: .captureFailed(code: "cancelled", message: msg)
        )
    }

    func abortActiveSession(
        for source: VoiceSource? = nil,
        notifySource: Bool,
        reason: VoiceSessionRejectionReason
    ) {
        if let source, active?.token.source != source { return }
        abortActive(notifySource: notifySource, reason: reason)
    }

    // MARK: - Sequenced Remote Audio Streaming (iPhone / BLE LinkServer)

    func isTerminatedSequencedSession(source: VoiceSource, externalSessionID: Int) -> Bool {
        let now = nowProvider()
        let key = TerminatedSessionKey(source: source, externalSessionID: externalSessionID)
        guard let record = terminatedSessions[key] else { return false }
        if now.timeIntervalSince(record.terminatedAt) > Self.terminatedSessionRetention {
            terminatedSessions.removeValue(forKey: key)
            return false
        }
        return true
    }

    private func pruneTerminatedSessions(now: Date) {
        terminatedSessions = terminatedSessions.filter {
            now.timeIntervalSince($0.value.terminatedAt) <= Self.terminatedSessionRetention
        }
        if terminatedSessions.count > Self.maxTerminatedSessions {
            let overflow = terminatedSessions.count - Self.maxTerminatedSessions
            let oldestKeys = terminatedSessions
                .sorted { $0.value.terminatedAt < $1.value.terminatedAt }
                .prefix(overflow)
                .map(\.key)
            for key in oldestKeys {
                terminatedSessions.removeValue(forKey: key)
            }
        }
    }

    private func recordTerminatedSession(_ token: VoiceSessionToken) {
        guard let externalSessionID = token.externalSessionID else { return }
        let now = nowProvider()
        let key = TerminatedSessionKey(source: token.source, externalSessionID: externalSessionID)
        terminatedSessions[key] = TerminatedSessionRecord(terminatedAt: now, loggedLateDrop: false)
        pruneTerminatedSessions(now: now)
    }

    private func shouldDropLatePacket(source: VoiceSource, externalSessionID: Int, seq: Int) -> Bool {
        let now = nowProvider()
        let key = TerminatedSessionKey(source: source, externalSessionID: externalSessionID)
        guard var record = terminatedSessions[key] else { return false }
        if now.timeIntervalSince(record.terminatedAt) > Self.terminatedSessionRetention {
            terminatedSessions.removeValue(forKey: key)
            return false
        }
        if !record.loggedLateDrop {
            record.loggedLateDrop = true
            terminatedSessions[key] = record
            IMicLog.write("mac.voice", "ignore late packet source=\(source.rawValue) ext=\(externalSessionID) seq=\(seq)")
        }
        return true
    }

    func appendSequencedPacket(
        source: VoiceSource,
        externalSessionID: Int,
        seq: Int,
        pcm: Data,
        canCaptureTarget: Bool
    ) {
        if shouldDropLatePacket(source: source, externalSessionID: externalSessionID, seq: seq) {
            return
        }

        if active == nil {
            IMicLog.write("mac.voice", "implicit start source=\(source.rawValue) ext=\(externalSessionID) seq=\(seq)")
            let result = beginSession(
                source: source,
                externalSessionID: externalSessionID,
                canCaptureTarget: canCaptureTarget
            )
            guard case .started = result else { return }
        }

        guard let session = active else { return }

        if session.token.source != source {
            let noticeKey = "\(source.rawValue):\(externalSessionID)"
            let now = nowProvider()
            if lastBusyNoticeKey != noticeKey || now.timeIntervalSince(lastBusyNoticeAt) >= 0.8 {
                lastBusyNoticeKey = noticeKey
                lastBusyNoticeAt = now
                let reason = VoiceSessionRejectionReason.sourceBusy(
                    activeSource: session.token.source,
                    requestedSource: source
                )
                rejectIncoming(source: source, externalSessionID: externalSessionID, reason: reason)
            }
            return
        }

        guard session.token.externalSessionID == externalSessionID, !session.broken else {
            return
        }

        let expected = session.frames
        if let waiting = session.waitingForSeq {
            if seq < waiting { return }
            if seq > waiting {
                requestAudioNeed(session, from: waiting)
                return
            }
            session.waitingForSeq = nil
            IMicLog.write("mac.voice", "replay filled seq=\(seq) frames=\(expected)")
        }

        if seq > expected {
            IMicLog.write("mac.voice", "gap ext=\(externalSessionID) expected=\(expected) received=\(seq)")
            requestAudioNeed(session, from: expected)
            return
        }
        if seq < expected {
            return
        }

        ingestPCM(pcm, into: session)

        if let pending = session.pendingEnd,
           active === session,
           pending.frames == session.frames,
           pending.samples == session.samples {
            session.pendingEnd = nil
            IMicLog.write("mac.voice", "replay completed end ext=\(externalSessionID) frames=\(session.frames)")
            completeEnd(session)
        }
    }

    func endSequencedSession(
        source: VoiceSource,
        externalSessionID: Int,
        expectedFrames: Int?,
        expectedSamples: Int?
    ) {
        guard let session = active,
              session.token.source == source,
              session.token.externalSessionID == externalSessionID else {
            return
        }
        let targetFrames = expectedFrames ?? -1
        let targetSamples = expectedSamples ?? -1
        IMicLog.write("mac.voice", "end ext=\(externalSessionID) frames=\(session.frames)/\(targetFrames) samples=\(session.samples)/\(targetSamples)")
        if targetFrames == session.frames, targetSamples == session.samples {
            completeEnd(session)
            return
        }
        if targetFrames > session.frames {
            session.pendingEnd = PendingSequencedEnd(
                externalSessionID: externalSessionID,
                frames: expectedFrames,
                samples: expectedSamples
            )
            requestAudioNeed(session, from: session.frames)
        } else {
            session.pendingEnd = nil
            completeEnd(session)
        }
    }

    // MARK: - Device / On-Edge Preview

    func submitDevicePreview(source: VoiceSource, text: String) {
        guard let session = active,
              session.token.source == source,
              session.config.livePreviewEnabled || session.cursorPrefix != nil,
              !session.recognitionFinalReceived else {
            return
        }
        if !text.isEmpty, !session.devicePreviewActive {
            session.devicePreviewActive = true
            cancelPreview(session)
            IMicLog.write("mac.preview", "source=device(\(source.rawValue)) until session ends")
        }
        handlePreview(text, session: session)
    }

    // MARK: - Watchdog Tick

    func tick() {
        guard let session = active else { return }
        let now = nowProvider()
        if let waiting = session.waitingForSeq {
            if now.timeIntervalSince(session.lastAudioNeedAt) > session.config.audioResendInterval {
                requestAudioNeed(session, from: waiting)
            }
            if now.timeIntervalSince(session.lastPacketAt) > session.config.audioResendTimeout {
                abortActive(
                    notifySource: true,
                    reason: .timeout(
                        code: "audio_resend_timeout",
                        message: L10n.text("Audio resend timed out. This input was canceled.")
                    )
                )
            }
            return
        }
        if session.stopAt == nil {
            if now.timeIntervalSince(session.lastPacketAt) > session.config.audioTransferTimeout {
                abortActive(
                    notifySource: true,
                    reason: .timeout(
                        code: "audio_transfer_timeout",
                        message: L10n.text("Audio transfer timed out. This input was canceled.")
                    )
                )
            }
        } else if let deadline = session.asr?.completionDeadline, now > deadline {
            abortActive(
                notifySource: true,
                reason: .timeout(
                    code: "recognition_timeout",
                    message: L10n.text("Timed out waiting for recognition")
                )
            )
        }
    }

    // MARK: - Core Pipeline Execution

    private func ingestPCM(_ pcm: Data, into session: ActiveSession) {
        guard active === session, !session.broken else { return }
        session.frames += 1
        session.samples += pcm.count / 2
        session.receivedPackets += 1
        session.lastPacketAt = nowProvider()

        if session.samples > IMicLink.sampleRate * session.config.maxSessionSeconds {
            abortActive(notifySource: true, reason: .recordingLimit)
            return
        }

        do {
            if let accepted = try session.gate.append(pcm) {
                if session.asr == nil { startRecognition(session) }
                guard active === session, !session.broken else { return }
                session.asr?.append(accepted)
            }
        } catch {
            abortActive(notifySource: true, reason: .audioIncomplete)
            return
        }

        let level = VoiceAudioMeter.normalizedLevel(pcm16: pcm)
        let elapsed = Double(session.samples) / Double(IMicLink.sampleRate)
        onAudioLevel?(session.token.source, level, elapsed, session.samples)
    }

    private func requestAudioNeed(_ session: ActiveSession, from seq: Int) {
        guard active === session, seq >= 0 else { return }
        session.waitingForSeq = seq
        session.lastAudioNeedAt = nowProvider()
        session.audioNeedCount += 1
        onAudioNeed?(session.token, seq)
    }

    private func startRecognition(_ session: ActiveSession) {
        guard active === session, session.asr == nil, session.gate.isOpen else { return }
        let token = session.token
        IMicLog.write("mac.voice", "recognition start id=\(token.id) source=\(token.source.rawValue) samples=\(session.samples)")
        let recognizer = asrFactory()
        session.asr = recognizer
        recognizer.previewEnabled = true
        recognizer.onPreview = { [weak self] text in
            self?.handleASRPreview(text, token: token)
        }
        recognizer.onConfirmed = { [weak self] text in
            self?.handleConfirmedText(text, token: token)
        }
        recognizer.onFinal = { [weak self] text, latency in
            self?.handleFinalRecognition(token: token, text: text, latency: latency)
        }
        recognizer.onFailure = { [weak self] failure in
            guard let self, self.active?.token == token else { return }
            self.onCloudFailure?(failure, .bailian, true)
        }
        recognizer.onError = { [weak self, weak recognizer] message in
            guard let self, self.active?.token == token else { return }
            self.onCloudFailure?(.service, .bailian, true)
            self.abortActive(
                notifySource: true,
                reason: .asrFailed(code: recognizer?.failureCode ?? "asr", message: message)
            )
        }
        recognizer.onVocabularyRejected = { [weak self] in
            self?.onVocabularyRejected?()
        }
        recognizer.start(
            key: session.config.apiKey,
            endpoint: session.config.asrEndpoint,
            model: session.config.asrModel,
            vocabulary: session.config.recognitionHotwords
        )
    }

    private func completeEnd(_ session: ActiveSession) {
        guard active === session else { return }
        session.pendingEnd = nil
        if session.waitingForSeq != nil { return }

        guard session.gate.isOpen else {
            let token = session.token
            let frames = session.frames
            let samples = session.samples
            let target = deliveryEngine.targetAppName
            cancelPreview(session)
            if session.cursorPrefix == nil {
                deliveryEngine.discardUnconfirmedInput(confirmedTranscript: session.confirmedTranscript)
            }
            releaseSession(session)
            let summary = VoiceSessionCompletion(
                token: token,
                originalText: "",
                finalText: "",
                latencyMS: 0,
                pasted: false,
                targetAppName: target,
                failureCode: nil,
                failureMessage: nil,
                copiedToClipboard: nil,
                polish: nil,
                polishFallback: false,
                polishFallbackIsCommand: false,
                isShortClip: true,
                isVoiceSendCommand: false,
                frames: frames,
                samples: samples
            )
            emitPhaseChange(.idle, source: nil)
            onSessionCompleted?(summary)
            return
        }

        session.previewWork?.cancel()
        session.previewWork = nil
        if !session.pendingPreview.isEmpty {
            applyPreview(session.pendingPreview, session: session)
        }
        session.stopAt = nowProvider()
        session.phase = .transcribing(source: session.token.source)
        emitPhaseChange(session.phase, source: session.token.source)
        if session.asr == nil { startRecognition(session) }
        session.asr?.end()
    }

    private func handleASRPreview(_ text: String, token: VoiceSessionToken) {
        guard let session = active,
              session.token == token,
              !session.recognitionFinalReceived,
              !text.isEmpty,
              !session.devicePreviewActive else {
            return
        }
        if !session.asrPreviewActive {
            cancelPreview(session)
            session.asrPreviewActive = true
        }
        handlePreview(text, session: session)
    }

    private func handleConfirmedText(_ text: String, token: VoiceSessionToken) {
        guard let session = active, session.token == token, !session.recognitionFinalReceived else { return }
        session.confirmedTranscript = text
        if !session.devicePreviewActive {
            handleASRPreview(text, token: token)
        }
    }

    private func handlePreview(_ text: String, session: ActiveSession) {
        guard active === session, !session.recognitionFinalReceived else { return }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        session.pendingPreview = clean
        guard session.config.livePreviewEnabled || session.cursorPrefix != nil else { return }
        let now = nowProvider()
        let interval = now.timeIntervalSince(session.lastPreviewApplied)
        let throttle = session.config.previewThrottleInterval
        if interval >= throttle {
            applyPreview(clean, session: session)
        } else if session.previewWork == nil {
            let token = session.token
            let work = DispatchWorkItem { [weak self] in
                guard let self, let current = self.active, current.token == token else { return }
                current.previewWork = nil
                self.applyPreview(current.pendingPreview, session: current)
            }
            session.previewWork = work
            scheduleAfter(throttle - interval, work)
        }
    }

    private func applyPreview(_ text: String, session: ActiveSession) {
        guard active === session,
              !session.recognitionFinalReceived,
              session.config.livePreviewEnabled || session.cursorPrefix != nil else {
            return
        }
        if text != session.transcriptText {
            session.transcriptText = text
            session.lastPreviewApplied = nowProvider()
            onTranscriptChanged?(text, false)
        }
        if session.cursorPrefix == nil, deliveryEngine.allowsStreamingPreview,
           !text.isEmpty || !deliveryEngine.committedInputText.isEmpty {
            deliveryEngine.deliverLivePreview(text)
        }
    }

    private func cancelPreview(_ session: ActiveSession) {
        session.previewWork?.cancel()
        session.previewWork = nil
        session.pendingPreview = ""
        deliveryEngine.cancelPendingInputWork()
    }

    private func handleFinalRecognition(token: VoiceSessionToken, text: String, latency: Double) {
        guard let session = active, session.token == token, !session.recognitionFinalReceived else { return }
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        onRawASR?(raw)
        guard !raw.isEmpty else {
            finishDelivery(session: session, finalText: "", latency: latency)
            return
        }
        cancelPreview(session)
        session.recognitionFinalReceived = true
        session.confirmedTranscript = raw

        checkInputFocus()
        if session.cursorPrefix == nil, session.config.voiceSendCommandEnabled, VoiceSendCommand.matches(raw) {
            completeVoiceSendCommand(session: session, raw: raw, latency: latency)
            return
        }

        let polishConfig = session.config.polish
        guard polishConfig.enabled else {
            finishDelivery(session: session, finalText: raw, latency: latency)
            return
        }

        session.sessionPolish = TextHistoryEntry.Polish(
            mode: polishConfig.options.mode.rawValue,
            tone: polishConfig.options.tone.rawValue,
            output: polishConfig.options.output.rawValue,
            fallback: false
        )
        session.polishFallbackIsCommand = polishConfig.options.isCommand
        let fallback = polishConfig.options.fallbackText(for: raw)

        if session.cursorPrefix == nil {
            visualEngine.prepareForDelivery(
                sessionID: token.id,
                committedText: deliveryEngine.committedInputText,
                allowed: { [weak self] in
                    guard let self, self.active?.token == token else { return false }
                    return true
                },
                interrupted: { [weak self] in
                    guard let self, let current = self.active, current.token == token, current.cursorPrefix == nil else { return }
                    self.deliveryEngine.markLiveInputBlocked()
                    self.handoffToCursorOverlay(current)
                }
            )
        }

        if case .invalid(let failure, let description) = polishEngine.validate(polishConfig) {
            IMicLog.write("mac.voice", "polish skipped provider=\(polishConfig.provider.rawValue) reason=invalid_config")
            onPolishConfigError?(description)
            onCloudFailure?(failure, polishConfig.provider, false)
            choosePolishResult(session: session, raw: fallback, polished: nil, latency: latency)
            return
        }

        session.asr = nil
        session.phase = .polishing(source: token.source)
        emitPhaseChange(session.phase, source: token.source)

        let deadline = DispatchWorkItem { [weak self] in
            guard let self, let current = self.active, current.token == token else { return }
            IMicLog.write("mac.voice", "polish hard_deadline id=\(token.id)")
            self.onCloudFailure?(.network, polishConfig.provider, false)
            self.choosePolishResult(session: current, raw: fallback, polished: nil, latency: latency)
        }
        let deadlineSeconds = polishEngine.hardDeadline(for: raw, config: polishConfig)
        session.polishDeadlineWork = deadline
        scheduleAfter(deadlineSeconds, deadline)

        session.polishTask = polishEngine.polish(
            text: raw,
            config: polishConfig,
            onFailure: { [weak self] failure in
                guard let self, let current = self.active, current.token == token,
                      current.polishFinalChoice.source == nil else { return }
                self.onCloudFailure?(failure, polishConfig.provider, false)
            },
            completion: { [weak self] polished in
                guard let self, let current = self.active, current.token == token else { return }
                self.choosePolishResult(session: current, raw: fallback, polished: polished, latency: latency)
            }
        )
    }

    private func choosePolishResult(session: ActiveSession, raw: String, polished: String?, latency: Double) {
        guard active === session, session.polishFinalChoice.source == nil else { return }
        checkInputFocus()
        let fallback = session.cursorPrefix == nil ? raw : session.confirmedTranscript
        guard let final = session.polishFinalChoice.settle(raw: fallback, polished: polished) else {
            return
        }
        let token = session.token
        session.polishFallback = polished == nil
        session.sessionPolish?.fallback = polished == nil
        session.polishDeadlineWork?.cancel()
        session.polishDeadlineWork = nil
        session.polishTask?.cancel()
        session.polishTask = nil
        session.phase = .delivering(source: token.source)
        emitPhaseChange(session.phase, source: token.source)

        if session.cursorPrefix != nil {
            finishDelivery(session: session, finalText: final, latency: latency)
            return
        }
        visualEngine.deliverAfterSweep { [weak self] in
            guard let self, let current = self.active, current.token == token else { return }
            self.finishDelivery(session: current, finalText: final, latency: latency)
        }
    }

    private func completeVoiceSendCommand(session: ActiveSession, raw: String, latency: Double) {
        let token = session.token
        session.focusTimer?.invalidate()
        session.phase = .delivering(source: token.source)
        emitPhaseChange(session.phase, source: token.source)
        deliveryEngine.deliverVoiceSendReturn { [weak self] sent, targetName in
            guard let self, let current = self.active, current.token == token else { return }
            let frames = current.frames
            let samples = current.samples
            self.visualEngine.finishDelivery(succeeded: false, finalText: "", verified: false)
            self.releaseSession(current)
            let summary = VoiceSessionCompletion(
                token: token,
                originalText: raw,
                finalText: "",
                latencyMS: latency,
                pasted: sent,
                targetAppName: targetName,
                failureCode: nil,
                failureMessage: nil,
                copiedToClipboard: nil,
                polish: nil,
                polishFallback: false,
                polishFallbackIsCommand: false,
                isShortClip: false,
                isVoiceSendCommand: true,
                frames: frames,
                samples: samples
            )
            self.emitPhaseChange(.idle, source: nil)
            self.onSessionCompleted?(summary)
        }
    }

    private func finishDelivery(session: ActiveSession, finalText: String, latency: Double) {
        guard active === session else { return }
        let token = session.token
        cancelPreview(session)
        let clean = finalText.trimmingCharacters(in: .whitespacesAndNewlines)
        if session.phase != .delivering(source: token.source) {
            session.phase = .delivering(source: token.source)
            emitPhaseChange(session.phase, source: token.source)
        }

        let complete: (VoiceDeliveryOutcome) -> Void = { [weak self] outcome in
            guard let self, let current = self.active, current.token == token else { return }
            current.pendingDelivery = nil
            if !outcome.pasted, !clean.isEmpty { self.handoffToCursorOverlay(current) }
            let rawOriginal = current.recognitionFinalReceived ? current.confirmedTranscript : clean
            let prefix = current.cursorPrefix
            let entry = TextHistoryEntry(
                appName: outcome.targetAppName, bundleID: outcome.targetBundleID,
                original: (prefix?.original ?? "") + rawOriginal.trimmingCharacters(in: .whitespacesAndNewlines),
                final: (prefix?.text ?? "") + clean, polish: current.sessionPolish,
                outcome: outcome.pasted ? .typed : .kept, source: token.source.rawValue
            )
            if !rawOriginal.isEmpty || !clean.isEmpty { self.historyStoreProvider()?.append(entry) }
            let summary = VoiceSessionCompletion(
                pendingEntry: prefix == nil || clean.isEmpty ? nil : entry,
                token: token,
                originalText: entry.original,
                finalText: entry.final,
                latencyMS: latency,
                pasted: outcome.pasted,
                targetAppName: outcome.targetAppName,
                failureCode: outcome.failureCode,
                failureMessage: outcome.failureMessage,
                copiedToClipboard: outcome.copiedToClipboard,
                polish: current.sessionPolish,
                polishFallback: current.polishFallback,
                polishFallbackIsCommand: current.polishFallbackIsCommand,
                isShortClip: false,
                isVoiceSendCommand: false,
                frames: current.frames,
                samples: current.samples
            )
            current.transcriptText = clean
            if prefix == nil {
                self.visualEngine.finishDelivery(succeeded: outcome.pasted, finalText: clean, verified: outcome.verified)
            }
            self.releaseSession(current)
            self.onTranscriptChanged?(entry.final, true)
            self.emitPhaseChange(.idle, source: nil)
            self.onSessionCompleted?(summary)
        }
        session.pendingDelivery = {
            complete(VoiceDeliveryOutcome(pasted: false, targetAppName: nil, targetBundleID: nil,
                                          failureCode: nil, failureMessage: nil, copiedToClipboard: nil, verified: false))
        }
        if session.cursorPrefix != nil {
            session.pendingDelivery?()
        } else {
            deliveryEngine.deliverFinalText(clean, completion: complete)
        }
    }

    private func abortActive(notifySource: Bool, reason: VoiceSessionRejectionReason) {
        if active?.cursorPrefix == nil { visualEngine.cancel() }
        guard let session = active else {
            deliveryEngine.cancelPendingInputWork()
            deliveryEngine.releaseTarget()
            return
        }
        let token = session.token
        let retainedPreview = session.pendingPreview.isEmpty ? session.transcriptText : session.pendingPreview
        cancelPreview(session)
        if session.cursorPrefix == nil {
            deliveryEngine.discardUnconfirmedInput(confirmedTranscript: session.confirmedTranscript)
        }
        let recovered: String
        if !session.recognitionFinalReceived {
            recovered = (notifySource ? retainedPreview : session.confirmedTranscript)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            recovered = session.confirmedTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if !recovered.isEmpty {
            historyStoreProvider()?.append(
                TextHistoryEntry(
                    appName: deliveryEngine.targetAppName,
                    bundleID: deliveryEngine.targetBundleID,
                    original: session.confirmedTranscript.isEmpty ? recovered : session.confirmedTranscript,
                    final: recovered,
                    polish: session.sessionPolish,
                    outcome: .failed,
                    source: token.source.rawValue
                )
            )
        }
        session.broken = true
        adapters[token.source]?.forceStop(reason: reason)
        releaseSession(session)
        emitPhaseChange(.idle, source: nil)
        onSessionAborted?(token, reason, notifySource, recovered)
    }

    private func releaseSession(_ session: ActiveSession) {
        session.focusTimer?.invalidate()
        session.pendingDelivery = nil
        recordTerminatedSession(session.token)
        session.previewWork?.cancel()
        session.previewWork = nil
        session.polishDeadlineWork?.cancel()
        session.polishDeadlineWork = nil
        session.polishTask?.cancel()
        session.polishTask = nil
        session.asr?.cancel()
        session.asr = nil
        session.gate.reset()
        deliveryEngine.cancelPendingInputWork()
        deliveryEngine.releaseTarget()
        if active === session {
            active = nil
        }
    }

    private func emitPhaseChange(_ newPhase: VoiceSessionPhase, source: VoiceSource?) {
        if let session = active, session.cursorPrefix != nil { showOverlay(session) }
        onPhaseChanged?(newPhase, source)
        NotificationCenter.default.post(
            name: Self.stateDidChangeNotification,
            object: self,
            userInfo: [
                "active": newPhase.isActive,
                "source": source?.rawValue ?? ""
            ]
        )
    }
}

// MARK: - Production Pipeline Adapters

final class BailianVoiceASRSession: VoiceASRSession {
    private let underlying = BailianASR()

    var previewEnabled: Bool {
        get { underlying.previewEnabled }
        set { underlying.previewEnabled = newValue }
    }
    var failureCode: String { underlying.failureCode }
    var completionDeadline: Date? { underlying.completionDeadline }
    var onPreview: ((String) -> Void)? {
        get { underlying.onPreview }
        set { underlying.onPreview = newValue }
    }
    var onConfirmed: ((String) -> Void)? {
        get { underlying.onConfirmed }
        set { underlying.onConfirmed = newValue }
    }
    var onFinal: ((String, Double) -> Void)? {
        get { underlying.onFinal }
        set { underlying.onFinal = newValue }
    }
    var onFailure: ((CloudFailure) -> Void)? {
        get { underlying.onFailure }
        set { underlying.onFailure = newValue }
    }
    var onError: ((String) -> Void)? {
        get { underlying.onError }
        set { underlying.onError = newValue }
    }
    var onVocabularyRejected: (() -> Void)? {
        get { underlying.onVocabularyRejected }
        set { underlying.onVocabularyRejected = newValue }
    }

    func start(key: String, endpoint: String, model: String, vocabulary: [String: Int]) {
        underlying.start(key: key, endpoint: endpoint, model: model, vocabulary: vocabulary)
    }

    func append(_ pcm: Data) {
        underlying.append(pcm)
    }

    func end() {
        underlying.end()
    }

    func cancel() {
        underlying.cancel()
    }
}

private final class DeepSeekVoicePolishHandle: VoicePolishHandle {
    private let underlying: PolishRequestHandle
    init(_ underlying: PolishRequestHandle) { self.underlying = underlying }
    func cancel() { underlying.cancel() }
}

final class DeepSeekVoicePolishEngine: VoicePolishEngine {
    func validate(_ config: VoicePolishRequestConfig) -> VoicePolishValidation {
        do {
            _ = try DeepSeekClient.validatedURL(
                provider: config.provider,
                model: config.model,
                endpoint: config.endpoint
            )
            guard PolishCredentials.valid(config.key, for: config.provider) else {
                throw PolishConfigurationError.key
            }
            return .valid
        } catch {
            let failure: CloudFailure = config.key.isEmpty ? .key : .address
            let message = L10n.text(
                "%@: %@. Original text kept.",
                L10n.argument(config.provider.title),
                L10n.argument(error.localizedDescription)
            )
            return .invalid(failure: failure, errorDescription: message)
        }
    }

    func hardDeadline(for text: String, config: VoicePolishRequestConfig) -> TimeInterval {
        DeepSeekClient.hardDeadline(for: text, options: config.options)
    }

    func polish(
        text: String,
        config: VoicePolishRequestConfig,
        onFailure: @escaping (CloudFailure) -> Void,
        completion: @escaping (String?) -> Void
    ) -> VoicePolishHandle? {
        guard let handle = DeepSeekClient.polishLong(
            text: text,
            key: config.key,
            model: config.model,
            endpoint: config.endpoint,
            provider: config.provider,
            options: config.options,
            glossary: config.glossary,
            failure: onFailure,
            completion: completion
        ) else {
            return nil
        }
        return DeepSeekVoicePolishHandle(handle)
    }
}
