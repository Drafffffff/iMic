import AppKit

extension AppDelegate: NSMenuDelegate {
    /// Called only at launch; explicit reopen actions always show the main window.
    func presentLaunchWindows(needsSetup: Bool) {
        if needsSetup { show(); showSetup() }
        else if MacPreferences.defaults.bool(forKey: "showMainWindowOnLaunch") { show() }
    }

    func buildStatusMenu() {
        let menu = NSMenu(); menu.autoenablesItems = false; menu.delegate = self
        func item(_ title: String, _ action: Selector?, key: String = "") -> NSMenuItem {
            let value = NSMenuItem(title: title, action: action, keyEquivalent: key)
            value.target = self; return value
        }
        menuStatusItem = item(L10n.text("VoxChord ready"), nil); menuStatusItem.isEnabled = false
        menu.addItem(menuStatusItem)
        menuIssueAction = item(L10n.text("Open Settings"), #selector(performIssueAction)); menuIssueAction.isHidden = true
        menu.addItem(menuIssueAction)

        menu.addItem(.separator())
        menuKeyStatusItem = item(L10n.text("○ VoxChord Key · Not paired"), #selector(showHardwareUSBWizard))
        menu.addItem(menuKeyStatusItem)
        menuPhoneStatusItem = item(L10n.text("○ iPhone · Standby"), #selector(openDevicesSettings))
        menu.addItem(menuPhoneStatusItem)
        menuMacStatusItem = item(L10n.text("○ Mac Mic · Ready"), #selector(openDevicesSettings))
        menu.addItem(menuMacStatusItem)

        menu.addItem(.separator())
        menuMacDirectItem = item(L10n.text("Mac direct recording"), #selector(toggleMenuMacDirect))
        menu.addItem(menuMacDirectItem)
        menu.addItem(item(VoiceStrings.text("Copy pending text"), #selector(copyPending)))
        menu.addItem(item(VoiceStrings.text("Use original"), #selector(usePendingOriginal)))
        menu.addItem(item(VoiceStrings.text("Cancel pending text"), #selector(cancelPending)))
        menuPolishItem = item(L10n.text("AI polish"), #selector(toggleMenuPolish)); menu.addItem(menuPolishItem)
        let modes = NSMenu(); modes.autoenablesItems = false
        menuModeItems = PolishMode.allCases.enumerated().map { index, mode in
            let value = item(mode.title, #selector(selectMenuMode(_:))); value.tag = index
            modes.addItem(value); return value
        }
        let mode = item(L10n.text("Conversion mode"), nil); mode.submenu = modes; menu.addItem(mode)
        menuVoiceSendItem = item(L10n.text("Voice send command"), #selector(toggleMenuVoiceSend))
        menu.addItem(menuVoiceSendItem)
        menuQwenNoteItem = item(L10n.text("QwenNote A2 input"), #selector(toggleMenuQwenNote))
        menuQwenNoteItem.isHidden = true
        menu.addItem(menuQwenNoteItem)

        menu.addItem(.separator())
        menu.addItem(item(L10n.text("Open VoxChord"), #selector(show)))
        menu.addItem(item(L10n.text("Text History…"), #selector(showTextHistory), key: "y"))
        menuHardwareWizardItem = item(L10n.text("Pair or update VoxChord Key…"), #selector(showHardwareUSBWizard))
        menu.addItem(menuHardwareWizardItem)
        menu.addItem(item(L10n.text("Pair a new iPhone…"), #selector(pairNewPhone)))
        menu.addItem(item(L10n.text("Settings…"), #selector(showSettings), key: ","))
        menu.addItem(.separator())
        menu.addItem(item(L10n.text("Check for updates…"), #selector(checkForUpdates)))
        menu.addItem(item(L10n.text("VoxChord website and help…"), #selector(openWebsite)))
        menu.addItem(.separator())
        menu.addItem(item(L10n.text("Quit VoxChord"), #selector(quit), key: "q"))
        statusMenu = menu

        let appMenu = NSMenu(); let root = NSMenuItem(); root.submenu = menu
        appMenu.addItem(root)
        // Key equivalents travel through the main menu to the first responder,
        // even for an LSUIElement app whose menu bar is normally hidden.
        let edit = NSMenu(title: L10n.text("Edit"))
        func editItem(_ title: String, _ action: Selector, _ key: String, shift: Bool = false) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: shift ? key.uppercased() : key)
            item.keyEquivalentModifierMask = shift ? [.command, .shift] : .command
            // Leave target nil so AppKit validates and routes through the responder chain.
            edit.addItem(item)
        }
        editItem(L10n.text("Undo"), Selector(("undo:")), "z")
        editItem(L10n.text("Redo"), Selector(("redo:")), "z", shift: true)
        edit.addItem(.separator())
        editItem(L10n.text("Cut"), #selector(NSText.cut(_:)), "x")
        editItem(L10n.text("Copy"), #selector(NSText.copy(_:)), "c")
        editItem(L10n.text("Paste"), #selector(NSText.paste(_:)), "v")
        editItem(L10n.text("Select All"), #selector(NSText.selectAll(_:)), "a")
        let editRoot = NSMenuItem(title: edit.title, action: nil, keyEquivalent: "")
        editRoot.submenu = edit; appMenu.addItem(editRoot)

        // Developer menu keeps Debug Playground (⌘D) available without cluttering the user dropdown.
        let developer = NSMenu(title: L10n.text("Developer"))
        let playgroundItem = item(L10n.text("Debug Playground…"), #selector(showDebugPlayground), key: "d")
        playgroundItem.keyEquivalentModifierMask = [.command]
        developer.addItem(playgroundItem)
        let developerRoot = NSMenuItem(title: developer.title, action: nil, keyEquivalent: "")
        developerRoot.submenu = developer
        appMenu.addItem(developerRoot)

        NSApp.mainMenu = appMenu
        refreshStatusMenu()
    }

    func popUpStatusMenu() {
        guard let button = statusItem.button else { return }
        statusMenu.popUp(positioning: menuStatusItem, at: NSPoint(x: 0, y: button.bounds.minY - 12), in: button)
    }

    @objc private func copyPending() {
        guard cursorOverlay.ready, let draft = cursorOverlay.draft else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(draft.text, forType: .string)
    }

    @objc private func usePendingOriginal() {
        cursorOverlay.useOriginal()
        if let draft = cursorOverlay.draft { transcriptText = draft.text; refreshUI() }
    }

    @objc private func cancelPending() { cursorOverlay.dismiss() }

    func menuWillOpen(_ menu: NSMenu) { refreshInputPermission(); refreshStatusMenu() }

    func refreshStatusMenu(_ snapshot: ThreeSourceSnapshot? = nil) {
        guard menuStatusItem != nil else { return }
        let sources = snapshot ?? currentThreeSourceSnapshot()

        if connectionRecovered {
            menuStatusItem.title = L10n.text("Connection check passed · Record again")
        } else if let cloudFailure {
            menuStatusItem.title = cloudFailure.title(service: issueServiceName)
        } else if automatic.state == .on && watchdog.presentation?.state.allowed != true {
            menuStatusItem.title = L10n.text("Setup required: Accessibility")
        } else if pairingRequested && currentSession == nil {
            menuStatusItem.title = L10n.text("Enter the pairing code on your iPhone")
        } else if let active = sources.activeSource {
            menuStatusItem.title = L10n.text("● Recording · %@", L10n.argument(active.displayName))
        } else if sources.anyReady {
            menuStatusItem.title = L10n.text("● Ready · %@/3 sources", L10n.argument(sources.readyCount))
        } else {
            menuStatusItem.title = L10n.text("○ No input source ready")
        }

        // VoxChord Key live row (Bluetooth state strictly separate from local USB attachment)
        let key = sources.key
        let usbConnected = key.isUSBAttachedToThisMac
        let keyPrefix = (key.isReady || usbConnected) ? "●" : "○"
        let keyStateText: String
        switch key.linkState {
        case .recording: keyStateText = L10n.text("Recording")
        case .hotLinked: keyStateText = L10n.text("Bluetooth connected")
        case .standby: keyStateText = L10n.text("Bluetooth standby")
        case .unpaired, .usbConnected: keyStateText = L10n.text("Not paired")
        }
        var keyParts = ["\(keyPrefix) VoxChord Key", keyStateText]
        if usbConnected {
            keyParts.append(L10n.text("USB on this Mac"))
        }
        if key.isReady {
            keyParts.append("S\(key.activeSlot)")
        }
        if let battery = key.batteryShortPercentText {
            keyParts.append(battery)
        }
        if let fw = key.cleanFirmwareVersion {
            keyParts.append(fw)
        }
        menuKeyStatusItem?.title = keyParts.joined(separator: " · ")

        // iPhone live row
        let phone = sources.iphone
        if let name = phone.connectedName {
            let transport = phone.transport == .ble ? "BLE" : "Wi-Fi"
            menuPhoneStatusItem?.title = L10n.text("● iPhone · %@ (%@)", L10n.argument(name), L10n.argument(transport))
        } else if phone.pairedCount > 0 {
            menuPhoneStatusItem?.title = L10n.text("○ iPhone · Standby")
        } else {
            menuPhoneStatusItem?.title = L10n.text("○ iPhone · Not paired")
        }

        // Mac Mic live row
        let mac = sources.macMic
        if !mac.enabled {
            menuMacStatusItem?.title = L10n.text("○ Mac Mic · Disabled")
        } else if mac.permission != .authorized {
            menuMacStatusItem?.title = L10n.text("○ Mac Mic · Mic permission required")
        } else {
            menuMacStatusItem?.title = L10n.text("● Mac Mic · %@ ready", L10n.argument(mac.hotkey.shortName))
        }

        menuMacDirectItem?.title = L10n.text("Mac direct recording (%@)", L10n.argument(mac.hotkey.shortName))
        for action in [#selector(copyPending), #selector(usePendingOriginal), #selector(cancelPending)] {
            statusMenu?.items.first { $0.action == action }?.isHidden = !cursorOverlay.ready
        }
        statusMenu?.items.first { $0.action == #selector(usePendingOriginal) }?.isEnabled =
            cursorOverlay.draft?.entry.hasDistinctOriginal == true && cursorOverlay.draft?.raw == false
        menuMacDirectItem?.state = mac.enabled ? .on : .off

        menuIssueAction?.isHidden = cloudFailure == nil
        menuIssueAction?.title = cloudFailure == .network ? L10n.text("Retry connection") : L10n.text("Open Settings")
        menuIssueAction?.isEnabled = currentSession == nil && connectionCheck == nil
        menuPolishItem.state = DeepSeekConfiguration.enabled ? .on : .off
        for (index, item) in menuModeItems.enumerated() {
            item.state = PolishMode.allCases[index] == DeepSeekConfiguration.options.mode ? .on : .off
        }
        menuVoiceSendItem?.state = voiceSendCommandEnabled ? .on : .off
        let qwenStatus = preview == nil ? QwenNoteBridge.status() : .notInstalled
        menuQwenNoteItem?.isHidden = qwenStatus == .notInstalled
        menuQwenNoteItem?.state = qwenStatus == .active ? .on : .off
    }

    @objc func openDevicesSettings() {
        settingsCoordinator?.select(.devices)
        showSettings()
    }

    @objc func toggleMenuMacDirect() {
        let next = !MacDirectMicConfig.isEnabled()
        MacDirectMicConfig.setEnabled(next)
        IMicLog.write("mac.settings", "macDirectRecording=\(next)")
        macDirectCheck?.state = next ? .on : .off
        refreshUI()
    }

    @objc func openWebsite() {
        guard preview == nil else { return }
        NSWorkspace.shared.open(SetupLinks.website)
    }

    @objc func toggleMenuPolish() {
        applyPolishPreferences(LinkPolishPreferences(enabled: !DeepSeekConfiguration.enabled,
            options: DeepSeekConfiguration.options), confirmingSave: false)
    }
    @objc func toggleMenuVoiceSend() {
        let next = !voiceSendCommandEnabled
        MacPreferences.defaults.set(next, forKey: "voiceSendCommand")
        IMicLog.write("mac.settings", "voiceSendCommand=\(next)")
        refreshStatusMenu()
    }
    @objc func toggleMenuQwenNote() {
        guard preview == nil else { return }
        let target = QwenNoteBridge.status() != .active
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let failure: Error?
            do {
                try QwenNoteBridge.setEnabled(target)
                failure = nil
            } catch {
                failure = error
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.refreshStatusMenu()
                self.settingsCoordinator?.refreshQwenNoteState()
                if let failure {
                    self.setStatus(failure.localizedDescription, transient: true)
                }
            }
        }
    }
    @objc func selectMenuMode(_ sender: NSMenuItem) {
        guard PolishMode.allCases.indices.contains(sender.tag) else { return }
        let options = DeepSeekConfiguration.options
        applyPolishPreferences(LinkPolishPreferences(enabled: DeepSeekConfiguration.enabled,
            options: PolishOptions(output: options.output, mode: PolishMode.allCases[sender.tag], tone: options.tone)), confirmingSave: false)
    }
    @objc func pairNewPhone() {
        pairPanelVisible = true
        refreshUI(); show()
    }
    @objc func hidePairCode() { dismissPairingPrompt() }

    func dismissPairingPrompt() {
        let wasRequested = pairingRequested
        pairPanelVisible = false
        pairingRequested = false
        pendingPairPresentation = false
        if wasRequested, currentSession == nil {
            if let name = connectedName {
                setStatus(L10n.text("Connected to %@", L10n.argument(name)))
            } else {
                setStatus(defaultIdleStatusText())
            }
        }
        refreshUI()
        updateStatusBar()
    }

    var issueServiceName: String {
        switch issueProvider {
        case .bailian: return L10n.text("Model Studio")
        case .deepseek: return "DeepSeek"
        case .custom: return L10n.text("Custom service")
        }
    }
    func showCloudFailure(_ failure: CloudFailure, provider: PolishProvider, recognition: Bool = false) {
        connectionRecovered = false
        cloudFailure = failure; issueProvider = provider; issueIsRecognition = recognition
        refreshCloudFailure(); refreshStatusMenu()
    }
    func clearCloudFailure() {
        issueGeneration = UUID(); connectionCheck?.cancel(); connectionCheck = nil
        cloudFailure = nil; connectionRecovered = false; polishFallback = false; polishFallbackIsCommand = false
        refreshCloudFailure(); refreshStatusMenu()
    }
    func refreshCloudFailure() {
        guard issueRow != nil else { return }
        issueRow.isHidden = cloudFailure == nil && !connectionRecovered
        if connectionRecovered {
            issueLabel.stringValue = L10n.text("Connection check passed. Record again.")
            issueButton.isHidden = true
            return
        }
        guard let cloudFailure else { return }
        issueButton.isHidden = false
        if polishFallback && currentSession == nil {
            issueLabel.stringValue = polishFallbackIsCommand
                ? L10n.text("Polish failed. Kept as a safe comment.")
                : lastInsertSucceeded ? L10n.text("Polish failed. Original text typed.") : L10n.text("Polish failed. Original text kept for copying.")
            issueLabel.stringValue += " " + cloudFailure.title(service: issueServiceName)
        } else { issueLabel.stringValue = cloudFailure.title(service: issueServiceName) }
        let console = issueProvider == .bailian && cloudFailure.needsConsole
        issueButton.title = console ? L10n.text("Open Model Studio Console") : cloudFailure == .network ? L10n.text("Retry connection") : L10n.text("Open Settings")
        issueButton.action = console ? #selector(openFailureConsole) : #selector(performIssueAction)
        issueButton.setAccessibilityLabel(issueButton.title)
        issueButton.isEnabled = currentSession == nil && connectionCheck == nil
        issueButton.toolTip = cloudFailure == .network ? L10n.text("Check the service connection. This audio will not be sent again. Record again after the connection recovers.") : nil
    }
    @objc private func openFailureConsole() {
        guard preview == nil else { return }
        NSWorkspace.shared.open(SetupLinks.bailianKeys)
    }
    func markConnectionRecovered() {
        clearCloudFailure(); connectionRecovered = true
        refreshCloudFailure(); refreshStatusMenu()
    }
    @objc func performIssueAction() {
        guard currentSession == nil, let failure = cloudFailure, connectionCheck == nil else { return }
        guard failure == .network else {
            settingsCoordinator?.select(failure == .address || issueProvider != .bailian ? .advanced : .bailian)
            showSettings(); return
        }
        // Audio is intentionally not retained. Retry only a read-only connectivity request.
        guard preview == nil else { markConnectionRecovered(); return }
        let generation = UUID(); issueGeneration = generation
        let provider = issueProvider
        let recognition = issueIsRecognition
        let credential = recognition ? key.stringValue : PolishCredentials.load(for: provider)
        let address = recognition ? endpoint.stringValue : DeepSeekConfiguration.endpoint(for: provider)
        let completion: (Result<Void, SettingsValidation.Failure>) -> Void = { [weak self] result in
            guard let self, self.issueGeneration == generation else { return }
            self.connectionCheck = nil
            // A response for an older credential/address cannot describe the current service.
            let currentKey = recognition ? self.key.stringValue : PolishCredentials.load(for: provider)
            let currentAddress = recognition ? self.endpoint.stringValue : DeepSeekConfiguration.endpoint(for: provider)
            guard currentKey == credential, currentAddress == address else { self.clearCloudFailure(); return }
            switch result {
            case .success:
                self.markConnectionRecovered()
            case .failure(let error):
                let issue: CloudFailure
                switch error {
                case .bailian(let reason): issue = reason == .network ? .network : .bailian(reason)
                case .rejected: issue = .key
                case .network: issue = .network
                case .http: issue = .service
                }
                self.showCloudFailure(issue, provider: provider, recognition: recognition)
            }
        }
        issueLabel.stringValue = L10n.text("Checking connection…")
        if recognition {
            connectionCheck = SettingsValidation.runBailian(key: credential, endpoint: address, completion: completion)
        } else if let request = try? SettingsValidation.request(provider: provider, key: credential,
                    model: DeepSeekConfiguration.modelName(for: provider), endpoint: address) {
            connectionCheck = SettingsValidation.run(request, completion: completion)
        } else { showCloudFailure(credential.isEmpty ? .key : .address, provider: provider); return }
        if connectionCheck != nil {
            refreshCloudFailure(); refreshStatusMenu()
            issueLabel.stringValue = L10n.text("Checking connection…")
        }
    }
}
