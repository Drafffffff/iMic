import AppKit
import ApplicationServices
import AVFoundation
import Speech

private let launchArguments = CommandLine.arguments
private let headlessMode = launchArguments.contains("--headless")
private let playgroundMode = launchArguments.contains("--playground")
private let previewMode = launchArguments.first { $0.hasPrefix("--ui-preview=") }
    .map { String($0.dropFirst("--ui-preview=".count)) } ?? (MacUpdater.testing ? "settings-general" : nil)
private let pairCodeArgument = launchArguments.first { $0.hasPrefix("--pair-code=") }
    .map { String($0.dropFirst("--pair-code=".count)) }
private let disableInput = headlessMode || launchArguments.contains("--no-input")
private let portArgument = launchArguments.first { $0.hasPrefix("--port=") }
    .flatMap { UInt16($0.dropFirst("--port=".count)) }
/// 仅 --headless 生效：从纯文本词库文件读取（格式同导出），不读写用户词库。
private let vocabularyFileArgument = launchArguments.first { $0.hasPrefix("--vocabulary-file=") }
    .map { String($0.dropFirst("--vocabulary-file=".count)) }

enum SingleInstance {
    static var reopenNotification: Notification.Name {
        Notification.Name("com.drafffffff.imic.reopen.\(getuid())")
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let store = PairingStore(directory: previewMode == nil ? PairingStore.defaultDirectory : FileManager.default.temporaryDirectory.appendingPathComponent("iMic-preview-\(UUID().uuidString)"))
    lazy var link = LinkServer(store: store, port: portArgument)
    lazy var hardwareKeyStore = HardwareKeyMetadataStore(persist: preview == nil && !headless)
    lazy var hardwareUSB = HardwareUSBManager(disabled: preview != nil || headless)

    var statusItem: NSStatusItem!
    var window: NSWindow!
    var settingsWindow: NSWindow!
    var settingsCoordinator: SettingsWindowCoordinator?
    var setupWizard: SetupWizard?
    var hardwareUSBWizard: HardwareUSBWizardController?
    var debugPlayground: DebugPlaygroundWindowController?
    let debugAudioCapture = DebugAudioCapture()
    var instanceLock: SingleInstanceLock?
    lazy var macUpdater = MacUpdater(app: self)
    /// Fake wizard state for --ui-preview=setup-*; never used with real permissions.
    var previewSetup: SetupSnapshot?
    var statusMenu: NSMenu!

    let stateLabel = NSTextField(labelWithString: "READY")
    var sourceBarView: ThreeSourceStatusBar?
    let activeSourceBadge = NSTextField(labelWithString: "")
    let pairPanel = NSStackView()
    let pairCodeLabel = NSTextField(labelWithString: "000 000")
    let pairHint = NSTextField(labelWithString: "")
    var pairCollapseButton: NSButton!
    var pairPanelVisible = false
    let waitingPanel = NSStackView()
    let pairedNames = NSTextField(wrappingLabelWithString: "")
    let firstPairSteps = NSTextField(wrappingLabelWithString: "")
    var menuStatusItem: NSMenuItem!
    var menuKeyStatusItem: NSMenuItem!
    var menuPhoneStatusItem: NSMenuItem!
    var menuMacStatusItem: NSMenuItem!
    var menuMacDirectItem: NSMenuItem!
    var menuHardwareWizardItem: NSMenuItem!
    var menuPolishItem: NSMenuItem!
    var menuModeItems: [NSMenuItem] = []
    var menuVoiceSendItem: NSMenuItem!
    var menuQwenNoteItem: NSMenuItem!
    var menuIssueAction: NSMenuItem!
    let issueLabel = NSTextField(wrappingLabelWithString: "")
    var issueButton: NSButton!
    var issueRow: NSStackView!
    var cloudFailure: CloudFailure?
    var issueProvider = PolishProvider.bailian
    var issueIsRecognition = false
    var connectionRecovered = false
    var issueGeneration = UUID()
    var connectionCheck: URLSessionDataTask?
    var polishFallback = false
    var polishFallbackIsCommand = false
    let stageTitle = NSTextField(labelWithString: "")
    let stageHint = NSTextField(labelWithString: "")
    let transcript = NSTextView()
    let resultScroll = NSScrollView()
    let emptyMark = NSImageView()
    let meter = AudioActivityView()
    let elapsedLabel = NSTextField(labelWithString: "0.0 s")
    let spinner = NSProgressIndicator()
    let activityHint = NSTextField(labelWithString: "")
    var lastLatencyMS = 0.0
    var activityRow: NSStackView!
    var stageStack: NSStackView!
    var controlsRow: NSStackView!
    var permissionRow: NSStackView!
    let automatic = NSButton(checkboxWithTitle: L10n.text("Automatic typing"), target: nil, action: nil)
    var copyButton: NSButton!
    let key = NSSecureTextField()
    let endpoint = NSTextField(string: ASRConfiguration.current().endpoint)
    let permissionState = NSTextField(labelWithString: "")
    let settingsPermissionLabel = NSTextField(labelWithString: "")
    var permissionButton: NSButton!
    var settingsPermissionButton: NSButton!
    var testInputButton: NSButton!
    let saveFeedback = NSTextField(labelWithString: "")
    var pairedList: NSStackView!
    var cueView: NSView!
    var snapReturnCheck: NSButton!
    var pullDeleteCheck: NSButton!
    var swipeCursorCheck: NSButton!
    var deepseekCheck: NSButton!
    /// Mode, tone, language and service; shown only while polish is on.
    var polishFields: NSStackView?
    let polishProviderPicker = NSPopUpButton(frame: .zero, pullsDown: false)
    var polishToneButtons: NSSegmentedControl!
    var polishModeButtons: NSSegmentedControl!
    var polishOptionsHint: NSTextField!
    var polishModeHint: NSTextField!
    var polishToneHint: NSTextField!
    var polishOutputPicker: NSPopUpButton!
    var livePreviewCheck: NSButton!
    var autoCopyOnFocusLossCheck: NSButton!
    var voiceHUDCheck: NSButton!
    var polishSweepCheck: NSButton!
    var polishSweepHint: NSTextField!
    let polishEffect = TextPolishEffect()
    var polishFinalChoice = PolishFinalChoice()
    var polishDeadlineWork: DispatchWorkItem?
    var polishTask: PolishRequestHandle?
    var bleFallbackCheck: NSButton!
    var macDirectCheck: NSButton!
    var macMicPicker: NSPopUpButton!
    var macHotkeyPicker: NSPopUpButton!
    var macTriggerModeButtons: NSSegmentedControl!
    var activeRecordingSource: VoiceInputSource?
    var lastRecordingSource: VoiceInputSource?
    enum PreviewSource: String {
        case none, phone, local, cloud
    }

    var pendingPreview = ""
    var previewWork: DispatchWorkItem?
    var lastPreviewApplied = Date.distantPast
    var recognitionFinalReceived = false
    var previewSource: PreviewSource = .none
    var localPreviewStarted = false
    var localPreviewBufferedText = ""
    var localPreviewFallbackWork: DispatchWorkItem?
    var inputAllowedAtStart = true
    var confirmedTranscript = ""
    var committedInputText = ""
    var liveInputBlocked = false
    var inputTarget: InputTarget?
    var inputWork: DispatchWorkItem?
    var inputMismatchSince: Date?
    let localSpeechPreview = SpeechPreview(logCategory: "mac.speech", requireOnDevice: true)

    // Session state.
    var gestureLease = LinkGestureLease()
    var clearingInput = false
    var currentSession: Int?
    var frames = 0
    var samples = 0
    var broken = false
    var waitingForSeq: Int?
    var pendingEndMessage: LinkMessage?
    var lastAudioNeedAt = Date.distantPast
    var audioNeedCount = 0
    var receivedPackets = 0
    var lastLoggedFrame = -1
    var startAt = Date()
    var lastPacketAt = Date()
    var stopAt: Date?
    var asr: BailianASR?
    var externalTextBridge: ExternalTextBridge?
    var externalSessionActive = false
    var externalSessionNextID = -1
    var externalTextCompletion: ((ExternalTextResponse) -> Void)?
    var gate = ShortClipGate()
    var targetPID: pid_t?
    var targetAppName: String?
    var targetBundleID: String?
    /// Polish settings captured when the final recognition arrived; nil when polish was off.
    var sessionPolish: TextHistoryEntry.Polish?
    /// Local-only history of every utterance. Disabled for headless test runs.
    lazy var textHistory: TextHistoryStore? = {
        if headless { return nil }
        if let preview {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("VoxChord-history-preview-\(UUID().uuidString)")
            let store = TextHistoryStore(directory: directory)
            if preview == "history" { TextHistoryPreview.seed(store) }
            return store
        }
        return TextHistoryStore(directory: PairingStore.defaultDirectory)
    }()
    var textHistoryWindow: TextHistoryWindowController?
    /// Local custom vocabulary. Headless runs use only --vocabulary-file (or nothing).
    lazy var vocabulary: VocabularyStore = {
        if headless {
            let text = vocabularyFileArgument.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? ""
            return VocabularyStore(entries: Vocabulary.parse(text).entries)
        }
        if let preview {
            return VocabularyStore(entries: preview == "settings-vocabulary" ? VocabularyPreview.entries : [])
        }
        return VocabularyStore(directory: PairingStore.defaultDirectory)
    }()
    var vocabularyForRecognition: Bool { MacPreferences.defaults.object(forKey: "vocabulary.recognition") as? Bool ?? true }
    var vocabularyForPolish: Bool { MacPreferences.defaults.object(forKey: "vocabulary.polish") as? Bool ?? true }
    /// Line breaks typed into a terminal would press Return and run the line.
    var targetIsTerminal = false
    var transcriptText = ""
    var lastInsertSucceeded = false
    var lastInsertFailureCode: String?
    var lastFocusLossCopied = false
    var inserting = false
    private struct ActiveTextDelivery {
        let seq: Int
        let deviceID: String
        let text: String
        let action: String
        let pid: pid_t
        let targetName: String?
    }
    private var activeTextDelivery: ActiveTextDelivery?
    var textDeliveryCache = TextDeliveryCache()
    var connectedName: String?
    var pairingRequested = false
    var pendingPairPresentation = false
    let watchdog = InputWatchdog()
    var lastRenderedSources: ThreeSourceSnapshot?
    var renderedPairedDevices: [PairedDevice]?
    var statusResetWork: DispatchWorkItem?
    var launched = false
    var pendingReopen = false
    var pendingPermissionGuide = false
    var lastStatusBarKey: String?

    var bleBridge: BLEBridge?
    var sleepWakeObservers: [NSObjectProtocol] = []
    /// Unified 3-source voice session engine (Key / iPhone / Mac built-in).
    lazy var voiceHUD = VoiceHUDPanel(headless: headless)
    let localMic = LocalMicCapture()
    let cursorOverlay = CursorOverlay()
    let hotkeyMonitor = GlobalHotkeyMonitor()
    lazy var voiceCoordinator: VoiceSessionCoordinator = makeVoiceCoordinator()
    private var voiceEngineConfigured = false
    private var lastLinkSource: VoiceSource = .iphone
    private var configObservers: [NSObjectProtocol] = []
    var preview: String? { previewMode }
    var headless: Bool { headlessMode }

    @objc func reopenFromAnotherInstance(_ notification: Notification) {
        let permission = notification.userInfo?["showPermissions"] as? Bool ?? false
        guard launched else {
            pendingReopen = true
            pendingPermissionGuide = pendingPermissionGuide || permission
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.show()
            if permission { self.permissions() }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if launched { show() } else { pendingReopen = true }
        return false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !launched else { return }
        launched = true
        if let code = pairCodeArgument { store.overrideCode(code) }
        hardwareKeyStore.syncWithPairingStore(store)
        hardwareKeyStore.onChange = { [weak self] in self?.refreshUI() }
        store.onChange = { [weak self] in
            guard let self else { return }
            self.hardwareKeyStore.syncWithPairingStore(self.store)
            self.refreshUI()
        }
        key.stringValue = MicCredentials.load()

        if headless {
            NSApp.setActivationPolicy(.prohibited)
            startHeadless()
            return
        }

        if preview == nil {
            ProcessInfo.processInfo.disableAutomaticTermination("VoxChord stays ready in the menu bar")
            ProcessInfo.processInfo.disableSuddenTermination()
            TextPolishEffect.prewarm()
            DeepSeekConfiguration.migrateDefaultProvider(hasDeepSeekKey: {
                PolishCredentials.resolve(for: .deepseek) != nil
            })
            DeepSeekConfiguration.migrateBailianDefaultModel()
        }

        NSApp.setActivationPolicy(.accessory)
        buildUI()
        DockPresence.shared = DockPresence()
        automatic.state = MacPreferences.defaults.object(forKey: "automaticInput") as? Bool ?? true ? .on : .off
        refreshInputPermission()
        refreshUI()
        updateStatusBar()

        if let preview = preview {
            showPreview(preview)
            #if DEBUG
            if MacUpdater.testing {
                IMicLog.write("mac.updater.test", "version=\(MacUpdater.version) accessibility=\(AXIsProcessTrusted())")
                if launchArguments.contains("--debug-update-check") { macUpdater.check() }
                else { macUpdater.start() }
            }
            #endif
            return
        }
        if pendingReopen { show(); pendingReopen = false }
        if pendingPermissionGuide { permissions(); pendingPermissionGuide = false }
        ASRConfiguration.migrateDefaults()

        installLinkHandlers()
        installHardwareUSBHandlers()
        configureVoiceEngine(enableLocalHotkey: true)
        installSleepWakeObservers()
        link.start()
        hardwareUSB.start()
        if !headless && preview == nil {
            let bridge = ExternalTextBridge { [weak self] request, reply in
                self?.submitExternalText(request, completion: reply)
            }
            bridge.start()
            externalTextBridge = bridge
        }
        presentLaunchWindows(needsSetup: shouldShowSetupOnLaunch())
        if playgroundMode { showDebugPlayground() }
        macUpdater.start()
        reconcileWatchdog()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard settingsWindow?.isVisible == true, let coordinator = settingsCoordinator else { return .terminateNow }
        let allowed = coordinator.confirmClose(
            onAllow: { sender.reply(toApplicationShouldTerminate: true) },
            onCancel: { sender.reply(toApplicationShouldTerminate: false) }
        )
        return allowed ? .terminateNow : .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        IMicLog.write("mac.app", "willTerminate")
        removeSleepWakeObservers()
        removeConfigObservers()
        voiceEngineConfigured = false
        watchdog.stop()
        hotkeyMonitor.stop()
        localMic.stop(flushTail: false)
        stopLocalPreview()
        voiceHUD.hide()
        voiceCoordinator.abortActiveSession(
            notifySource: false,
            reason: .captureFailed(code: "terminated", message: L10n.text("This input was canceled"))
        )
        asr?.cancel()
        link.stop()
        hardwareUSB.stop()
        bleBridge?.stop()
        externalTextBridge?.stop()
        instanceLock?.release()
    }

    // MARK: - Link

    func installLinkHandlers() {
        polishEffect.onVisualFinished = { [weak self] in self?.sendGestureState() }
        link.onState = { [weak self] state in
            guard let self = self else { return }
            IMicLog.write("mac.link", "state=\(String(describing: state))")
            switch state {
            case .starting:
                self.setStatus(L10n.text("Starting connection…"))
            case .advertising:
                if self.connectedName != nil { self.connectedName = nil }
                self.startBLEBridge()
                self.syncHardwareKeyTelemetryFromLink()
                self.setStatus(self.defaultIdleStatusText())
            case .connected(let name):
                self.connectedName = name
                self.lastLinkSource = self.link.isVoxChordKeyPeer ? .voxchordKey : .iphone
                self.syncHardwareKeyTelemetryFromLink()
                if self.link.hasPendingPair {
                    self.setStatus(L10n.text("Enter the pairing code on your iPhone"))
                } else {
                    self.pairingRequested = false
                    self.pairPanelVisible = false
                    self.pendingPairPresentation = false
                    self.setStatus(L10n.text("Connected to %@", L10n.argument(name)))
                }
                self.sendFeatureSettings()
                self.syncHardwareKeyTelemetryFromLink()
            case .failed(let message):
                self.connectedName = nil
                self.setStatus(L10n.text("Connection failed to start · %@", L10n.argument(message)))
            }
            self.refreshUI()
            self.updateStatusBar()
        }
        link.onPairRequest = { [weak self] in
            self?.handlePairRequest()
        }
        link.onPeerReady = { [weak self] in
            self?.sendFeatureSettings()
            self?.syncHardwareKeyTelemetryFromLink()
        }
        link.onPeersChange = { [weak self] in
            self?.syncHardwareKeyTelemetryFromLink()
        }
        link.onDisconnect = { [weak self] in
            guard let self = self else { return }
            IMicLog.write("mac.link", "disconnected")
            let disconnectedSource = self.lastLinkSource
            self.connectedName = nil
            self.syncHardwareKeyTelemetryFromLink()
            self.rejectActiveTextDeliveryIfNeeded(
                code: "disconnected",
                message: L10n.text("Disconnected from your Mac. Held text is still on the string."),
                notifyLink: false
            )
            self.voiceCoordinator.abortActiveSession(
                for: disconnectedSource,
                notifySource: false,
                reason: .captureFailed(code: "disconnected", message: L10n.text("Device disconnected"))
            )
            if self.voiceCoordinator.activeSource == nil {
                self.setStatus(self.pairingRequested ? L10n.text("Enter the pairing code on your iPhone") : self.defaultIdleStatusText())
            }
            self.refreshUI()
            self.updateStatusBar()
        }
        link.onMessage = { [weak self] message in
            self?.handle(message)
        }
        link.onPolishPreferences = { [weak self] preferences, features in
            let preferences = LinkPolishPreferences(enabled: DeepSeekConfiguration.enabled, options: DeepSeekConfiguration.options)
                .applying(preferences, features: features)
            self?.applyPolishPreferences(preferences, confirmingSave: true)
        }
        link.onAudio = { [weak self] packet in
            self?.handle(packet)
        }
    }

    private func startHeadless() {
        installLinkHandlers()
        configureVoiceEngine(enableLocalHotkey: false)
        link.onState = { [weak self] state in
            guard let self = self else { return }
            switch state {
            case .advertising:
                self.startBLEBridge()
                self.emit("LISTENING")
            case .connected(let name):
                self.connectedName = name
                self.lastLinkSource = self.link.isVoxChordKeyPeer ? .voxchordKey : .iphone
                self.emit("CONNECTED \(name)")
                self.sendFeatureSettings()
                self.syncHardwareKeyTelemetryFromLink()
            case .failed(let message):
                self.emit("LINK_FAILED \(message)")
            case .starting:
                break
            }
        }
        link.onPairRequest = { [weak self] in self?.emit("PAIR_REQUEST") }
        link.onDisconnect = { [weak self] in
            guard let self else { return }
            self.rejectActiveTextDeliveryIfNeeded(code: "disconnected", message: "disconnected", notifyLink: false)
            self.voiceCoordinator.abortActiveSession(
                for: self.lastLinkSource,
                notifySource: false,
                reason: .captureFailed(code: "disconnected", message: "disconnected")
            )
            self.emit("DISCONNECTED")
        }
        automatic.state = .off
        emit("PAIR_CODE=\(store.currentCode())")
        emit("MAC_ID=\(store.macID)")
        link.start()
        emit("HEADLESS_READY")
    }

    private var lastAppActivation = ProcessInfo.processInfo.systemUptime
    private var lastActivatedPID: pid_t = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0

    func requestLocalSpeechPermission(completion: ((SFSpeechRecognizerAuthorizationStatus) -> Void)? = nil) {
        let current = SFSpeechRecognizer.authorizationStatus()
        guard current == .notDetermined else {
            completion?(current)
            return
        }
        SFSpeechRecognizer.requestAuthorization { status in
            IMicLog.write("mac.speech", "speech permission=\(status.rawValue)")
            DispatchQueue.main.async {
                completion?(status)
            }
        }
    }

    private func installSleepWakeObservers() {
        guard !headless, preview == nil, sleepWakeObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        let activation = center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let self else { return }
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let pid = app?.processIdentifier ?? NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
            if pid != self.lastActivatedPID {
                self.lastActivatedPID = pid
                self.lastAppActivation = ProcessInfo.processInfo.systemUptime
            }
        }
        let willSleep = center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.cursorOverlay.dismiss()
            self?.bleBridge?.handleSystemWillSleep()
        }
        let didWake = center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.lastAppActivation = ProcessInfo.processInfo.systemUptime
            self?.lastActivatedPID = 0
            self?.link.handleSystemDidWake()
            self?.bleBridge?.handleSystemDidWake()
        }
        let screensDidWake = center.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.bleBridge?.handleScreenDidWake()
        }
        sleepWakeObservers = [activation, willSleep, didWake, screensDidWake]
    }

    private func removeSleepWakeObservers() {
        let center = NSWorkspace.shared.notificationCenter
        for observer in sleepWakeObservers { center.removeObserver(observer) }
        sleepWakeObservers.removeAll()
    }

    private func startBLEBridge() {
        guard preview == nil, bleFallbackEnabled, bleBridge == nil, let port = link.localPort else { return }
        let bridge = BLEBridge(portProvider: { [weak self] in self?.link.localPort }, macID: store.macID)
        bridge.start()
        bleBridge = bridge
        IMicLog.write("mac.ble", "bridge started port=\(port)")
    }

    private func emit(_ line: String) {
        print(line)
        fflush(stdout)
    }

    private func currentLinkVoiceSource() -> VoiceSource {
        let source: VoiceSource = link.sessionSourceIsHardwareKey ? .voxchordKey : .iphone
        lastLinkSource = source
        return source
    }

    private func handle(_ message: LinkMessage) {
        IMicLog.write("mac.session", "message=\(message.t) session=\(message.session ?? -1) frames=\(message.frames ?? -1) samples=\(message.samples ?? -1) chars=\(message.text?.count ?? 0)")
        switch message.t {
        case "audio.start":
            let session = message.session ?? 0
            let source = currentLinkVoiceSource()
            if activeTextDelivery != nil, !voiceCoordinator.isActive {
                rejectActiveTextDeliveryIfNeeded(
                    code: "cancelled",
                    message: L10n.text("Resend was canceled on your Mac. Text is still held on the string.")
                )
            }
            let result = voiceCoordinator.beginSession(
                source: source,
                externalSessionID: session,
                canCaptureTarget: link.canCaptureInputTarget(lastActivation: lastAppActivation)
            )
            switch result {
            case .started, .alreadyActive:
                link.send(.state(session: session, phase: "listening"))
            case .rejected:
                link.clearActiveSession(ifSessionID: session)
            }
        case "audio.end":
            let session = message.session ?? 0
            voiceCoordinator.endSequencedSession(
                source: currentLinkVoiceSource(),
                externalSessionID: session,
                expectedFrames: message.frames,
                expectedSamples: message.samples
            )
        case "audio.cancel":
            if let session = message.session {
                voiceCoordinator.cancelSession(
                    for: currentLinkVoiceSource(),
                    externalSessionID: session,
                    notifySource: false,
                    message: L10n.text("This input was canceled")
                )
            }
        case "input":
            handleInput(message)
        case "text.deliver":
            handleDeliverText(message)
        case "pong":
            break // onPeersChange already delivers telemetry for every peer.
        case "preview":
            let source = currentLinkVoiceSource()
            if source == .iphone, !(message.text ?? "").isEmpty {
                stopLocalPreview()
            }
            voiceCoordinator.submitDevicePreview(
                source: source,
                text: message.text ?? ""
            )
        default:
            break
        }
    }

    private var snapReturnEnabled: Bool {
        MacPreferences.defaults.object(forKey: "snapReturn") as? Bool ?? true
    }

    var voiceSendCommandEnabled: Bool {
        MacPreferences.defaults.object(forKey: "voiceSendCommand") as? Bool ?? true
    }
    private var pullDeleteEnabled: Bool {
        MacPreferences.defaults.object(forKey: "pullDelete") as? Bool ?? true
    }
    private var swipeCursorEnabled: Bool {
        MacPreferences.defaults.object(forKey: "swipeCursor") as? Bool ?? true
    }
    private var livePreviewEnabled: Bool {
        MacPreferences.defaults.object(forKey: "livePreview") as? Bool ?? true
    }
    private var bleFallbackEnabled: Bool {
        MacPreferences.defaults.object(forKey: "bleFallback") as? Bool ?? true
    }
    private var featureMask: Int {
        (livePreviewEnabled ? 0b0001 : 0)
            | (snapReturnEnabled ? 0b0010 : 0)
            | (pullDeleteEnabled ? 0b0100 : 0)
            | (swipeCursorEnabled ? 0b1000 : 0)
            | IMicLink.polishPreferencesFeature
            | IMicLink.gestureControlFeature
            | IMicLink.polishOutputFeature
            | IMicLink.polishModesFeature
            | IMicLink.resendTextFeature
            | IMicLink.audioADPCMFeature
    }

    private var polishPreferences: LinkPolishPreferences {
        LinkPolishPreferences(enabled: DeepSeekConfiguration.enabled, options: DeepSeekConfiguration.options)
    }

    func sendFeatureSettings() {
        guard link.isConnected else { return }
        IMicLog.write("mac.settings", "send features=\(featureMask)")
        link.send(.settings(features: featureMask, polish: polishPreferences))
        sendGestureState()
    }

    func applyPolishPreferences(_ preferences: LinkPolishPreferences, confirmingSave: Bool) {
        let defaults = MacPreferences.defaults
        defaults.set(preferences.enabled, forKey: "deepseekEnabled")
        defaults.set(preferences.options.strength.rawValue, forKey: "deepseekStrength")
        defaults.set(preferences.options.scenario.rawValue, forKey: "deepseekScenario")
        defaults.set(preferences.options.output.rawValue, forKey: "polishOutput")
        defaults.set(preferences.options.mode.rawValue, forKey: "polishMode")
        defaults.set(preferences.options.tone.rawValue, forKey: "polishTone")
        let saved = polishPreferences
        deepseekCheck?.state = saved.enabled ? .on : .off
        polishFields?.isHidden = !saved.enabled
        polishToneButtons?.selectedSegment = PolishTone.allCases.firstIndex(of: saved.options.tone) ?? 0
        polishModeButtons?.selectedSegment = PolishMode.allCases.firstIndex(of: saved.options.mode) ?? 0
        polishOutputPicker?.selectItem(at: PolishOutput.languages.firstIndex(of: saved.options.output) ?? 0)
        updatePolishOptionControls(saved.options)
        settingsCoordinator?.resize()
        refreshStatusMenu()
        IMicLog.write("mac.settings", "polish source=\(confirmingSave ? "phone" : "mac") enabled=\(saved.enabled) mode=\(saved.options.mode.rawValue) tone=\(saved.options.tone.rawValue) output=\(saved.options.output.rawValue)")
        if confirmingSave {
            link.send(.polishSaved(features: featureMask, polish: saved))
        } else {
            sendFeatureSettings()
        }
    }

    private func sendGestureState() {
        gestureLease.update(ready: currentSession == nil && !inserting && !clearingInput && !polishEffect.blocksGestures)
        if link.isConnected { link.send(.inputState(revision: gestureLease.revision, ready: gestureLease.ready)) }
        if gestureLease.ready && !headless { macUpdater.drainIfPending() }
    }

    private func clearInput(_ message: LinkMessage) {
        guard let revision = message.seq else { return }
        guard pullDeleteEnabled, gestureLease.permits(revision), currentSession == nil, !inserting,
              !clearingInput, !polishEffect.blocksGestures, inputAllowed(), !disableInput,
              let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid() else {
            link.send(.inputResult(revision: revision, applied: false, code: "clear_busy", message: L10n.text("Mac is busy or the text field is unavailable")))
            return
        }
        clearingInput = true
        sendGestureState() // Revoke the old lease before touching the field.
        InputTarget.clearFocusedText(pid: app.processIdentifier) { [weak self] applied in
            guard let self else { return }
            self.clearingInput = false
            self.link.send(.inputResult(revision: revision, applied: applied, code: applied ? nil : "clear_unsafe",
                message: applied ? nil : L10n.text("This text field cannot be safely cleared. Clear it on your computer.")))
            self.sendGestureState()
            self.setStatus(applied ? L10n.text("Text field cleared##0c8ec41f") : L10n.text("Could not clear this text field"), transient: true)
            self.presentPendingPairRequestIfNeeded()
        }
    }

    /// 中心弦手势及硬件快双击发送映射到当前前台应用的按键。
    private func handleInput(_ message: LinkMessage) {
        let action = message.action ?? ""
        if action == "clear" { clearInput(message); return }
        let reqSeq = message.seq
        let isHardwareReturn = action == "return" && link.primaryIsHardwareKey && reqSeq != nil
        func replyHardwareReturn(applied: Bool, code: String? = nil, message text: String? = nil) {
            guard isHardwareReturn, let seq = reqSeq else { return }
            link.send(.inputResult(revision: seq, applied: applied, action: "return", code: code, message: text))
        }
        guard !disableInput, currentSession == nil, !inserting, !clearingInput, !polishEffect.blocksGestures,
              isHardwareReturn || message.seq == nil || gestureLease.permits(message.seq) else {
            replyHardwareReturn(applied: false, code: "clear_busy", message: L10n.text("Mac is busy or the text field is unavailable"))
            return
        }
        guard inputAllowed() else {
            IMicLog.write("mac.input", "ignored action=\(action) permission=false")
            refreshInputPermission()
            let msg = L10n.text("Accessibility permission is required for gestures")
            setStatus(msg, transient: true)
            replyHardwareReturn(applied: false, code: "permission_required", message: msg)
            return
        }
        let front = NSWorkspace.shared.frontmostApplication
        let pid: pid_t?
        let appName: String
        if let front, front.processIdentifier != getpid() {
            pid = front.processIdentifier
            appName = front.localizedName ?? "-"
        } else if let targetPID {
            pid = targetPID
            appName = targetAppName ?? "-"
        } else {
            pid = nil
            appName = "-"
        }
        guard let pid else {
            IMicLog.write("mac.input", "ignored action=\(action) no target")
            let msg = L10n.text("No app available for typing")
            setStatus(msg, transient: true)
            replyHardwareReturn(applied: false, code: "focus_lost", message: msg)
            return
        }
        if action == "return" {
            guard isHardwareReturn || snapReturnEnabled else { return }
            guard postReturnKey(to: pid) else {
                IMicLog.write("mac.input", "event create failed action=return")
                replyHardwareReturn(applied: false, code: "input_failed")
                return
            }
            if currentSession != nil { liveInputBlocked = true }
            IMicLog.write("mac.input", "action=\(isHardwareReturn ? "hardware_return" : "return") pid=\(pid) app=\(appName)")
            setStatus(L10n.text("Return"), transient: true)
            if isHardwareReturn {
                voiceHUD.showSent(source: .voxchordKey)
            }
            replyHardwareReturn(applied: true)
            return
        }
        let key: CGKeyCode
        let label: String
        switch action {
        case "delete":
            guard pullDeleteEnabled else { return }
            key = 51; label = L10n.text("Delete")
        case "left":
            guard swipeCursorEnabled else { return }
            key = 123; label = L10n.text("Cursor ←")
        case "right":
            guard swipeCursorEnabled else { return }
            key = 124; label = L10n.text("Cursor →")
        default:
            IMicLog.write("mac.input", "unknown action=\(action)")
            return
        }
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else {
            IMicLog.write("mac.input", "event create failed action=\(action)")
            return
        }
        if currentSession != nil { liveInputBlocked = true }
        down.setIntegerValueField(.eventSourceUserData, value: InputTarget.keyboardEventTag)
        up.setIntegerValueField(.eventSourceUserData, value: InputTarget.keyboardEventTag)
        down.flags = []
        up.flags = []
        down.postToPid(pid)
        up.postToPid(pid)
        IMicLog.write("mac.input", "action=\(action) pid=\(pid) app=\(appName)")
        setStatus(label, transient: true)
    }

    private func handle(_ packet: AudioPacket) {
        let source = currentLinkVoiceSource()
        let sessionID = Int(packet.session)
        let wasIdle = !voiceCoordinator.isActive
        if voiceCoordinator.isTerminatedSequencedSession(source: source, externalSessionID: sessionID) {
            voiceCoordinator.appendSequencedPacket(
                source: source,
                externalSessionID: sessionID,
                seq: Int(packet.seq),
                pcm: packet.pcm,
                canCaptureTarget: false
            )
            if wasIdle && !voiceCoordinator.isActive {
                link.clearActiveSession(ifSessionID: sessionID)
            }
            return
        }
        debugAudioCapture.append(pcm: packet.pcm)
        if localPreviewStarted, voiceCoordinator.activeSource == source {
            localSpeechPreview.append(pcm16le: packet.pcm)
        }
        voiceCoordinator.appendSequencedPacket(
            source: source,
            externalSessionID: sessionID,
            seq: Int(packet.seq),
            pcm: packet.pcm,
            canCaptureTarget: link.canCaptureInputTarget(lastActivation: lastAppActivation)
        )
        if wasIdle, let activeToken = voiceCoordinator.activeToken,
           activeToken.source == source,
           activeToken.externalSessionID == sessionID {
            link.send(.state(session: sessionID, phase: "listening"))
        } else if wasIdle && !voiceCoordinator.isActive {
            link.clearActiveSession(ifSessionID: sessionID)
        }
    }

    private func startLocalPreview(source: VoiceSource, tokenID: Int) {
        guard !headless, preview == nil, livePreviewEnabled || cursorOverlay.active else { return }
        let hotwords = vocabularyForRecognition
            ? Array(Vocabulary.hotwords(vocabulary.entries, mode: DeepSeekConfiguration.options.mode).keys) : []
        let started = MainActor.assumeIsolated {
            localSpeechPreview.start(
                contextualStrings: hotwords,
                onExhausted: { [weak self] in
                    guard let self, self.voiceCoordinator.activeToken?.id == tokenID else { return }
                    self.localPreviewStarted = false
                },
                onText: { [weak self] text in
                    guard let self, self.voiceCoordinator.activeToken?.id == tokenID,
                          !text.isEmpty else { return }
                    self.voiceCoordinator.submitDevicePreview(source: source, text: text)
                }
            )
        }
        localPreviewStarted = started
        if started {
            IMicLog.write("mac.preview", "local on-device speech armed source=\(source.rawValue) token=\(tokenID)")
        }
    }

    private func finishLocalPreview() {
        localPreviewFallbackWork?.cancel()
        localPreviewFallbackWork = nil
        guard localPreviewStarted else { return }
        localPreviewStarted = false
        MainActor.assumeIsolated { localSpeechPreview.finish() }
    }

    private func stopLocalPreview() {
        localPreviewFallbackWork?.cancel()
        localPreviewFallbackWork = nil
        localPreviewStarted = false
        localPreviewBufferedText = ""
        MainActor.assumeIsolated { localSpeechPreview.stop() }
    }

    private func submitExternalText(_ request: ExternalTextRequest, completion: @escaping (ExternalTextResponse) -> Void) {
        let raw = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            completion(ExternalTextResponse(
                ok: false, pasted: false, targetApp: nil,
                original: "", final: "", polishFallback: false, error: "empty"
            ))
            return
        }
        guard !voiceCoordinator.isActive, currentSession == nil, !inserting, !clearingInput else {
            IMicLog.write("mac.external", "rejected busy source=\(request.source ?? "-")")
            completion(ExternalTextResponse(
                ok: false, pasted: false, targetApp: nil,
                original: raw, final: "", polishFallback: false, error: "busy"
            ))
            return
        }
        cursorOverlay.dismiss()
        let session = externalSessionNextID
        externalSessionNextID -= 1
        cancelPreview()
        lastPreviewApplied = .distantPast
        polishEffect.beginSession()
        polishDeadlineWork?.cancel(); polishDeadlineWork = nil
        polishTask?.cancel(); polishTask = nil
        polishFinalChoice = PolishFinalChoice()
        recognitionFinalReceived = false
        stopLocalPreview()
        previewSource = .none
        confirmedTranscript = ""
        committedInputText = ""
        liveInputBlocked = false
        inputMismatchSince = nil
        inserting = false
        clearCloudFailure()
        currentSession = session
        externalSessionActive = true
        externalTextCompletion = completion
        pairPanelVisible = false
        pairingRequested = false
        pendingPairPresentation = false
        frames = 0
        samples = 0
        broken = false
        waitingForSeq = nil
        pendingEndMessage = nil
        startAt = Date()
        lastPacketAt = Date()
        stopAt = Date()
        asr = nil
        gate.reset()
        transcriptText = ""
        lastLatencyMS = 0
        lastInsertSucceeded = false
        lastInsertFailureCode = nil
        lastFocusLossCopied = false
        targetPID = nil
        targetAppName = nil
        targetBundleID = nil
        sessionPolish = nil
        inputTarget = nil
        targetIsTerminal = false
        if let app = NSWorkspace.shared.frontmostApplication,
           app.processIdentifier != getpid(),
           app.bundleIdentifier != "art.malette.qwnoteworkbench" {
            targetPID = app.processIdentifier
            targetAppName = app.localizedName
            targetBundleID = app.bundleIdentifier
        }
        if let targetPID { inputTarget = InputTarget.capture(pid: targetPID) }
        targetIsTerminal = inputTarget?.isTerminal ?? false
        IMicLog.write("mac.external", "intake session=\(session) source=\(request.source ?? "-") chars=\(raw.count) target=\(targetAppName ?? "-")")
        sendGestureState()
        if voiceSendCommandEnabled, VoiceSendCommand.matches(raw) {
            recognitionFinalReceived = true
            confirmedTranscript = raw
            completeVoiceSendCommand(session, raw: raw, latency: 0)
            return
        }
        // 当启用润色且目标支持流式输入时，先将原文落进输入框，给目标应用一帧渲染时间，
        // 从而完整触发 TextPolishEffect 的下划线与荧光扫光替换动效。
        if DeepSeekConfiguration.enabled, automatic.state == .on, !disableInput,
           let target = inputTarget, target.allowsStreaming, targetPID != nil {
            transcriptText = raw
            refreshUI()
            func beginExternalPolishAfterDraft(deadline: Date) {
                guard self.currentSession == session else { return }
                if let inserted = self.insert(raw) {
                    IMicLog.write("mac.external", "draft typed=\(inserted) chars=\(self.committedInputText.count)")
                    let renderDelay: TimeInterval = inserted ? 0.09 : 0
                    DispatchQueue.main.asyncAfter(deadline: .now() + renderDelay) { [weak self] in
                        guard let self, self.currentSession == session else { return }
                        self.finishSession(session, text: raw, latency: 0)
                    }
                } else if Date() < deadline {
                    self.scheduleInput { beginExternalPolishAfterDraft(deadline: deadline) }
                } else {
                    self.finishSession(session, text: raw, latency: 0)
                }
            }
            beginExternalPolishAfterDraft(deadline: Date().addingTimeInterval(0.35))
        } else {
            finishSession(session, text: raw, latency: 0)
        }
    }

    private func finishSession(_ session: Int, text: String, latency: Double) {
        guard currentSession == session, !recognitionFinalReceived else { return }
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        debugAudioCapture.recordASRResult(raw)
        if debugAudioCapture.frameCount > 0 { _ = try? debugAudioCapture.writeWAV() }
        // Headless test runs print the raw recognition so vocabulary effects can be told apart from polish.
        if headless { emit("ASR_RAW \(raw)") }
        guard !raw.isEmpty else {
            completeSession(session, text: "", latency: latency)
            return
        }
        // Freeze what the user already sees. Neither raw ASR nor the polished
        // candidate is presented until the final choice and one visual handoff.
        stopLocalPreview()
        cancelPreview()
        recognitionFinalReceived = true
        confirmedTranscript = raw
        if voiceSendCommandEnabled, VoiceSendCommand.matches(raw) {
            completeVoiceSendCommand(session, raw: raw, latency: latency)
            return
        }
        let options = DeepSeekConfiguration.options
        let provider = DeepSeekConfiguration.provider
        let polishKey = PolishCredentials.load(for: provider)
        guard DeepSeekConfiguration.enabled else {
            completeSession(session, text: raw, latency: latency)
            return
        }
        sessionPolish = TextHistoryEntry.Polish(mode: options.mode.rawValue, tone: options.tone.rawValue,
                                                output: options.output.rawValue, fallback: false)
        if !headless, automatic.state == .on, !disableInput,
           let target = inputTarget, target.allowsStreaming, let pid = targetPID {
            polishEffect.prepare(pid: pid, element: target.visualElement, text: committedInputText, isTerminal: target.isTerminal,
                allowed: { [weak self, weak target] in
                    guard let self, let target else { return false }
                    return self.currentSession == session && self.inputTarget === target
                        && !self.liveInputBlocked && target.permitsVisualEffect
                }, interrupted: { [weak self] in
                    guard let self, self.currentSession == session else { return }
                    self.liveInputBlocked = true
                })
        }
        let polishModel = DeepSeekConfiguration.modelName(for: provider)
        let polishAddress = DeepSeekConfiguration.endpoint(for: provider)
        // 终端命令模式下，润色失败不能把原话当命令输入，改为单行注释。
        let fallback = options.fallbackText(for: raw)
        polishFallbackIsCommand = options.isCommand
        do {
            _ = try DeepSeekClient.validatedURL(provider: provider, model: polishModel, endpoint: polishAddress)
            guard PolishCredentials.valid(polishKey, for: provider) else { throw PolishConfigurationError.key }
        } catch {
            IMicLog.write("mac.polish", "skipped provider=\(provider.rawValue) reason=invalid_configuration")
            settingsCoordinator?.showServiceError(L10n.text("%@: %@. Original text kept.", L10n.argument(provider.title), L10n.argument(error.localizedDescription)))
            showCloudFailure(polishKey.isEmpty ? .key : .address, provider: provider)
            choosePolishResult(session, raw: fallback, polished: nil, latency: latency)
            return
        }
        asr = nil
        setStatus(L10n.text("Polishing…"))
        IMicLog.write("mac.session", "polish session=\(session) provider=\(provider.rawValue) chars=\(raw.count) mode=\(options.mode.rawValue) tone=\(options.tone.rawValue) output=\(options.output.rawValue)")
        // URLSession's request timeout is not a hard wall-clock deadline when
        // a server keeps sending bytes. The utterance has its own terminal gate.
        let deadline = DispatchWorkItem { [weak self] in
            guard let self, self.currentSession == session else { return }
            IMicLog.write("mac.polish", "fallback reason=hard_deadline session=\(session)")
            self.showCloudFailure(.network, provider: provider)
            self.choosePolishResult(session, raw: fallback, polished: nil, latency: latency)
        }
        let deadlineSeconds = DeepSeekClient.hardDeadline(for: raw, options: options)
        polishDeadlineWork = deadline
        DispatchQueue.main.asyncAfter(deadline: .now() + deadlineSeconds, execute: deadline)
        polishTask = DeepSeekClient.polishLong(
            text: raw,
            key: polishKey,
            model: polishModel,
            endpoint: polishAddress,
            provider: provider,
            options: options,
            glossary: vocabularyForPolish ? Vocabulary.glossary(vocabulary.entries, mode: options.mode) : [],
            failure: { [weak self] failure in
                guard let self, self.currentSession == session, self.polishFinalChoice.source == nil else { return }
                self.showCloudFailure(failure, provider: provider)
            }
        ) { [weak self] polished in
            guard let self = self, self.currentSession == session else { return }
            self.choosePolishResult(session, raw: fallback, polished: polished, latency: latency)
        }
    }

    private func choosePolishResult(_ session: Int, raw: String, polished: String?, latency: Double) {
        guard currentSession == session, let final = polishFinalChoice.settle(raw: raw, polished: polished) else { return }
        polishFallback = polished == nil
        sessionPolish?.fallback = polished == nil
        polishDeadlineWork?.cancel(); polishDeadlineWork = nil
        polishTask?.cancel(); polishTask = nil
        if !headless { setStatus(L10n.text("Finishing typing…")) }
        polishEffect.deliverAfterSweep { [weak self] in
            guard let self, self.currentSession == session else { return }
            self.completeSession(session, text: final, latency: latency)
        }
    }

    private func handlePreview(_ text: String) {
        guard livePreviewEnabled, currentSession != nil, !inserting, !recognitionFinalReceived else {
            IMicLog.write("mac.preview", "ignored chars=\(text.count) enabled=\(livePreviewEnabled)")
            return
        }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        pendingPreview = clean
        let pureAppend = transcriptText.isEmpty || clean.hasPrefix(transcriptText)
        let cadence: TimeInterval = pureAppend ? 0.10 : 0.22
        let now = Date()
        let interval = now.timeIntervalSince(lastPreviewApplied)
        if interval >= cadence {
            applyPreview(clean)
        } else if previewWork == nil {
            let work = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                self.previewWork = nil
                self.applyPreview(self.pendingPreview)
            }
            previewWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + (cadence - interval), execute: work)
        }
    }

    private func applyPreview(_ text: String) {
        guard currentSession != nil, !inserting, !recognitionFinalReceived, livePreviewEnabled else { return }
        if text != transcriptText {
            transcriptText = text
            lastPreviewApplied = Date()
            refreshUI()
            IMicLog.write("mac.preview", "displayed chars=\(text.count) source=\(previewSource.rawValue)")
        }
        if automatic.state == .on, !disableInput, inputAllowedAtStart,
           inputTarget?.allowsStreaming == true,
           !text.isEmpty || !committedInputText.isEmpty {
            requestInput(text)
        }
    }

    private func cancelPreview() {
        previewWork?.cancel()
        previewWork = nil
        pendingPreview = ""
        cancelInputWork()
    }

    private func discardUnconfirmedInput() {
        guard !recognitionFinalReceived, !committedInputText.isEmpty,
              committedInputText != confirmedTranscript,
              automatic.state == .on, !disableInput,
              inputTarget?.allowsStreaming == true else { return }
        _ = insert(confirmedTranscript)
    }

    private func deliverVoiceSendReturn() -> Bool {
        guard automatic.state == .on, !disableInput else { return false }
        guard inputAllowed() else {
            IMicLog.write("mac.input", "voice_send ignored permission=false")
            refreshInputPermission()
            setStatus(L10n.text("Accessibility permission is required for gestures"), transient: true)
            return false
        }
        guard let pid = targetPID else {
            IMicLog.write("mac.input", "voice_send ignored no target")
            setStatus(L10n.text("No app available for typing"), transient: true)
            return false
        }
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != getpid(),
           front.processIdentifier != pid {
            IMicLog.write("mac.input", "voice_send ignored frontmost_changed expected=\(pid) actual=\(front.processIdentifier)")
            setStatus(L10n.text("Active app changed · Text kept"), transient: true)
            return false
        }
        guard postReturnKey(to: pid) else {
            IMicLog.write("mac.input", "voice_send event create failed")
            return false
        }
        IMicLog.write("mac.input", "action=voice_send_return pid=\(pid) app=\(targetAppName ?? "-")")
        setStatus(L10n.text("Return"), transient: true)
        return true
    }

    private func completeVoiceSendCommand(_ session: Int, raw: String, latency: Double) {
        guard currentSession == session else { return }
        cancelPreview()
        if !committedInputText.isEmpty, automatic.state == .on, !disableInput {
            if !inserting {
                inputMismatchSince = nil
                inserting = true
            }
            guard insert("") != nil else {
                scheduleInput { [weak self] in
                    self?.completeVoiceSendCommand(session, raw: raw, latency: latency)
                }
                return
            }
        }
        let target = targetAppName
        let sent = deliverVoiceSendReturn()
        IMicLog.write("mac.session", "voice_send session=\(session) sent=\(sent) target=\(target ?? "-")")
        let wasExternal = externalSessionActive
        let externalCallback = externalTextCompletion
        externalSessionActive = false
        externalTextCompletion = nil
        inserting = false
        polishEffect.finishDelivery(succeeded: false, finalText: "", verified: false)
        currentSession = nil
        polishDeadlineWork?.cancel(); polishDeadlineWork = nil
        polishTask?.cancel(); polishTask = nil
        inputTarget = nil
        asr = nil
        gate.reset()
        stopAt = nil
        waitingForSeq = nil
        pendingEndMessage = nil
        audioNeedCount = 0
        transcriptText = ""
        lastLatencyMS = latency
        lastInsertSucceeded = sent
        refreshCloudFailure()
        if wasExternal {
            externalCallback?(ExternalTextResponse(
                ok: true,
                pasted: sent,
                targetApp: target,
                original: raw,
                final: "",
                polishFallback: false,
                error: nil
            ))
        } else {
            link.send(.result(
                session: session,
                text: "",
                latency: latency,
                pasted: sent,
                target: target
            ))
            link.clearActiveSession()
        }
        sendGestureState()
        if headless {
            emit("RESULT_BEGIN")
            emit("")
            emit("RESULT_END latency_ms=\(Int(latency)) pasted=\(sent)")
        }
        refreshUI()
        updateStatusBar()
        presentPendingPairRequestIfNeeded()
    }

    private func completeSession(_ session: Int, text: String, latency: Double) {
        guard currentSession == session else { return }
        cancelPreview()
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = targetAppName
        var pasted = false
        var failureCode: String?
        var failureMessage: String?
        var copiedToClipboard: Bool?
        if !clean.isEmpty, automatic.state == .on, !disableInput {
            if !inserting {
                // Final delivery owns a fresh confirmation window; time spent
                // waiting for raw ASR/polish is not evidence of user takeover.
                inputMismatchSince = nil
                inserting = true
            }
            guard let result = insert(clean) else {
                scheduleInput { [weak self] in
                    self?.completeSession(session, text: clean, latency: latency)
                }
                return
            }
            pasted = result
            if !pasted {
                if !committedInputText.isEmpty || lastInsertFailureCode == "partial_typed" {
                    failureCode = "partial_typed"
                    failureMessage = L10n.text("Part of the text was already typed before focus changed. Full text is kept for copying.")
                    lastInsertFailureCode = "partial_typed"
                    lastFocusLossCopied = false
                    copiedToClipboard = false
                } else if lastInsertFailureCode == "permission_required" {
                    failureCode = "permission_required"
                    failureMessage = L10n.text("Allow Accessibility permission on your Mac to type automatically.")
                    lastFocusLossCopied = false
                    copiedToClipboard = false
                } else if lastInsertFailureCode == "focus_lost" {
                    let copied = applyFocusLossRetention(text: clean)
                    failureCode = "focus_lost"
                    failureMessage = copied
                        ? L10n.text("No editable text field detected. Copied to Mac clipboard and kept on the string.")
                        : L10n.text("No editable text field detected on your Mac. Text is kept on the string.")
                    copiedToClipboard = copied
                    lastInsertFailureCode = "focus_lost"
                } else {
                    failureCode = "input_unverified"
                    failureMessage = L10n.text("Could not verify typing on your Mac. Full text is kept for copying.")
                    lastInsertFailureCode = "input_unverified"
                    lastFocusLossCopied = false
                    copiedToClipboard = false
                }
            } else {
                lastInsertFailureCode = nil
                lastFocusLossCopied = false
            }
        } else if !clean.isEmpty {
            failureCode = "auto_typing_off"
            failureMessage = L10n.text("Automatic typing is turned off on your Mac.")
            lastInsertFailureCode = "auto_typing_off"
            lastFocusLossCopied = false
            copiedToClipboard = false
            setStatus(L10n.text("Recognition complete"))
        } else {
            lastInsertFailureCode = nil
            lastFocusLossCopied = false
            setStatus(L10n.text("No speech recognized"))
        }
        IMicLog.write("mac.session", "finish session=\(session) chars=\(clean.count) latency_ms=\(Int(latency)) pasted=\(pasted) code=\(failureCode ?? "-") copied=\(copiedToClipboard ?? false) frames=\(frames) samples=\(samples)")
        let rawOriginal = recognitionFinalReceived ? confirmedTranscript : clean
        recordHistory(original: rawOriginal, final: clean,
                      outcome: pasted ? .typed : .kept)
        let wasExternal = externalSessionActive
        let externalCallback = externalTextCompletion
        externalSessionActive = false
        externalTextCompletion = nil
        inserting = false
        polishEffect.finishDelivery(succeeded: pasted, finalText: clean,
                                    verified: inputTarget?.requiresConfirmation == true)
        currentSession = nil
        polishDeadlineWork?.cancel(); polishDeadlineWork = nil
        polishTask?.cancel(); polishTask = nil
        inputTarget = nil
        asr = nil
        gate.reset()
        stopAt = nil
        waitingForSeq = nil
        pendingEndMessage = nil
        audioNeedCount = 0
        transcriptText = clean
        lastLatencyMS = latency
        lastInsertSucceeded = pasted
        refreshCloudFailure()
        if wasExternal {
            externalCallback?(ExternalTextResponse(
                ok: true,
                pasted: pasted,
                targetApp: target,
                original: rawOriginal,
                final: clean,
                polishFallback: polishFallback,
                error: nil
            ))
        } else {
            link.send(.result(
                session: session,
                text: clean,
                latency: latency,
                pasted: pasted,
                target: target,
                code: failureCode,
                message: failureMessage,
                copied: copiedToClipboard
            ))
            link.clearActiveSession()
        }
        sendGestureState()
        if headless {
            emit("RESULT_BEGIN")
            emit(clean)
            emit("RESULT_END latency_ms=\(Int(latency)) pasted=\(pasted)")
        }
        refreshUI()
        updateStatusBar()
        presentPendingPairRequestIfNeeded()
    }

    private func abortSession(notifyPhone: Bool, code: String = "asr", message: String) {
        polishEffect.cancel()
        polishDeadlineWork?.cancel(); polishDeadlineWork = nil
        polishTask?.cancel(); polishTask = nil
        guard let session = currentSession else {
            rejectActiveTextDeliveryIfNeeded(code: "cancelled", message: message)
            cancelInputWork()
            inserting = false
            inputTarget = nil
            asr?.cancel()
            asr = nil
            gate.reset()
            stopAt = nil
            waitingForSeq = nil
            pendingEndMessage = nil
            sendGestureState()
            refreshUI()
            updateStatusBar()
            presentPendingPairRequestIfNeeded()
            return
        }
        IMicLog.write("mac.session", "abort session=\(session) notify=\(notifyPhone) frames=\(frames) samples=\(samples) waiting=\(waitingForSeq ?? -1) pendingEnd=\(pendingEndMessage != nil) reason=\(message)")
        let retainedPreview = pendingPreview.isEmpty ? transcriptText : pendingPreview
        stopLocalPreview()
        cancelPreview()
        discardUnconfirmedInput()
        // On failure keep the latest local transcript available for copying,
        // independently of any best-effort rollback in the target editor.
        if !recognitionFinalReceived { transcriptText = notifyPhone ? retainedPreview : confirmedTranscript }
        // Interrupted sessions are the ones most likely to lose text: keep what was recognized.
        let recovered = transcriptText.trimmingCharacters(in: .whitespacesAndNewlines)
        recordHistory(original: confirmedTranscript.isEmpty ? recovered : confirmedTranscript,
                      final: recovered, outcome: .failed)
        currentSession = nil
        if externalSessionActive {
            let callback = externalTextCompletion
            externalSessionActive = false
            externalTextCompletion = nil
            callback?(ExternalTextResponse(
                ok: false, pasted: false, targetApp: targetAppName,
                original: confirmedTranscript, final: recovered,
                polishFallback: polishFallback, error: message
            ))
        }
        inputTarget = nil
        inserting = false
        broken = true
        asr?.cancel()
        asr = nil
        gate.reset()
        stopAt = nil
        waitingForSeq = nil
        pendingEndMessage = nil
        audioNeedCount = 0
        meter.doubleValue = 0
        if notifyPhone {
            link.send(.failure(session: session, code: code, message: message))
        }
        link.clearActiveSession()
        sendGestureState()
        if headless { emit("FAILURE \(message)") }
        setStatus(message)
        refreshUI()
        updateStatusBar()
        presentPendingPairRequestIfNeeded()
    }

    private var needsPermissionChecks: Bool {
        !headless && (watchdog.presentation?.state.allowed != true ||
            setupWizard?.window?.isVisible == true || settingsWindow?.isVisible == true)
    }

    func reconcileWatchdog() {
        guard voiceEngineConfigured else { return }
        watchdog.reconcile(sessionActive: voiceCoordinator.isActive, checkPermissions: needsPermissionChecks) { [weak self] in
            self?.tick()
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        guard !headless, preview == nil, settingsWindow?.isVisible != true else { return }
        refreshInputPermission()
    }

    private func tick() {
        if needsPermissionChecks { refreshInputPermission() }
        else if !voiceCoordinator.isActive { watchdog.stop() }
        if voiceCoordinator.isActive {
            voiceCoordinator.tick()
            if voiceCoordinator.activeStopAt == nil {
                elapsedLabel.stringValue = String(format: "%.1f s", locale: L10n.locale, Double(voiceCoordinator.activeSamples) / 16000)
            }
        }
    }

    // MARK: - Insertion

    func inputPermissionState() -> InputPermissionState {
        if let preview = preview {
            let allowed = preview != "permission"
            return InputPermissionState(accessibility: allowed, posting: allowed)
        }
        return InputPermissionState(
            accessibility: AXIsProcessTrusted(),
            posting: CGPreflightPostEventAccess()
        )
    }

    func inputAllowed() -> Bool { inputPermissionState().allowed }

    private func applyFocusLossRetention(text: String) -> Bool {
        let copied = FocusLossClipboardPolicy.backupIfEnabled(text, defaults: MacPreferences.defaults)
        lastFocusLossCopied = copied
        if copied {
            setStatus(L10n.text("No text field detected · Copied to clipboard"))
        } else {
            setStatus(L10n.text("No text field detected · Held on iPhone"))
        }
        IMicLog.write("mac.input", "focus_lost retained chars=\(text.count) clipboard_backup=\(copied)")
        return copied
    }

    private func postReturnKey(to pid: pid_t) -> Bool {
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: 36, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 36, keyDown: false) else {
            return false
        }
        down.setIntegerValueField(.eventSourceUserData, value: InputTarget.keyboardEventTag)
        up.setIntegerValueField(.eventSourceUserData, value: InputTarget.keyboardEventTag)
        down.flags = []
        up.flags = []
        down.postToPid(pid)
        up.postToPid(pid)
        return true
    }

    private func rejectActiveTextDeliveryIfNeeded(code: String, message: String, notifyLink: Bool = true) {
        guard let delivery = activeTextDelivery else { return }
        activeTextDelivery = nil
        cancelInputWork()
        inserting = false
        inputTarget = nil
        if notifyLink {
            link.send(.textDelivered(
                seq: delivery.seq, action: delivery.action, applied: false, pasted: false,
                target: delivery.targetName, code: code, message: message, copied: false
            ))
        }
        sendGestureState()
    }

    private func handleDeliverText(_ message: LinkMessage) {
        guard let seq = message.seq, seq >= 0 else { return }
        let clean = (message.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let action = message.action ?? "type"
        guard !clean.isEmpty, action == "type" || action == "type_and_return" else { return }
        let deviceID = link.connectedDeviceID ?? "peer"
        if let cached = textDeliveryCache.cachedReply(deviceID: deviceID, seq: seq, action: action, text: clean) {
            IMicLog.write("mac.input", "text.deliver idempotent replay seq=\(seq) action=\(action) pasted=\(cached.pasted ?? false)")
            link.send(cached)
            return
        }
        guard currentSession == nil, !inserting, activeTextDelivery == nil, !clearingInput, !polishEffect.blocksGestures else {
            link.send(.textDelivered(
                seq: seq, action: action, applied: false, pasted: false,
                code: "busy", message: L10n.text("Your Mac is still processing. Please retry shortly."), copied: false
            ))
            return
        }
        guard automatic.state == .on, !disableInput else {
            link.send(.textDelivered(
                seq: seq, action: action, applied: false, pasted: false,
                code: "auto_typing_off", message: L10n.text("Automatic typing is turned off on your Mac."), copied: false
            ))
            return
        }
        guard inputAllowed() else {
            refreshInputPermission()
            link.send(.textDelivered(
                seq: seq, action: action, applied: false, pasted: false,
                code: "permission_required", message: L10n.text("Allow Accessibility permission on your Mac to type automatically."), copied: false
            ))
            return
        }
        guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid() else {
            let copied = applyFocusLossRetention(text: clean)
            transcriptText = clean
            lastInsertSucceeded = false
            lastInsertFailureCode = "focus_lost"
            refreshUI()
            link.send(.textDelivered(
                seq: seq, action: action, applied: false, pasted: false,
                code: "focus_lost",
                message: copied
                    ? L10n.text("No editable text field detected. Copied to Mac clipboard and kept on the string.")
                    : L10n.text("No editable text field detected on your Mac. Text is kept on the string."),
                copied: copied
            ))
            return
        }
        let freshTarget = InputTarget.capture(pid: front.processIdentifier)
        if case .focusLost(let reason) = freshTarget.currentFocusDecision() {
            IMicLog.write("mac.input", "text.deliver blocked seq=\(seq) reason=\(reason) app=\(front.localizedName ?? "-")")
            let copied = applyFocusLossRetention(text: clean)
            targetPID = front.processIdentifier
            targetAppName = front.localizedName
            targetBundleID = front.bundleIdentifier
            transcriptText = clean
            lastInsertSucceeded = false
            lastInsertFailureCode = "focus_lost"
            refreshUI()
            link.send(.textDelivered(
                seq: seq, action: action, applied: false, pasted: false,
                target: front.localizedName, code: "focus_lost",
                message: copied
                    ? L10n.text("No editable text field detected. Copied to Mac clipboard and kept on the string.")
                    : L10n.text("No editable text field detected on your Mac. Text is kept on the string."),
                copied: copied
            ))
            return
        }
        targetPID = front.processIdentifier
        targetAppName = front.localizedName
        targetBundleID = front.bundleIdentifier
        inputTarget = freshTarget
        targetIsTerminal = freshTarget.isTerminal
        committedInputText = ""
        liveInputBlocked = false
        inputMismatchSince = nil
        lastInsertFailureCode = nil
        lastFocusLossCopied = false
        inserting = true
        cursorOverlay.dismiss()
        activeTextDelivery = ActiveTextDelivery(
            seq: seq, deviceID: deviceID, text: clean, action: action,
            pid: front.processIdentifier, targetName: front.localizedName
        )
        sendGestureState()
        completeDeliverText(seq: seq, text: clean, action: action, pid: front.processIdentifier, targetName: front.localizedName)
    }

    private func completeDeliverText(seq: Int, text: String, action: String, pid: pid_t, targetName: String?) {
        guard inserting, currentSession == nil, let delivery = activeTextDelivery, delivery.seq == seq else {
            if activeTextDelivery?.seq == seq {
                rejectActiveTextDeliveryIfNeeded(
                    code: "cancelled",
                    message: L10n.text("Resend was canceled on your Mac. Text is still held on the string.")
                )
            }
            return
        }
        guard let pasted = insert(text) else {
            scheduleInput { [weak self] in
                self?.completeDeliverText(seq: seq, text: text, action: action, pid: pid, targetName: targetName)
            }
            return
        }
        let capturedTarget = inputTarget
        activeTextDelivery = nil
        inserting = false
        inputTarget = nil
        transcriptText = text
        lastInsertSucceeded = pasted
        if !pasted {
            let code: String
            let message: String
            let copied: Bool
            if !committedInputText.isEmpty || lastInsertFailureCode == "partial_typed" {
                code = "partial_typed"
                message = L10n.text("Part of the text was already typed before focus changed. Full text is kept for copying.")
                copied = false
            } else if lastInsertFailureCode == "permission_required" {
                code = "permission_required"
                message = L10n.text("Allow Accessibility permission on your Mac to type automatically.")
                copied = false
            } else if lastInsertFailureCode == "focus_lost" {
                copied = applyFocusLossRetention(text: text)
                code = "focus_lost"
                message = copied
                    ? L10n.text("No editable text field detected. Copied to Mac clipboard and kept on the string.")
                    : L10n.text("No editable text field detected on your Mac. Text is kept on the string.")
            } else {
                code = "input_unverified"
                message = L10n.text("Could not verify typing on your Mac. Full text is kept for copying.")
                copied = false
            }
            lastInsertFailureCode = code
            lastFocusLossCopied = copied
            sendGestureState()
            link.send(.textDelivered(
                seq: seq, action: action, applied: false, pasted: false,
                target: targetName, code: code, message: message, copied: copied
            ))
            refreshUI()
            updateStatusBar()
            presentPendingPairRequestIfNeeded()
            return
        }
        lastInsertFailureCode = nil
        lastFocusLossCopied = false
        recordHistory(original: text, final: text, outcome: .typed)
        var finalAction = "type"
        var resultCode: String? = nil
        var resultMessage: String? = nil
        if action == "type_and_return" {
            if !snapReturnEnabled {
                resultCode = "return_disabled"
                resultMessage = L10n.text("Text typed into your Mac. Return launch is turned off in Mac settings.")
            } else if capturedTarget?.hasUserIntervened == false,
                      NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                      postReturnKey(to: pid) {
                finalAction = "type_and_return"
                setStatus(L10n.text("Sent · %@", L10n.argument(targetName ?? L10n.text("the active app"))), transient: true)
            } else {
                resultCode = "focus_lost"
                resultMessage = L10n.text("Text typed, but focus changed before pressing Return.")
            }
        } else {
            setStatus(L10n.text("Typed · %@", L10n.argument(targetName ?? L10n.text("the active app"))), transient: true)
        }
        IMicLog.write("mac.input", "text.deliver complete seq=\(seq) action=\(finalAction) pasted=true app=\(targetName ?? "-")")
        let reply = LinkMessage.textDelivered(
            seq: seq, action: finalAction, applied: true, pasted: true,
            target: targetName, code: resultCode, message: resultMessage, copied: false
        )
        textDeliveryCache.record(deviceID: delivery.deviceID, seq: seq, action: delivery.action, text: delivery.text, reply: reply)
        sendGestureState()
        link.send(reply)
        refreshUI()
        updateStatusBar()
        presentPendingPairRequestIfNeeded()
    }

    /// nil means the target's asynchronous AX snapshot has not settled yet.
    /// Callers must wait before another revision or reporting final delivery.
    func insert(_ text: String) -> Bool? {
        // Every path into the target (preview revisions and the final result)
        // passes here; the copyable transcript keeps its original line breaks.
        let text = TypedTextSafety.sanitize(text, terminal: targetIsTerminal)
        let hasCommittedPrefix = !committedInputText.isEmpty
        guard !liveInputBlocked else {
            if hasCommittedPrefix {
                lastInsertFailureCode = "partial_typed"
            } else if lastInsertFailureCode == nil {
                lastInsertFailureCode = "input_unverified"
            }
            setStatus(L10n.text("Input position changed · Text kept"))
            return false
        }
        guard inputAllowed() else {
            lastInsertFailureCode = hasCommittedPrefix ? "partial_typed" : "permission_required"
            refreshInputPermission()
            setStatus(L10n.text("Text kept · Allow automatic typing"))
            return false
        }
        guard let pid = targetPID,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        else {
            liveInputBlocked = true
            lastInsertFailureCode = hasCommittedPrefix ? "partial_typed" : "focus_lost"
            setStatus(L10n.text("Active app changed · Text kept"))
            return false
        }
        switch inputTarget?.settlePendingReplacement() ?? .none {
        case .none: break
        case .waiting: return nil
        case .applied(let confirmed):
            committedInputText = confirmed
            inputMismatchSince = nil
        case .blocked:
            liveInputBlocked = true
            lastInsertFailureCode = committedInputText.isEmpty ? "input_unverified" : "partial_typed"
            setStatus(L10n.text("Could not verify typing · Full text kept"))
            IMicLog.write("mac.input", "AX write unresolved; no automatic replay")
            return false
        }
        if requiresVoiceFocus && !hasFocusedVoiceInput {
            liveInputBlocked = true
            lastInsertFailureCode = hasCommittedPrefix ? "partial_typed" : "focus_lost"
            return false
        }
        if !requiresVoiceFocus, (committedInputText.isEmpty || inserting),
           let inputTarget,
           case .focusLost(let reason) = inputTarget.currentFocusDecision() {
            liveInputBlocked = true
            lastInsertFailureCode = committedInputText.isEmpty ? "focus_lost" : "partial_typed"
            setStatus(L10n.text("No text field detected · Text kept"))
            IMicLog.write("mac.input", "focus lost before typing reason=\(reason) partial=\(!committedInputText.isEmpty)")
            return false
        }
        if !committedInputText.isEmpty, let inputTarget, inputTarget.allowsStreaming {
            switch inputTarget.validate(committedInputText) {
            case .ready:
                inputMismatchSince = nil
            case .interrupted(let reason):
                liveInputBlocked = true
                lastInsertFailureCode = "partial_typed"
                setStatus(L10n.text("Input position changed · Text kept"))
                IMicLog.write("mac.input", "revision interrupted reason=\(reason)")
                return false
            case .waiting(let reason):
                if inputMismatchSince == nil {
                    inputMismatchSince = Date()
                    IMicLog.write("mac.input", "waiting for target reason=\(reason)")
                }
                guard Date().timeIntervalSince(inputMismatchSince!) < 1.5 else {
                    inputMismatchSince = nil
                    if inputTarget.enableKeyboardCompatibility() {
                        IMicLog.write("mac.input", "mode=keyboard_compatibility reason=range_timeout details=\(reason)")
                        return insert(text)
                    }
                    lastInsertFailureCode = "partial_typed"
                    setStatus(L10n.text("Input range not synchronized yet · Text kept"))
                    IMicLog.write("mac.input", "target confirmation timed out recoverable=true reason=\(reason)")
                    return false
                }
                return nil
            }
        }
        if text != committedInputText {
            guard let inputTarget else {
                liveInputBlocked = true
                lastInsertFailureCode = committedInputText.isEmpty ? "focus_lost" : "partial_typed"
                setStatus(L10n.text("Could not confirm input position · Text kept"))
                return false
            }
            let revision = TextRevision(from: committedInputText, to: text)
            let succeeded: Bool
            if committedInputText.isEmpty {
                switch inputTarget.prepareInitialInsertion() {
                case .ready: succeeded = typeText(text, pid: pid)
                case .collapseSelection: succeeded = typeText(text, pid: pid, collapseSelection: true)
                case .changed: succeeded = false
                }
            } else if revision.deleteCount > 0 {
                let replacement = inputTarget.replaceTail(previous: committedInputText, next: text, revision: revision) { deleting, inserting in
                    typeText(inserting, pid: pid, deletingCharacters: deleting)
                }
                switch replacement {
                case .applied: succeeded = true
                case .pending: return nil
                case .blocked: succeeded = false
                }
            } else {
                succeeded = typeText(revision.insertion, pid: pid)
            }
            guard succeeded else {
                liveInputBlocked = true
                if !committedInputText.isEmpty {
                    lastInsertFailureCode = "partial_typed"
                } else {
                    lastInsertFailureCode = inputTarget.currentFocusDecision().isFocusLost ? "focus_lost" : "input_unverified"
                }
                setStatus(L10n.text("Input range changed · Existing content untouched, result kept"))
                IMicLog.write("mac.input", "revision blocked: field, caret or owned range could not be verified")
                return false
            }
            committedInputText = text
            IMicLog.write("mac.input", "owned revision chars=\(text.count) delete=\(revision.deleteCount) insert=\(revision.insertion.count) mode=\(inputTarget.mode.rawValue)")
            if inputTarget.requiresConfirmation, !text.isEmpty {
                inputMismatchSince = Date()
                return nil
            }
        }
        lastInsertFailureCode = nil
        if currentSession == nil || recognitionFinalReceived {
            let verb = inputTarget?.requiresConfirmation == true ? L10n.text("Typed") : L10n.text("Delivered")
            setStatus(L10n.text("%@ · %@", L10n.argument(verb), L10n.argument(targetAppName ?? L10n.text("the active app"))))
        }
        return true
    }

    private func requestInput(_ text: String) {
        cancelInputWork()
        if let success = insert(text) {
            if !success && requiresVoiceFocus {
                liveInputBlocked = true
                voiceCoordinator.checkInputFocus()
            }
            return
        }
        scheduleInput { [weak self] in self?.requestInput(text) }
    }

    private func scheduleInput(_ action: @escaping () -> Void) {
        let target = inputTarget
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard self.inputTarget === target else {
                self.rejectActiveTextDeliveryIfNeeded(
                    code: "cancelled",
                    message: L10n.text("Resend was canceled on your Mac. Text is still held on the string.")
                )
                return
            }
            self.inputWork = nil
            action()
        }
        inputWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02, execute: work)
    }

    private func cancelInputWork() {
        inputWork?.cancel()
        inputWork = nil
    }


    private func typeText(_ text: String, pid: pid_t, collapseSelection: Bool = false, deletingCharacters: Int = 0) -> Bool {
        guard let source = CGEventSource(stateID: .privateState) else { return false }
        source.userData = InputTarget.keyboardEventTag
        if collapseSelection || deletingCharacters > 0 {
            // Delete only the computed session tail; compatibility mode relies on takeover monitors.
            // Unknown initial selections are collapsed with Right, never deleted.
            // Pace large backspace bursts so Electron/Chromium targets do not drop deletes
            // and leave an unpolished preview prefix before the final text.
            let key: CGKeyCode = collapseSelection ? 124 : 51
            let count = collapseSelection ? 1 : deletingCharacters
            for index in 0..<count {
                if index > 0, index % 12 == 0, requiresVoiceFocus, !hasFocusedVoiceInput { return false }
                guard let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
                      let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else { return false }
                down.flags = []
                up.flags = []
                down.postToPid(pid)
                up.postToPid(pid)
                if !collapseSelection, count > 12, (index + 1) % 12 == 0, index + 1 < count {
                    usleep(2_000)
                }
            }
            if !collapseSelection, count > 12, !text.isEmpty {
                usleep(4_000)
            }
        }
        let paceEveryChunk = inputTarget?.isWebArea == true
        var chunk = ""
        var postedChunks = 0
        func post(final: Bool = false) -> Bool {
            guard !chunk.isEmpty else { return true }
            if postedChunks > 0 || deletingCharacters > 0, requiresVoiceFocus, !hasFocusedVoiceInput { return false }
            let utf16 = Array(chunk.utf16)
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else { return false }
            down.flags = []
            up.flags = []
            down.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: utf16)
            up.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: utf16)
            down.postToPid(pid)
            up.postToPid(pid)
            chunk = ""
            postedChunks += 1
            if !final {
                if paceEveryChunk {
                    usleep(8_000)
                } else if postedChunks % 4 == 0 {
                    usleep(1_500)
                }
            }
            return true
        }
        for character in text {
            if chunk.utf16.count + String(character).utf16.count > 20, !post() { return false }
            chunk.append(character)
        }
        return post(final: true)
    }

    // MARK: - Actions

    @objc func show() {
        DockPresence.willShowWindow()
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
    }

    func handlePairRequest() {
        IMicLog.write("mac.link", "pair requested")
        let wasVisiblePairing = window?.isVisible == true && !pairPanel.isHidden && pairingRequested
        pairingRequested = true
        pairPanelVisible = true
        settingsCoordinator?.refreshPairCode()
        if currentSession != nil || inserting || clearingInput {
            pendingPairPresentation = true
            refreshUI()
            updateStatusBar()
            return
        }
        pendingPairPresentation = false
        setStatus(L10n.text("Enter the pairing code on your iPhone"))
        refreshUI()
        updateStatusBar()
        presentPairingWindow()
        cuePairing(playSound: !wasVisiblePairing)
    }

    func presentPairingWindow() {
        pendingPairPresentation = false
        guard !headless else { return }
        show()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pairingRequested, self.currentSession == nil,
                  self.window.isVisible else { return }
            self.window.makeKeyAndOrderFront(nil)
            self.window.orderFrontRegardless()
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func presentPendingPairRequestIfNeeded() {
        guard pendingPairPresentation, currentSession == nil, !inserting, !clearingInput else { return }
        pendingPairPresentation = false
        guard pairingRequested else { return }
        setStatus(L10n.text("Enter the pairing code on your iPhone"))
        refreshUI()
        updateStatusBar()
        presentPairingWindow()
        cuePairing()
    }

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === window else { return }
        if pairPanelVisible || pairingRequested {
            dismissPairingPrompt()
        }
    }

    @objc func statusClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            popUpStatusMenu()
        } else if window.isVisible && NSApp.isActive {
            window.orderOut(nil)
            DockPresence.shared?.update()
        } else {
            show()
        }
    }

    @objc func copyPairCode() {
        let code = PairingCode.formatted(store.currentCode())
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code, forType: .string)
        setStatus(L10n.text("Pairing code copied"))
        pairHint.stringValue = L10n.text("Copied · Enter %@ on your iPhone", L10n.argument(code))
    }

    @objc func rotatePairCode() {
        store.rotateCode()
        setStatus(L10n.text("New pairing code generated"))
        settingsCoordinator?.refreshPairCode()
        refreshUI()
    }

    @objc func copyText() {
        guard !transcriptText.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(transcriptText, forType: .string)
        copyButton.title = L10n.text("Copied")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.copyButton.title = L10n.text("Copy text")
        }
    }

    private func recordHistory(original: String, final: String, outcome: TextHistoryEntry.Outcome) {
        let original = original.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !original.isEmpty || !final.isEmpty else { return }
        textHistory?.append(TextHistoryEntry(appName: targetAppName, bundleID: targetBundleID,
                                             original: original, final: final,
                                             polish: sessionPolish, outcome: outcome))
        IMicLog.write("mac.history", "recorded outcome=\(outcome.rawValue) polish=\(sessionPolish != nil)")
    }

    @objc func showTextHistory() {
        guard let textHistory else { return }
        if textHistoryWindow == nil { textHistoryWindow = TextHistoryWindowController(store: textHistory) }
        textHistoryWindow?.present()
    }

    @objc func showHardwareUSBWizard() {
        openHardwareUSBWizard(mode: .pair)
    }

    func openHardwareUSBWizard(mode: HardwareUSBWizardController.Mode) {
        guard !headless else { return }
        if hardwareUSBWizard == nil {
            hardwareUSBWizard = HardwareUSBWizardController(app: self)
        }
        hardwareUSBWizard?.present(mode: mode)
    }

    @objc func showDebugPlayground() {
        if debugPlayground == nil { debugPlayground = DebugPlaygroundWindowController(app: self) }
        DockPresence.willShowWindow()
        debugPlayground?.show()
    }

    @objc func toggleMacDirectRecording() {
        let enabled = macDirectCheck.state == .on
        MacDirectMicConfig.setEnabled(enabled)
        IMicLog.write("mac.settings", "macDirectRecording=\(enabled)")
        settingsCoordinator?.refreshDevicesAndInputs()
        refreshUI()
    }

    func installHardwareUSBHandlers() {
        hardwareUSB.onStateChange = { [weak self] _ in
            self?.hardwareUSBWizard?.refresh()
            self?.refreshUI()
        }
        hardwareUSB.onSerialDeviceChanged = { [weak self] device in
            guard let self else { return }
            if let device {
                self.hardwareKeyStore.recordUSBDetected(serialNumber: device.serialNumber)
            } else {
                self.hardwareKeyStore.recordUSBDisconnected()
            }
            self.hardwareUSBWizard?.refresh()
            self.refreshUI()
        }
        hardwareUSB.onDeviceInfo = { [weak self] info, serial in
            guard let self else { return }
            let charging = info.usbPowered == true
                || info.chargingState == "charging_est"
                || info.chargingState == "full_est"
            self.hardwareKeyStore.updateLiveTelemetry(
                batteryPercent: info.batteryPct,
                batteryMV: info.batteryMV,
                usbPowered: info.usbPowered,
                chargingState: info.chargingState,
                isCharging: charging,
                activeSlot: info.hostSlot,
                pairedSlotsMask: info.pairedSlots,
                slotMacIDs: info.slots,
                currentMacID: self.store.macID,
                currentMacName: self.store.macName,
                firmwareVersion: info.fwVersion,
                serialNumber: serial
            )
            self.hardwareUSBWizard?.autoSelectSuggestedSlot()
            self.hardwareUSBWizard?.refresh()
            self.refreshUI()
        }
        hardwareUSB.onProvisionSent = { [weak self] slot, serial, mask in
            guard let self else { return }
            self.hardwareKeyStore.recordUSBProvision(
                slot: slot,
                macID: self.store.macID,
                macName: self.store.macName,
                serialNumber: serial,
                pairedSlotsMask: mask
            )
            self.hardwareUSBWizard?.refresh()
            self.refreshUI()
        }
        hardwareUSB.onFirmwareFlashed = { [weak self] version in
            self?.hardwareKeyStore.recordFirmwareUpdated(version: version)
            self?.hardwareUSBWizard?.refresh()
            self?.refreshUI()
        }
    }

    func syncHardwareKeyTelemetryFromLink() {
        let peers = link.debugSnapshot().peers
        if let keyPeer = peers.first(where: {
            $0.deviceType == "voxchord_key"
                || ($0.name == "VoxChord Key" && $0.deviceID.lowercased().hasPrefix("88902f54-466b-4800-"))
        }) {
            let t = keyPeer.telemetry
            let charging: Bool? = {
                if let state = t.chargingState {
                    return state == "charging_est" || state == "full_est"
                }
                return t.usbPowered
            }()
            hardwareKeyStore.updateLiveTelemetry(
                hotLinked: true,
                recording: voiceCoordinator.activeSource == .voxchordKey,
                batteryPercent: t.batteryPct,
                batteryMV: t.batteryMV,
                usbPowered: t.usbPowered,
                chargingState: t.chargingState,
                isCharging: charging,
                activeSlot: t.hostSlot,
                pairedSlotsMask: t.pairedSlots,
                currentMacID: store.macID,
                currentMacName: store.macName,
                firmwareVersion: t.fwVersion
            )
        } else if hardwareKeyStore.snapshot.linkState == .hotLinked || hardwareKeyStore.snapshot.linkState == .recording {
            hardwareKeyStore.updateLiveTelemetry(hotLinked: false, recording: false)
        }
        // The store's synchronous onChange may already have rendered this update.
        guard !headless, currentThreeSourceSnapshot() != lastRenderedSources else { return }
        refreshUI()
    }

    /// Unified snapshot of all three first-class sources (VoxChord Key, iPhone, Mac Mic).
    func currentThreeSourceSnapshot() -> ThreeSourceSnapshot {
        var keySnap = hardwareKeyStore.snapshot
        keySnap.lastSeenAt = nil // Only compare fields used by the UI.
        let usbAttachedHere = hardwareUSB.detectedSerialDevice != nil || hardwareUSB.detectedBootloaderVolume != nil
        keySnap.isUSBAttachedToThisMac = usbAttachedHere
        if usbAttachedHere {
            keySnap.usbPowered = true
            keySnap.isCharging = true
        }
        let pairedToThisMac = keySnap.slots.contains {
            $0.macID?.caseInsensitiveCompare(store.macID) == .orderedSame
        }
        // Keep linkState strictly for Bluetooth voice link state — never mix with USB attachment.
        if keySnap.linkState == .usbConnected {
            keySnap.linkState = pairedToThisMac ? .standby : .unpaired
        } else if keySnap.linkState == .standby && !pairedToThisMac && keySnap.slots.contains(where: \.isOccupied) {
            keySnap.linkState = .unpaired
        }
        if activeRecordingSource == .voxchordKey && currentSession != nil {
            keySnap.linkState = .recording
        }

        let peers = link.debugSnapshot().peers
        let livePhone = peers.first {
            $0.deviceType != "voxchord_key"
                && !($0.name == "VoxChord Key" && $0.deviceID.lowercased().hasPrefix("88902f54-466b-4800-"))
        }
        let phoneName: String?
        let phoneTransport: IPhoneTransport
        if let livePhone {
            phoneName = livePhone.name
            phoneTransport = livePhone.transport == "BLE" ? .ble : .wifi
        } else if let name = connectedName, link.connectedDeviceType != "voxchord_key" {
            phoneName = name
            phoneTransport = .wifi
        } else {
            phoneName = nil
            phoneTransport = .none
        }
        let pairedPhones = store.devices.filter {
            $0.name != "VoxChord Key" && !$0.id.lowercased().hasPrefix("88902f54-466b-4800-")
        }.count
        let phoneSnap = IPhoneSourceSnapshot(
            connectedName: phoneName,
            transport: phoneTransport,
            pairedCount: pairedPhones,
            isRecording: activeRecordingSource == .iphone && currentSession != nil
        )

        let inputs = preview == nil ? localMic.inputSnapshot() : nil
        let macSnap = MacMicSourceSnapshot(
            enabled: MacDirectMicConfig.isEnabled(),
            permission: inputs?.permission ?? .authorized,
            hotkey: MacDirectMicConfig.hotkey(),
            triggerMode: MacDirectMicConfig.triggerMode(),
            microphoneName: MacDirectMicConfig.selectedMicrophoneName(in: inputs?.devices ?? []),
            isRecording: activeRecordingSource == .macMic && currentSession != nil
        )

        return ThreeSourceSnapshot(
            key: keySnap,
            iphone: phoneSnap,
            macMic: macSnap,
            activeSource: currentSession != nil ? activeRecordingSource : nil,
            lastSource: lastRecordingSource
        )
    }

    func defaultIdleStatusText() -> String {
        if key.stringValue.isEmpty {
            return L10n.text("Configure your Model Studio API Key first##b5e24567")
        }
        let sources = currentThreeSourceSnapshot()
        if let name = connectedName {
            return L10n.text("Connected to %@", L10n.argument(name))
        }
        if sources.anyReady {
            return L10n.text("Ready · %@/3 sources", L10n.argument(sources.readyCount))
        }
        return L10n.text("No input source ready")
    }

    @objc func showSettings() {
        rebuildPairedList()
        settingsCoordinator?.show()
        DockPresence.willShowWindow()
        settingsWindow.makeKeyAndOrderFront(nil)
        reconcileWatchdog()
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func toggleAutoInput() {
        if currentSession != nil, !committedInputText.isEmpty { liveInputBlocked = true }
        MacPreferences.defaults.set(automatic.state == .on, forKey: "automaticInput")
        refreshInputPermission()
        refreshUI()
    }

    @objc func toggleSnapReturn() {
        MacPreferences.defaults.set(snapReturnCheck.state == .on, forKey: "snapReturn")
        IMicLog.write("mac.settings", "snapReturn=\(snapReturnCheck.state == .on)")
        sendFeatureSettings()
    }

    @objc func togglePullDelete() {
        MacPreferences.defaults.set(pullDeleteCheck.state == .on, forKey: "pullDelete")
        IMicLog.write("mac.settings", "pullDelete=\(pullDeleteCheck.state == .on)")
        sendFeatureSettings()
    }

    @objc func toggleSwipeCursor() {
        MacPreferences.defaults.set(swipeCursorCheck.state == .on, forKey: "swipeCursor")
        IMicLog.write("mac.settings", "swipeCursor=\(swipeCursorCheck.state == .on)")
        sendFeatureSettings()
    }

    @objc func toggleDeepSeek() {
        applyPolishPreferences(
            LinkPolishPreferences(enabled: deepseekCheck.state == .on, options: DeepSeekConfiguration.options),
            confirmingSave: false
        )
    }

    func loadPolishProviderFields() { settingsCoordinator?.refreshCredentials() }

    @objc func changePolishOptions(_ sender: NSSegmentedControl) {
        let modes = PolishMode.allCases
        let tones = PolishTone.allCases
        guard modes.indices.contains(polishModeButtons.selectedSegment),
              tones.indices.contains(polishToneButtons.selectedSegment) else { return }
        let languages = PolishOutput.languages
        let index = polishOutputPicker?.indexOfSelectedItem ?? -1
        let output = languages.indices.contains(index) ? languages[index] : DeepSeekConfiguration.options.output
        applyPolishPreferences(LinkPolishPreferences(enabled: DeepSeekConfiguration.enabled,
            options: PolishOptions(output: output, mode: modes[polishModeButtons.selectedSegment],
                                   tone: tones[polishToneButtons.selectedSegment])), confirmingSave: false)
    }

    @objc func changePolishOutput(_ sender: NSPopUpButton) {
        changePolishOptions(polishModeButtons)
    }

    func updatePolishOptionControls(_ options: PolishOptions) {
        polishToneButtons?.isEnabled = !options.isCommand
        polishOutputPicker?.isEnabled = !options.isCommand
        polishModeHint?.stringValue = options.mode.detail
        polishToneHint?.stringValue = options.isCommand
            ? L10n.text("Terminal commands ignore tone. Your choice is kept for text modes.")
            : L10n.text("%@\nExample: %@", L10n.argument(options.tone.detail), L10n.argument(options.tone.example))
        polishOptionsHint?.stringValue = options.isCommand
            ? L10n.text("Commands always use zsh syntax, regardless of output language. Your language choice is kept.")
            : L10n.text("Conversion uses the selected language.")
    }

    @objc func toggleLivePreview() {
        MacPreferences.defaults.set(livePreviewCheck.state == .on, forKey: "livePreview")
        settingsCoordinator?.refreshLocalSpeechPreview()
        settingsCoordinator?.resize()
        IMicLog.write("mac.settings", "livePreview=\(livePreviewCheck.state == .on)")
        sendFeatureSettings()
    }

    @objc func toggleAutoCopyOnFocusLoss() {
        let enabled = autoCopyOnFocusLossCheck.state == .on
        FocusLossClipboardPolicy.setEnabled(enabled, defaults: MacPreferences.defaults)
        IMicLog.write("mac.settings", "autoCopyOnFocusLoss=\(enabled)")
    }

    @objc func toggleVoiceHUD() {
        let enabled = voiceHUDCheck.state == .on
        voiceHUD.isEnabled = enabled
        IMicLog.write("mac.settings", "voiceHUD=\(enabled)")
    }

    @objc func togglePolishSweep() {
        MacPreferences.defaults.set(polishSweepCheck.state == .on, forKey: "polishSweep")
        if polishSweepCheck.state == .on { TextPolishEffect.prewarm() }
        // Changing visual preferences must not discard an in-flight final result.
        if polishSweepCheck.state == .off {
            polishSweepHint.stringValue = L10n.text("Highlight disabled. Text is still written once polish finishes. Original Model Studio text is kept if polish fails.")
        }
    }

    @objc func requestSweepPermission() {
        guard preview == nil else { return }
        let allowed = CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess()
        polishSweepHint.stringValue = allowed
            ? L10n.text("Screen Recording allowed. Screenshots and OCR are processed only on this Mac. Failure to locate text does not block typing.")
            : L10n.text("Allow VoxChord in System Settings → Privacy & Security → Screen Recording. Typing still works without permission.")
    }

    @objc func openBluetoothSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Bluetooth-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc func toggleBLEFallback() {
        MacPreferences.defaults.set(bleFallbackCheck.state == .on, forKey: "bleFallback")
        IMicLog.write("mac.settings", "bleFallback=\(bleFallbackCheck.state == .on)")
        if bleFallbackCheck.state == .on {
            startBLEBridge()
        } else {
            bleBridge?.stop()
            bleBridge = nil
        }
    }

    @objc func permissions() {
        showSetup(at: .permissions)
    }

    @objc func showSetupAction() {
        showSetup()
    }

    func showSetup(at step: SetupStep? = nil) {
        guard !headless else { return }
        if let wizard = setupWizard {
            wizard.reopen(at: step)
        } else {
            let wizard = SetupWizard(host: self)
            setupWizard = wizard
            wizard.reopen(at: step)
        }
        reconcileWatchdog()
    }

    /// New users, anyone missing the one required key, and a wizard interrupted by a
    /// relaunch (Screen Recording asks to reopen iMic) start in the wizard.
    func shouldShowSetupOnLaunch() -> Bool {
        let defaults = MacPreferences.defaults
        switch SetupLaunchPolicy.decide(
            keyPresent: !key.stringValue.isEmpty,
            completedVersion: defaults.integer(forKey: SetupWizard.completedKey),
            currentVersion: SetupWizard.version,
            inProgress: SetupProgress.saved(defaults) != nil,
            inputAllowed: inputAllowed()) {
        case .show: return true
        case .skip: return false
        case .skipAndMarkComplete:
            // Installs from before the wizard existed are not interrupted.
            defaults.set(SetupWizard.version, forKey: SetupWizard.completedKey)
            return false
        }
    }

    func requestInputAuthorization() {
        guard preview == nil else { return }
        if !AXIsProcessTrusted() {
            _ = AXIsProcessTrustedWithOptions([
                kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true
            ] as CFDictionary)
        } else if !CGPreflightPostEventAccess() {
            _ = CGRequestPostEventAccess()
        }
    }

    @objc func testInput() {
        guard preview == nil else { saveFeedback.stringValue = L10n.text("Preview mode does not send text"); return }
        guard currentSession == nil else { setStatus(L10n.text("Finish the current recording first")); return }
        guard inputAllowed() else { permissions(); return }
        setStatus(L10n.text("Typing in 3 seconds. Click the target text field."))
        saveFeedback.stringValue = L10n.text("Click the target text field within 3 seconds")
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self = self, self.currentSession == nil else { return }
            let app = NSWorkspace.shared.frontmostApplication
            self.targetPID = app?.processIdentifier == getpid() ? nil : app?.processIdentifier
            self.targetAppName = app?.localizedName
            self.committedInputText = ""
            self.liveInputBlocked = false
            self.inputTarget = self.targetPID.map { InputTarget.capture(pid: $0) }
            self.inputMismatchSince = nil
            self.completeInputTest()
        }
    }

    private func completeInputTest() {
        guard currentSession == nil else { return }
        guard let succeeded = insert(L10n.text("VoxChord typing test")) else {
            scheduleInput { [weak self] in self?.completeInputTest() }
            return
        }
        inputTarget = nil
        saveFeedback.stringValue = succeeded ? L10n.text("Test text delivered") : L10n.text("No automatic typing. Check the target and permissions.")
    }

    @objc func forgetDevice(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        textDeliveryCache.removeAll(forDeviceID: id)
        store.forget(deviceID: id)
        if !store.isPaired { link.disconnect() }
        rebuildPairedList()
        refreshUI()
    }

    @objc func forgetAllDevices() {
        textDeliveryCache.reset()
        store.forgetAll()
        link.disconnect()
        rebuildPairedList()
        refreshUI()
    }

    @objc func quit() {
        if settingsWindow?.isVisible == true, let coordinator = settingsCoordinator {
            if coordinator.confirmClose(onAllow: { [weak self] in self?.performQuit() }) {
                performQuit()
            }
            return
        }
        performQuit()
    }

    private func performQuit() {
        hotkeyMonitor.stop()
        localMic.stop(flushTail: false)
        stopLocalPreview()
        voiceHUD.hide()
        voiceCoordinator.abortActiveSession(
            notifySource: false,
            reason: .captureFailed(code: "quit", message: L10n.text("This input was canceled"))
        )
        asr?.cancel()
        link.stop()
        hardwareUSB.stop()
        bleBridge?.stop()
        externalTextBridge?.stop()
        NSApp.terminate(nil)
    }

    func setStatus(_ text: String, transient: Bool = false) {
        IMicLog.write("mac.ui", "status=\(text) transient=\(transient)")
        stateLabel.stringValue = text
        stateLabel.toolTip = text
        refreshStatusMenu()
        statusResetWork?.cancel()
        statusResetWork = nil
        if transient {
            let work = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                if self.pairingRequested, self.currentSession == nil {
                    self.setStatus(L10n.text("Enter the pairing code on your iPhone"))
                } else {
                    self.setStatus(self.defaultIdleStatusText())
                }
            }
            statusResetWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
        }
        if headless { emit("STATUS \(text)") }
    }

    func cuePairing(playSound: Bool = true) {
        guard let cue = cueView else { return }
        cue.isHidden = false
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            cue.animator().alphaValue = 1
        } completionHandler: {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.7
                cue.animator().alphaValue = 0.15
            }
        }
        if playSound { NSSound(named: "Ping")?.play() }
    }

    // MARK: - Preview

    private func showPreview(_ preview: String) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        connectedName = preview == "ready" || preview == "result" || preview == "listening" || preview == "processing" || preview == "menu" ? "iPhone 17 Pro" : nil
        switch preview {
        case "pairing":
            pairingRequested = true
            setStatus(L10n.text("Enter the pairing code on your iPhone"))
            pairHint.stringValue = L10n.text("Enter this pairing code on your iPhone##preview")
        case "paired-waiting":
            try? store.trust(deviceID: UUID().uuidString, name: "iPhone 17 Pro", token: Data(repeating: 0x42, count: 32))
            setStatus(defaultIdleStatusText())
        case "ready":
            hardwareKeyStore.updateLiveTelemetry(hotLinked: true, batteryPercent: 86, isCharging: false, activeSlot: 1, firmwareVersion: "0.3.0", serialNumber: "VK-B-0042")
            setStatus(L10n.text("Connected to iPhone 17 Pro"))
        case "listening":
            setStatus(L10n.text("Listening…"))
            activeRecordingSource = .iphone
            currentSession = 1
            samples = 12_800
            frames = 40
            meter.prepareForSession(currentSession)
            meter.doubleValue = 0.62
            elapsedLabel.stringValue = "0.8 s"
        case "processing":
            setStatus(L10n.text("Preparing text…"))
            activeRecordingSource = .iphone
            currentSession = 1
            stopAt = Date()
            samples = 22_400
        case "result":
            setStatus(L10n.text("Typed · Craft"))
            lastRecordingSource = .iphone
            transcriptText = L10n.text("Turn today's discussion about interaction details into a one-page brief. Keep the rhythm of hold to speak, release to type.##b37bdbc1")
            lastInsertSucceeded = true
            samples = 51_200
        case let name where name.hasPrefix("setup"):
            previewSetup = previewSetupSnapshot(name)
            setStatus(defaultIdleStatusText())
        case "permission":
            setStatus(L10n.text("Text kept · Allow automatic typing"))
            transcriptText = L10n.text("Recognition is complete. Copy the text to use it now.")
            automatic.state = .on
        case "usb-wizard":
            hardwareUSB.setPreviewState(.serialReady(USBSerialKeyDevice(
                calloutPath: "/dev/cu.usbmodemVOXKEY01",
                serialNumber: "VK-B-0042",
                productName: "VoxChord Key B",
                vendorID: HardwareUSBProtocol.keyVendorID,
                productID: HardwareUSBProtocol.keyProductID
            )))
            setStatus(defaultIdleStatusText())
        case "hud-listening":
            voiceHUD.previewForceEnabled = true
            voiceHUD.showListening(source: .macBuiltIn)
            voiceHUD.updateLevel(0.62)
            setStatus(L10n.text("Listening…"))
        case "hud-polishing":
            voiceHUD.previewForceEnabled = true
            voiceHUD.showPolishing(source: .voxchordKey)
            setStatus(L10n.text("Polishing…"))
        case "hud-done":
            voiceHUD.previewForceEnabled = true
            voiceHUD.showDone(source: .iphone, pasted: true, autoHideDelay: 30)
            setStatus(L10n.text("Typed"))
        case "hud-sent":
            voiceHUD.previewForceEnabled = true
            voiceHUD.showSent(source: .voxchordKey, autoHideDelay: 30)
            setStatus(L10n.text("Return"))
        case "hud-busy":
            voiceHUD.previewForceEnabled = true
            voiceHUD.showBusy(activeSource: .iphone, requestedSource: .macBuiltIn, autoDismissDelay: 30)
            setStatus(VoiceStrings.text("Other device is recording"))
        default:
            setStatus(defaultIdleStatusText())
        }
        store.overrideCode("482916")
        refreshUI()
        updateStatusBar()
        show()
        if preview == "usb-wizard" { showHardwareUSBWizard() }
        if preview == "settings" || preview.hasPrefix("settings-") {
            let rawPane = String(preview.dropFirst("settings-".count))
            let mapped = rawPane == "iphone" ? "devices" : rawPane
            if let pane = SettingsPane(rawValue: mapped) { settingsCoordinator?.select(pane) }
            showSettings()
        }
        if preview == "history" { showTextHistory() }
        if preview == "menu" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.popUpStatusMenu() }
        }
        if let setup = previewSetup {
            let permissionsPreview = preview == "setup-move" || preview == "setup-granted"
            showSetup(at: permissionsPreview ? .permissions : SetupStep.first(for: setup))
        }
    }

    private func previewSetupSnapshot(_ name: String) -> SetupSnapshot {
        let detected = ResolvedCredential(key: "sk-preview-detected-key", source: .shell(path: "~/.zshrc", name: "DASHSCOPE_API_KEY"))
        var snapshot = SetupSnapshot(
            key: nil, permission: InputPermissionState(accessibility: false, posting: false),
            screenCapture: false, location: .applications,
            applicationURL: PermissionApplication.current, asrEndpoint: ASRConfiguration.defaultEndpoint)
        switch name {
        case "setup-move": snapshot.location = .translocated
        case "setup-granted": snapshot.permission = InputPermissionState(accessibility: true, posting: true)
        case "setup-key", "setup-key-detected":
            snapshot.permission = InputPermissionState(accessibility: true, posting: true)
            snapshot.screenCapture = true
            if name == "setup-key-detected" { snapshot.key = detected }
        default: break
        }
        return snapshot
    }
}

