import AppKit
import CoreImage
import CryptoKit

/// Where the running bundle lives. Accessibility approval is bound to this path.
enum SetupLocation: Equatable {
    case applications
    /// Gatekeeper runs quarantined apps from a random read-only copy; approval would not survive a relaunch.
    case translocated
    case elsewhere

    static func classify(_ url: URL?) -> SetupLocation {
        guard let path = url?.standardizedFileURL.path else { return .elsewhere }
        if path.contains("/AppTranslocation/") || path.hasPrefix("/Volumes/") { return .translocated }
        let user = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
        if path.hasPrefix("/Applications/") || path.hasPrefix(user + "/") { return .applications }
        return .elsewhere
    }
}

struct SetupSnapshot {
    var key: ResolvedCredential?
    var permission: InputPermissionState
    var screenCapture: Bool
    var location: SetupLocation
    var applicationURL: URL?
    var asrEndpoint: String
}

protocol SetupWizardHost: AnyObject {
    var setupPreview: Bool { get }
    func setupSnapshot() -> SetupSnapshot
    /// Stores a pasted key in iMic's own file and starts using it.
    func setupSaveKey(_ key: String) -> Bool
    /// Uses a key found in the environment or shell files without copying it.
    func setupUseKey(_ credential: ResolvedCredential)
    func setupApplyService(_ selection: BailianDiscovery.Selection)
    func setupRequestAccessibility()
    func setupRequestScreenCapture()
    func setupFinished(polishEnabled: Bool)
}

/// The key comes first: it never needs a relaunch. Permissions come last because granting
/// Screen Recording can make macOS ask to quit and reopen iMic.
enum SetupStep: Int, CaseIterable {
    case key, permissions
    var tag: String { self == .key ? "01 API KEY" : "02 PERMISSIONS" }

    /// Where a fresh opening starts when no step was saved.
    static func first(for snapshot: SetupSnapshot) -> SetupStep {
        snapshot.key != nil && !snapshot.permission.allowed ? .permissions : .key
    }

    static func complete(_ step: SetupStep, _ snapshot: SetupSnapshot) -> Bool {
        step == .permissions ? snapshot.permission.allowed : snapshot.key != nil
    }
}

/// The wizard's position survives a relaunch until the user presses 完成.
enum SetupProgress {
    static let stepKey = "setup.inProgressStep"
    static func saved(_ defaults: UserDefaults = MacPreferences.defaults) -> SetupStep? {
        (defaults.object(forKey: stepKey) as? Int).flatMap(SetupStep.init(rawValue:))
    }
    static func save(_ step: SetupStep, _ defaults: UserDefaults = MacPreferences.defaults) {
        defaults.set(step.rawValue, forKey: stepKey)
    }
    static func clear(_ defaults: UserDefaults = MacPreferences.defaults) {
        defaults.removeObject(forKey: stepKey)
    }
    static func isCompleted(_ defaults: UserDefaults = MacPreferences.defaults) -> Bool {
        defaults.integer(forKey: SetupWizard.completedKey) >= SetupWizard.version
    }
    static func isSetupInProgress(_ defaults: UserDefaults = MacPreferences.defaults, windowVisible: Bool = false) -> Bool {
        guard saved(defaults) != nil else { return false }
        if isCompleted(defaults) && !windowVisible {
            clear(defaults)
            return false
        }
        return true
    }
}

enum SetupLaunchPolicy {
    enum Decision: Equatable { case show, skip, skipAndMarkComplete }

    /// A wizard that was started but not finished always comes back, even when a key from
    /// the shell and an earlier permission grant would otherwise look like a finished setup.
    /// Only installs that never opened this wizard are treated as already set up.
    static func decide(keyPresent: Bool, completedVersion: Int, currentVersion: Int,
                       inProgress: Bool, inputAllowed: Bool) -> Decision {
        if !keyPresent { return .show }
        if completedVersion >= currentVersion { return .skip }
        if inProgress { return .show }
        return inputAllowed ? .skipAndMarkComplete : .show
    }
}

