import AppKit
import Foundation
import Speech

func check(_ value: @autoclosure () -> Bool, _ message: String) {
    if !value() { fatalError(message) }
}
func wait(until condition: () -> Bool, timeout: TimeInterval = 3, line: Int = #line) {
    let end = Date().addingTimeInterval(timeout)
    while !condition(), Date() < end {
        if let event = NSApplication.shared.nextEvent(matching: .any, until: Date().addingTimeInterval(0.01), inMode: .default, dequeue: true) {
            NSApplication.shared.sendEvent(event)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
    check(condition(), "Timed out waiting for a settings action at line \(line)")
}
func allViews(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(allViews) }
func fileFingerprint() -> Data? { try? Data(contentsOf: CredentialFile.defaultURL) }

let application = NSApplication.shared
// Match the visible app so the main menu receives keyboard shortcuts.
application.setActivationPolicy(.regular)
application.finishLaunching()
application.activate(ignoringOtherApps: true)
// Setup wizard launch policy: a relaunch in the middle of the wizard must come back to it.
func decide(key: Bool, completed: Int, progress: Bool, allowed: Bool) -> SetupLaunchPolicy.Decision {
    SetupLaunchPolicy.decide(keyPresent: key, completedVersion: completed, currentVersion: 1,
                             inProgress: progress, inputAllowed: allowed)
}
check(decide(key: false, completed: 0, progress: false, allowed: false) == .show, "New user starts in the wizard")
check(decide(key: false, completed: 1, progress: false, allowed: true) == .show, "A lost key reopens the wizard")
check(decide(key: true, completed: 0, progress: true, allowed: true) == .show,
      "Relaunch mid-wizard with a shell key and permissions granted must resume the wizard")
check(decide(key: true, completed: 0, progress: true, allowed: false) == .show, "Relaunch mid-wizard resumes")
check(decide(key: true, completed: 1, progress: true, allowed: true) == .skip, "A finished wizard stays closed")
check(decide(key: true, completed: 0, progress: false, allowed: true) == .skipAndMarkComplete,
      "Installs from before the wizard are not interrupted")
check(decide(key: true, completed: 0, progress: false, allowed: false) == .show, "Missing permission shows the wizard")
check(SetupStep.allCases.first == .key && SetupStep.allCases.last == .permissions,
      "Key comes first; permissions, which may force a relaunch, come last")
let progressDefaults = UserDefaults(suiteName: "iMic.setup-progress.\(UUID().uuidString)")!
check(SetupProgress.saved(progressDefaults) == nil, "No progress before the wizard opens")
SetupProgress.save(.permissions, progressDefaults)
check(SetupProgress.saved(progressDefaults) == .permissions, "Progress survives as the saved step")
SetupProgress.clear(progressDefaults)
check(SetupProgress.saved(progressDefaults) == nil, "Finishing clears progress")

let speechReady = LocalSpeechPreviewPermission(status: .authorized)
check(speechReady.isReady && speechReady.statusMark == "●" && speechReady.action == .none && !speechReady.buttonEnabled && speechReady.buttonTitle == L10n.text("Ready"),
      "Authorized local speech shows a ready state without another prompt")
let speechNotDetermined = LocalSpeechPreviewPermission(status: .notDetermined)
check(!speechNotDetermined.isReady && speechNotDetermined.statusMark == "○" && speechNotDetermined.action == .request && speechNotDetermined.buttonEnabled && speechNotDetermined.buttonTitle == L10n.text("Enable Local Preview"),
      "Undetermined local speech offers the one-click authorization action")
let speechDenied = LocalSpeechPreviewPermission(status: .denied)
check(speechDenied.action == .openSettings && speechDenied.buttonEnabled && speechDenied.buttonTitle == L10n.text("Open Settings…"),
      "Denied local speech guides to System Settings instead of re-prompting")
let speechRestricted = LocalSpeechPreviewPermission(status: .restricted)
check(speechRestricted.action == .openSettings && speechRestricted.buttonEnabled,
      "Restricted local speech also points to System Settings")
check(SetupLinks.speechRecognition.absoluteString == "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition",
      "Local speech settings link targets the Speech Recognition privacy pane")

check(PolishCredentials.valid(String(repeating: "a", count: 4096), for: .custom), "4096-byte custom token is valid")
check(!PolishCredentials.valid(String(repeating: "a", count: 4097), for: .custom), "Oversized custom token is rejected")
let tempCredDir = FileManager.default.temporaryDirectory.appendingPathComponent("iMic-cred-test-\(UUID().uuidString)")
defer { try? FileManager.default.removeItem(at: tempCredDir) }
try! FileManager.default.createDirectory(at: tempCredDir, withIntermediateDirectories: true)
let corruptCredURL = tempCredDir.appendingPathComponent("credentials.json")
let corruptBytes = Data("{not-valid-json".utf8)
try! corruptBytes.write(to: corruptCredURL)
check(!PolishCredentials.save("sk-valid-test-credential-1234", for: .bailian, file: CredentialFile(url: corruptCredURL)), "Corrupt credential file refuses silent overwrite")
check((try? Data(contentsOf: corruptCredURL)) == corruptBytes, "Corrupt credential file contents preserved")
let oversizedBytes = Data(repeating: 0x20, count: 64_001)
try! oversizedBytes.write(to: corruptCredURL)
check(!PolishCredentials.save("sk-valid-test-credential-1234", for: .bailian, file: CredentialFile(url: corruptCredURL)), "Oversized credential file refuses silent overwrite")
check((try? Data(contentsOf: corruptCredURL)) == oversizedBytes, "Oversized credential file contents preserved")
let before = fileFingerprint()
let standardBefore = UserDefaults.standard.object(forKey: "polishProvider") as? String
let app = AppDelegate()
app.buildUI()
check(!app.window.isVisible, "Building the UI must not show a window")
MacPreferences.defaults.set(false, forKey: "showMainWindowOnLaunch")
app.presentLaunchWindows(needsSetup: false)
check(!app.window.isVisible, "Completed setup launches silently by default")
MacPreferences.defaults.set(true, forKey: "showMainWindowOnLaunch")
app.presentLaunchWindows(needsSetup: false)
check(app.window.isVisible, "Startup visibility preference is honored")
app.window.orderOut(nil)
MacPreferences.defaults.set(false, forKey: "showMainWindowOnLaunch")
app.launched = true
_ = app.applicationShouldHandleReopen(application, hasVisibleWindows: false)
check(app.window.isVisible, "Finder reopen still shows the main window")
app.window.orderOut(nil)
app.refreshUI()
check(app.pairPanel.isHidden && app.waitingPanel.isHidden && !app.stageStack.isHidden, "Three-source main window never blocks on single-device waiting screen")
check(app.sourceBarView == nil && app.currentThreeSourceSnapshot().anyReady && !app.activeSourceBadge.isHidden, "Minimal main window enters ready state with compact top source badge without 3-card bar")
try! app.store.trust(deviceID: UUID().uuidString, name: "Preview Phone", token: Data(repeating: 1, count: 32))
app.refreshUI()
check(app.pairPanel.isHidden && app.waitingPanel.isHidden && !app.stageStack.isHidden, "Paired phone still keeps 3-source ready stage without blocking")
app.pairNewPhone()
check(app.window.isVisible && !app.pairPanel.isHidden, "New pairing opens main and reveals code")
app.hidePairCode()
check(app.pairPanel.isHidden && !app.stageStack.isHidden, "Pair code collapses back to 3-source stage without losing paired devices")
app.window.orderOut(nil)
let settings = app.settingsCoordinator!
check(!settings.loginCheck.isEnabled, "Preview/build paths cannot register login items")
let tabs = settings.window.contentViewController as! NSTabViewController
check(tabs.tabStyle == .toolbar && tabs.tabViewItems.count == 6, "Six native toolbar tabs")
// General tab: auto-copy to clipboard on focus loss toggle persists and honors on/off semantics.
settings.select(.general)
let generalPane = tabs.tabViewItems[0].viewController!.view
let focusCopyCheck = allViews(generalPane).compactMap { $0 as? NSButton }.first {
    $0.title == L10n.text("Auto-copy to clipboard on focus loss")
}!
check(focusCopyCheck === app.autoCopyOnFocusLossCheck, "Focus-loss clipboard checkbox is wired to AppDelegate")
check(focusCopyCheck.state == .off && !FocusLossClipboardPolicy.isEnabled(defaults: MacPreferences.defaults), "Auto-copy on focus loss defaults to off to preserve existing clipboard")
var simulatedClipboard = "keep-clean"
check(!FocusLossClipboardPolicy.backupIfEnabled("do not overwrite", defaults: MacPreferences.defaults) { simulatedClipboard = $0 }, "Backup skipped by default when disabled")
check(simulatedClipboard == "keep-clean", "Clipboard remains untouched when switch is off")
focusCopyCheck.performClick(nil)
check(focusCopyCheck.state == .on && FocusLossClipboardPolicy.isEnabled(defaults: MacPreferences.defaults), "Toggling on persists to MacPreferences")
check(FocusLossClipboardPolicy.backupIfEnabled("retained text", defaults: MacPreferences.defaults) { simulatedClipboard = $0 }, "Backup writes when enabled")
check(simulatedClipboard == "retained text", "Backup copied full text when enabled")
focusCopyCheck.performClick(nil)
check(focusCopyCheck.state == .off && !FocusLossClipboardPolicy.isEnabled(defaults: MacPreferences.defaults), "Toggling back off persists to MacPreferences")

// Local on-device live preview permission row: status, one-click request, and denied guidance.
let speechStatus = allViews(generalPane).compactMap { $0 as? NSTextField }.first { $0.identifier?.rawValue == "localSpeechStatus" }!
let speechDetail = allViews(generalPane).compactMap { $0 as? NSTextField }.first { $0.identifier?.rawValue == "localSpeechDetail" }!
let speechAction = allViews(generalPane).compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "localSpeechAction" }!
check(speechStatus.stringValue == "○" && speechAction.title == L10n.text("Enable Local Preview") && speechAction.isEnabled,
      "General live preview area shows local speech permission status and action")
check(speechDetail.stringValue == LocalSpeechPreviewPermission(status: .notDetermined).detail,
      "General live preview area explains why Speech Recognition is requested")
var speechRequests = 0
var speechCompletion: ((LocalSpeechPreviewPermission) -> Void)?
var speechOpened: [URL] = []
settings.localSpeechPermissionProvider = { LocalSpeechPreviewPermission(status: .notDetermined) }
settings.localSpeechRequester = { completion in speechRequests += 1; speechCompletion = completion }
settings.localSpeechSettingsOpener = { speechOpened.append($0) }
settings.select(.general)
settings.refreshPermissions()
check(speechRequests == 0, "Opening settings and refreshing never auto-prompts Speech Recognition")
app.livePreviewCheck.performClick(nil)
check(app.livePreviewCheck.state == .off && !speechAction.isEnabled && speechRequests == 0,
      "Turning preview off disables the permission action without a prompt")
app.livePreviewCheck.performClick(nil)
check(speechAction.isEnabled && speechRequests == 0, "Turning preview on never triggers authorization")
speechAction.performClick(nil)
check(speechRequests == 1 && !speechAction.isEnabled, "Clicking Enable Local Preview requests permission once")
settings.refreshPermissions()
check(!speechAction.isEnabled, "Activation during the system prompt must not re-enable the request")
// The system's synchronous status query can lag behind the authorization reply.
speechCompletion?(.ready)
check(speechStatus.stringValue == "●" && speechAction.title == L10n.text("Ready") && !speechAction.isEnabled,
      "Authorized local speech updates the row to Ready")
check(speechDetail.stringValue == LocalSpeechPreviewPermission(status: .authorized).detail,
      "Ready detail explains local preview availability")
settings.localSpeechPermissionProvider = { LocalSpeechPreviewPermission(status: .denied) }
settings.select(.general)
check(speechStatus.stringValue == "○" && speechAction.title == L10n.text("Open Settings…") && speechAction.isEnabled,
      "Denied local speech shows System Settings guidance")
check(speechDetail.stringValue == LocalSpeechPreviewPermission(status: .denied).detail,
      "Denied detail tells the user to allow Speech Recognition in System Settings")
speechAction.performClick(nil)
check(speechRequests == 1 && speechOpened == [SetupLinks.speechRecognition],
      "Denied local speech opens Speech Recognition settings without prompting again")
settings.localSpeechPermissionProvider = { .ready }
settings.refreshPermissions()
check(speechStatus.stringValue == "●" && !speechAction.isEnabled && speechRequests == 1,
      "Returning from System Settings refreshes the granted permission without a second request")
settings.localSpeechSettingsOpener = nil

let hudCheck = allViews(generalPane).compactMap { $0 as? NSButton }.first {
    $0.title == L10n.text("Show floating voice HUD")
}!
check(hudCheck === app.voiceHUDCheck, "Floating voice HUD checkbox is wired to AppDelegate")
check(hudCheck.state == .off && !app.voiceHUD.isEnabled, "Floating voice HUD defaults to off")
app.voiceHUD.showListening(source: .macBuiltIn)
check(app.voiceHUD.state == .hidden, "Floating voice HUD does not activate while disabled")
hudCheck.performClick(nil)
check(hudCheck.state == .on && app.voiceHUD.isEnabled, "Enabling floating voice HUD persists and hot-applies")
app.voiceHUD.showListening(source: .macBuiltIn)
check(app.voiceHUD.state == .listening(source: .macBuiltIn), "Enabled floating voice HUD activates immediately")
hudCheck.performClick(nil)
check(hudCheck.state == .off && !app.voiceHUD.isEnabled && app.voiceHUD.state == .hidden, "Disabling floating voice HUD hides active HUD immediately")
app.transcriptText = "Focus lost sample"
app.lastInsertSucceeded = false
app.lastInsertFailureCode = "focus_lost"
app.lastFocusLossCopied = true
app.refreshUI()
check(app.stageTitle.stringValue == L10n.text("Focus lost · Copied to clipboard"), "Main window clearly reports clipboard backup on focus loss")
app.lastFocusLossCopied = false
app.refreshUI()
check(app.stageTitle.stringValue == L10n.text("Focus lost · Text kept"), "Main window clearly reports text kept without clipboard overwrite")
app.transcriptText = ""
app.lastInsertFailureCode = nil
app.refreshUI()
settings.select(.bailian)
settings.window.makeKeyAndOrderFront(nil)
RunLoop.main.run(until: Date().addingTimeInterval(0.2))
let pane = tabs.tabViewItems[1].viewController!.view
let key = allViews(pane).compactMap { $0 as? SettingsField }.first { $0.id == "bailian.key" }!
check(!allViews(key).compactMap { $0 as? NSTextField }.filter(\.isEditable).contains { $0 is NSSecureTextField }, "External key starts read-only")
let override = allViews(pane).compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "overrideBailianKey" }!
override.performClick(nil)
check(allViews(key).compactMap { $0 as? NSSecureTextField }.first!.isEditable, "Explicit override allows editing")
let initialBackend = app.key.stringValue
key.value = "sk-valid-preview-new-key"
check(key.dirty && app.key.stringValue == initialBackend, "A draft must not alter running credentials")
var done = false
key.save { check($0, "Valid preview key saves"); done = true }
check(!key.saveButton.isEnabled && key.feedback.stringValue == L10n.text("Detecting region…"), "Validation is visibly pending")
wait(until: { done })
check(!key.dirty && app.key.stringValue == "sk-valid-preview-new-key", "Only a verified save adopts the draft")
key.value = "sk-bad-preview-key"
done = false
key.save { check(!$0, "Rejected key must not save"); done = true }
wait(until: { done })
check(key.feedback.stringValue.contains(BailianIssue.invalidKey.message), "Rejection is actionable inline")
check(app.key.stringValue == "sk-valid-preview-new-key", "Rejected draft leaves running credential intact")
settings.window.performClose(nil)
check(settings.window.attachedSheet != nil, "Dirty drafts require a close sheet")
print("Checking close / cancel")
allViews(settings.window.attachedSheet!.contentView!).compactMap { $0 as? NSButton }.first { $0.title == L10n.text("Cancel") }!.performClick(nil)
wait(until: { settings.window.attachedSheet == nil })
check(settings.window.isVisible && key.dirty, "Cancel retains the draft")
settings.window.performClose(nil)
print("Checking close / discard")
allViews(settings.window.attachedSheet!.contentView!).compactMap { $0 as? NSButton }.first { $0.title == L10n.text("Discard") }!.performClick(nil)
wait(until: { !settings.window.isVisible && !key.dirty })
check(!settings.window.isVisible && !key.dirty, "Discard closes and clears only drafts")
app.polishProviderPicker.selectItem(at: PolishProvider.allCases.firstIndex(of: .deepseek)!)
app.polishProviderPicker.sendAction(app.polishProviderPicker.action!, to: app.polishProviderPicker.target)
check(DeepSeekConfiguration.provider == .deepseek, "Provider switches immediately without a key")
settings.select(.advanced)
let advanced = tabs.tabViewItems[SettingsPane.allCases.firstIndex(of: .advanced)!].viewController!.view
check(allViews(advanced).compactMap { $0 as? NSTextField }.contains { $0.stringValue.contains(L10n.text("This provider has no valid Key. Polish will keep the original text.")) }, "Missing key warning stays visible")
let customKeyField = allViews(advanced).compactMap { $0 as? SettingsField }.first { $0.id == "custom.key" }!
let customModelField = allViews(advanced).compactMap { $0 as? SettingsField }.first { $0.id == "custom.model" }!
let customEndpointField = allViews(advanced).compactMap { $0 as? SettingsField }.first { $0.id == "custom.endpoint" }!
customKeyField.value = "custom-preview-token"
customModelField.value = "local-polish-model-v1"
customEndpointField.value = "http://127.0.0.1:1234/v1/chat/completions"
check(customKeyField.dirty && customModelField.dirty && customEndpointField.dirty, "All three custom provider drafts start dirty")
var staleSaveFinished = false
customKeyField.save { check(!$0, "Changing a sibling draft during async validation aborts save"); staleSaveFinished = true }
customModelField.value = "local-polish-model"
wait(until: { staleSaveFinished })
check(customKeyField.dirty && customModelField.dirty && customEndpointField.dirty, "Aborted save keeps all sibling drafts dirty")
var customSaved = false
customKeyField.save { check($0, "First-time custom provider save merges sibling drafts"); customSaved = true }
wait(until: { customSaved })
check(!customKeyField.dirty && !customModelField.dirty && !customEndpointField.dirty, "Saving one custom field marks all merged sibling drafts saved")
check(DeepSeekConfiguration.modelName(for: .custom) == "local-polish-model", "Custom model draft persisted")
check(DeepSeekConfiguration.endpoint(for: .custom) == "http://127.0.0.1:1234/v1/chat/completions", "Custom endpoint draft persisted")
app.applyPolishPreferences(LinkPolishPreferences(enabled: false, options: PolishOptions(output: .japanese, mode: .terminal, tone: .rant)), confirmingSave: true)
check(app.deepseekCheck.state == .off && app.polishFields?.isHidden == true, "Phone preference entry updates the Mac switch")
check(app.polishModeButtons.selectedSegment == PolishMode.allCases.firstIndex(of: .terminal), "Phone mode reaches the same segmented control")
check(!app.polishToneButtons.isEnabled && !app.polishOutputPicker.isEnabled, "Command mode keeps its constraints")
check(app.menuPolishItem.state == .off, "Phone toggle updates the menu")
app.toggleMenuPolish()
check(app.deepseekCheck.state == .on && app.menuPolishItem.state == .on, "Menu toggle reuses the settings/phone entry")
let menuMode = app.menuModeItems.first { $0.title == PolishMode.agent.title }!
app.selectMenuMode(menuMode)
check(DeepSeekConfiguration.options.mode == .agent && DeepSeekConfiguration.options.output == .japanese && DeepSeekConfiguration.options.tone == .rant, "Menu changes mode only, keeping tone and language")
check(menuMode.state == .on && app.polishModeButtons.selectedSegment == 0, "Menu and settings checks agree")
check(app.menuVoiceSendItem.state == .on && app.voiceSendCommandEnabled, "Voice send command defaults to on in menu")
app.toggleMenuVoiceSend()
check(app.menuVoiceSendItem.state == .off && !app.voiceSendCommandEnabled, "Menu toggles voice send command off")
app.toggleMenuVoiceSend()
check(app.menuVoiceSendItem.state == .on && app.voiceSendCommandEnabled, "Menu toggles voice send command back on")
let updatesIndex = app.statusMenu.items.firstIndex { $0.title == L10n.text("Check for updates…") }!
let websiteItem = app.statusMenu.items[updatesIndex + 1]
check(websiteItem.title == L10n.text("VoxChord website and help…") && websiteItem.action == #selector(AppDelegate.openWebsite), "Website help follows updates in menu")
let websiteButton = allViews(advanced).compactMap { $0 as? NSButton }.first { $0.title == L10n.text("VoxChord website ↗") }
check(websiteButton?.action == #selector(AppDelegate.openWebsite), "Advanced help shares the menu action")
check(SetupLinks.website.absoluteString == "https://drafffffff.github.io/iMic/" + (L10n.isChinese ? "" : "en/"), "Shared website destination")
app.openWebsite() // Preview must return before opening the browser.
check(!app.statusMenu.items.contains { $0.title == L10n.text("Copy pairing code") || $0.title == "设置向导…" }, "Low frequency operations leave the top-level menu")
app.showCloudFailure(.key, provider: .bailian, recognition: true)
check(app.issueLabel.stringValue.contains(BailianIssue.invalidKey.message) && app.menuStatusItem.title.contains(BailianIssue.invalidKey.message), "ASR failures show reason in main and menu")
app.polishFallback = true
app.lastInsertSucceeded = false
app.refreshCloudFailure()
check(app.issueLabel.stringValue.contains(L10n.text("Polish failed. Original text kept for copying.")), "Failed delivery never claims text was inserted")
app.lastInsertSucceeded = true
app.refreshCloudFailure()
check(app.issueLabel.stringValue.contains(L10n.text("Polish failed. Original text typed.")), "Polish fallback after input is explicit")
app.showCloudFailure(.network, provider: .bailian, recognition: true)
app.performIssueAction()
check(app.connectionRecovered && app.issueLabel.stringValue.contains(L10n.text("Connection check passed. Record again.")) && app.menuIssueAction.isHidden, "Retry checks connectivity and asks for a fresh recording")
app.refreshUI()
check(app.issueLabel.stringValue.contains(L10n.text("Connection check passed. Record again.")), "Recovery message survives a UI refresh")
app.clearCloudFailure()
check(app.issueRow.isHidden && app.menuIssueAction.isHidden, "A new session clears stale failures")
settings.window.makeKeyAndOrderFront(nil)
let keyEvent = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
    timestamp: 0, windowNumber: settings.window.windowNumber, context: nil,
    characters: "3", charactersIgnoringModifiers: "3", isARepeat: false, keyCode: 20)!
check(SettingsPane.allCases == [.general, .bailian, .vocabulary, .devices, .permissions, .advanced], "Settings tabs place Vocabulary next to Model Studio, Devices & Inputs fourth, and Advanced last")
check(settings.window.performKeyEquivalent(with: keyEvent) && tabs.selectedTabViewItemIndex == 2, "Command-3 selects Vocabulary using the real window keyboard handler")
let second = SettingsWindowCoordinator(app: app)
check((second.window.contentViewController as! NSTabViewController).selectedTabViewItemIndex == 2, "Last selected tab persists")
// Exercise NSEvent -> main menu -> field editor, with production discovery and mocked HTTP.
final class KeyModelsProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var requests = 0
    static var count: Int { lock.lock(); defer { lock.unlock() }; return requests }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        check(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(syntheticKey)", "Discovery preserves the synthetic Bearer header")
        check(BailianAddress.hosts.contains(request.url!.host!), "Mock sees only allowed discovery hosts")
        Self.lock.lock(); Self.requests += 1; Self.lock.unlock()
        let status = request.url!.host == BailianAddress.hosts[0] ? 200 : 401
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"data":[{"id":"deepseek-v4.1-flash-1214"}]}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
let syntheticKey = "sk-ws-AAAA.BBBB.CCCC." + String(repeating: "Ab09+/", count: 15) + "=="
let mockConfig = URLSessionConfiguration.ephemeral
mockConfig.protocolClasses = [KeyModelsProtocol.self]
let mockSession = URLSession(configuration: mockConfig)
let pasteboard = NSPasteboard.general
// Preserve clipboard contents in memory only; captures never include clipboard text.
let clipboard = pasteboard.pasteboardItems?.map { item -> NSPasteboardItem in
    let copy = NSPasteboardItem()
    for type in item.types { if let data = item.data(forType: type) { copy.setData(data, forType: type) } }
    return copy
} ?? []
func command(_ character: String, in window: NSWindow, shift: Bool = false) {
    let codes: [String: UInt16] = ["a": 0, "v": 9, "c": 8, "x": 7, "z": 6]
    let event = NSEvent.keyEvent(with: .keyDown, location: .zero,
        modifierFlags: shift ? [.command, .shift] : .command,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: shift ? character.uppercased() : character,
        charactersIgnoringModifiers: shift ? character.uppercased() : character,
        isARepeat: false, keyCode: codes[character]!)!
    application.sendEvent(event)
}
func paste(_ text: String, into field: NSTextField) {
    let window = field.window!
    window.makeKeyAndOrderFront(nil)
    application.activate(ignoringOtherApps: true)
    // AppKit activation is asynchronous. Menu shortcuts follow the key window.
    wait(until: { application.isActive && application.keyWindow === window })
    check(window.makeFirstResponder(field), "Input accepts focus")
    check(field.currentEditor() != nil, "Native field editor is active")
    command("a", in: window)
    check((field.currentEditor() as! NSTextView).selectedRange().length == field.stringValue.utf16.count, "Cmd+A selects all")
    pasteboard.clearContents(); pasteboard.setString(text, forType: .string)
    command("v", in: window)
    check(field.stringValue == text, "Cmd+V pastes through the main menu")
}
func checkSingleLine(_ field: NSTextField) {
    check(field.maximumNumberOfLines == 1 && field.cell?.wraps == false
          && field.cell?.isScrollable == true && field.cell?.usesSingleLineMode == true,
          "Long key uses a scrolling single-line cell")
    guard let editor = field.currentEditor() as? NSTextView, let layout = editor.layoutManager,
          let container = editor.textContainer else { return }
    layout.ensureLayout(for: container)
    var lines = 0
    layout.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs)) { _, _, _, _, _ in lines += 1 }
    check(lines == 1, "Long secure mask renders as exactly one line in the field editor")
    check(editor.insertionPointColor.alphaComponent > 0, "Dark appearance has a visible caret")
}
let captureDirectory = ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--capture-key-fields=") }
    .map { URL(fileURLWithPath: String($0.dropFirst("--capture-key-fields=".count))).appendingPathComponent(L10n.language) }