// MARK: - Setup wizard host

extension AppDelegate: SetupWizardHost {
    var setupPreview: Bool { preview != nil }

    func setupSnapshot() -> SetupSnapshot {
        if let fake = previewSetup { return fake }
        if preview != nil {
            return SetupSnapshot(key: ResolvedCredential(key: "sk-preview-wizard-credential", source: .app),
                permission: InputPermissionState(accessibility: true, posting: true), screenCapture: false,
                location: .applications, applicationURL: PermissionApplication.current, asrEndpoint: ASRConfiguration.defaultEndpoint)
        }
        var active: ResolvedCredential?
        if !key.stringValue.isEmpty {
            let found = MicCredentials.resolve()
            active = found?.key == key.stringValue ? found : ResolvedCredential(key: key.stringValue, source: .app)
        }
        return SetupSnapshot(
            key: active,
            permission: inputPermissionState(),
            screenCapture: CGPreflightScreenCaptureAccess(),
            location: SetupLocation.classify(PermissionApplication.current),
            applicationURL: PermissionApplication.current,
            asrEndpoint: endpoint.stringValue)
    }

    func setupSaveKey(_ value: String) -> Bool {
        if preview != nil {
            if previewSetup == nil { previewSetup = setupSnapshot() }
            previewSetup?.key = ResolvedCredential(key: value, source: .app)
            return true
        }
        guard MicCredentials.save(value) else { return false }
        key.stringValue = MicCredentials.load()
        keyChanged()
        return true
    }