enum SetupLinks {
    static var website: URL { URL(string: "https://drafffffff.github.io/iMic/" + (L10n.isChinese ? "" : "en/"))! }
    static var bailianKeys: URL { URL(string: L10n.isChinese ? "https://bailian.console.aliyun.com/?tab=model#/api-key" : "https://modelstudio.console.alibabacloud.com/ap-southeast-1/model/settings/api-key")! }
    static let testFlight = URL(string: "https://testflight.apple.com/join/BZmRwkZC")!
    static let accessibility = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
    static let screenCapture = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!

    /// Renders a crisp nearest-neighbor QR code (dark ink on ivory quiet zone) with zero network/assets.
    static func qrCodeImage(for url: URL, size: CGFloat) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(url.absoluteString.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let context = CIContext()
        guard let cgImage = context.createCGImage(output, from: output.extent) else { return nil }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        let modules = cgImage.width
        let total = CGFloat(modules + 2)
        return NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            NSColor.imicIvory.setFill()
            rect.fill()
            NSColor.imicInk.setFill()
            let cell = rect.width / total
            for y in 0..<modules {
                for x in 0..<modules where (rep.colorAt(x: x, y: y)?.brightnessComponent ?? 1) < 0.5 {
                    NSRect(x: CGFloat(x + 1) * cell, y: CGFloat(y + 1) * cell,
                           width: ceil(cell), height: ceil(cell)).fill()
                }
            }
            return true
        }
    }
}

/// Remembers which key already passed the online check, without storing the key itself.
enum VerifiedKeyMemory {
    private static let defaultsKey = "setup.verifiedKeyDigest"
    static func digest(_ key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }
    static func isVerified(_ key: String, defaults: UserDefaults = MacPreferences.defaults) -> Bool {
        defaults.string(forKey: defaultsKey) == digest(key)
    }
    static func remember(_ key: String, defaults: UserDefaults = MacPreferences.defaults) {
        defaults.set(digest(key), forKey: defaultsKey)
    }
}