func captureKeyField(_ window: NSWindow, _ name: String) {
    guard let directory = captureDirectory else { return }
    try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    window.contentView!.layoutSubtreeIfNeeded()
    let view = window.contentView!.superview!
    let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
    view.cacheDisplay(in: view.bounds, to: bitmap)
    try! bitmap.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent(name + ".png"))
}
let edit = application.mainMenu!.items.compactMap(\.submenu).first { $0.title == L10n.text("Edit") }!
check(Set(["undo:", "redo:", "cut:", "copy:", "paste:", "selectAll:"]).isSubset(of: Set(edit.items.compactMap { $0.action?.description })), "All standard editing actions are installed")
app.previewSetup = app.setupSnapshot()
app.previewSetup?.key = nil
let wizard = SetupWizard(host: app, validationSession: mockSession)
wizard.reopen(at: .key)
let wizardContent = wizard.window!.contentView!
let wizardKey = allViews(wizardContent).compactMap { $0 as? NSSecureTextField }.first!
paste(syntheticKey, into: wizardKey)
checkSingleLine(wizardKey)
captureKeyField(wizard.window!, "setup-long-key")
wait(until: { app.setupSnapshot().key?.key == syntheticKey })
check(KeyModelsProtocol.count == 4, "Wizard Cmd+V automatically runs real region discovery against mocked HTTP")
check(app.endpoint.stringValue == BailianAddress.asr(BailianAddress.hosts[0]), "Wizard applies Beijing")
check(wizardKey.stringValue == syntheticKey, "Cleanup preserves the dotted key")
check(allViews(wizardContent).compactMap { $0 as? NSButton }.contains { $0.title == L10n.text("Next") && $0.isEnabled }, "Automatic verification enables Next")
captureKeyField(wizard.window!, "setup-success")
paste("sk-synthetic;invalid", into: wizardKey)
wait(until: { allViews(wizardContent).compactMap { $0 as? NSTextField }.contains { $0.stringValue == ShellCredentials.formatMessage } })
check(KeyModelsProtocol.count == 4, "Invalid format makes no HTTP request")
captureKeyField(wizard.window!, "setup-format-error")
paste("export DASHSCOPE_API_KEY='\(syntheticKey)'", into: wizardKey)
wait(until: { wizardKey.stringValue == syntheticKey && KeyModelsProtocol.count == 8 })
check(app.setupSnapshot().key?.key == syntheticKey, "Cmd+V uses automatic cleanup and validation")
wizard.close()