    func setupUseKey(_ credential: ResolvedCredential) {
        guard preview == nil else { return }
        key.stringValue = credential.key
        keyChanged()
    }

    func setupApplyService(_ selection: BailianDiscovery.Selection) {
        selection.apply()
        endpoint.stringValue = BailianAddress.asr(selection.host)
        if preview != nil { previewSetup?.asrEndpoint = endpoint.stringValue }
        deepseekCheck.state = DeepSeekConfiguration.enabled ? .on : .off
        polishFields?.isHidden = !DeepSeekConfiguration.enabled
        sendCurrentFeatureSettings()
        settingsCoordinator?.refreshCredentials()
    }

    private func keyChanged() {
        updateKeySource()
        if connectedName == nil { setStatus(defaultIdleStatusText()) }
        refreshUI()
    }

    func setupRequestAccessibility() { requestInputAuthorization() }

    func setupRequestScreenCapture() {
        guard preview == nil else { return }
        _ = CGRequestScreenCaptureAccess()
    }

    func setupFinished(polishEnabled: Bool) {
        guard preview == nil else { show(); return }
        applyPolishPreferences(LinkPolishPreferences(enabled: polishEnabled, options: DeepSeekConfiguration.options), confirmingSave: false)
        MacPreferences.defaults.set(SetupWizard.version, forKey: SetupWizard.completedKey)
        SetupProgress.clear()
        show()
    }