/// Two steps only: paste a Bailian key, then grant permissions. Everything else lives in Settings.
final class SetupWizard: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
    static let completedKey = "setup.completedVersion"
    static let version = 1

    private enum KeyState: Equatable { case idle, checking, valid, rejected, offline, format }

    private weak var host: SetupWizardHost?
    private let validationSession: URLSession?
    private(set) var step: SetupStep = .key
    private var snapshot: SetupSnapshot

    private var stepLabels: [NSTextField] = []
    private var stepBars: [NSView] = []
    private let body = NSView()
    private var current: NSView?
    private let primary = NSButton(title: "", target: nil, action: nil)
    private let secondary = NSButton(title: "", target: nil, action: nil)

    // Permissions
    private var accessibilityRow: PermissionRow?
    private var screenRow: PermissionRow?
    private var permissionStepHint: NSTextField?
    private var staleHelp: NSView?
    private var staleToggle: NSButton?
    private var requestedAt: Date?
    private var screenRequested = false
    private var lastAllowed = false

    // Key
    private let keyField = NSSecureTextField()
    private let keyMessage = NSTextField(wrappingLabelWithString: "")
    private var keyState = KeyState.idle
    private var keyTask: BailianDiscovery?
    private var keyGeneration = UUID()
    private var debounce: DispatchWorkItem?
    private var validationMessage = ""
    private var selection: BailianDiscovery.Selection?
    private let baseField = NSTextField()
    private let advanced = NSStackView()
    private let consoleHelp = NSButton(title: L10n.text("Open Model Studio Console ↗"), target: nil, action: nil)
    private var checkedKey = ""
    private let polishCheck = NSButton(checkboxWithTitle: L10n.text("Also enable AI polish (recommended)"), target: nil, action: nil)

    init(host: SetupWizardHost, validationSession: URLSession? = nil) {
        self.host = host
        self.validationSession = validationSession
        snapshot = host.setupSnapshot()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 420),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = L10n.text("Set up VoxChord")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.backgroundColor = .imicInk
        window.appearance = NSAppearance(named: .darkAqua)
        super.init(window: window)
        window.delegate = self
        polishCheck.state = .on
        build()
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: - Public

    /// Called on every permission tick.
    func refresh() {
        guard let host = host, window?.isVisible == true else { return }
        snapshot = host.setupSnapshot()
        let allowed = snapshot.permission.allowed
        defer { lastAllowed = allowed }
        updateStepper()
        guard step == .permissions else { return }
        updatePermissions()
        if allowed && !lastAllowed {
            // Come back from System Settings on our own once approval lands; 完成 is now enabled.
            window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func reopen(at requested: SetupStep? = nil) {
        guard let host = host else { return }
        snapshot = host.setupSnapshot()
        lastAllowed = snapshot.permission.allowed
        show(requested ?? SetupProgress.saved() ?? SetupStep.first(for: snapshot))
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - Layout

    private func build() {
        guard let window = window else { return }
        let content = InkView()
        window.contentView = content

        let logo = NSImageView(image: MicBrand.logo(size: 20))
        logo.translatesAutoresizingMaskIntoConstraints = false
        logo.widthAnchor.constraint(equalToConstant: 20).isActive = true
        logo.heightAnchor.constraint(equalToConstant: 20).isActive = true
        let stepper = NSStackView()
        stepper.orientation = .horizontal
        stepper.distribution = .fillEqually
        stepper.spacing = 8
        for _ in SetupStep.allCases {
            let label = NSTextField(labelWithString: "")
            let bar = NSView()
            bar.wantsLayer = true
            bar.translatesAutoresizingMaskIntoConstraints = false
            bar.heightAnchor.constraint(equalToConstant: 2).isActive = true
            let cell = Self.column([label, bar], spacing: 6)
            bar.widthAnchor.constraint(equalTo: cell.widthAnchor).isActive = true
            stepper.addArrangedSubview(cell)
            stepLabels.append(label)
            stepBars.append(bar)
        }
        let header = Self.row([logo, stepper], spacing: 16)

        body.translatesAutoresizingMaskIntoConstraints = false

        secondary.target = self
        secondary.action = #selector(secondaryAction)
        secondary.isBordered = false
        secondary.contentTintColor = .imicMuted
        secondary.font = .systemFont(ofSize: 12)
        primary.target = self
        primary.action = #selector(primaryAction)
        primary.bezelStyle = .rounded
        primary.bezelColor = .imicOrange
        primary.keyEquivalent = "\r"
        primary.controlSize = .large
        let footer = Self.row([secondary, NSView(), primary], spacing: 12)

        let stack = Self.column([header, body, footer], spacing: 28)
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 32),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -32),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 40),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -24),
        ])
        for view in [header, body, footer] as [NSView] {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        stepper.setContentHuggingPriority(.init(1), for: .horizontal)
        body.setContentHuggingPriority(.init(1), for: .vertical)
    }

    private func show(_ next: SetupStep) {
        if next != .key { keyTask?.cancel(); keyTask = nil; debounce?.cancel(); keyGeneration = UUID() }
        window?.setContentSize(NSSize(width: next == .key ? 640 : 480, height: next == .key ? 690 : 440))
        step = next
        SetupProgress.save(next)
        current?.removeFromSuperview()
        let view = next == .permissions ? buildPermissions() : buildKey()
        view.translatesAutoresizingMaskIntoConstraints = false
        body.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            view.topAnchor.constraint(equalTo: body.topAnchor),
            view.bottomAnchor.constraint(lessThanOrEqualTo: body.bottomAnchor),
        ])
        current = view
        updateStepper()
        if next == .permissions { updatePermissions() } else { updateKey() }
    }

    private func updateStepper() {
        for item in SetupStep.allCases {
            let active = item == step
            let done = SetupStep.complete(item, snapshot)
            let color: NSColor = active ? .imicOrange : done ? .imicIvory : .imicMuted
            stepLabels[item.rawValue].attributedStringValue = NSAttributedString(string: item.tag, attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 10, weight: active ? .bold : .medium),
                .foregroundColor: color, .kern: 1.4,
            ])
            stepBars[item.rawValue].layer?.backgroundColor = (active ? NSColor.imicOrange
                : done ? NSColor.imicIvory.withAlphaComponent(0.45) : NSColor.imicHairline).cgColor
        }
    }

    private func footer(primary title: String, enabled: Bool, secondary skip: String?) {
        primary.title = title
        primary.setAccessibilityLabel(title)
        primary.isEnabled = enabled
        secondary.title = skip ?? ""
        secondary.setAccessibilityLabel(skip ?? "")
        secondary.isHidden = skip == nil
    }

    @objc private func primaryAction() {
        switch step {
        case .key:
            if keyState == .valid && keyIsActive { show(.permissions) } else { verifyKey() }
        case .permissions: finish()
        }
    }

    @objc private func secondaryAction() {
        switch step {
        case .key:
            if !snapshot.permission.allowed { show(.permissions) } else { finish() }
        case .permissions:
            show(.key)
        }
    }

    private func finish() {
        host?.setupFinished(polishEnabled: polishCheck.state == .on)
        close()
    }

    // MARK: - 02 Permissions

    private func buildPermissions() -> NSView {
        var items: [NSView] = [Self.title(L10n.text("Allow VoxChord to type"))]
        if snapshot.location == .translocated {
            let note = Self.text(L10n.text("Drag VoxChord to Applications and open it from there first. Otherwise, permission will be lost the next time you open it."))
            note.textColor = .imicIvory
            items += [note, Self.link(L10n.text("Show VoxChord in Finder"), self, #selector(revealApp))]
            let view = Self.column(items, spacing: 16)
            note.widthAnchor.constraint(equalTo: view.widthAnchor).isActive = true
            return view
        }
        let accessibility = PermissionRow(
            name: L10n.text("Accessibility"), detail: L10n.text("Type recognized text into the active app"),
            action: L10n.text("Open Settings##07c3e915"), target: self, selector: #selector(requestAccessibility))
        let screen = PermissionRow(
            name: L10n.text("Screen Recording"), detail: L10n.text("Optional · Polish highlight. macOS may ask you to reopen VoxChord. Setup will return to this step."),
            action: L10n.text("Open Settings##07c3e915"), target: self, selector: #selector(requestScreenCapture))
        accessibilityRow = accessibility
        screenRow = screen

        let stepHint = Self.text(L10n.text("In System Settings, turn on the switch next to VoxChord. Setup will return here automatically."), size: 11)
        stepHint.textColor = .imicIvory
        stepHint.isHidden = true
        permissionStepHint = stepHint

        let toggle = Self.link(L10n.text("Enabled the switch but it still doesn't work?"), self, #selector(toggleStale))
        let help = Self.text(L10n.text("Select VoxChord in System Settings and click − to remove it. Then return here and click Open Settings. This is common after reinstalling or updating."), size: 11)
        help.isHidden = true
        staleHelp = help
        staleToggle = toggle

        items += [accessibility, stepHint, screen, toggle, help]
        let view = Self.column(items, spacing: 14)
        view.setCustomSpacing(22, after: items[0])
        view.detachesHiddenViews = true
        for item in [accessibility, stepHint, screen, help] as [NSView] {
            item.widthAnchor.constraint(equalTo: view.widthAnchor).isActive = true
        }
        return view
    }

    private func updatePermissions() {
        guard step == .permissions else { return }
        let allowed = snapshot.permission.allowed
        accessibilityRow?.update(granted: allowed)
        screenRow?.update(granted: snapshot.screenCapture)
        permissionStepHint?.isHidden = allowed || requestedAt == nil
        staleToggle?.isHidden = allowed || requestedAt == nil
        if allowed { staleHelp?.isHidden = true }
        if !allowed, let asked = requestedAt, Date().timeIntervalSince(asked) > 15 { staleHelp?.isHidden = false }
        // Accessibility stays optional: without it text is kept in the window for copying.
        footer(primary: allowed ? L10n.text("Done") : L10n.text("Skip and finish"), enabled: true, secondary: L10n.text("Back##da336fdc"))
    }

    @objc private func requestAccessibility() {
        guard host?.setupPreview == false else { return }
        // The first click shows the system prompt, which also adds iMic to the list.
        // Later clicks go straight to the list. Approval always stays with the user.
        if requestedAt == nil { host?.setupRequestAccessibility() }
        else { NSWorkspace.shared.open(SetupLinks.accessibility) }
        requestedAt = Date()
        updatePermissions()
    }

    @objc private func requestScreenCapture() {
        guard host?.setupPreview == false else { return }
        if screenRequested { NSWorkspace.shared.open(SetupLinks.screenCapture) }
        else { host?.setupRequestScreenCapture() }
        screenRequested = true
    }

    @objc private func revealApp() {
        guard host?.setupPreview == false, let url = snapshot.applicationURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @objc private func toggleStale() { staleHelp?.isHidden.toggle() }

    // MARK: - 01 Key

    private var enteredKey: String { ShellCredentials.clean(keyField.stringValue) }
    private var keyIsActive: Bool { !enteredKey.isEmpty && snapshot.key?.key == enteredKey }

    private func buildKey() -> NSView {
        let context = Self.text(L10n.text("VoxChord runs no middleman server—your Mac sends audio straight to Model Studio. Eligible new accounts include free quota."), size: 12)
        context.textColor = .imicIvory
        var locationItems: [NSView] = []
        if snapshot.location == .translocated {
            let warn = Self.text(L10n.text("VoxChord is running from a disk image or temporary folder. Move it to Applications first so permissions survive relaunches."), size: 12)
            warn.textColor = .imicOrange
            let reveal = Self.link(L10n.text("Show VoxChord in Finder"), self, #selector(revealApp))
            let box = Self.column([warn, reveal], spacing: 6)
            box.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
            box.wantsLayer = true
            box.layer?.backgroundColor = NSColor.imicCard.cgColor
            box.layer?.cornerRadius = 8
            box.layer?.borderWidth = 1
            box.layer?.borderColor = NSColor.imicOrange.withAlphaComponent(0.45).cgColor
            warn.widthAnchor.constraint(equalTo: box.widthAnchor, constant: -24).isActive = true
            locationItems = [box]
        }
        let intro = Self.text(L10n.text("1. Open Model Studio (Bailian) on Alibaba Cloud's international site. Sign in with your own account and complete the required account information."))
        let step2 = Self.text(L10n.text("2. Select Singapore at the top right. Create a pay-as-you-go API Key with permissions set to All. Eligible international models have a new-user quota."))
        let step3 = Self.text(L10n.text("3. Copy the Key and paste it below."))
        let get = NSButton(title: L10n.text("Get a Model Studio API Key ↗"), target: self, action: #selector(openConsole))
        get.setAccessibilityLabel(get.title)
        get.bezelStyle = .rounded
        get.controlSize = .large

        keyField.placeholderString = "sk-…"
        keyField.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        keyField.bezelStyle = .roundedBezel
        keyField.configureSingleLineInput()
        keyField.delegate = self
        keyField.setAccessibilityLabel(L10n.text("Model Studio API Key"))
        keyField.heightAnchor.constraint(equalToConstant: 32).isActive = true
        keyField.setContentHuggingPriority(.init(1), for: .horizontal)
        keyField.stringValue = snapshot.key?.key ?? ""
        let paste = NSButton(title: L10n.text("Paste"), target: self, action: #selector(pasteKey))
        paste.setAccessibilityLabel(paste.title)
        paste.bezelStyle = .rounded
        paste.controlSize = .large
        let field = Self.row([keyField, paste], spacing: 8)

        keyMessage.font = .systemFont(ofSize: 12)
        keyMessage.maximumNumberOfLines = 0
        consoleHelp.target = self; consoleHelp.action = #selector(openConsole)
        consoleHelp.bezelStyle = .rounded; consoleHelp.isHidden = true
        let toggle = Self.link(L10n.text("Advanced options · Set service address manually"), self, #selector(toggleAdvanced))
        baseField.placeholderString = L10n.text("https://workspace.ap-southeast-1.maas.aliyuncs.com/compatible-mode/v1")
        baseField.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        baseField.delegate = self; baseField.setAccessibilityLabel(L10n.text("Model Studio Base URL"))
        advanced.arrangedSubviews.forEach { advanced.removeArrangedSubview($0); $0.removeFromSuperview() }
        advanced.orientation = .vertical; advanced.alignment = .leading
        let addressHint = Self.text(L10n.text("Paste any address from the console's API Quick Access dialog: API Host (hostname only), OpenAI-compatible URL (/compatible-mode/v1), or DashScope URL (/api/v1). URLs must use HTTPS. Leave blank to detect automatically."), size: 11)
        advanced.addArrangedSubview(addressHint)
        addressHint.widthAnchor.constraint(equalTo: advanced.widthAnchor).isActive = true
        advanced.addArrangedSubview(baseField)
        baseField.widthAnchor.constraint(equalTo: advanced.widthAnchor).isActive = true
        advanced.isHidden = true

        polishCheck.setAccessibilityLabel(L10n.text("Also enable AI polish (recommended)"))
        let polishHint = Self.text(L10n.text("Recognition and polish are billed by Model Studio usage. Eligible Singapore models have a new-user quota; check your console for availability and limits."), size: 11)
        let polish = Self.column([polishCheck, polishHint], spacing: 6)
        polishHint.widthAnchor.constraint(equalTo: polish.widthAnchor).isActive = true
        let headerTitle = Self.title(L10n.text("Enter your Model Studio API Key"))
        let view = Self.column([headerTitle, context] + locationItems + [intro, get, step2, step3, Self.text(L10n.text("For overseas accounts, use Alibaba Cloud’s international site and create a Key in Singapore."), size: 11), field, keyMessage, consoleHelp, toggle, advanced, polish], spacing: 14)
        view.setCustomSpacing(8, after: headerTitle)
        view.setCustomSpacing(20, after: context)
        view.setCustomSpacing(20, after: get)
        view.detachesHiddenViews = true
        for item in ([context] + locationItems + [intro, step2, step3, field, keyMessage, advanced, polish]) as [NSView] {
            item.widthAnchor.constraint(equalTo: view.widthAnchor).isActive = true
        }

        // A key found on this Mac is filled in and checked without asking.
        if snapshot.key != nil {
            if keyState != .checking { verifyKey() }
        } else {
            keyState = .idle
        }
        return view
    }

    private func updateKey() {
        guard step == .key else { return }
        let message: String
        var color = NSColor.imicMuted
        switch keyState {
        case .idle: message = ""
        case .checking: message = validationMessage
        case .valid:
            message = validationMessage
            color = .imicOrange
        case .rejected:
            message = validationMessage
            color = .systemRed
        case .offline:
            message = BailianIssue.network.message
            color = .systemRed
        case .format:
            message = ShellCredentials.formatMessage
            color = .systemRed
        }
        keyMessage.stringValue = message
        keyMessage.textColor = color
        let ready = keyState == .valid && keyIsActive
        polishCheck.isEnabled = ready && selection?.polishListed != false
        footer(primary: ready ? L10n.text("Next") : keyState == .checking ? L10n.text("Verifying…") : L10n.text("Verify"),
               enabled: ready || (!enteredKey.isEmpty && keyState != .checking),
               secondary: ready ? nil : L10n.text("Pair iPhone first"))
    }

    func controlTextDidChange(_ notification: Notification) {
        guard step == .key else { return }
        keyTask?.cancel(); keyTask = nil; debounce?.cancel(); keyGeneration = UUID()
        keyState = .idle
        consoleHelp.isHidden = true
        updateKey()
        guard !enteredKey.isEmpty else { return }
        let work = DispatchWorkItem { [weak self] in self?.verifyKey() }
        debounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
    }

    @objc private func toggleAdvanced() {
        advanced.isHidden.toggle()
        window?.setContentSize(NSSize(width: 640, height: advanced.isHidden ? 690 : 760))
        controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
    }

    @objc private func pasteKey() {
        guard let text = NSPasteboard.general.string(forType: .string) else { return }
        keyField.stringValue = ShellCredentials.clean(text)
        controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))

    }

    @objc private func openConsole() {
        guard host?.setupPreview == false else { return }
        NSWorkspace.shared.open(SetupLinks.bailianKeys)
    }

    private func verifyKey() {
        let key = enteredKey
        guard !key.isEmpty else { return }
        guard ShellCredentials.valid(key) else {
            keyState = BailianAddress.isPlan(key) ? .rejected : .format
            validationMessage = BailianIssue.plan.message
            consoleHelp.isHidden = !BailianAddress.isPlan(key)
            updateKey(); return
        }
        keyTask?.cancel(); debounce?.cancel()
        keyField.stringValue = key
        keyGeneration = UUID(); let generation = keyGeneration
        keyState = .checking; validationMessage = L10n.text("Detecting region…")
        consoleHelp.isHidden = true
        updateKey()
        let finish: (Result<BailianDiscovery.Selection, BailianIssue>) -> Void = { [weak self] result in
            guard let self, self.keyGeneration == generation, self.enteredKey == key else { return }
            self.keyTask = nil
            switch result {
            case .success(let selection):
                guard self.adopt(key) else { return }
                self.host?.setupApplyService(selection)
                self.snapshot = self.host?.setupSnapshot() ?? self.snapshot
                self.selection = selection
                if !selection.polishListed { self.polishCheck.state = .off }
                self.validationMessage = selection.message
                self.checkedKey = key; self.keyState = .valid
            case .failure(let issue):
                self.keyState = .rejected; self.validationMessage = issue.message
                self.consoleHelp.isHidden = !issue.needsConsole
            }
            self.updateKey(); self.updateStepper()
        }
        if host?.setupPreview == true && validationSession == nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                finish(key.contains("bad") ? .failure(.invalidKey) : .success(.init(host: BailianAddress.hosts[0], asrListed: false, polishListed: true)))
            }
            return
        }
        keyTask = BailianDiscovery.start(key: key, baseURL: advanced.isHidden ? "" : baseField.stringValue,
            session: validationSession ?? SettingsValidation.session,
            progress: { [weak self] message in
                guard let self, self.keyGeneration == generation else { return }
                self.validationMessage = message; self.updateKey()
            }, completion: finish)
    }

    /// A key already set on this Mac is used as-is; a pasted key is saved by iMic.
    private func adopt(_ key: String) -> Bool {
        guard let host else { return false }
        if let found = snapshot.key, found.key == key, found.source.isExternal {
            host.setupUseKey(found)
        } else if !host.setupSaveKey(key) {
            keyState = .idle
            updateKey()
            keyMessage.stringValue = L10n.text("Could not save the Key. Check disk permissions.")
            keyMessage.textColor = .systemRed
            return false
        }
        snapshot = host.setupSnapshot()
        return true
    }

    // MARK: - Window

    func windowWillClose(_ notification: Notification) {
        keyTask?.cancel(); keyTask = nil; debounce?.cancel(); keyGeneration = UUID(); keyState = .idle
        if SetupProgress.isCompleted() { SetupProgress.clear() }
    }

    #if DEBUG
    /// Deterministic native-view captures; no network, real credentials or permissions.
    func previewKeyState(_ name: String) {
        guard host?.setupPreview == true else { return }
        keyTask?.cancel(); debounce?.cancel(); keyGeneration = UUID()
        keyField.stringValue = name == "initial" ? "" : "sk-preview-onboarding-key"
        consoleHelp.isHidden = true; selection = nil
        switch name {
        case "initial": keyState = .idle
        case "checking": keyState = .checking; validationMessage = L10n.text("Detecting region…")
        case "models": keyState = .checking; validationMessage = L10n.text("Checking model access…")
        case "success":
            let selected = BailianDiscovery.Selection(host: BailianAddress.hosts[1], asrListed: false, polishListed: true)
            snapshot.key = ResolvedCredential(key: keyField.stringValue, source: .app)
            selection = selected; keyState = .valid; validationMessage = selected.message
        default:
            let issues: [String: BailianIssue] = ["invalid": .invalidKey, "plan": .plan, "permission": .permission,
                "ip": .ip, "billing": .billing, "network": .network, "unsupported": .unsupported(L10n.text("China (Hong Kong)"))]
            let issue = issues[name] ?? .workspace
            keyState = .rejected; validationMessage = issue.message; consoleHelp.isHidden = !issue.needsConsole
        }
        polishCheck.state = .on
        updateKey(); window?.contentView?.layoutSubtreeIfNeeded()
    }
    #endif

    // MARK: - Style

    private static func title(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: 22, weight: .semibold)
        field.textColor = .imicIvory
        return field
    }

    fileprivate static func text(_ text: String, size: CGFloat = 13) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: size)
        field.textColor = .imicMuted
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    private static func link(_ title: String, _ target: AnyObject, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.isBordered = false
        button.contentTintColor = .imicOrange
        button.font = .systemFont(ofSize: 12, weight: .medium)
        return button
    }

    private static func row(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = spacing
        return stack
    }

    fileprivate static func column(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        return stack
    }
}

/// One permission: name, one-line purpose, and either a button or an ON mark.
private final class PermissionRow: NSStackView {
    private let state = NSTextField(labelWithString: "")
    private let button: NSButton

    init(name: String, detail: String, action: String, target: AnyObject, selector: Selector) {
        button = NSButton(title: action, target: target, action: selector)
        super.init(frame: .zero)
        let title = NSTextField(labelWithString: name)
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        title.textColor = .imicIvory
        let info = SetupWizard.text(detail, size: 12)
        let text = SetupWizard.column([title, info], spacing: 3)
        button.bezelStyle = .rounded
        button.setContentHuggingPriority(.required, for: .horizontal)
        state.setContentHuggingPriority(.required, for: .horizontal)
        orientation = .horizontal
        alignment = .centerY
        spacing = 12
        edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        wantsLayer = true
        layer?.backgroundColor = NSColor.imicCard.cgColor
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        for view in [text, NSView(), state, button] { addArrangedSubview(view) }
        setAccessibilityElement(true)
        setAccessibilityLabel(name)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func update(granted: Bool) {
        state.attributedStringValue = NSAttributedString(string: "ON", attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .bold),
            .foregroundColor: NSColor.imicOrange, .kern: 1.4,
        ])
        state.isHidden = !granted
        button.isHidden = granted
        layer?.borderColor = (granted ? NSColor.imicOrange.withAlphaComponent(0.45) : NSColor.imicHairline).cgColor
    }
}