let keySettings = SettingsWindowCoordinator(app: app, validationSession: mockSession)
keySettings.select(.bailian); keySettings.window.makeKeyAndOrderFront(nil)
let keyTabs = keySettings.window.contentViewController as! NSTabViewController
let keyPane = keyTabs.tabViewItems[1].viewController!.view
let keyRow = allViews(keyPane).compactMap { $0 as? SettingsField }.first { $0.id == "bailian.key" }!
allViews(keyPane).compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "overrideBailianKey" }!.performClick(nil)
let settingsKey = allViews(keyRow).compactMap { $0 as? NSSecureTextField }.first!
paste(syntheticKey, into: settingsKey)
checkSingleLine(settingsKey)
check(settingsKey.frame.height == 28, "Secure field keeps the standard settings input height")
captureKeyField(keySettings.window, "settings-long-key")
wait(until: { !keyRow.dirty && keyRow.feedback.stringValue.contains(L10n.text("Detected: %@.", BailianAddress.title("cn-beijing"))) })
check(KeyModelsProtocol.count == 12 && keyRow.value == syntheticKey, "Settings Cmd+V automatically verifies and saves via mocked HTTP")
check(keyRow.feedback.stringValue.contains(L10n.text("The model list does not include the speech model. Access will be confirmed on first recognition.")), "Missing ASR entry remains an accurate first-recognition notice")
captureKeyField(keySettings.window, "settings-success")
paste("sk-synthetic;invalid", into: settingsKey)
wait(until: { keyRow.feedback.stringValue == ShellCredentials.formatMessage })
check(KeyModelsProtocol.count == 12, "Settings rejects invalid format before HTTP")
captureKeyField(keySettings.window, "settings-format-error")
paste("export DASHSCOPE_API_KEY='\(syntheticKey)'", into: settingsKey)
wait(until: { !keyRow.dirty && KeyModelsProtocol.count == 16 })
check(settingsKey.stringValue == syntheticKey, "Settings cleans pasted assignment without altering key content")
keySettings.window.orderOut(nil)