    func credentialNote(for provider: PolishProvider) -> String {
        PolishCredentials.resolve(for: provider)?.source.isExternal == true ? L10n.text("Automatically loaded the Key configured on this Mac.") : ""
    }

    func updateKeySource() { settingsCoordinator?.refreshCredentials() }

    @objc func openBailianConsole() {
        guard preview == nil else { return }
        NSWorkspace.shared.open(SetupLinks.bailianKeys)
    }
}

// MARK: - 3-Source Voice Engine

private final class AppDelegatePolishVisualEngine: VoicePolishVisualEngine {
    weak var app: AppDelegate?
    init(app: AppDelegate) { self.app = app }

    func beginSession() {
        app?.polishEffect.beginSession()
    }

    func prepareForDelivery(
        sessionID: Int,
        committedText: String,
        allowed: @escaping () -> Bool,
        interrupted: @escaping () -> Void
    ) {
        guard let app, !app.headless, app.automatic.state == .on, !disableInput,
              let target = app.inputTarget, target.allowsStreaming, let pid = app.targetPID else {
            return
        }
        app.polishEffect.prepare(
            pid: pid,
            element: target.visualElement,
            text: committedText,
            isTerminal: target.isTerminal,
            allowed: { [weak app, weak target] in
                guard let app, let target else { return false }
                return allowed()
                    && app.inputTarget === target
                    && !app.liveInputBlocked
                    && target.permitsVisualEffect
            },
            interrupted: interrupted
        )
    }

