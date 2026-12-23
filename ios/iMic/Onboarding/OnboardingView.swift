import SwiftUI
import UIKit

struct GuideTitle: View {
    let text: String
    var cell: CGFloat = 3
    var color: Color = Theme.orange
    var body: some View {
        PixelText(text: text, cell: cell, color: color)
            .accessibilityElement(children: .ignore).accessibilityLabel(text)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Shared download actions, with a real Handoff activity and system share sheet.
struct MacDownloadView: View {
    @State private var copied = false
    @State private var activity: NSUserActivity?
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            InstrumentIdentity()
            Hairline()
            Text(L10n.text("Send the download link to your Mac, then return here to pair."))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.ivory)
                .fixedSize(horizontal: false, vertical: true)
            ShareLink(item: OnboardingLinks.download) {
                HStack {
                    Text(L10n.text("Share link")).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.ivory)
                    Spacer()
                    HUDLabel(text: "SHARE ›", color: Theme.orange)
                }
                .frame(minHeight: 44).contentShape(Rectangle())
                .overlay(alignment: .bottom) { Hairline() }
            }
            Button {
                UIPasteboard.general.url = OnboardingLinks.download
                copied = true; Haptics.shared.play(.copy)
            } label: {
                HStack {
                    Text(copied ? L10n.text("Copied") : L10n.text("Copy link"))
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.ivory)
                    Spacer()
                    HUDLabel(text: "COPY ›", color: Theme.orange)
                }
                .frame(minHeight: 44).contentShape(Rectangle())
                .overlay(alignment: .bottom) { Hairline() }
            }.accessibilityIdentifier("download.copy")
            VStack(alignment: .leading, spacing: 10) {
                HUDLabel(text: "ON YOUR MAC", color: Theme.orange)
                macStep("01", L10n.text("Open the link (or Safari Handoff icon) and drag VoxChord to Applications"))
                macStep("02", L10n.text("Follow setup for your Alibaba Cloud Bailian Key and Accessibility"))
                macStep("03", L10n.text("Return here on the same Wi-Fi and enter the 6-digit code"))
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.panel)
            .overlay(Rectangle().stroke(Theme.line, lineWidth: 1))
        }
        .padding(24).frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(Theme.ivory).tint(Theme.orange)
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        .presentationBackground(Theme.ink)
        .onAppear {
            let next = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
            next.webpageURL = OnboardingLinks.download; next.title = L10n.text("Get VoxChord for Mac")
            next.isEligibleForHandoff = true; next.becomeCurrent(); activity = next
        }
        .onDisappear { activity?.invalidate(); activity = nil }
    }

    private func macStep(_ index: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            HUDLabel(text: index, color: Theme.orange).padding(.top, 2)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Target HUD, interactive anatomy callouts, and live simulated Mac input preview.
struct OnboardingView: View {
    @EnvironmentObject private var onboarding: OnboardingCoordinator
    @EnvironmentObject private var session: SessionModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    let source: CGRect
    let torus: CGRect
    let size: CGSize
    let topInset: CGFloat
    var cancelArmed = false

    private var moreVisible: Bool { onboarding.step == .practice && onboarding.action == .more }
    private var target: CGRect {
        onboarding.step == .welcome || onboarding.step == .ready || onboarding.action.bar ? source.insetBy(dx: -4, dy: -4) : torus
    }
    var body: some View {
        ZStack {
            if moreVisible {
                more
            } else if !onboarding.celebrating {
                HUDTarget(store: session.spectrumStore, target: target)
                    .allowsHitTesting(false).accessibilityHidden(true)
                if onboarding.step == .welcome {
                    WelcomeBriefing(source: source, torus: torus) {
                        Haptics.shared.play(.tap)
                        onboarding.go(.link)
                    }
                } else if onboarding.step == .practice {
                    CoachTouch(action: onboarding.action, source: source, torus: torus, reduceMotion: reduceMotion)
                        .allowsHitTesting(false).accessibilityHidden(true)
                    if onboarding.action != .cancel || session.phase != .idle || onboarding.hintBanner != nil {
                        PracticeMacPreviewCard(source: source, torus: torus, cancelArmed: cancelArmed)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
            }
            #if DEBUG
            OnboardingAudit().position(x: size.width / 2, y: 100)
            #endif
        }
        .task(id: onboarding.action) {
            if voiceOver { UIAccessibility.post(notification: .announcement, argument: onboarding.action.prompt) }
        }
        .task(id: onboarding.celebrating) {
            guard onboarding.celebrating, onboarding.preview != "complete" else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { onboarding.complete() }
        }
    }

    private var more: some View {
        let contentHeight = max(1, size.height - topInset)
        let statusBottom = topInset + contentHeight * 0.145 + 132
        let railTop = source.minY - 26
        let bandTop = statusBottom + 16
        let bandBottom = railTop - 16
        let panelHeight = min(278, max(236, bandBottom - bandTop))
        let midY = (bandTop + bandBottom) / 2
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                HUDLabel(text: "MORE / GESTURES", color: Theme.orange)
                Spacer()
                HUDLabel(text: "OPTIONAL · 04")
            }
            .frame(height: 34)
            .overlay(alignment: .bottom) { Hairline() }

            ScrollView {
                VStack(spacing: 0) {
                    gestureRow(.delete, symbol: .up)
                    gestureRow(.cursor, symbol: .sideways)
                    gestureRow(.clear, symbol: .clear)
                    gestureRow(.cancel, symbol: .cancel)
                }
            }.scrollIndicators(.hidden)

            Button { onboarding.finishPractice() } label: {
                HStack(spacing: 8) {
                    Text(onboarding.replay ? L10n.text("Done practicing") : L10n.text("Continue · Connect Mac"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.orange)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    HUDLabel(text: onboarding.replay ? "DONE ›" : "CONNECT ›", color: Theme.orange)
                }
                .frame(height: 48)
                .contentShape(Rectangle())
            }.accessibilityIdentifier("onboarding.later")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .frame(width: source.width, height: panelHeight)
        .background(Theme.panel)
        .overlay(alignment: .leading) { Rectangle().fill(Theme.orange).frame(width: 3) }
        .overlay(Rectangle().stroke(Theme.line, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("onboarding.morePanel")
        .position(x: source.midX, y: midY)
    }

    private func gestureRow(_ action: OnboardingCoordinator.Action, symbol: PixelSymbol.Kind) -> some View {
        let done = onboarding.triedOptional.contains(action)
        return Button { onboarding.setAction(action) } label: {
            HStack(spacing: 12) {
                PixelSymbol(kind: done ? .check : symbol, color: done ? Theme.orange : Theme.muted)
                    .frame(width: 13, height: 13)
                Text(action.prompt)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(Theme.ivory)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                HUDLabel(text: done ? "DONE ›" : "TRY ›", color: Theme.orange)
            }
            .frame(minHeight: 46).contentShape(Rectangle())
            .overlay(alignment: .bottom) { Hairline() }
        }.accessibilityIdentifier(action == .delete ? "onboarding.more" : "onboarding.try." + action.rawValue)
    }
}

/// First-screen anatomy callouts + unmistakable direct-pair shortcut for desktop-first users.
private struct WelcomeBriefing: View {
    let source: CGRect
    let torus: CGRect
    let onPairMac: () -> Void

    var body: some View {
        let bottomBound = source.minY - 40
        let compact = (bottomBound - torus.midY) < 185
        let cardHeight: CGFloat = compact ? 48 : 76
        let cardMidY = bottomBound - cardHeight / 2
        ZStack {
            HStack(spacing: 8) {
                HUDLabel(text: "↕ ↔", color: Theme.orange)
                Text(L10n.text("Center string · Pull to send, delete, or move cursor"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.ivory)
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Theme.ink.opacity(0.90))
            .overlay(Rectangle().stroke(Theme.line, lineWidth: 1))
            .position(x: torus.midX, y: torus.midY)
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 0) {
                if !compact {
                    HStack(spacing: 6) {
                        HUDLabel(text: "HOW IT WORKS", color: Theme.orange)
                        Spacer(minLength: 4)
                        Text(L10n.text("Speak on iPhone → Types at your Mac cursor"))
                            .font(.system(size: 11, weight: .regular))
                            .foregroundStyle(Theme.muted)
                            .lineLimit(1)
                    }
                    .frame(height: 30)
                    .allowsHitTesting(false)

                    Hairline()
                }

                Button(action: onPairMac) {
                    HStack(spacing: 8) {
                        Text(L10n.text("VoxChord already open on Mac? Pair directly"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Theme.ivory)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        HUDLabel(text: "PAIR ›", color: Theme.orange)
                    }
                    .frame(height: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("onboarding.welcomePair")
            }
            .padding(.horizontal, 14)
            .frame(width: source.width, height: cardHeight)
            .background(Theme.panel)
            .overlay(alignment: .leading) { Rectangle().fill(Theme.orange).frame(width: 3) }
            .overlay(Rectangle().stroke(Theme.line, lineWidth: 1))
            .position(x: source.midX, y: cardMidY)
        }
    }
}

/// Real-time simulated Mac editor during offline gesture practice so every hold, pull,
/// backspace, cursor slide, clear, and cancel shows immediate visual cause-and-effect.
private struct PracticeMacPreviewCard: View {
    @EnvironmentObject private var onboarding: OnboardingCoordinator
    @EnvironmentObject private var session: SessionModel
    let source: CGRect
    let torus: CGRect
    let cancelArmed: Bool

    var body: some View {
        let _ = session.practiceCursor
        let _ = session.practiceSentCount
        let bottomBound = source.minY - 40
        let compact = (bottomBound - torus.midY) < 185
        let cardHeight: CGFloat = compact ? 56 : 68
        let cardMidY = bottomBound - cardHeight / 2
        VStack(alignment: .leading, spacing: compact ? 5 : 8) {
            HStack(spacing: 8) {
                HUDLabel(text: "MAC / CURSOR PREVIEW", color: Theme.orange)
                Spacer(minLength: 4)
                HUDLabel(text: stateBadge, color: stateBadgeHighlight ? Theme.orange : Theme.muted)
            }
            previewLine
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, compact ? 8 : 10)
        .frame(width: source.width, height: cardHeight, alignment: .topLeading)
        .background(Theme.panel)
        .overlay(alignment: .leading) { Rectangle().fill(Theme.orange).frame(width: 3) }
        .overlay(Rectangle().stroke(Theme.line, lineWidth: 1))
        .position(x: source.midX, y: cardMidY)
    }

    private var stateBadgeHighlight: Bool {
        onboarding.hintBanner != nil || session.phase == .listening || cancelArmed || session.practiceSentCount > 0
    }

    private var stateBadge: String {
        if onboarding.hintBanner != nil { return "TRY AGAIN" }
        if session.phase == .listening {
            if onboarding.action == .cancel { return cancelArmed ? "RELEASE TO CANCEL" : "SLIDE UP ↑" }
            return "LISTENING…"
        }
        if session.phase == .transcribing { return "POLISHING…" }
        switch onboarding.action {
        case .hold: return "STEP 01 / 03"
        case .release: return "STEP 02 / 03"
        case .send: return session.practiceSentCount > 0 ? "SENT ↵" : "STEP 03 / 03 · READY"
        case .delete: return "OPTIONAL 01 / 04 · ⌫"
        case .cursor: return "OPTIONAL 02 / 04 · ↔"
        case .clear: return session.transcript.isEmpty ? "CLEARED" : "OPTIONAL 03 / 04"
        case .cancel: return "OPTIONAL 04 / 04"
        case .more: return "DONE"
        }
    }

    @ViewBuilder
    private var previewLine: some View {
        if let banner = onboarding.hintBanner {
            Text(banner)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Theme.orange)
                .lineLimit(2)
        } else if session.phase == .listening {
            if onboarding.action == .cancel && cancelArmed {
                Text(L10n.text("Cancel zone reached — release now to discard"))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.orange)
                    .lineLimit(1)
            } else {
                cursorLine(prefix: session.liveTranscript, suffix: "")
            }
        } else if session.phase == .transcribing {
            cursorLine(prefix: session.liveTranscript, suffix: "")
        } else if session.phase == .result {
            let text = session.transcript
            let idx = text.index(text.startIndex, offsetBy: min(session.practiceCursor, text.count))
            cursorLine(prefix: String(text[..<idx]), suffix: String(text[idx...]))
        } else if onboarding.action == .clear && session.transcript.isEmpty {
            Text(L10n.text("Simulated Mac input cleared"))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.orange)
                .lineLimit(1)
        } else if onboarding.action == .cancel {
            placeholderLine(L10n.text("Hold the orange bar below, then slide up to cancel"))
        } else {
            placeholderLine(L10n.text("Hold the orange bar below to watch live typing here…"))
        }
    }

    private func cursorLine(prefix: String, suffix: String) -> some View {
        (Text(prefix).foregroundColor(Theme.ivory)
            + Text("│").foregroundColor(Theme.orange).bold()
            + Text(suffix).foregroundColor(Theme.ivory))
            .font(.system(size: 14.5, weight: .medium))
            .lineLimit(1)
    }

    private func placeholderLine(_ hint: String) -> some View {
        (Text("│ ").foregroundColor(Theme.orange).bold()
            + Text(hint).foregroundColor(Theme.muted))
            .font(.system(size: 12.5, weight: .regular))
            .lineLimit(1)
    }
}

/// Compact guidance strip shown on HomeView when not yet connected to a Mac.
struct DisconnectedGuideCard: View {
    let source: CGRect
    let onOpenGuide: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(L10n.text("Open VoxChord on Mac, then tap below to pair"))
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(Theme.ivory)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button {
                Haptics.shared.play(.tap)
                onOpenGuide()
            } label: {
                Text(L10n.text("Gesture guide ›"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.orange)
                    .frame(minHeight: 42)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .frame(width: source.width, height: 44)
        .background(Theme.panel)
        .overlay(alignment: .leading) { Rectangle().fill(Theme.orange).frame(width: 3) }
        .overlay(Rectangle().stroke(Theme.line, lineWidth: 1))
        .position(x: source.midX, y: source.minY - 48)
    }
}

/// One-tap interactive gesture cheat sheet & practice launcher accessible from HomeView.
struct GestureGuideSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var onboarding: OnboardingCoordinator
    @State private var showDownload = false

    var body: some View {
        ZStack {
            Theme.ink.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .center, spacing: 12) {
                    PixelText(text: "GUIDE", cell: 2.3, color: Theme.ivory, tracking: 1.6)
                    Rectangle().fill(Theme.orange).frame(width: 4, height: 20)
                    Spacer()
                    Button {
                        Haptics.shared.play(.tap)
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Theme.muted)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(L10n.text("Close"))
                }
                Hairline()
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        VStack(alignment: .leading, spacing: 10) {
                            HUDLabel(text: "HOW VOXCHORD WORKS", color: Theme.orange)
                            Text(L10n.text("Your iPhone acts as a wireless push-to-talk mic and tactile string controller for your Mac. Spoken words type straight into whichever Mac input field has focus—or into VoxChord's own window when trying it out."))
                                .font(.system(size: 13))
                                .lineSpacing(3)
                                .foregroundStyle(Theme.ivory)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.panel)
                        .overlay(Rectangle().stroke(Theme.line, lineWidth: 1))

                        VStack(alignment: .leading, spacing: 0) {
                            HUDLabel(text: "6 CORE GESTURES", color: Theme.orange)
                                .padding(.bottom, 10)
                            guideItem(symbol: .microphone, zone: L10n.text("Bottom orange bar · Hold"),
                                      effect: L10n.text("Hold to speak, release to transcribe and type on Mac"))
                            guideItem(symbol: .cancel, zone: L10n.text("Bottom orange bar · Hold + Slide up"),
                                      effect: L10n.text("Cancel the current recording before sending"))
                            guideItem(symbol: .up, rotate: 180, zone: L10n.text("Center string · Pull down + Release"),
                                      effect: L10n.text("Press Return (↵) on Mac to send your message"))
                            guideItem(symbol: .up, zone: L10n.text("Center string · Pull up / Hold"),
                                      effect: L10n.text("Backspace on Mac · Hold up for ratchet repeat-delete"))
                            guideItem(symbol: .sideways, zone: L10n.text("Center string · Slide left / right"),
                                      effect: L10n.text("Move the Mac text cursor character by character"))
                            guideItem(symbol: .clear, zone: L10n.text("Center string · Drag to top edge"),
                                      effect: L10n.text("Clear the current voice-typed text in the field"))
                        }

                        VStack(spacing: 10) {
                            Button {
                                Haptics.shared.play(.tap)
                                dismiss()
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                    onboarding.startPractice(replay: true)
                                }
                            } label: {
                                HStack {
                                    Text(L10n.text("Start 30-sec interactive gesture practice"))
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(Theme.orange)
                                    Spacer()
                                    HUDLabel(text: "PRACTICE ›", color: Theme.orange)
                                }
                                .padding(.horizontal, 14)
                                .frame(minHeight: 48)
                                .background(Theme.panel)
                                .overlay(Rectangle().stroke(Theme.orange.opacity(0.6), lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("guide.practice")

                            Button {
                                Haptics.shared.play(.tap)
                                showDownload = true
                            } label: {
                                HStack {
                                    Text(L10n.text("Get VoxChord for Mac / Send download link"))
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(Theme.ivory)
                                    Spacer()
                                    HUDLabel(text: "MAC ›", color: Theme.muted)
                                }
                                .padding(.horizontal, 14)
                                .frame(minHeight: 46)
                                .background(Theme.panel)
                                .overlay(Rectangle().stroke(Theme.line, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.bottom, 20)
                }
                .scrollIndicators(.hidden)
            }
            .padding(.horizontal, 24)
            .padding(.top, 22)
            .padding(.bottom, 18)
        }
        .modifier(PhosphorNativeGlass())
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.ink)
        .sheet(isPresented: $showDownload) { MacDownloadView() }
    }

    private func guideItem(symbol: PixelSymbol.Kind, rotate: Double = 0, zone: String, effect: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            PixelSymbol(kind: symbol, color: Theme.orange)
                .rotationEffect(.degrees(rotate))
                .frame(width: 14, height: 14)
                .padding(.top, 3)
            VStack(alignment: .leading, spacing: 4) {
                Text(zone)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.ivory)
                Text(effect)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 11)
        .overlay(alignment: .bottom) { Hairline() }
    }
}

private struct HUDTarget: View {
    @ObservedObject var store: SpectrumStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let target: CGRect
    var body: some View {
        Canvas { context, _ in
            let opacity = reduceMotion ? 1 : 0.8 + 0.2 * sin(CACurrentMediaTime() * 2 * .pi / 1.6)
            var brackets = Path()
            for (x, y, dx, dy) in [(target.minX, target.minY, 1.0, 1.0),
                                   (target.maxX, target.minY, -1.0, 1.0),
                                   (target.minX, target.maxY, 1.0, -1.0),
                                   (target.maxX, target.maxY, -1.0, -1.0)] {
                brackets.move(to: CGPoint(x: x + dx * 10, y: y))
                brackets.addLine(to: CGPoint(x: x, y: y))
                brackets.addLine(to: CGPoint(x: x, y: y + dy * 10))
            }
            context.stroke(brackets, with: .color(Theme.ivory.opacity(opacity)), lineWidth: 0.9)
        }
    }
}

private struct CoachTouch: View {
    let action: OnboardingCoordinator.Action
    let source: CGRect
    let torus: CGRect
    let reduceMotion: Bool
    @State private var moved = false
    @State private var visible = false
    @State private var pulsing = false

    private var start: CGPoint {
        if action == .hold { return CGPoint(x: min(source.maxX - 76, source.midX + 54), y: source.midY) }
        return action.bar ? CGPoint(x: source.midX, y: source.midY) : CGPoint(x: torus.midX, y: torus.midY)
    }
    private var delta: CGSize {
        switch action {
        case .send: return CGSize(width: 0, height: 92)
        case .delete: return CGSize(width: 0, height: -76)
        case .cursor: return CGSize(width: 88, height: 0)
        case .clear: return CGSize(width: 0, height: 84 - torus.midY)
        case .cancel: return CGSize(width: 0, height: -86)
        default: return .zero
        }
    }
    private var calloutText: String? {
        switch action {
        case .send: return L10n.text("↓ Pull string down & release = Return")
        case .delete: return L10n.text("↑ Pull string up = Delete (hold to repeat)")
        case .cursor: return L10n.text("← Slide string sideways = Move cursor →")
        case .clear: return L10n.text("⇈ Drag all the way to top = Clear all")
        case .cancel: return L10n.text("↑ Hold bar & slide up = Cancel")
        default: return nil
        }
    }
    private var calloutPosition: CGPoint {
        switch action {
        case .send, .cursor:
            return CGPoint(x: torus.midX, y: max(torus.minY + 18, torus.midY - 58))
        case .delete, .clear:
            return CGPoint(x: torus.midX, y: min(torus.maxY - 18, torus.midY + 58))
        default:
            return CGPoint(x: torus.midX, y: torus.midY)
        }
    }

    var body: some View {
        ZStack {
            if let calloutText {
                Text(calloutText)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.ivory)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(Theme.ink.opacity(0.92))
                    .overlay(Rectangle().stroke(Theme.orange.opacity(0.55), lineWidth: 1))
                    .position(calloutPosition)
            }

            if action == .release {
                EmptyView()
            } else if reduceMotion {
                if action == .hold {
                    reticle.position(start)
                } else {
                    PixelSymbol(kind: action == .cursor ? .sideways : .up, color: Theme.ivory)
                        .rotationEffect(.degrees(action == .send ? 180 : 0)).frame(width: 11, height: 11)
                        .position(x: start.x + 48, y: start.y)
                }
            } else if action == .hold {
                reticle
                    .scaleEffect(pulsing ? 0.86 : 1.15)
                    .opacity(pulsing ? 0.96 : 0.45)
                    .position(start)
            } else {
                Canvas { context, _ in
                    let end = CGPoint(x: start.x + delta.width, y: start.y + delta.height)
                    var guide = Path()
                    guide.move(to: start)
                    guide.addLine(to: end)
                    context.stroke(guide, with: .color(Theme.ivory.opacity(0.42)),
                                   style: StrokeStyle(lineWidth: 1.2, dash: [4, 4]))

                    context.fill(Path(CGRect(x: start.x - 2.5, y: start.y - 2.5, width: 5, height: 5)),
                                 with: .color(Theme.orange.opacity(0.85)))

                    let angle = atan2(delta.height, delta.width)
                    let wing: CGFloat = 7
                    var arrow = Path()
                    arrow.move(to: CGPoint(x: end.x - wing * cos(angle - .pi / 6),
                                           y: end.y - wing * sin(angle - .pi / 6)))
                    arrow.addLine(to: end)
                    arrow.addLine(to: CGPoint(x: end.x - wing * cos(angle + .pi / 6),
                                              y: end.y - wing * sin(angle + .pi / 6)))
                    context.stroke(arrow, with: .color(Theme.orange), lineWidth: 1.5)
                }
                .opacity(visible ? 1 : 0)

                reticle
                    .position(x: start.x + (moved ? delta.width : 0), y: start.y + (moved ? delta.height : 0))
                    .opacity(visible ? 1 : 0)
            }
        }
        .task(id: action) {
            moved = false; visible = false; pulsing = false
            guard !reduceMotion, action != .release else { return }
            if action == .hold {
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                    pulsing = true
                }
                return
            }
            while !Task.isCancelled {
                moved = false
                withAnimation(.easeOut(duration: 0.2)) { visible = true }
                try? await Task.sleep(for: .milliseconds(220))
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: 0.85)) { moved = true }
                try? await Task.sleep(for: .milliseconds(1050))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.25)) { visible = false }
                try? await Task.sleep(for: .milliseconds(600))
            }
        }
    }

    private var reticle: some View {
        ZStack {
            Circle().fill(Theme.ivory.opacity(0.10)).frame(width: 24, height: 24)
            Circle().stroke(Theme.ivory.opacity(0.92), lineWidth: 1.3).frame(width: 16, height: 16)
            Rectangle().fill(Theme.ivory).frame(width: 4.5, height: 4.5)
        }
    }
}

struct GuideSettingsSection: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var onboarding: OnboardingCoordinator
    @State private var download = false
    @State private var cheatSheet = false
    var onPresentationChanged: (Bool) -> Void = { _ in }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            GuideTitle(text: "GUIDE", cell: 1.6).accessibilityLabel(L10n.text("How to use VoxChord"))
            Button(L10n.text("Open gesture cheat sheet")) { cheatSheet = true }
                .frame(minHeight: 44).contentShape(Rectangle())
            Button(L10n.text("Practice gestures again")) {
                dismiss()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { onboarding.startPractice(replay: true) }
            }.frame(minHeight: 44).contentShape(Rectangle())
            Button(L10n.text("Get the Mac app")) { download = true }.frame(minHeight: 44).contentShape(Rectangle())
        }
        .onChange(of: download) { _, value in onPresentationChanged(value || cheatSheet) }
        .onChange(of: cheatSheet) { _, value in onPresentationChanged(value || download) }
        .sheet(isPresented: $download) { MacDownloadView() }
        .sheet(isPresented: $cheatSheet) { GestureGuideSheet().environmentObject(onboarding) }
    }
}
