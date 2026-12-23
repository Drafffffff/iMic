import SwiftUI

/// 由主页面 NavigationStack 推入；配对码直接在列表中输入，不叠加第二个弹层。
struct DeviceSelectionView: View {
    @EnvironmentObject private var link: LinkClient
    @EnvironmentObject private var session: SessionModel
    @EnvironmentObject private var onboarding: OnboardingCoordinator
    @Environment(\.openURL) private var openURL
    var onboardingMode = false
    @State private var searchExpired = false
    @State private var showDownload = false
    @State private var pendingSelection: RememberedMac?
    @State private var confirmSwitch = false
    @State private var pendingForget: RememberedMac?
    @State private var confirmForget = false

    private var nearbyIDs: Set<String> { Set(link.macs.map(\.id)) }
    private var otherRemembered: [RememberedMac] {
        link.rememberedMacs.filter { !nearbyIDs.contains($0.id) }
    }

    var body: some View {
        Group {
            if onboardingMode { instrumentLink } else { regularList }
        }
        .background(Theme.ink.ignoresSafeArea())
        .modifier(PhosphorNativeGlass())
        .navigationTitle(onboardingMode ? "" : L10n.text("Connect to a computer"))
        .toolbar(onboardingMode ? .hidden : .visible, for: .navigationBar)
        .navigationBarTitleDisplayMode(.inline)
        .tint(Theme.orange)
        .sheet(isPresented: $showDownload) { MacDownloadView() }
        .task {
            guard onboardingMode else { return }
            link.startDeferred = false
            link.start()
            if link.phase.isReady { onboarding.go(.ready); return }
            #if DEBUG
            if onboarding.preview == "download" {
                searchExpired = true
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled { showDownload = true }
                return
            }
            #endif
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { searchExpired = true }
        }
        .onChange(of: link.phase) { _, phase in
            if onboardingMode, phase.isReady { onboarding.go(.ready) }
        }
        .confirmationDialog(L10n.text("Cancel this voice session and switch Macs?"), isPresented: $confirmSwitch, titleVisibility: .visible) {
            Button(L10n.text("Cancel session and switch"), role: .destructive) {
                if let mac = pendingSelection { performSelection(mac) }
                pendingSelection = nil
            }
            Button(L10n.text("Continue this session"), role: .cancel) { pendingSelection = nil }
        } message: {
            Text(L10n.text("Recording or recognition will stop. Unsent audio will not go to another Mac. Completed results will be kept."))
        }
        .confirmationDialog(forgetTitle, isPresented: $confirmForget, titleVisibility: .visible) {
            Button(forgetCancelsVoice ? L10n.text("Cancel session and forget") : L10n.text("Forget Mac"), role: .destructive) {
                guard let mac = pendingForget else { return }
                if mac.id == link.selectedMacID { session.cancelForDeviceSwitch() }
                link.forgetMac(id: mac.id)
                pendingForget = nil
            }
            Button(L10n.text("Cancel"), role: .cancel) { pendingForget = nil }
        } message: {
            Text(forgetCancelsVoice
                ? L10n.text("Recording or recognition will stop. Local text is kept. Enter the pairing code again to reconnect.")
                : L10n.text("This removes the pairing from this iPhone. Enter the pairing code again to reconnect."))
        }
    }