    func deliverAfterSweep(_ action: @escaping () -> Void) {
        guard let app else { action(); return }
        app.polishEffect.deliverAfterSweep(action)
    }

    func finishDelivery(succeeded: Bool, finalText: String, verified: Bool) {
        app?.polishEffect.finishDelivery(succeeded: succeeded, finalText: finalText, verified: verified)
    }

    func cancel() {
        app?.polishEffect.cancel()
    }
}

private final class AppDelegateInputDeliveryEngine: VoiceInputDeliveryEngine {
    weak var app: AppDelegate?
    init(app: AppDelegate) { self.app = app }

    var committedInputText: String { app?.committedInputText ?? "" }
    var targetAppName: String? { app?.targetAppName }
    var targetBundleID: String? { app?.targetBundleID }
    var hasFocusedInput: Bool { app?.hasFocusedVoiceInput == true }
    var allowsStreamingPreview: Bool {
        guard let app else { return false }
        return app.automatic.state == .on && !disableInput && app.inputTarget?.allowsStreaming == true
    }

    func captureTarget(source: VoiceSource, canCaptureTarget: Bool) {
        app?.voiceCaptureTarget(source: source, canCaptureTarget: canCaptureTarget)
    }

    func deliverLivePreview(_ text: String) {
        app?.voiceDeliverLivePreview(text)
    }

