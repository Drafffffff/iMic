import AppKit
import Sparkle

/// All Sparkle entry points run on the main thread. The same gate covers setup,
/// recording, ASR/polish, sweep animation and delivery, including the relaunch race.
final class MacUpdater: NSObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    weak var app: AppDelegate?
    private(set) var controller: SPUStandardUpdaterController!
    private var started = false
    private let pending = PendingUpdates()
    private var manualCheck = false

    init(app: AppDelegate) {
        self.app = app
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
    }

    static var testing: Bool {
        #if DEBUG
        return Bundle.main.object(forInfoDictionaryKey: "IMicUpdaterTest") as? Bool == true
        #else
        return false
        #endif
    }
    static var configured: Bool {
        guard let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              Data(base64Encoded: key)?.count == 32 else { return false }
        return true
    }
    static var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        return "\(info["CFBundleShortVersionString"] as? String ?? "—") (\(info["CFBundleVersion"] as? String ?? "—"))"
    }

    var idle: Bool { app?.updateIsIdle == true }
    var automaticallyChecks: Bool { Self.configured && controller.updater.automaticallyChecksForUpdates }
    var automaticallyInstalls: Bool { Self.configured && controller.updater.automaticallyDownloadsUpdates }
    func setAutomaticChecks(_ value: Bool) { controller.updater.automaticallyChecksForUpdates = value && Self.configured }
    func setAutomaticInstalls(_ value: Bool) { controller.updater.automaticallyDownloadsUpdates = value && Self.configured }

    func start() {
        guard app?.preview == nil || Self.testing else { return }
        drain()
    }

    private func reconcileTimer() {
        pending.reconcile(needsStart: !started && Self.configured) { [weak self] in self?.drain() }
    }

    func drainIfPending() {
        guard pending.timer != nil else { return }
        // Finish session teardown before presenting a modal or handing off a relaunch.
        DispatchQueue.main.async { [weak self] in
            if self?.pending.timer != nil { self?.drain() }
        }
    }

    @objc func check() {
        guard (app?.preview == nil || Self.testing) else { return }
        if !Self.configured { pending.message = L10n.text("This build has no update public key. Wait for an official build from the publisher.") }
        else { pending.check = true }
        drain()
    }

    func drain() {
        defer { reconcileTimer() }
        guard idle else { return }
        if let relaunch = pending.relaunch {
            pending.relaunch = nil
            app?.prepareForUpdateRestart()
            relaunch()
            return
        }
        if let message = pending.message {
            pending.message = nil
            let alert = NSAlert(); alert.messageText = L10n.text("VoxChord Update"); alert.informativeText = message
            alert.runModal()
        }
        guard Self.configured else { return }
        if !started {
            started = true
            controller.updater.sendsSystemProfile = false
            controller.startUpdater()
            // Do not allow an old defaults override to redirect release builds.
            controller.updater.clearFeedURLFromUserDefaults()
        }
        if pending.presentation {
            pending.presentation = false
            controller.checkForUpdates(nil)
        } else if pending.check && !controller.updater.sessionInProgress {
            pending.check = false; manualCheck = true
            // Checking itself must not open a progress/error window during an input
            // session that starts while the network request is still in flight.
            controller.updater.checkForUpdatesInBackground()
        }
    }

    func feedURLString(for updater: SPUUpdater) -> String? {
        #if DEBUG
        if let value = CommandLine.arguments.first(where: { $0.hasPrefix("--debug-update-feed=") }) {
            let url = String(value.dropFirst("--debug-update-feed=".count))
            if let parsed = URL(string: url), parsed.scheme == "http", parsed.host == "127.0.0.1" { return url }
        }
        #endif
        return "https://drafffffff.github.io/iMic/appcast.xml"
    }

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        guard idle else {
            pending.check = true
            reconcileTimer()
            throw NSError(domain: "iMic.Updater", code: 1, userInfo: [NSLocalizedDescriptionKey: L10n.text("Waiting for this input session and setup to finish before checking for updates.")])
        }
    }
    var supportsGentleScheduledUpdateReminders: Bool { true }
    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        // Even a manual request uses a background check first, so this gate applies
        // when the feed finishes loading after the user has started speaking.
        false
    }
    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        if !handleShowingUpdate { pending.presentation = true; reconcileTimer() }
        manualCheck = false
    }
    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        if manualCheck, let error { pending.message = (error as NSError).localizedDescription }
        reconcileTimer()
        manualCheck = false
    }
    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem, untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        if !idle { pending.relaunch = installHandler; reconcileTimer(); return true }
        app?.prepareForUpdateRestart()
        return false
    }
    func updaterWillRelaunchApplication(_ updater: SPUUpdater) { app?.prepareForUpdateRestart() }
}

extension AppDelegate {
    var updateIsIdle: Bool {
        #if DEBUG
        if let marker = CommandLine.arguments.first(where: { $0.hasPrefix("--debug-update-busy-file=") }),
           FileManager.default.fileExists(atPath: String(marker.dropFirst("--debug-update-busy-file=".count))) { return false }
        #endif
        return currentSession == nil && !inserting && !clearingInput && !polishEffect.blocksGestures
            && polishTask == nil && inputWork == nil
            && setupWizard?.window?.isVisible != true
            && !SetupProgress.isSetupInProgress(windowVisible: setupWizard?.window?.isVisible == true)
    }
    func prepareForUpdateRestart() {
        // Called only after the idle gate passes; disconnect and release the
        // single-instance lock before Sparkle terminates and relaunches.
        IMicLog.write("mac.updater", "prepareForUpdateRestart")
        link.disconnect()
        link.stop()
        _ = link.isConnected // Serial-queue barrier: the disconnect completes before exit.
        bleBridge?.stop()
        externalTextBridge?.stop()
        instanceLock?.release()
    }
    @objc func checkForUpdates() { macUpdater.check() }
}