// Standard fields share the same menu, including Base URL and custom service addresses.
keySettings.select(.advanced)
let addresses = allViews(keyTabs.tabViewItems[4].viewController!.view).compactMap { $0 as? SettingsField }
for row in addresses where row.id.hasSuffix(".endpoint") && row.id != "bailian.endpoint" {
    let field = allViews(row).compactMap { $0 as? NSTextField }.first { $0.isEditable }!
    let original = field.stringValue
    paste("https://synthetic.example/v1/chat/completions", into: field)
    command("a", in: keySettings.window); command("c", in: keySettings.window)
    check(pasteboard.string(forType: .string) == field.stringValue, "Cmd+C copies an ordinary input")
    command("x", in: keySettings.window)
    check(field.stringValue.isEmpty, "Cmd+X cuts an ordinary input")
    command("z", in: keySettings.window)
    check(!field.stringValue.isEmpty, "Cmd+Z undoes the cut")
    command("z", in: keySettings.window, shift: true)
    check(field.stringValue.isEmpty, "Cmd+Shift+Z redoes the cut")
    row.value = original; row.cancel()
    break
}
keySettings.select(.bailian)
keySettings.window.makeKeyAndOrderFront(nil)
allViews(keyPane).compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "bailianAdvancedToggle" }!.performClick(nil)
captureKeyField(keySettings.window, "settings-service-address")
keySettings.window.orderOut(nil)
let addressWizard = SetupWizard(host: app)
addressWizard.reopen(at: .key)
allViews(addressWizard.window!.contentView!).compactMap { $0 as? NSButton }.first {
    $0.title == L10n.text("Advanced options · Set service address manually")
}!.performClick(nil)
captureKeyField(addressWizard.window!, "setup-service-address")
addressWizard.close()
mockSession.invalidateAndCancel()
pasteboard.clearContents(); pasteboard.writeObjects(clipboard)
print("Key fields: Cmd+V/A via native events, mocked discovery, cleanup, format rejection, single-line masks and ordinary C/X/Z/redo passed")