    func cancelPendingInputWork() {
        app?.voiceCancelPendingInputWork()
    }

    func discardUnconfirmedInput(confirmedTranscript: String) {
        app?.voiceDiscardUnconfirmedInput(confirmedTranscript: confirmedTranscript)
    }

    func deliverVoiceSendReturn(completion: @escaping (Bool, String?) -> Void) {
        guard let app else { completion(false, nil); return }
        app.voiceDeliverSendReturn(completion: completion)
    }

    func deliverFinalText(_ text: String, completion: @escaping (VoiceDeliveryOutcome) -> Void) {
        guard let app else {
            completion(VoiceDeliveryOutcome(
                pasted: false, targetAppName: nil, targetBundleID: nil,
                failureCode: "unavailable", failureMessage: nil, copiedToClipboard: false, verified: false
            ))
            return
        }
        app.voiceDeliverFinalText(text, completion: completion)
    }

    func markLiveInputBlocked() {
        app?.liveInputBlocked = true
    }

    func releaseTarget() {
        app?.voiceReleaseTarget()
    }
}

extension AppDelegate {
    private static func uiSource(for source: VoiceSource) -> VoiceInputSource {
        switch source {
        case .voxchordKey: return .voxchordKey
        case .iphone: return .iphone
        case .macBuiltIn: return .macMic
        }
    }