    private var instrumentLink: some View {
        GeometryReader { geometry in
            ZStack(alignment: .top) {
                TechBackground()
                ScrollView {
                    VStack(spacing: 0) {
                        HStack(alignment: .top) {
                            InstrumentIdentity()
                            Spacer()
                            Button { onboarding.connectLater() } label: {
                                HUDLabel(text: "GUIDE · " + L10n.text("Connect later"), color: Theme.ivory).frame(minHeight: 44).contentShape(Rectangle())
                            }.buttonStyle(.plain).offset(y: -9)
                                .accessibilityIdentifier("onboarding.connectLater")
                        }.frame(height: 62, alignment: .top)
                        HUDDivider(store: session.spectrumStore, connected: link.phase.isReady).frame(height: 10)
                        InstrumentStatus(label: "LINK / MAC", word: linkWord,
                            description: linkDescription,
                            detail: linkDetail, teaching: true)
                            .padding(.top, 18).padding(.bottom, 16)
                        VStack(alignment: .leading, spacing: 6) {
                            linkStepRow(index: "01", text: L10n.text("Open VoxChord on your Mac (in Applications)"),
                                        state: needsPairing || !link.macs.isEmpty ? .done : .active)
                            linkStepRow(index: "02", text: L10n.text("Select your Mac below on the same Wi-Fi"),
                                        state: needsPairing ? .done : (!link.macs.isEmpty ? .active : .pending))
                            linkStepRow(index: "03", text: L10n.text("Enter the 6-digit pairing code once"),
                                        state: needsPairing ? .active : .pending)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.panel)
                        .overlay(Rectangle().stroke(Theme.line, lineWidth: 1))
                        .padding(.bottom, 10)

                        VStack(alignment: .leading, spacing: 12) {
                            if needsPairing {
                                PairingSheet(embedded: true, instrumentStyle: true).id(link.selectedMacID)
                            } else {
                                HStack { HUDLabel(text: "NEARBY / MAC"); Spacer(); HUDLabel(text: String(link.macs.count)) }
                            }
                            if link.macs.isEmpty {
                                HStack(spacing: 12) {
                                    PixelScan().accessibilityIdentifier("onboarding.searching")
                                    Text(L10n.text("Looking for a Mac…"))
                                        .font(.system(size: 13))
                                        .foregroundStyle(Theme.muted)
                                }.frame(minHeight: 44).accessibilityElement(children: .combine)
                            } else {
                                VStack(spacing: 0) { ForEach(link.macs) { mac in deviceRow(id: mac.id, name: mac.name, nearby: true) } }
                            }
                            if !otherRemembered.isEmpty {
                                HUDLabel(text: "REMEMBERED / MAC")
                                ForEach(otherRemembered) { mac in deviceRow(id: mac.id, name: mac.name, nearby: false) }
                            }
                            if link.localNetworkDenied {
                                Button(L10n.text("Open Settings")) {
                                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                                }
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Theme.orange)
                                .frame(minHeight: 44)
                            }
                            if link.macs.isEmpty && !needsPairing {
                                Button { showDownload = true } label: {
                                    HStack(spacing: 10) {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(L10n.text("No VoxChord on your Mac yet?"))
                                                .font(.system(size: 13, weight: .medium))
                                                .foregroundStyle(Theme.ivory)
                                            Text(L10n.text("Send the download link via AirDrop, WeChat, or Handoff"))
                                                .font(.system(size: 11.5))
                                                .foregroundStyle(Theme.muted)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                        Spacer(minLength: 4)
                                        HUDLabel(text: "GET ›", color: Theme.orange)
                                    }
                                    .padding(12)
                                    .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
                                    .background(Theme.panel)
                                    .overlay(Rectangle().stroke(Theme.orange.opacity(0.45), lineWidth: 1))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("onboarding.download")
                            }
                            if searchExpired && link.macs.isEmpty && !needsPairing {
                                Hairline()
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(L10n.text("Opened VoxChord on your Mac, still not found?"))
                                        .font(.system(size: 12.5, weight: .medium))
                                        .foregroundStyle(Theme.ivory)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Text(L10n.text("· Connect both devices to the same Wi-Fi (avoid guest AP isolation)\n· Allow Local Network in iPhone Settings → VoxChord\n· Pause global VPN/proxy, or turn on Bluetooth on both devices"))
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(Theme.muted)
                                        .lineSpacing(3)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Button {
                                        Haptics.shared.play(.tap)
                                        link.retry()
                                    } label: {
                                        HStack {
                                            Text(L10n.text("Search again"))
                                                .font(.system(size: 12.5, weight: .medium))
                                                .foregroundStyle(Theme.orange)
                                            Spacer(); HUDLabel(text: "RETRY ›", color: Theme.orange)
                                        }.frame(minHeight: 44).contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }.padding(14).overlay(Rectangle().stroke(Theme.line, lineWidth: 1))

                        Button {
                            Haptics.shared.play(.tap)
                            onboarding.startPractice(replay: false)
                        } label: {
                            HStack {
                                Text(L10n.text("Waiting for Mac install? Try 30-sec gesture practice"))
                                    .font(.system(size: 12, weight: .regular))
                                    .foregroundStyle(Theme.muted)
                                Spacer(minLength: 4)
                                HUDLabel(text: "PRACTICE ›", color: Theme.orange)
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 6)
                        .accessibilityIdentifier("onboarding.repractice")

                        Spacer(minLength: 12)
                        HStack { HUDLabel(text: "LOCAL / ENCRYPTED"); Spacer(); HUDLabel(text: "RX / 01") }
                    }
                    .padding(.horizontal, 24).padding(.top, 12).padding(.bottom, 18)
                    .frame(minHeight: geometry.size.height, alignment: .top)
                }.scrollIndicators(.hidden).scrollDismissesKeyboard(.interactively)
            }
        }
    }
    private enum LinkStepState { case pending, active, done }
    private func linkStepRow(index: String, text: String, state: LinkStepState) -> some View {
        HStack(spacing: 10) {
            if state == .done {
                PixelSymbol(kind: .check, color: Theme.orange).frame(width: 11, height: 11)
            } else {
                HUDLabel(text: index, color: state == .active ? Theme.orange : Theme.muted)
                    .frame(width: 16, alignment: .leading)
            }
            Text(text)
                .font(.system(size: 12, weight: state == .active ? .medium : .regular))
                .foregroundStyle(state == .pending ? Theme.muted : Theme.ivory)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
    private var linkWord: String {
        if needsPairing { return "PAIR" }
        if case .connecting = link.phase { return "LINK" }
        return link.macs.isEmpty ? "SCAN" : "FOUND"
    }
    private var linkDescription: String {
        if needsPairing { return L10n.text("Enter the pairing code shown on your Mac") }
        if !link.macs.isEmpty { return L10n.text("Tap your Mac below to pair") }
        return L10n.text("Open VoxChord on your Mac")
    }
    private var linkDetail: String? {
        if needsPairing { return L10n.text("Find the 6-digit code in the VoxChord window or menu bar") }
        if link.macs.isEmpty { return L10n.text("Allow Local Network on the same Wi-Fi to find your Mac") }
        return L10n.text("You will enter the 6-digit pairing code once")
    }
    private var regularList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                VStack(alignment: .leading, spacing: 10) {
                    PixelText(text: "LINK", cell: 5, color: Theme.ivory, tracking: 3)
                    Text(L10n.text("Choose the Mac that receives your voice"))
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.muted)
                }
                currentTarget
                if needsPairing {
                    PairingSheet(embedded: true)
                        .id(link.selectedMacID)
                }
                VStack(alignment: .leading, spacing: 8) {
                    sectionTitle(L10n.text("Nearby Macs"), suffix: "\(link.macs.count)")
                    if link.macs.isEmpty {
                        Text(L10n.text("No Mac found. Open VoxChord on your computer. Connect over the same Wi-Fi or nearby Bluetooth."))
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.vertical, 14)
                    } else {
                        ForEach(link.macs) { mac in
                            deviceRow(id: mac.id, name: mac.name, nearby: true)
                        }
                    }
                }
                if !otherRemembered.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        sectionTitle(L10n.text("Remembered Macs"), suffix: L10n.text("Not found on the local network"))
                        ForEach(otherRemembered) { mac in
                            deviceRow(id: mac.id, name: mac.name, nearby: false)
                        }
                    }
                }
                Text(L10n.text("Switching keeps your pairings. VoxChord will reconnect only to the selected Mac and will not switch to another computer automatically."))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 24)
            .padding(.top, 22)
            .padding(.bottom, 34)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var forgetCancelsVoice: Bool {
        pendingForget?.id == link.selectedMacID && (session.phase == .listening || session.phase == .transcribing)
    }
    private var forgetTitle: String {
        let name = pendingForget?.name ?? "Mac"
        return forgetCancelsVoice ? L10n.text("Cancel this voice session and forget %@?", L10n.argument(name))
            : L10n.text("Forget %@?", L10n.argument(name))
    }