// Automatic pairing popup tests across menu-bar background state, retained transcript history,
// active old-phone connection, minimized window, window close reset, and mid-session deferral.
do {
    check(app.window.collectionBehavior.contains(.moveToActiveSpace), "Main window moves to the active Space when surfaced")
    app.installLinkHandlers()
    app.window.orderOut(nil)
    check(!app.window.isVisible, "Main window hidden before background pairing request")

    // 1. Retained transcript from an earlier session + window hidden in menu bar:
    //    incoming pairing request must pop up the window and reveal pairPanel (not stageStack).
    app.transcriptText = "Earlier recognized utterance kept in main window"
    app.lastInsertSucceeded = true
    app.refreshUI()
    check(app.pairPanel.isHidden && !app.stageStack.isHidden, "Idle with retained transcript shows stage before pairing request")

    app.link.onPairRequest?()
    wait(until: { app.window.isVisible && !app.pairPanel.isHidden })
    check(!app.pairPanel.isHidden && app.stageStack.isHidden && !app.pairCollapseButton.isHidden,
          "New phone pairing popup reveals pair code over retained transcript")
    check(app.pairCodeLabel.stringValue == PairingCode.formatted(app.store.currentCode()), "Popup displays formatted current pairing code")
    check(app.statusItem.button?.title == " PAIR", "Menu bar badge indicates PAIR while awaiting code")
    check(app.menuStatusItem.title == L10n.text("Enter the pairing code on your iPhone"), "Status menu indicates pairing code entry")

    // 2. Completing pairing hides pair code and returns to the ready stage.
    app.link.onState?(.connected("New iPhone"))
    check(app.connectedName == "New iPhone" && !app.pairingRequested && !app.pairPanelVisible,
          "Connected transition clears pairing flags when no pending pair remains")
    check(app.pairPanel.isHidden && !app.stageStack.isHidden && app.statusItem.button?.title == "",
          "Completing pairing hides pair code and returns to connected stage")

    // 3. Another new phone requesting pairing while an existing phone is actively connected
    //    must still reveal the pairing code; closing the window resets pairing prompt state.
    app.window.orderOut(nil)
    app.link.onPairRequest?()
    wait(until: { app.window.isVisible && !app.pairPanel.isHidden })
    check(app.stageStack.isHidden && app.statusItem.button?.title == " PAIR"
          && app.menuStatusItem.title == L10n.text("Enter the pairing code on your iPhone"),
          "Pairing code reveals even while an existing iPhone is connected")
    app.window.performClose(nil)
    wait(until: { !app.window.isVisible && !app.pairingRequested })
    check(!app.pairPanelVisible && app.statusItem.button?.title == ""
          && app.stateLabel.stringValue == L10n.text("Connected to %@", L10n.argument("New iPhone")),
          "Closing main window clears pairing badge and restores connected status")

    // 4. Minimized window deminiaturizes on incoming pairing request.
    app.show()
    app.window.miniaturize(nil)
    wait(until: { app.window.isMiniaturized })
    app.link.onPairRequest?()
    wait(until: { !app.window.isMiniaturized && app.window.isVisible && !app.pairPanel.isHidden })
    app.hidePairCode()
    check(app.pairPanel.isHidden && !app.pairingRequested
          && app.stateLabel.stringValue == L10n.text("Connected to %@", L10n.argument("New iPhone")),
          "Collapsing pairing code restores connected status")
    app.window.orderOut(nil)

    // 5. Pairing request arriving during an active recording session defers focus-stealing
    //    until the session finishes, then presents the pairing code.
    app.currentSession = 77
    app.refreshUI()
    app.link.onPairRequest?()
    check(!app.window.isVisible && app.pendingPairPresentation && !app.stageStack.isHidden,
          "Mid-session pairing request defers window popup without hiding active recording stage")
    app.currentSession = nil
    app.presentPendingPairRequestIfNeeded()
    wait(until: { app.window.isVisible && !app.pairPanel.isHidden && !app.pendingPairPresentation })

    // Restore clean baseline fixture state for subsequent settings tests.
    app.hidePairCode()
    app.connectedName = nil
    app.transcriptText = ""
    app.lastInsertSucceeded = false
    app.setStatus(L10n.text("Waiting for your iPhone"))
    app.window.orderOut(nil)
    app.refreshUI()
}