    func makeVoiceCoordinator() -> VoiceSessionCoordinator {
        let visual = AppDelegatePolishVisualEngine(app: self)
        let delivery = AppDelegateInputDeliveryEngine(app: self)
        let polish = DeepSeekVoicePolishEngine()
        let coordinator = VoiceSessionCoordinator(
            configProvider: { [weak self] in
                guard let self else {
                    return VoiceSessionConfiguration(
                        apiKey: "",
                        polish: VoicePolishRequestConfig(
                            enabled: false, provider: .bailian, key: "", model: "", endpoint: "",
                            options: PolishOptions(), glossary: [], hardDeadlineSeconds: 15
                        )
                    )
                }
                let options = DeepSeekConfiguration.options
                let provider = DeepSeekConfiguration.provider
                let polishKey = PolishCredentials.load(for: provider)
                let hotwords = self.vocabularyForRecognition
                    ? Vocabulary.hotwords(self.vocabulary.entries, mode: options.mode)
                    : [:]
                if self.headless { self.emit("VOCABULARY recognition=\(hotwords.count)") }
                let glossary = self.vocabularyForPolish
                    ? Vocabulary.glossary(self.vocabulary.entries, mode: options.mode)
                    : []
                let polishConfig = VoicePolishRequestConfig(
                    enabled: DeepSeekConfiguration.enabled,
                    provider: provider,
                    key: polishKey,
                    model: DeepSeekConfiguration.modelName(for: provider),
                    endpoint: DeepSeekConfiguration.endpoint(for: provider),
                    options: options,
                    glossary: glossary,
                    hardDeadlineSeconds: DeepSeekClient.hardDeadline(for: String(repeating: "a", count: 400), options: options)
                )
                return VoiceSessionConfiguration(
                    apiKey: self.key.stringValue,
                    asrEndpoint: self.endpoint.stringValue,
                    asrModel: ASRConfiguration.model,
                    recognitionHotwords: hotwords,
                    livePreviewEnabled: self.livePreviewEnabled,
                    voiceSendCommandEnabled: self.voiceSendCommandEnabled,
                    polish: polishConfig
                )
            },
            asrFactory: { BailianVoiceASRSession() },
            polishEngine: polish,
            visualEngine: visual,
            deliveryEngine: delivery,
            historyStoreProvider: { [weak self] in self?.textHistory }
        )
        coordinator.cursorOverlayEnabled = { [weak self] in self?.headless == false && CursorPrefix.enabled }
        coordinator.isClearingInput = { [weak self] in self?.clearingInput == true }
        coordinator.isExternalTextBusy = { [weak self] in self?.externalSessionActive == true }
        return coordinator
    }

    func configureVoiceEngine(enableLocalHotkey: Bool) {
        guard !voiceEngineConfigured else { return }
        voiceEngineConfigured = true

        voiceCoordinator.registerAdapter(localMic)
        installConfigObservers()

        voiceCoordinator.onNewRecording = { [weak self] source in self?.cursorOverlay.yield(to: source) }
        voiceCoordinator.onCursorOverlayPhase = { [weak self] phase, text in
            guard let self else { return }
            if !self.cursorOverlay.active {
                self.voiceHUD.hide()
                self.targetPID = nil
                self.targetAppName = nil
                self.targetBundleID = nil
                self.committedInputText = ""
            }
            self.cursorOverlay.followSession(phase, text: text)
        }
        voiceCoordinator.onPhaseChanged = { [weak self] phase, source in
            guard let self else { return }
            switch phase {
            case .listening(let src):
                let tokenID = self.voiceCoordinator.activeToken?.id ?? 0
                self.currentSession = tokenID
                self.stopAt = nil
                self.recognitionFinalReceived = false
                self.pairPanelVisible = false
                self.pairingRequested = false
                self.pendingPairPresentation = false
                self.clearCloudFailure()
                self.transcriptText = ""
                self.lastLatencyMS = 0
                self.lastInsertSucceeded = false
                self.lastInsertFailureCode = nil
                self.lastFocusLossCopied = false
                self.frames = 0
                self.samples = 0
                let mapped = Self.uiSource(for: src)
                self.activeRecordingSource = mapped
                self.lastRecordingSource = mapped
                if src == .voxchordKey {
                    self.hardwareKeyStore.updateLiveTelemetry(recording: true)
                }
                self.debugAudioCapture.begin(session: tokenID, source: src.displayName)
                if src == .voxchordKey || src == .macBuiltIn {
                    self.startLocalPreview(source: src, tokenID: tokenID)
                }
                self.sendGestureState()
                if !self.cursorOverlay.active { self.voiceHUD.showListening(source: src) }
                self.setStatus(L10n.text("Listening…"))
                self.refreshUI()
                self.updateStatusBar()

            case .transcribing(let src):
                self.finishLocalPreview()
                self.stopAt = self.voiceCoordinator.activeStopAt ?? Date()
                if let ext = self.voiceCoordinator.activeToken?.externalSessionID {
                    self.link.send(.state(session: ext, phase: "transcribing"))
                }
                if !self.cursorOverlay.active { self.voiceHUD.showPolishing(source: src) }
                self.setStatus(L10n.text("Preparing text…"))
                self.refreshUI()
                self.updateStatusBar()

            case .polishing(let src):
                self.stopLocalPreview()
                self.recognitionFinalReceived = true
                if !self.cursorOverlay.active { self.voiceHUD.showPolishing(source: src) }
                self.setStatus(L10n.text("Polishing…"))
                self.refreshUI()
                self.updateStatusBar()

            case .delivering:
                self.stopLocalPreview()
                self.recognitionFinalReceived = true
                if !self.headless { self.setStatus(L10n.text("Finishing typing…")) }

            case .idle:
                self.stopLocalPreview()
                let wasKey = self.activeRecordingSource == .voxchordKey
                self.activeRecordingSource = nil
                self.currentSession = nil
                self.stopAt = nil
                self.inserting = false
                self.link.clearActiveSession()
                if wasKey {
                    self.syncHardwareKeyTelemetryFromLink()
                }
                self.sendGestureState()
                self.refreshUI()
                self.updateStatusBar()
                self.presentPendingPairRequestIfNeeded()
            }
            self.reconcileWatchdog()
            _ = source
        }

        voiceCoordinator.onAudioLevel = { [weak self] _, level, elapsed, totalSamples in
            guard let self else { return }
            self.samples = totalSamples
            self.frames = self.voiceCoordinator.activeFrames
            self.meter.doubleValue = level
            if self.stopAt == nil {
                self.elapsedLabel.stringValue = String(format: "%.1f s", locale: L10n.locale, elapsed)
            }
            if self.cursorOverlay.active { self.cursorOverlay.updateLevel(level) }
            else { self.voiceHUD.updateLevel(level) }
        }

        voiceCoordinator.onTranscriptChanged = { [weak self] text, _ in
            guard let self else { return }
            self.cursorOverlay.preview(text)
            if self.transcriptText != text {
                self.transcriptText = text
                self.refreshUI()
            }
        }

        voiceCoordinator.onSourceRejected = { [weak self] reason, externalSessionID in
            guard let self else { return }
            switch reason {
            case .sourceBusy(let activeSource, let requestedSource):
                if !self.cursorOverlay.active { self.voiceHUD.showBusy(activeSource: activeSource, requestedSource: requestedSource) }
                if requestedSource == .macBuiltIn {
                    self.hotkeyMonitor.resetActiveSession()
                }
                if let ext = externalSessionID {
                    self.link.send(.failure(session: ext, code: reason.code, message: reason.localizedMessage))
                }
            case .missingAPIKey:
                if let ext = externalSessionID {
                    self.link.send(.failure(session: ext, code: reason.code, message: reason.localizedMessage))
                }
                self.hotkeyMonitor.resetActiveSession()
                self.showSetup(at: .key)
            default:
                if let ext = externalSessionID {
                    self.link.send(.failure(session: ext, code: reason.code, message: reason.localizedMessage))
                }
                self.hotkeyMonitor.resetActiveSession()
            }
        }

        voiceCoordinator.onSessionCompleted = { [weak self] summary in
            guard let self else { return }
            if summary.token.source == .macBuiltIn {
                self.hotkeyMonitor.resetActiveSession()
            }
            self.transcriptText = summary.finalText
            self.lastLatencyMS = summary.latencyMS
            self.lastInsertSucceeded = summary.pasted
            self.polishFallback = summary.polishFallback
            self.polishFallbackIsCommand = summary.polishFallbackIsCommand
            self.refreshCloudFailure()

            if self.cursorOverlay.active {
                self.cursorOverlay.finish(summary.pendingEntry)
                if let result = summary.overlayResult(pasted: self.lastInsertSucceeded, target: self.targetAppName) {
                    self.link.send(result)
                }
                self.transcriptText = self.cursorOverlay.draft?.text ?? summary.finalText
                if self.cursorOverlay.ready {
                    self.setStatus(VoiceStrings.text("Click a text field or tap Right Option"))
                } else if summary.isShortClip || summary.finalText.isEmpty {
                    self.setStatus(self.defaultIdleStatusText())
                }
            } else if summary.isShortClip {
                self.voiceHUD.handleSessionCleared()
                if let ext = summary.token.externalSessionID {
                    self.link.send(.result(
                        session: ext, text: "", latency: 0, pasted: false, target: summary.targetAppName
                    ))
                }
                self.setStatus(L10n.text("Recording too short. Ignored."), transient: true)
            } else if summary.isVoiceSendCommand {
                if summary.pasted {
                    self.voiceHUD.showSent(source: summary.token.source)
                } else {
                    self.voiceHUD.showDone(source: summary.token.source, pasted: false)
                }
                if let ext = summary.token.externalSessionID {
                    self.link.send(.result(
                        session: ext, text: "", latency: summary.latencyMS,
                        pasted: summary.pasted, target: summary.targetAppName
                    ))
                }
                if self.headless {
                    self.emit("RESULT_BEGIN")
                    self.emit("")
                    self.emit("RESULT_END latency_ms=\(Int(summary.latencyMS)) pasted=\(summary.pasted)")
                }
            } else {
                if !summary.finalText.isEmpty {
                    self.voiceHUD.showDone(source: summary.token.source, pasted: summary.pasted)
                } else {
                    self.voiceHUD.handleSessionCleared()
                }
                if let ext = summary.token.externalSessionID {
                    self.link.send(.result(
                        session: ext,
                        text: summary.finalText,
                        latency: summary.latencyMS,
                        pasted: summary.pasted,
                        target: summary.targetAppName,
                        code: summary.failureCode,
                        message: summary.failureMessage,
                        copied: summary.copiedToClipboard
                    ))
                }
                if self.headless {
                    self.emit("RESULT_BEGIN")
                    self.emit(summary.finalText)
                    self.emit("RESULT_END latency_ms=\(Int(summary.latencyMS)) pasted=\(summary.pasted)")
                }
            }
            self.refreshUI()
            self.updateStatusBar()
        }

        voiceCoordinator.onSessionAborted = { [weak self] token, reason, notifySource, recoveredText in
            guard let self else { return }
            self.stopLocalPreview()
            if token.source == .macBuiltIn {
                self.hotkeyMonitor.resetActiveSession()
            }
            if self.cursorOverlay.active { self.cursorOverlay.finish(nil) }
            else { self.voiceHUD.handleSessionCleared() }
            self.transcriptText = self.cursorOverlay.draft?.text ?? recoveredText
            self.meter.doubleValue = 0
            if notifySource, let ext = token.externalSessionID {
                self.link.send(.failure(session: ext, code: reason.code, message: reason.localizedMessage))
            }
            if self.headless { self.emit("FAILURE \(reason.localizedMessage)") }
            if self.cursorOverlay.ready {
                self.setStatus(VoiceStrings.text("Click a text field or tap Right Option"))
            } else {
                self.setStatus(reason.localizedMessage, transient: reason.code == "cancelled")
            }
            self.refreshUI()
            self.updateStatusBar()
        }

        voiceCoordinator.onAudioNeed = { [weak self] token, fromSeq in
            guard let self, let ext = token.externalSessionID else { return }
            if self.headless {
                self.emit("AUDIO_NEED session=\(ext) from=\(fromSeq) frames=\(self.voiceCoordinator.activeFrames)")
            }
            self.link.send(.audioNeed(session: ext, from: fromSeq))
        }

        voiceCoordinator.onCloudFailure = { [weak self] failure, provider, isRecognition in
            guard let self else { return }
            if isRecognition && self.cloudFailure != nil { return }
            self.showCloudFailure(failure, provider: provider, recognition: isRecognition)
        }

        voiceCoordinator.onPolishConfigError = { [weak self] description in
            self?.settingsCoordinator?.showServiceError(description)
        }

        voiceCoordinator.onVocabularyRejected = { [weak self] in
            guard let self else { return }
            if self.headless { self.emit("VOCABULARY rejected"); return }
            MacPreferences.defaults.set(true, forKey: "vocabulary.lastRejected")
            NotificationCenter.default.post(name: VocabularyStore.didChange, object: nil)
        }

        voiceCoordinator.onRawASR = { [weak self] raw in
            self?.cursorOverlay.preview(raw)
            if self?.headless == true { self?.emit("ASR_RAW \(raw)") }
        }

        localMic.onPCMFrame = { [weak self] token, pcm in
            guard let self else { return }
            self.debugAudioCapture.append(pcm: pcm)
            if self.localPreviewStarted, self.voiceCoordinator.activeSource == .macBuiltIn {
                self.localSpeechPreview.append(pcm16le: pcm)
            }
            self.voiceCoordinator.appendPCM(pcm, token: token)
        }

        localMic.onCaptureError = { [weak self] token, error in
            guard let self else { return }
            self.hotkeyMonitor.resetActiveSession()
            self.voiceCoordinator.abortActiveSession(
                for: token.source,
                notifySource: false,
                reason: .captureFailed(code: error.code, message: error.localizedMessage)
            )
        }

        localMic.onForceStopped = { [weak self] _ in
            self?.hotkeyMonitor.resetActiveSession()
        }

        if enableLocalHotkey {
            hotkeyMonitor.config = MacDirectMicConfig.makeHotkeyConfig()
            cursorOverlay.onDismiss = { [weak self] in
                guard let self, self.currentSession == nil else { return }
                self.setStatus(self.defaultIdleStatusText())
                self.refreshUI()
            }
            cursorOverlay.canType = { [weak self] in
                guard let self else { return false }
                return !disableInput && self.automatic.state == .on && self.inputAllowed()
            }
            cursorOverlay.deliver = { [weak self] target, draft in
                guard let self, !self.voiceCoordinator.isActive, !self.externalSessionActive,
                      !self.inserting, !self.clearingInput, self.activeTextDelivery == nil else { return false }
                let text = TypedTextSafety.sanitize(draft.text, terminal: target.isTerminal)
                guard !text.isEmpty else { return false }
                self.inserting = true
                self.inputTarget = target
                defer { self.inserting = false; self.inputTarget = nil }
                guard self.typeText(text, pid: target.pid) else { return false }
                let app = NSRunningApplication(processIdentifier: target.pid)
                self.textHistory?.markTyped(id: draft.entry.id, appName: app?.localizedName, bundleID: app?.bundleIdentifier)
                self.targetAppName = app?.localizedName
                self.lastInsertSucceeded = true
                return true
            }
            cursorOverlay.canAppend = { [weak self] in
                guard let self else { return false }
                return CursorPrefix.canAppend(self.hotkeyMonitor.config)
            }
            cursorOverlay.hotkey = { [weak self] action in
                guard let self else { return }
                if action == .cancelRecording, let token = self.voiceCoordinator.activeToken, token.source != .macBuiltIn {
                    self.voiceCoordinator.cancelSession(token: token, notifySource: true)
                } else {
                    self.handleLocalHotkeyAction(action)
                }
            }
            hotkeyMonitor.onKeyboardEvent = { [weak self] in self?.cursorOverlay.keyboard($0) ?? false }
            hotkeyMonitor.onAction = { [weak self] action in
                self?.handleLocalHotkeyAction(action)
            }
            hotkeyMonitor.start()
        }
    }