    private var needsPairing: Bool {
        if case .needsCode = link.phase { return true }
        return link.pairing && !link.phase.isReady
    }

    private var currentTarget: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionTitle(L10n.text("Current target"), suffix: link.phase.isReady
                         ? (link.transport == .bluetooth ? L10n.text("Bluetooth · Encrypted") : L10n.text("Local network · Encrypted")) : "")
            HStack(alignment: .top, spacing: 12) {
                Rectangle().fill(Theme.orange).frame(width: 3, height: 38)
                VStack(alignment: .leading, spacing: 6) {
                    Text(link.selectedMacName ?? link.phase.macName ?? L10n.text("No Mac selected"))
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(Theme.ivory)
                        .lineLimit(2)
                        .truncationMode(.middle)
                    Text(connectionStatus)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if case .connecting = link.phase {
                    ProgressView().tint(Theme.orange)
                }
            }
            if !link.phase.isReady && !needsPairing {
                Button(L10n.text("Reconnect / Search")) {
                    Haptics.shared.play(.tap)
                    link.retry()
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.orange)
                .frame(minHeight: 36)
            }
            if link.phase.isReady, link.transport == .bluetooth,
               session.phase != .listening, session.phase != .transcribing {
                Button(L10n.text("Use local network")) {
                    Haptics.shared.play(.tap)
                    link.reconnectUsingNetwork()
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.orange)
                .frame(minHeight: 36)
            }
            Hairline()
        }
    }

    private var connectionStatus: String {
        switch link.phase {
        case .ready:
            return link.transport == .bluetooth
                ? L10n.text("Bluetooth has limited bandwidth. Long recordings may keep uploading after release. Use the local network on the same Wi-Fi for faster transfers.")
                : L10n.text("Voice and keystrokes go to this Mac over the local network")
        case .connecting: return L10n.text("Connecting to the selected Mac. Retry later or choose another computer.")
        case .needsCode: return L10n.text("For your first connection, enter the 6-digit pairing code shown on your Mac")
        case .failed(let message): return message
        case .searching, .idle:
            if link.selectedMacID != nil { return L10n.text("The selected Mac is offline or not yet found. Waiting to connect.") }
            return L10n.text("Searching for Macs. Choose a computer below.")
        }
    }

    private func sectionTitle(_ title: String, suffix: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.orange)
            Spacer(minLength: 8)
            Text(suffix).font(.system(size: 11)).foregroundStyle(Theme.muted)
        }
    }

    private func deviceRow(id: String, name: String, nearby: Bool) -> some View {
        let selected = id == link.selectedMacID
        return HStack(spacing: 8) {
        Button {
            guard !selected || !link.phase.isReady else { return }
            Haptics.shared.play(.selection)
            let mac = RememberedMac(id: id, name: name)
            if session.phase == .listening || session.phase == .transcribing {
                pendingSelection = mac
                confirmSwitch = true
            } else {
                performSelection(mac)
            }
        } label: {
            HStack(spacing: 12) {
                PixelSymbol(kind: .computer, color: selected ? Theme.orange : Theme.muted)
                    .frame(width: 28, height: 22)
                VStack(alignment: .leading, spacing: 5) {
                    Text(name)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Theme.ivory)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(L10n.text("%@ · %@", L10n.argument(link.pairedMacIDs.contains(id) ? L10n.text("Paired") : L10n.text("Pairing required")), L10n.argument(nearby ? L10n.text("Local network available") : L10n.text("Waiting for Wi-Fi / Bluetooth"))))
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(2)
                }
                Spacer(minLength: 4)
                if selected {
                    PixelSymbol(kind: .check, color: Theme.orange).frame(width: 12, height: 12)
                } else { HUDLabel(text: "›") }
            }
            .padding(.vertical, 16)
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) { Hairline() }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.text("%@, %@, %@", L10n.argument(name), L10n.argument(selected ? L10n.text("Current target") : L10n.text("Switch to this Mac")), L10n.argument(link.pairedMacIDs.contains(id) ? L10n.text("Paired") : L10n.text("Pairing required"))))
        .accessibilityIdentifier("devices.select.\(id)")
        if link.pairedMacIDs.contains(id) {
            Button(role: .destructive) {
                Haptics.shared.play(.tap)
                pendingForget = RememberedMac(id: id, name: name)
                confirmForget = true
            } label: {
                Image(systemName: "trash").font(.system(size: 16)).foregroundStyle(Theme.orange)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.text("Forget %@, paired Mac", L10n.argument(name)))
            .accessibilityIdentifier("devices.forget.\(id)")
        }
        }
    }

    private func performSelection(_ mac: RememberedMac) {
        session.cancelForDeviceSwitch()
        link.selectRememberedMac(mac)
    }
}