#if DEBUG
if let output = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--capture-onboarding=") }) {
    let directory = URL(fileURLWithPath: String(output.dropFirst("--capture-onboarding=".count)))
    try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let capture = SetupWizard(host: app); capture.reopen(at: .key)
    for state in ["initial", "checking", "models", "success", "invalid", "plan", "permission", "ip", "billing", "network", "unsupported"] {
        capture.previewKeyState(state)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let content = capture.window!.contentView!
        content.layoutSubtreeIfNeeded()
        let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds)!
        content.cacheDisplay(in: content.bounds, to: bitmap)
        try! bitmap.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent("setup-key-\(state).png"))
    }
    capture.close()
    print("Captured 11 native onboarding states (DEBUG, synthetic credentials only)")
}
#endif
check(fileFingerprint() == before, "Previews and unchanged external credentials must not touch credentials.json")
check(UserDefaults.standard.object(forKey: "polishProvider") as? String == standardBefore, "Preview actions must not change real preferences")
print("Mac settings: six toolbar panes, external key override, verified save, rejected draft, close sheet, immediate provider, phone/menu sync, silent launch/reopen, waiting/pairing, failure actions and preview isolation passed")

settings.select(.general)
let general = tabs.tabViewItems[0].viewController!.view
let generalButtons = allViews(general).compactMap { $0 as? NSButton }
check(generalButtons.contains { $0.title == L10n.text("Check for updates automatically") }, "General has automatic update checks")
check(generalButtons.contains { $0.title == L10n.text("Download and install updates automatically") && $0.state == .off }, "Automatic installation defaults off")
check(allViews(general).compactMap { $0 as? NSTextField }.contains { $0.stringValue == MacUpdater.version }, "General shows marketing and build versions")
check(app.statusMenu.items.contains { $0.title == L10n.text("Check for updates…") && $0.action == #selector(AppDelegate.checkForUpdates) }, "Menu shares updater action")
app.currentSession = nil; app.inserting = false; app.clearingInput = false
check(!app.updateIsIdle, "The native wizard above was closed unfinished; updates must remain deferred")
SetupProgress.clear() // Finish the separate wizard fixture before checking other idle states.
check(app.updateIsIdle, "Idle permits update UI")
app.currentSession = 42
check(!app.updateIsIdle, "Recording / recognition / polish session defers update UI")
app.currentSession = nil; app.inserting = true
check(!app.updateIsIdle, "Typing defers update UI")
app.inserting = false; app.clearingInput = true
check(!app.updateIsIdle, "Clearing defers update UI")
app.clearingInput = false
SetupProgress.save(.key)
check(!app.updateIsIdle, "Unfinished setup defers updates even when its window is closed")
SetupProgress.clear()
check(app.updateIsIdle, "Finishing setup resumes updates")
MacPreferences.defaults.set(SetupWizard.version, forKey: SetupWizard.completedKey)
app.showSetup(at: .key)
check(app.setupWizard?.window?.isVisible == true && !app.updateIsIdle, "Visible reopened wizard still defers updates while open")
app.setupWizard?.close()
check(SetupProgress.saved() == nil && app.updateIsIdle, "Closing a reopened wizard after completion clears inProgressStep and does not block updates")
SetupProgress.save(.permissions)
check(app.updateIsIdle && SetupProgress.saved() == nil, "Stale inProgressStep after completed setup does not block updates")
MacPreferences.defaults.removeObject(forKey: SetupWizard.completedKey)

// Quit / termination draft confirmation callback and pair code rotation in Settings.
settings.select(.devices)
settings.window.makeKeyAndOrderFront(nil)
let devicesPane = tabs.tabViewItems[SettingsPane.allCases.firstIndex(of: .devices)!].viewController!.view
check(allViews(devicesPane).compactMap { $0 as? NSButton }.contains { $0.title == L10n.text("USB Pair") }, "Devices & Inputs exposes VoxChord Hardware USB pairing")
check(allViews(devicesPane).compactMap { $0 as? NSButton }.contains { $0.title == L10n.text("Firmware Upgrade") }, "Devices & Inputs exposes UF2 upgrade entry")
check(app.macDirectCheck != nil && app.macMicPicker != nil && app.macHotkeyPicker != nil && app.macTriggerModeButtons != nil, "Devices & Inputs exposes Mac Microphone controls")
allViews(devicesPane).compactMap { $0 as? NSButton }.first { $0.title == L10n.text("Pair a new iPhone") }!.performClick(nil)
let pairCodeField = allViews(devicesPane).compactMap { $0 as? NSTextField }.first { $0.identifier?.rawValue == "settingsPairCode" }!
app.store.overrideCode("111222")
settings.refreshPairCode()
let beforePairLabel = pairCodeField.stringValue
app.rotatePairCode()
check(pairCodeField.stringValue != beforePairLabel && pairCodeField.stringValue.contains(PairingCode.formatted(app.store.currentCode())), "Regenerate immediately updates the pair code in Settings")

// Permissions tab includes Microphone row, and Advanced includes Debug Playground (⌘D).
settings.select(.permissions)
let permissionsPane = tabs.tabViewItems[SettingsPane.allCases.firstIndex(of: .permissions)!].viewController!.view
check(allViews(permissionsPane).compactMap { $0 as? NSTextField }.contains { $0.stringValue == L10n.text("Microphone") }, "Permissions pane includes Microphone authorization row")
settings.select(.advanced)
let advancedPane = tabs.tabViewItems[SettingsPane.allCases.firstIndex(of: .advanced)!].viewController!.view
check(allViews(advancedPane).compactMap { $0 as? NSButton }.contains { $0.title == L10n.text("Debug Playground… (⌘D)") }, "Advanced pane exposes Debug Playground (⌘D)")

// Hardware USB protocol checks (slots 1-3 aligned to Rev B 0.3.0 + legacy fallback + UF2 magic validation).
let slot1Payload = try! HardwareUSBProtocol.provisionLine(macID: app.store.macID, code: "123456", slot: 1)
check(String(decoding: slot1Payload, as: UTF8.self) == "SLOT 1 \(app.store.macID) 123456\n", "Slot 1 uses Rev B 0.3.0 SLOT wire format")
let slot3Payload = try! HardwareUSBProtocol.provisionLine(macID: app.store.macID, code: "654321", slot: 3)
check(String(decoding: slot3Payload, as: UTF8.self) == "SLOT 3 \(app.store.macID) 654321\n", "Slot 3 encodes SLOT 3 prefix cleanly")
let legacyPayload = try! HardwareUSBProtocol.provisionLine(macID: app.store.macID, code: "123456", slot: 1, legacy: true)
check(String(decoding: legacyPayload, as: UTF8.self) == "\(app.store.macID) 123456\n", "Legacy fallback preserves Rev B 0.2.x wire format")
var fakeUF2 = Data(repeating: 0, count: 512)
fakeUF2.replaceSubrange(0..<4, with: withUnsafeBytes(of: UInt32(0x0A32_4655).littleEndian) { Data($0) })
fakeUF2.replaceSubrange(4..<8, with: withUnsafeBytes(of: UInt32(0x9E5D_5157).littleEndian) { Data($0) })
fakeUF2.replaceSubrange(508..<512, with: withUnsafeBytes(of: UInt32(0x0AB1_6F30).littleEndian) { Data($0) })
check(HardwareUSBProtocol.isValidUF2(fakeUF2), "UF2 validator accepts valid 512-byte UF2 block")
check(!HardwareUSBProtocol.isValidUF2(Data(repeating: 0, count: 512)), "UF2 validator rejects invalid magic bytes")

// Multi-slot USB INFO, reply parsing, auto-INFO safety gate, and BLE slot deduplication checks.
do {
    let parsedReply = HardwareUSBProtocol.parseProvisionReply("OK pairing slot=2 mask=3")
    check(parsedReply.slot == 2 && parsedReply.mask == 3, "parseProvisionReply extracts slot and bitmask")
    let legacyDev = USBSerialKeyDevice(calloutPath: "/dev/cu.usbmodem1", serialNumber: "OLD", productName: "VoxChord Key B", vendorID: 0x2FE3, productID: 0x0100)
    let v031Dev = USBSerialKeyDevice(calloutPath: "/dev/cu.usbmodem2", serialNumber: "NEW", productName: "VoxChord Key B 0.3", vendorID: 0x2FE3, productID: 0x0100)
    check(!legacyDev.supportsAutoUSBInfo && v031Dev.supportsAutoUSBInfo, "Auto USB INFO activates only on 0.3.1+ descriptor, never legacy D15F")

    let macA = "11111111-1111-4111-8111-111111111111"
    let macB = app.store.macID
    let infoJSON = """
    {"device_type":"voxchord_key","hw_rev":"rev-b","fw_version":"0.3.1","battery_mv":4060,"battery_pct":88,"usb_powered":true,"charging_state":"charging_est","host_slot":1,"paired_slots":1,"slots":["\(macA)","",""]}
    """
    let decodedInfo = try! JSONDecoder().decode(USBKeyInfoResponse.self, from: Data(infoJSON.utf8))
    let slotStore = HardwareKeyMetadataStore(persist: false)
    slotStore.updateLiveTelemetry(
        batteryPercent: decodedInfo.batteryPct,
        batteryMV: decodedInfo.batteryMV,
        usbPowered: decodedInfo.usbPowered,
        chargingState: decodedInfo.chargingState,
        isCharging: true,
        activeSlot: decodedInfo.hostSlot,
        pairedSlotsMask: decodedInfo.pairedSlots,
        slotMacIDs: decodedInfo.slots,
        currentMacID: macB,
        currentMacName: "Mac B",
        firmwareVersion: decodedInfo.fwVersion
    )
    check(slotStore.snapshot.slots[0].macID == macA && !slotStore.snapshot.slots[1].isOccupied && !slotStore.snapshot.slots[2].isOccupied,
          "INFO JSON populates Slot 1 with other Mac while keeping Slot 2/3 empty")

    // Simulate stale Mac B assignment in Slot 1, then live BLE telemetry confirming Mac B is actually Slot 2 with mask=3
    slotStore.recordUSBProvision(slot: 1, macID: macB, macName: "Mac B", serialNumber: "SN1")
    slotStore.updateLiveTelemetry(
        hotLinked: true,
        activeSlot: 2,
        pairedSlotsMask: 3,
        currentMacID: macB,
        currentMacName: "Mac B",
        firmwareVersion: "0.3.1"
    )
    // Verify Bluetooth status vs local USB attachment separation & clean zero-noise header in Settings.
    app.hardwareKeyStore.reset()
    app.hardwareUSB.setPreviewState(.disconnected)
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    settings.refreshDevicesAndInputs()
    let devicesTextsDisconnected = allViews(devicesPane).compactMap { $0 as? NSTextField }.filter { !$0.isHiddenOrHasHiddenAncestor }
    check(!devicesTextsDisconnected.contains { $0.stringValue == L10n.text("USB on this Mac") },
          "USB on this Mac badge stays hidden when hardware is not plugged into this Mac")
    check(!devicesTextsDisconnected.contains { $0.stringValue.contains("USB-C / BLE") || $0.stringValue.contains("未知") || $0.stringValue == "—" },
          "Settings hardware header omits placeholder debug strings when battery and firmware are unknown")

    // Simulate Bluetooth standby on Slot 2 while physically plugged into USB on this Mac.
    app.hardwareKeyStore.updateLiveTelemetry(
        hotLinked: false,
        batteryPercent: 86,
        activeSlot: 2,
        pairedSlotsMask: 3,
        slotMacIDs: [macA, macB, ""],
        currentMacID: macB,
        currentMacName: "Mac B",
        firmwareVersion: "0.3.1"
    )
    app.hardwareUSB.setPreviewState(.serialReady(v031Dev))
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    settings.refreshDevicesAndInputs()
    let devicesTextsUSB = allViews(devicesPane).compactMap { $0 as? NSTextField }.filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    check(devicesTextsUSB.contains(L10n.text("Bluetooth standby")),
          "Bluetooth status remains Bluetooth standby when USB is plugged in without active BLE link")
    check(devicesTextsUSB.contains(L10n.text("USB on this Mac")),
          "USB on this Mac badge appears only when physically attached via USB-C to this Mac")
    check(devicesTextsUSB.contains("86% · v0.3.1"),
          "Real battery percent and clean firmware version render concisely on the right")
    app.hardwareUSB.setPreviewState(.disconnected)
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    app.hardwareKeyStore.reset()
}

// Menu bar includes 3-source live status rows & Mac direct recording toggle.
check(app.menuKeyStatusItem != nil && app.menuPhoneStatusItem != nil && app.menuMacStatusItem != nil && app.menuMacDirectItem != nil, "Status menu exposes all three sources and Mac direct recording toggle")
app.toggleMenuMacDirect()
check(!MacDirectMicConfig.isEnabled() && app.menuMacDirectItem.state == .off, "Status menu toggles Mac direct recording off")
app.toggleMenuMacDirect()
check(MacDirectMicConfig.isEnabled() && app.menuMacDirectItem.state == .on, "Status menu toggles Mac direct recording back on")
settings.select(.bailian)
key.value = "sk-unsaved-quit-draft-key"
check(key.dirty && settings.window.isVisible, "Draft prepared for termination check")
var closeAllowed = false
var closeCancelled = false
check(!settings.confirmClose(onAllow: { closeAllowed = true }, onCancel: { closeCancelled = true }), "Dirty settings window defers close/quit")
check(settings.window.attachedSheet != nil, "Quit confirmation presents draft sheet")
allViews(settings.window.attachedSheet!.contentView!).compactMap { $0 as? NSButton }.first { $0.title == L10n.text("Cancel") }!.performClick(nil)
wait(until: { settings.window.attachedSheet == nil && closeCancelled })
check(!closeAllowed && closeCancelled && key.dirty, "Cancelling close sheet invokes onCancel and preserves draft")
key.reset()
var synchronousCloseCallback = false
check(settings.confirmClose(onAllow: { synchronousCloseCallback = true }), "Clean settings approve closing synchronously")
check(!synchronousCloseCallback, "Synchronous approval must not send a terminateLater reply")
check(app.applicationShouldTerminate(NSApp) == .terminateNow, "Clean settings do not defer application termination")
// Vocabulary pane: preview store is in memory only, never the user's file.
settings.select(.vocabulary)
settings.window.makeKeyAndOrderFront(nil)
RunLoop.main.run(until: Date().addingTimeInterval(0.1))
check(app.vocabulary.fileURL == nil, "Preview vocabulary never touches disk")
let vocab = settings.vocabularySettings!
let vocabularyPane = tabs.tabViewItems[SettingsPane.allCases.firstIndex(of: .vocabulary)!].viewController!.view
let vocabularyChecks = allViews(vocabularyPane).compactMap { $0 as? NSButton }
check(vocabularyChecks.contains { $0.identifier?.rawValue == "vocabulary.recognition" && $0.state == .on }, "Recognition vocabulary defaults on")
check(vocabularyChecks.contains { $0.identifier?.rawValue == "vocabulary.polish" && $0.state == .on }, "Polish glossary defaults on")
vocab.addField.stringValue = "  VoxChord "
vocab.addTerm()
check(app.vocabulary.entries.map(\.term) == ["VoxChord"] && app.vocabulary.entries[0].weight == 4, "Add trims and uses weight 4")
check(vocab.table.numberOfRows == 1 && vocab.countLabel.stringValue == "1 / 2000", "Table and count follow the store")
vocab.addField.stringValue = "voxchord"
vocab.addTerm()
check(app.vocabulary.entries.count == 1 && !vocab.issueLabel.isHidden && vocab.issueLabel.stringValue == L10n.text("This term already exists"), "Duplicate is rejected with a message")
vocab.addField.stringValue = String(repeating: "\u{5B57}", count: 16)
vocab.addTerm()
check(app.vocabulary.entries.count == 1 && vocab.issueLabel.stringValue == L10n.text("Terms with Chinese or other non-ASCII characters can have up to 15 characters."), "Length rule is enforced locally")
let imported = vocab.importText("Kubernetes\t5\tterminal\nvoxchord\nbad\t9\n")
check(imported.entries.count == 1 && imported.skipped == 2 && app.vocabulary.entries.count == 2, "Import merges and skips duplicates and invalid weights")
check(Vocabulary.hotwords(app.vocabulary.entries, mode: .agent) == ["VoxChord": 4], "Mode-scoped term stays out of other modes")
check(Vocabulary.hotwords(app.vocabulary.entries, mode: .terminal) == ["VoxChord": 4, "Kubernetes": 5], "Mode-scoped term applies to its mode")
vocab.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
vocab.removeSelected()
check(app.vocabulary.entries.map(\.term) == ["Kubernetes"] && vocab.table.numberOfRows == 1, "Remove deletes the selected term")
try! app.vocabulary.replaceAll([])
settings.window.orderOut(nil)
print("Mac updater settings, menu and recording / typing / clearing / setup gates passed")

#if DEBUG
if let output = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--capture-ui=") }) {
    let directory = URL(fileURLWithPath: String(output.dropFirst("--capture-ui=".count))).appendingPathComponent(L10n.language)
    try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    func captureView(_ view: NSView, _ name: String) {
        view.layoutSubtreeIfNeeded()
        let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try! bitmap.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent(name + ".png"))
    }
    try! app.vocabulary.replaceAll(VocabularyPreview.entries)
    settings.vocabularySettings?.addField.stringValue = ""
    // Populate realistic live VoxChord Key 0.3.4 telemetry for visual inspection of battery + firmware + soft S1/S2/S3 colors.
    app.hardwareUSB.setPreviewState(.disconnected)
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    app.hardwareKeyStore.updateLiveTelemetry(
        hotLinked: true,
        batteryPercent: 96,
        batteryMV: 4160,
        usbPowered: false,
        chargingState: "discharging",
        isCharging: false,
        activeSlot: 1,
        pairedSlotsMask: 7,
        slotMacIDs: [app.store.macID, "22222222-2222-4222-8222-222222222222", "33333333-3333-4333-8333-333333333333"],
        currentMacID: app.store.macID,
        currentMacName: app.store.macName,
        firmwareVersion: "0.3.4",
        serialNumber: "A5AAE37CA0BD7233"
    )
    app.refreshUI()
    for pane in SettingsPane.allCases {
        settings.select(pane); settings.window.makeKeyAndOrderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        captureView(settings.window.contentView!.superview!, "settings-" + pane.rawValue)
    }

    // Also capture Devices & Inputs when Bluetooth is Standby while USB IS attached to this Mac.
    let previewUSBDevice = USBSerialKeyDevice(
        calloutPath: "/dev/cu.usbmodem21201",
        serialNumber: "A5AAE37CA0BD7233",
        productName: "VoxChord Key B 0.3",
        vendorID: HardwareUSBProtocol.keyVendorID,
        productID: HardwareUSBProtocol.keyProductID
    )
    app.hardwareKeyStore.updateLiveTelemetry(
        hotLinked: false,
        batteryPercent: 96,
        batteryMV: 4160,
        usbPowered: true,
        chargingState: "charging_est",
        isCharging: true,
        activeSlot: 2,
        pairedSlotsMask: 3,
        slotMacIDs: ["11111111-1111-4111-8111-111111111111", app.store.macID, ""],
        currentMacID: app.store.macID,
        currentMacName: app.store.macName,
        firmwareVersion: "0.3.1"
    )
    app.hardwareUSB.setPreviewState(.serialReady(previewUSBDevice))
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    settings.select(.devices); settings.window.makeKeyAndOrderFront(nil)
    RunLoop.main.run(until: Date().addingTimeInterval(0.15))
    captureView(settings.window.contentView!.superview!, "settings-devices-usb")
    settings.window.orderOut(nil)

    // Capture both focused 2-step USB wizards (Pairing & Firmware Upgrade) in en and zh-Hans.
    let usbWizard = HardwareUSBWizardController(app: app)
    usbWizard.present(mode: .pair)
    RunLoop.main.run(until: Date().addingTimeInterval(0.15))
    captureView(usbWizard.window!.contentView!.superview!, "usb-wizard-pair")
    usbWizard.present(mode: .upgrade)
    RunLoop.main.run(until: Date().addingTimeInterval(0.15))
    captureView(usbWizard.window!.contentView!.superview!, "usb-wizard-upgrade")
    usbWizard.close()
    app.hardwareUSB.setPreviewState(.disconnected)
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    app.show(); captureView(app.window.contentView!.superview!, "main")
    let hudCapture = VoiceHUDPanel(headless: false)
    hudCapture.previewForceEnabled = true
    hudCapture.showDone(source: .voxchordKey, pasted: true, autoHideDelay: 60)
    hudCapture.debugPrepareForSnapshot()
    if let hudView = hudCapture.debugPanelView { captureView(hudView, "hud-done") }
    hudCapture.showSent(source: .voxchordKey, autoHideDelay: 60)
    hudCapture.debugPrepareForSnapshot()
    if let hudView = hudCapture.debugPanelView { captureView(hudView, "hud-sent") }
    hudCapture.hide()
    let wizard = SetupWizard(host: app)
    wizard.reopen(at: .key); wizard.previewKeyState("invalid")
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    captureView(wizard.window!.contentView!.superview!, "setup-key-error")
    wizard.reopen(at: .permissions)
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    captureView(wizard.window!.contentView!.superview!, "setup-permissions")
    wizard.close()
    print("Captured main, all settings panes and both setup steps")
}
#endif