    private func installConfigObservers() {
        guard configObservers.isEmpty else { return }
        let center = NotificationCenter.default
        let cfgObs = center.addObserver(forName: MacDirectMicConfig.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.hotkeyMonitor.config = MacDirectMicConfig.makeHotkeyConfig()
            self.refreshUI()
        }
        let devObs = center.addObserver(forName: LocalMicCapture.devicesDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            guard !self.headless else { return }
            _ = self.localMic.inputSnapshot(refresh: true)
            self.refreshUI()
        }
        let closeObs = center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, let window = note.object as? NSWindow,
                  window === self.settingsWindow || window === self.setupWizard?.window else { return }
            // willClose fires while the closing window is still visible.
            DispatchQueue.main.async { [weak self] in
                self?.reconcileWatchdog()
                self?.macUpdater.drainIfPending()
            }
        }
        configObservers = [cfgObs, devObs, closeObs]
    }

    private func removeConfigObservers() {
        let center = NotificationCenter.default
        for observer in configObservers { center.removeObserver(observer) }
        configObservers.removeAll()
    }

    func handleLocalHotkeyAction(_ action: GlobalHotkeyAction) {
        switch action {
        case .none:
            break
        case .startRecording:
            guard MacDirectMicConfig.isEnabled() else {
                hotkeyMonitor.resetActiveSession()
                return
            }
            if activeTextDelivery != nil, !voiceCoordinator.isActive {
                rejectActiveTextDeliveryIfNeeded(
                    code: "cancelled",
                    message: L10n.text("Resend was canceled on your Mac. Text is still held on the string.")
                )
            }
            if cursorOverlay.appendPrefix != nil && LocalMicCapture.permissionStatus() != .authorized {
                hotkeyMonitor.resetActiveSession()
                setStatus(LocalMicError.permissionDenied.localizedMessage, transient: true)
                return
            }
            let result = voiceCoordinator.beginSession(
                source: .macBuiltIn,
                externalSessionID: nil,
                canCaptureTarget: true,
                cursorPrefix: cursorOverlay.appendPrefix
            )
            switch result {
            case .started(let token):
                switch localMic.start(token: token) {
                case .success:
                    break
                case .failure(let error):
                    hotkeyMonitor.resetActiveSession()
                    voiceCoordinator.abortActiveSession(
                        for: .macBuiltIn,
                        notifySource: false,
                        reason: .captureFailed(code: error.code, message: error.localizedMessage)
                    )
                }
            case .alreadyActive:
                break
            case .rejected:
                hotkeyMonitor.resetActiveSession()
            }

        case .stopRecording:
            localMic.stop(flushTail: true)
            voiceCoordinator.endSession(for: .macBuiltIn)

        case .cancelRecording:
            localMic.stop(flushTail: false)
            voiceCoordinator.cancelSession(
                for: .macBuiltIn,
                notifySource: false,
                message: L10n.text("This input was canceled")
            )
        }
    }

    // MARK: - VoiceInputDeliveryEngine Helpers

    private var requiresVoiceFocus: Bool {
        voiceCoordinator.isActive && voiceCoordinator.cursorOverlayEnabled()
    }

    var hasFocusedVoiceInput: Bool {
        !liveInputBlocked && !disableInput && automatic.state == .on && inputAllowed()
            && inputTarget?.hasFocusedInput == true
    }

    func voiceCaptureTarget(source: VoiceSource, canCaptureTarget: Bool) {
        committedInputText = ""
        liveInputBlocked = false
        inputMismatchSince = nil
        inserting = false
        targetPID = nil
        targetAppName = nil
        targetBundleID = nil
        inputTarget = nil
        targetIsTerminal = false
        if canCaptureTarget, (!requiresVoiceFocus || cursorOverlay.canType()),
           let app = NSWorkspace.shared.frontmostApplication,
           app.processIdentifier != getpid() {
            targetPID = app.processIdentifier
            targetAppName = app.localizedName
            targetBundleID = app.bundleIdentifier
        }
        if let targetPID { inputTarget = InputTarget.capture(pid: targetPID) }
        targetIsTerminal = inputTarget?.isTerminal ?? false
        IMicLog.write(
            "mac.input",
            "source=\(source.rawValue) target=\(targetAppName ?? "-") pid=\(targetPID ?? -1) streaming=\(inputTarget?.allowsStreaming == true) mode=\(inputTarget?.mode.rawValue ?? "unavailable")"
        )
    }

    func voiceDeliverLivePreview(_ text: String) {
        requestInput(text)
    }

    func voiceCancelPendingInputWork() {
        cancelInputWork()
    }

    func voiceDiscardUnconfirmedInput(confirmedTranscript: String) {
        guard !recognitionFinalReceived, !committedInputText.isEmpty,
              committedInputText != confirmedTranscript,
              automatic.state == .on, !disableInput,
              inputTarget?.allowsStreaming == true else { return }
        _ = insert(confirmedTranscript)
    }

    func voiceDeliverSendReturn(completion: @escaping (Bool, String?) -> Void) {
        if !committedInputText.isEmpty, automatic.state == .on, !disableInput {
            if !inserting {
                inputMismatchSince = nil
                inserting = true
            }
            guard insert("") != nil else {
                scheduleInput { [weak self] in
                    self?.voiceDeliverSendReturn(completion: completion)
                }
                return
            }
        }
        let target = targetAppName
        let sent = (!requiresVoiceFocus || hasFocusedVoiceInput) && deliverVoiceSendReturn()
        inserting = false
        completion(sent, target)
    }

    func voiceDeliverFinalText(_ clean: String, completion: @escaping (VoiceDeliveryOutcome) -> Void) {
        let target = targetAppName
        let bundle = targetBundleID
        let verified = inputTarget?.requiresConfirmation == true
        var pasted = false
        var failureCode: String?
        var failureMessage: String?
        var copiedToClipboard: Bool?

        if !clean.isEmpty, automatic.state == .on, !disableInput {
            if !inserting {
                inputMismatchSince = nil
                inserting = true
            }
            guard let result = insert(clean) else {
                scheduleInput { [weak self] in
                    self?.voiceDeliverFinalText(clean, completion: completion)
                }
                return
            }
            pasted = result
            if !pasted {
                if !committedInputText.isEmpty || lastInsertFailureCode == "partial_typed" {
                    failureCode = "partial_typed"
                    failureMessage = L10n.text("Part of the text was already typed before focus changed. Full text is kept for copying.")
                    lastInsertFailureCode = "partial_typed"
                    lastFocusLossCopied = false
                    copiedToClipboard = false
                } else if lastInsertFailureCode == "permission_required" {
                    failureCode = "permission_required"
                    failureMessage = L10n.text("Allow Accessibility permission on your Mac to type automatically.")
                    lastFocusLossCopied = false
                    copiedToClipboard = false
                } else if lastInsertFailureCode == "focus_lost" {
                    let copied = applyFocusLossRetention(text: clean)
                    failureCode = "focus_lost"
                    failureMessage = copied
                        ? L10n.text("No editable text field detected. Copied to Mac clipboard and kept on the string.")
                        : L10n.text("No editable text field detected on your Mac. Text is kept on the string.")
                    copiedToClipboard = copied
                    lastInsertFailureCode = "focus_lost"
                } else {
                    failureCode = "input_unverified"
                    failureMessage = L10n.text("Could not verify typing on your Mac. Full text is kept for copying.")
                    lastInsertFailureCode = "input_unverified"
                    lastFocusLossCopied = false
                    copiedToClipboard = false
                }
            } else {
                lastInsertFailureCode = nil
                lastFocusLossCopied = false
            }
        } else if !clean.isEmpty {
            failureCode = "auto_typing_off"
            failureMessage = L10n.text("Automatic typing is turned off on your Mac.")
            lastInsertFailureCode = "auto_typing_off"
            lastFocusLossCopied = false
            copiedToClipboard = false
            setStatus(L10n.text("Recognition complete"))
        } else {
            lastInsertFailureCode = nil
            lastFocusLossCopied = false
            setStatus(L10n.text("No speech recognized"))
        }

        inserting = false
        completion(VoiceDeliveryOutcome(
            pasted: pasted,
            targetAppName: target,
            targetBundleID: bundle,
            failureCode: failureCode,
            failureMessage: failureMessage,
            copiedToClipboard: copiedToClipboard,
            verified: verified
        ))
    }

    func voiceReleaseTarget() {
        inputTarget = nil
        inserting = false
    }
}

// MARK: - Entry point

// Ignore SIGPIPE process-wide so writing to a closed local socket or pipe
// never terminates the background menu-bar app silently.
signal(SIGPIPE, SIG_IGN)

if headlessMode || previewMode != nil {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    // 直接运行可执行文件时不会经过 Launch Services，需要手动补齐启动通知。
    delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
    withExtendedLifetime(delegate) { app.run() }
} else {
    let instanceURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/iMic/instance.lock")
    let instanceLock = SingleInstanceLock(url: instanceURL)
    let reopenNotification = SingleInstance.reopenNotification
    do {
        var acquired = try instanceLock.acquire()
        if !acquired {
            // During a Sparkle update relaunch or rapid restart, the previous
            // process may still be tearing down; wait briefly if no live owner
            // is running before treating this launch as a duplicate.
            for _ in 0..<10 where !acquired {
                let owner = instanceLock.ownerPID.flatMap { NSRunningApplication(processIdentifier: $0) }
                if let owner, !owner.isTerminated, owner.bundleIdentifier == "com.drafffffff.imic" {
                    break
                }
                usleep(50_000)
                acquired = try instanceLock.acquire()
            }
        }
        if !acquired {
            if let pid = instanceLock.ownerPID {
                DistributedNotificationCenter.default().postNotificationName(
                    reopenNotification,
                    object: String(pid),
                    userInfo: ["showPermissions": CommandLine.arguments.contains("--show-permissions")],
                    deliverImmediately: true
                )
                if let running = NSRunningApplication(processIdentifier: pid),
                   running.bundleIdentifier == "com.drafffffff.imic" {
                    running.activate(options: [.activateAllWindows])
                }
            }
            exit(0)
        }
    } catch {
        fputs("iMic could not acquire its instance lock: \(error)\n", stderr)
        exit(1)
    }
    let app = NSApplication.shared
    let delegate = AppDelegate()
    delegate.instanceLock = instanceLock
    app.delegate = delegate
    DistributedNotificationCenter.default().addObserver(
        delegate,
        selector: #selector(AppDelegate.reopenFromAnotherInstance(_:)),
        name: reopenNotification,
        object: String(ProcessInfo.processInfo.processIdentifier),
        suspensionBehavior: .deliverImmediately
    )
    withExtendedLifetime(delegate) {
        app.run()
    }
    DistributedNotificationCenter.default().removeObserver(
        delegate,
        name: reopenNotification,
        object: String(ProcessInfo.processInfo.processIdentifier)
    )
    instanceLock.release()
}
