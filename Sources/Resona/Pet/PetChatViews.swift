import AppKit
import Combine
import QuartzCore
import SwiftUI

/// Chat panel: key-capable (typing) but never main, and
/// nonactivating so opening it does not pull Resona in front
/// of the window being discussed. Overrides `constrainFrameRect`
/// like Tako's `SideWindow` so AppKit never pushes an attached
/// side drawer down away from the menu bar / target window top.
final class PetChatPanel: NSPanel {
    var onBecameKeyOrClicked: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    override func becomeKey() {
        super.becomeKey()
        onBecameKeyOrClicked?()
    }

    override func sendEvent(_ event: NSEvent) {
        super.sendEvent(event)
        if event.type == .leftMouseDown {
            onBecameKeyOrClicked?()
        }
    }
}

/// Border/pet/aux floating panel subclass (`Tako SideWindow` / `BorderWindow` parity):
/// bypasses macOS menu-bar/screen-edge clamping so the pet seated at the top of
/// an edge-hugging window stays flush in its header seat instead of sliding down
/// into the content stream.
final class PetUnconstrainedPanel: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

/// Clean macOS adaptive paper palette (Tako `side.html` 1:1):
/// crisp `#FBFBFA` / `#1B1C20` paper surface fused cleanly to adjacent windows
/// in attached mode and a rounded desktop card when floating.
private struct PetChatPalette {
    let paper: Color
    let primaryText: Color
    let secondaryText: Color
    let placeholder: Color
    let userBubble: Color
    let userText: Color
    let inputFill: Color
    let inputBorder: Color
    let divider: Color
    let chipFill: Color
    let accentText: Color
    let cardBorder: Color
    let sendFill: Color
    let sendFg: Color
    let disabledFill: Color
    let disabledFg: Color
    let gripFill: Color

    init(_ scheme: ColorScheme) {
        if scheme == .dark {
            paper = Color(red: 0.106, green: 0.110, blue: 0.125)
            primaryText = Color(white: 0.93)
            secondaryText = Color(white: 0.60)
            placeholder = Color(white: 0.46)
            userBubble = Color(red: 0.21, green: 0.22, blue: 0.265)
            userText = .white
            inputFill = Color(red: 0.145, green: 0.15, blue: 0.175)
            inputBorder = Color.white.opacity(0.13)
            divider = Color.white.opacity(0.09)
            chipFill = Color.white.opacity(0.065)
            accentText = Color(red: 0.56, green: 0.80, blue: 1.0)
            cardBorder = Color.white.opacity(0.12)
            sendFill = Color(white: 0.92)
            sendFg = Color(red: 0.10, green: 0.105, blue: 0.12)
            disabledFill = Color.white.opacity(0.12)
            disabledFg = Color.white.opacity(0.34)
            gripFill = Color.white.opacity(0.20)
        } else {
            paper = Color(red: 0.984, green: 0.984, blue: 0.980)
            primaryText = Color(red: 0.086, green: 0.086, blue: 0.094)
            secondaryText = Color(red: 0.44, green: 0.44, blue: 0.47)
            placeholder = Color(red: 0.58, green: 0.58, blue: 0.61)
            userBubble = Color(red: 0.11, green: 0.115, blue: 0.135)
            userText = .white
            inputFill = .white
            inputBorder = Color.black.opacity(0.11)
            divider = Color.black.opacity(0.08)
            chipFill = Color.black.opacity(0.045)
            accentText = Color(red: 0.24, green: 0.20, blue: 0.78)
            cardBorder = Color.black.opacity(0.12)
            sendFill = Color(red: 0.11, green: 0.115, blue: 0.135)
            sendFg = .white
            disabledFill = Color.black.opacity(0.12)
            disabledFg = Color.black.opacity(0.32)
            gripFill = Color.black.opacity(0.16)
        }
    }
}

struct PetChatContainerView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var intelligence: IntelligenceStore
    @EnvironmentObject var videoWatch: VideoWatchCoordinator
    @EnvironmentObject var desktopAutomation: DesktopAutomationEngine
    @ObservedObject var controller: OctopusPetController
    @ObservedObject var settings: AppSettings
    @ObservedObject var perception: PerceptionStore
    @ObservedObject var voice: PetVoiceStore

    @Environment(\.colorScheme) private var colorScheme
    @State private var draft = ""
    @State private var copiedID: UUID?
    @State private var filledID: UUID?
    @State private var expandedTraceIDs: Set<UUID> = []

    private var pal: PetChatPalette { PetChatPalette(colorScheme) }

    private var l: L10n { settings.l10n }
    private var running: Bool {
        intelligence.state(for: .petChat).isRunning || desktopAutomation.isRunning
    }
    private var canSend: Bool {
        !running
            && !draft.trimmingCharacters(
                in: .whitespacesAndNewlines).isEmpty
    }
    /// Screen text would actually go out with the next question:
    /// gate on, not paused, fresh frame of the attached window
    /// (mirrors AppState.askPetAboutAttachedWindow).
    private var contextLive: Bool {
        settings.screenTextToLLMEnabled
            && !perception.watchingPaused
            && perception.attached != nil
            && perception.latestScreenEntry.map {
                $0.appName == perception.attached?.appName
                    && Date().timeIntervalSince($0.capturedAt) < 120
            } == true
    }
    private var statusText: String {
        guard let attached = perception.attached else {
            return l.t("askPet.detached")
        }
        if perception.watchingPaused {
            return l.tf("attach.pausedWatching",
                        attached.sourceLabel)
        }
        return l.tf("attach.watching", attached.sourceLabel)
    }

    private var cardShape: UnevenRoundedRectangle {
        let attached = perception.isAttached
        return UnevenRoundedRectangle(
            topLeadingRadius: attached ? 0 : 12,
            bottomLeadingRadius: attached ? 0 : 12,
            bottomTrailingRadius: 12,
            topTrailingRadius: 12,
            style: .continuous
        )
    }

    var body: some View {
        ZStack(alignment: .leading) {
            VStack(spacing: 0) {
                header
                Rectangle().fill(pal.divider).frame(height: 1)
                if showsVideoWatchBar {
                    videoWatchBar
                    Rectangle().fill(pal.divider).frame(height: 1)
                }
                if desktopAutomation.isRunning || desktopAutomation.pendingConfirmation != nil {
                    desktopAutomationBar
                    Rectangle().fill(pal.divider).frame(height: 1)
                }
                messageStream
                if voice.continuousVoiceMode {
                    Rectangle().fill(pal.divider).frame(height: 1)
                    continuousVoiceBanner
                }
                inputBar
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(pal.paper)
            .clipShape(cardShape)
            .overlay(cardShape.stroke(pal.cardBorder, lineWidth: 1))

            if perception.isAttached && controller.chatUserOffset == nil {
                ZStack {
                    PetChatLeftEdgeGrip(controller: controller)
                    Capsule(style: .continuous)
                        .fill(pal.gripFill)
                        .frame(width: 3, height: 36)
                        .allowsHitTesting(false)
                }
                .frame(width: 10)
                .frame(maxHeight: .infinity)
            }
        }
        .scaleEffect(
            controller.chatCardRevealed ? 1.0 : 0.06,
            anchor: UnitPoint(x: 0.08, y: 0.05)
        )
        .opacity(controller.chatCardRevealed ? 1.0 : 0.0)
        .onExitCommand {
            if !desktopAutomation.isRunning {
                controller.closeChat()
            }
        }
        .environment(\.openURL, OpenURLAction { url in
            guard let link = TimestampCitationPolicy.parseDeepLink(url) else {
                return .systemAction
            }
            if case .recording = link {
                appState.pet.openMainWindow()
            }
            appState.handleResonaDeepLink(link)
            return .handled
        })
    }

    private var header: some View {
        let isExt = settings.agentExecutionMode == AgentExecutionMode.externalAgent.rawValue
        return HStack(alignment: .center, spacing: 4) {
            if controller.petChatSeated {
                // Leading slot reserved strictly for the live corner-seated octopus (`Tako 58pt`).
                Spacer().frame(width: CGFloat(PetDesktopChatPlacement.headerLeadingReserve - 10))
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(perception.attached?.sourceLabel ?? l.tf("askPet.title", voice.petName))
                    .font(Theme.TypeScale.uiControlSemibold)
                    .foregroundStyle(pal.primaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                HStack(spacing: 4) {
                    Circle()
                        .fill(contextLive
                              ? Color(red: 0.05, green: 0.72, blue: 0.56)
                              : pal.placeholder)
                        .frame(width: 6, height: 6)
                    Text(statusText)
                        .font(Theme.TypeScale.metaCaptionMedium)
                        .foregroundStyle(pal.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(minWidth: 40, maxWidth: .infinity, alignment: .leading)

            // Fixed 26x26 flat square icon controls (`Tako side.html .ib`) — never compress when narrow.
            Menu {
                Button {
                    settings.agentExecutionMode = AgentExecutionMode.builtIn.rawValue
                } label: {
                    if !isExt {
                        Label(l.t("agent.pillBuiltIn"), systemImage: "checkmark")
                    } else {
                        Text(l.t("agent.pillBuiltIn"))
                    }
                }
                Button {
                    settings.agentExecutionMode = AgentExecutionMode.externalAgent.rawValue
                } label: {
                    if isExt {
                        Label(l.t("agent.pillExternal"), systemImage: "checkmark")
                    } else {
                        Text(l.t("agent.pillExternal"))
                    }
                }
            } label: {
                headerIconBox(
                    systemImage: isExt ? "terminal" : "cpu",
                    tint: isExt ? .orange : pal.secondaryText,
                    active: isExt
                )
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(l.t("agent.pillHelp"))

            Button {
                settings.petSpeechEnabled.toggle()
            } label: {
                headerIconBox(
                    systemImage: settings.petSpeechEnabled
                        ? "speaker.wave.2" : "speaker.slash",
                    tint: settings.petSpeechEnabled ? pal.accentText : pal.secondaryText,
                    active: false
                )
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help(l.t(settings.petSpeechEnabled
                      ? "askPet.speechOn" : "askPet.speechOff"))

            if !controller.petChatSeated {
                Button {
                    controller.recallPetToChatSeat()
                } label: {
                    headerIconBox(
                        systemImage: "arrow.down.to.line.compact",
                        tint: pal.accentText,
                        active: false
                    )
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help(l.t("askPet.recallPet"))
            }

            if perception.isAttached && controller.chatUserOffset != nil {
                Button {
                    controller.resetChatOffset()
                } label: {
                    headerIconBox(
                        systemImage: "pin.fill",
                        tint: pal.accentText,
                        active: false
                    )
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help(l.t("askPet.snapBack"))
            }

            if !intelligence.petChatMessages.isEmpty {
                Button {
                    intelligence.clearPetChat()
                    copiedID = nil
                } label: {
                    headerIconBox(
                        systemImage: "trash",
                        tint: pal.secondaryText,
                        active: false
                    )
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help(l.t("askPet.clear"))
            }

            Button {
                controller.closeChat()
            } label: {
                headerIconBox(
                    systemImage: "xmark",
                    tint: pal.secondaryText,
                    active: false,
                    weight: .bold
                )
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help(l.t("askPet.close"))
        }
        .padding(.horizontal, 10)
        .frame(height: CGFloat(PetDesktopChatPlacement.headerBarHeight))
        .background(PetChatHeaderDragArea(controller: controller))
    }

    private func headerIconBox(
        systemImage: String,
        tint: Color,
        active: Bool,
        weight: Font.Weight = .medium
    ) -> some View {
        Image(systemName: systemImage)
            .font(.system(size: 12, weight: weight))
            .foregroundStyle(tint)
            .frame(width: 26, height: 26)
            .background(
                active ? Color.orange.opacity(0.12) : pal.chipFill,
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
    }

    private var messageStream: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(spacing: 10) {
                    if intelligence.petChatMessages.isEmpty && !running {
                        emptyState
                    }
                    ForEach(intelligence.petChatMessages) { message in
                        bubble(message).id(message.id)
                    }
                    if running && !intelligence.livePetChatSteps.isEmpty {
                        liveExecutionTraceCard
                            .id("pet-chat-live-trace")
                    }
                    if let streaming = intelligence.streamingPetChatAnswer,
                       !streaming.isEmpty,
                       running {
                        streamingBubble(streaming)
                            .id("pet-chat-streaming")
                    } else if running && intelligence.livePetChatSteps.isEmpty {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text(desktopAutomation.statusLine
                                 ?? intelligence.agentHub.activeToolStatus
                                 ?? l.t("askPet.thinking"))
                                .font(Theme.TypeScale.toolbarAction)
                                .foregroundStyle(pal.secondaryText)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(pal.chipFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .id("pet-chat-thinking")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            .onChange(of: intelligence.petChatMessages.count) {
                scrollToBottom(proxy)
            }
            .onChange(of: intelligence.streamingPetChatAnswer) {
                scrollToBottom(proxy)
            }
            .onChange(of: intelligence.livePetChatSteps.count) {
                scrollToBottom(proxy)
            }
            .onChange(of: running) {
                scrollToBottom(proxy)
            }
            .onAppear { scrollToBottom(proxy) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        DispatchQueue.main.async {
            withAnimation(.easeOut(duration: 0.2)) {
                if running,
                   let streaming = intelligence.streamingPetChatAnswer,
                   !streaming.isEmpty {
                    proxy.scrollTo("pet-chat-streaming", anchor: .bottom)
                } else if running && !intelligence.livePetChatSteps.isEmpty {
                    proxy.scrollTo("pet-chat-live-trace", anchor: .bottom)
                } else if running {
                    proxy.scrollTo("pet-chat-thinking", anchor: .bottom)
                } else if let last = intelligence.petChatMessages.last {
                    proxy.scrollTo(last.id, anchor: .bottom)
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(l.t("askPet.emptyTitle"))
                .font(Theme.TypeScale.listTitleSemibold)
                .foregroundStyle(pal.primaryText)
                .padding(.horizontal, 2)
            VStack(spacing: 6) {
                quickStarterRow(
                    icon: "doc.text.magnifyingglass",
                    text: l.t("askPet.example1"),
                    sendImmediately: true
                )
                quickStarterRow(
                    icon: "text.bubble",
                    text: l.t("askPet.example2"),
                    sendImmediately: true
                )
                quickStarterRow(
                    icon: "cursorarrow.click.2",
                    text: l.t("askPet.example3"),
                    sendImmediately: false
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 56)
    }

    private func quickStarterRow(icon: String, text: String, sendImmediately: Bool) -> some View {
        Button {
            if sendImmediately && !running {
                draft = text
                send()
            } else {
                draft = text
                controller.focusChatInput()
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(Theme.TypeScale.toolbarAction)
                    .foregroundStyle(pal.accentText)
                    .frame(width: 18)
                Text(text)
                    .font(Theme.TypeScale.uiControlMedium)
                    .foregroundStyle(pal.primaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Image(systemName: sendImmediately ? "arrow.up.circle" : "pencil")
                    .font(Theme.TypeScale.metaCaption)
                    .foregroundStyle(pal.placeholder)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(pal.chipFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(pal.divider, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private var liveExecutionTraceCard: some View {
        let steps = intelligence.livePetChatSteps
        let startedAt = intelligence.petChatRunStartedAt ?? Date()
        return VStack(alignment: .leading, spacing: 6) {
            TimelineView(.periodic(from: startedAt, by: 0.1)) { context in
                let elapsed = max(0, context.date.timeIntervalSince(startedAt))
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                    Text(l.t("askPet.traceRunning"))
                        .font(Theme.TypeScale.toolbarActionSemibold)
                        .foregroundStyle(pal.primaryText)
                    Text("·")
                        .foregroundStyle(pal.placeholder)
                    Text(l.tf("askPet.traceStepsCount", steps.count))
                        .font(Theme.TypeScale.metaCaptionMedium)
                        .foregroundStyle(pal.secondaryText)
                    Spacer(minLength: 4)
                    Text(String(format: "%.1fs", elapsed))
                        .font(Theme.TypeScale.metaMono)
                        .foregroundStyle(pal.secondaryText)
                }
            }
            Rectangle().fill(pal.divider).frame(height: 1)
            stepTimelineRows(steps: steps)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(pal.chipFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(pal.divider, lineWidth: 1)
        )
    }

    private func completedTraceBlock(for message: PetChatMessage) -> some View {
        let expanded = expandedTraceIDs.contains(message.id)
        let steps = message.steps
        let durationLabel: String = {
            if let ms = message.durationMs, ms > 0 {
                if ms < 1000 { return "\(ms)ms" }
                return String(format: "%.1fs", Double(ms) / 1000.0)
            }
            return ""
        }()
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    if expanded {
                        expandedTraceIDs.remove(message.id)
                    } else {
                        expandedTraceIDs.insert(message.id)
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "point.3.connected.trianglepath.dotted")
                        .font(Theme.TypeScale.toolbarActionSemibold)
                        .foregroundStyle(pal.accentText)
                    Text(l.t("askPet.traceTitle"))
                        .font(Theme.TypeScale.toolbarActionSemibold)
                        .foregroundStyle(pal.primaryText)
                    Text("·")
                        .foregroundStyle(pal.placeholder)
                    Text(l.tf("askPet.traceStepsCount", steps.count))
                        .font(Theme.TypeScale.metaCaptionMedium)
                        .foregroundStyle(pal.secondaryText)
                    if !durationLabel.isEmpty {
                        Text("· \(durationLabel)")
                            .font(Theme.TypeScale.metaMono)
                            .foregroundStyle(pal.placeholder)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(Theme.TypeScale.microBadge)
                        .foregroundStyle(pal.secondaryText)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(pal.chipFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(pal.divider, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)

            if expanded {
                stepTimelineRows(steps: steps)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(pal.chipFill.opacity(0.65), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }

    private func stepTimelineRows(steps: [PetChatStep]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                HStack(alignment: .top, spacing: 7) {
                    VStack(spacing: 2) {
                        stepStatusIcon(step.status)
                            .frame(width: 12, height: 14)
                        if index < steps.count - 1 {
                            Rectangle()
                                .fill(pal.divider)
                                .frame(width: 1.5, height: 10)
                        }
                    }
                    Image(systemName: stepKindSymbol(step.kind))
                        .font(Theme.TypeScale.metaCaptionMedium)
                        .foregroundStyle(pal.secondaryText)
                        .frame(width: 14, height: 14)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(step.title)
                            .font(Theme.TypeScale.toolbarAction)
                            .foregroundStyle(step.status == .failed ? Color.orange : pal.primaryText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if let detail = step.detail, !detail.isEmpty {
                            Text(detail)
                                .font(Theme.TypeScale.metaCaption)
                                .foregroundStyle(pal.secondaryText)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    Spacer(minLength: 4)
                    if let fin = step.finishedAt {
                        let ms = max(0, Int((fin.timeIntervalSince(step.startedAt) * 1000).rounded()))
                        Text(ms < 1000 ? "\(ms)ms" : String(format: "%.1fs", Double(ms) / 1000.0))
                            .font(Theme.TypeScale.metaCaption.monospacedDigit())
                            .foregroundStyle(pal.placeholder)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func stepStatusIcon(_ status: PetChatStep.Status) -> some View {
        switch status {
        case .running:
            ProgressView()
                .controlSize(.mini)
                .scaleEffect(0.75)
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .font(Theme.TypeScale.metaCaption)
                .foregroundStyle(Color(red: 0.05, green: 0.72, blue: 0.56))
        case .failed:
            Image(systemName: "xmark.circle.fill")
                .font(Theme.TypeScale.metaCaption)
                .foregroundStyle(Color.orange)
        case .cancelled:
            Image(systemName: "minus.circle.fill")
                .font(Theme.TypeScale.metaCaption)
                .foregroundStyle(pal.placeholder)
        }
    }

    private func stepKindSymbol(_ kind: PetChatStep.Kind) -> String {
        switch kind {
        case .observe: return "eye"
        case .plan: return "sparkles"
        case .action: return "cursorarrow.click.2"
        case .tool: return "wrench.and.screwdriver"
        case .confirm: return "checkmark.shield"
        case .handoff: return "arrow.triangle.branch"
        case .video: return "play.rectangle"
        }
    }

    private func streamingBubble(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            RichMarkdownView(
                markdown: text,
                style: .compact(
                    primaryText: pal.primaryText,
                    secondaryText: pal.secondaryText,
                    accent: pal.accentText,
                    surfaceTint: pal.chipFill,
                    hairline: pal.divider
                )
            )
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 5) {
                Circle()
                    .fill(pal.accentText)
                    .frame(width: 5, height: 5)
                Text(l.t("askPet.streamingLabel"))
                    .font(Theme.TypeScale.metaCaptionMedium)
                    .foregroundStyle(pal.placeholder)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func bubble(_ message: PetChatMessage) -> some View {
        switch message.role {
        case .user:
            HStack {
                Spacer(minLength: 42)
                Text(message.text)
                    .font(Theme.TypeScale.listRowRegular)
                    .lineSpacing(2.5)
                    .foregroundStyle(pal.userText)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        pal.userBubble,
                        in: UnevenRoundedRectangle(
                            topLeadingRadius: 12,
                            bottomLeadingRadius: 12,
                            bottomTrailingRadius: 3,
                            topTrailingRadius: 12,
                            style: .continuous
                        )
                    )
            }
        case .error:
            VStack(alignment: .leading, spacing: 6) {
                if !message.steps.isEmpty {
                    completedTraceBlock(for: message)
                }
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(Theme.TypeScale.toolbarActionSemibold)
                        .foregroundStyle(.orange)
                        .padding(.top, 2)
                    Text(message.text)
                        .font(Theme.TypeScale.listRowRegular)
                        .lineSpacing(2.5)
                        .foregroundStyle(pal.primaryText)
                        .textSelection(.enabled)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color.orange.opacity(0.12),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.orange.opacity(0.35), lineWidth: 1))
            }
        case .assistant:
            VStack(alignment: .leading, spacing: 6) {
                if !message.steps.isEmpty {
                    completedTraceBlock(for: message)
                }
                RichMarkdownView(
                    markdown: message.text,
                    style: .compact(
                        primaryText: pal.primaryText,
                        secondaryText: pal.secondaryText,
                        accent: pal.accentText,
                        surfaceTint: pal.chipFill,
                        hairline: pal.divider
                    )
                )
                .frame(maxWidth: .infinity, alignment: .leading)

                let isReadingThis = voice.isSpeaking && voice.speakingMessageID == message.id
                HStack(spacing: 14) {
                    Button {
                        copy(message)
                    } label: {
                        Label(
                            copiedID == message.id
                                ? l.t("reply.copied")
                                : l.t("reply.copy"),
                            systemImage: copiedID == message.id
                                ? "checkmark" : "doc.on.doc")
                            .font(Theme.TypeScale.toolbarAction)
                            .foregroundStyle(copiedID == message.id ? pal.accentText : pal.secondaryText)
                    }
                    .buttonStyle(.plain)

                    Button {
                        voice.toggleSpeakMessage(id: message.id, text: message.text)
                    } label: {
                        Label(
                            l.t(isReadingThis ? "askPet.stopReading" : "askPet.readAloud"),
                            systemImage: isReadingThis
                                ? "stop.circle.fill" : "speaker.wave.2")
                            .font(Theme.TypeScale.toolbarAction)
                            .foregroundStyle(isReadingThis ? Color.orange : pal.secondaryText)
                    }
                    .buttonStyle(.plain)

                    if perception.isAttached {
                        Button {
                            Task {
                                let outcome = await appState
                                    .fillReplyIntoAttachedWindow(message.text)
                                if outcome.succeeded {
                                    filledID = message.id
                                }
                            }
                        } label: {
                            Label(
                                filledID == message.id
                                    ? l.t("reply.filled")
                                    : l.t("reply.fillInput"),
                                systemImage: filledID == message.id
                                    ? "checkmark" : "square.and.pencil")
                                .font(Theme.TypeScale.toolbarAction)
                                .foregroundStyle(filledID == message.id ? pal.accentText : pal.secondaryText)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func copy(_ message: PetChatMessage) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(message.text, forType: .string)
        copiedID = message.id
    }

    private var continuousVoiceBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: voice.isCommandListening
                  ? "waveform"
                  : (voice.isSpeaking ? "speaker.wave.2.fill" : "ellipsis.bubble.fill"))
                .font(Theme.TypeScale.toolbarActionSemibold)
                .foregroundStyle(voice.isCommandListening ? Color.red : pal.accentText)
            Text(continuousBannerLabel)
                .font(Theme.TypeScale.toolbarAction)
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 4)
            if voice.isCommandListening && !voice.partialText.isEmpty {
                Text(voice.partialText)
                    .font(Theme.TypeScale.toolbarActionRegular)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Button {
                    let isWakeOnly = VoiceBargeInMode.from(settings.voiceBargeInMode) == .wakeOnly
                    settings.voiceBargeInMode = isWakeOnly
                        ? VoiceBargeInMode.auto.rawValue
                        : VoiceBargeInMode.wakeOnly.rawValue
                } label: {
                    let isWakeOnly = VoiceBargeInMode.from(settings.voiceBargeInMode) == .wakeOnly
                    Text(l.t(isWakeOnly ? "voice.bargeInWakeOnly" : "voice.bargeInAuto"))
                        .font(Theme.TypeScale.metaCaptionMedium)
                        .foregroundStyle(isWakeOnly ? .orange : pal.secondaryText)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(pal.chipFill, in: Capsule())
                }
                .buttonStyle(.plain)
                .help(l.t("voice.bargeInHint"))
            }
            Button(l.t("voice.continuousStop")) {
                voice.stopContinuousVoice(feedback: nil)
            }
            .buttonStyle(.plain)
            .font(Theme.TypeScale.toolbarActionSemibold)
            .foregroundStyle(pal.accentText)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(pal.chipFill, in: Capsule())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(pal.chipFill.opacity(0.65))
    }

    private var continuousBannerLabel: String {
        if voice.isCommandListening {
            return l.t("voice.continuousListening")
        }
        if voice.isSpeaking {
            let isWakeOnly = VoiceBargeInMode.from(settings.voiceBargeInMode) == .wakeOnly
                && settings.petWakeEnabled
            return l.t(isWakeOnly ? "voice.continuousWakeOnlyHint" : "voice.continuousBargeInHint")
        }
        if running {
            return l.t("voice.continuousThinking")
        }
        return l.t("voice.continuousWaiting")
    }

    @ViewBuilder
    private var desktopAutomationBar: some View {
        if let pending = desktopAutomation.pendingConfirmation {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.shield.fill")
                    .font(Theme.TypeScale.toolbarAction)
                    .foregroundStyle(.orange)
                Text(pending.message)
                    .font(Theme.TypeScale.toolbarAction)
                    .foregroundStyle(pal.primaryText)
                    .lineLimit(2)
                Spacer(minLength: 4)
                Button(l.t("desktop.cancelBtn")) {
                    desktopAutomation.resolveConfirmation(approved: false)
                }
                .buttonStyle(.plain)
                .font(Theme.TypeScale.metaCaptionMedium)
                .foregroundStyle(pal.secondaryText)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(pal.chipFill, in: Capsule())

                Button(l.t("desktop.confirmBtn")) {
                    desktopAutomation.resolveConfirmation(approved: true)
                }
                .buttonStyle(.plain)
                .font(Theme.TypeScale.metaCaptionSemibold)
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color.orange, in: Capsule())
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color.orange.opacity(0.10))
        } else if desktopAutomation.isRunning {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                VStack(alignment: .leading, spacing: 1) {
                    Text(desktopAutomation.statusLine ?? l.t("desktop.running"))
                        .font(Theme.TypeScale.toolbarActionSemibold)
                        .foregroundStyle(pal.primaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(l.t("desktop.escHint"))
                        .font(Theme.TypeScale.metaCaption)
                        .foregroundStyle(pal.secondaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Button {
                    desktopAutomation.cancelActiveTask(announce: true)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 9))
                        Text("Esc×2")
                            .font(Theme.TypeScale.microBadge)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.red.opacity(0.85), in: Capsule())
                }
                .buttonStyle(.plain)
                .help(l.t("desktop.escHint"))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(pal.chipFill.opacity(0.65))
        }
    }

    private var inputBar: some View {
        VStack(spacing: 4) {
            ZStack(alignment: .topLeading) {
                if draft.isEmpty {
                    Text(l.t("askPet.placeholder"))
                        .font(Theme.TypeScale.listRowRegular)
                        .foregroundStyle(pal.placeholder)
                        .lineLimit(2)
                        .padding(.leading, 5)
                        .padding(.top, 3)
                        .allowsHitTesting(false)
                }
                PetChatInputView(
                    text: $draft,
                    focusSeq: controller.chatFocusSeq,
                    onSend: send,
                    onEscape: { controller.closeChat() })
                    .frame(height: 44)
            }
            HStack(spacing: 4) {
                Button {
                    if voice.isCommandListening {
                        voice.cancelVoiceInput()
                    } else {
                        voice.beginVoiceInput()
                    }
                } label: {
                    Image(systemName: voice.isCommandListening
                          ? "waveform" : "mic.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(voice.isCommandListening
                                         ? Color.red : pal.secondaryText)
                        .frame(width: 26, height: 26)
                        .background(
                            voice.isCommandListening ? Color.red.opacity(0.10) : pal.chipFill,
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(l.tf("voice.talk", voice.petName))

                Button {
                    voice.toggleContinuousVoiceMode()
                } label: {
                    Image(systemName: voice.continuousVoiceMode
                          ? "waveform.circle.fill" : "waveform.circle")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(voice.continuousVoiceMode
                                         ? pal.accentText : pal.secondaryText)
                        .frame(width: 26, height: 26)
                        .background(
                            voice.continuousVoiceMode ? pal.accentText.opacity(0.12) : pal.chipFill,
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(l.t("voice.continuousToggle"))

                Spacer(minLength: 0)

                if running {
                    Button {
                        desktopAutomation.cancelActiveTask(announce: true)
                        intelligence.cancelTask(.petChat)
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 26, height: 26)
                            .background(
                                Color.orange,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help(l.t("askPet.stopReading"))
                } else {
                    Button(action: send) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(canSend ? pal.sendFg : pal.disabledFg)
                            .frame(width: 26, height: 26)
                            .background(
                                canSend ? pal.sendFill : pal.disabledFill,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                    .help(l.t("askPet.send"))
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 7)
        .background(pal.inputFill,
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(pal.inputBorder, lineWidth: 1))
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .padding(.top, 6)
    }

    private var showsVideoWatchBar: Bool {
        if videoWatch.isActive { return true }
        guard let att = perception.attached else { return false }
        return BrowserWatchTargetPolicy.isBrowserOrVideoHost(
            appName: att.appName, bundleID: att.bundleID)
    }

    private var videoWatchBar: some View {
        HStack(spacing: 8) {
            switch videoWatch.phase {
            case .watching:
                Circle()
                    .fill(Color.red)
                    .frame(width: 7, height: 7)
                VStack(alignment: .leading, spacing: 1) {
                    Text(l.tf("videoWatch.watchingStatus", videoWatch.keyframesCount))
                        .font(Theme.TypeScale.toolbarActionSemibold)
                        .foregroundStyle(pal.primaryText)
                        .lineLimit(1)
                    if let countdown = videoWatch.silenceCountdownSeconds {
                        Text(l.tf("videoWatch.countdown", countdown))
                            .font(Theme.TypeScale.metaCaptionMedium)
                            .foregroundStyle(.orange)
                    } else if let note = videoWatch.latestVisualNote, !note.isEmpty {
                        Text(note)
                            .font(Theme.TypeScale.metaCaption)
                            .foregroundStyle(pal.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                Spacer(minLength: 4)
                if videoWatch.silenceCountdownSeconds != nil {
                    Button(l.t("videoWatch.keepWatching")) {
                        videoWatch.dismissCountdown()
                    }
                    .buttonStyle(.plain)
                    .font(Theme.TypeScale.metaCaptionMedium)
                    .foregroundStyle(pal.secondaryText)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(pal.chipFill, in: Capsule())
                }
                Button {
                    Task { await videoWatch.stopAndAnalyze() }
                } label: {
                    Text(l.t("videoWatch.stopCTA"))
                        .font(Theme.TypeScale.metaCaptionSemibold)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.orange, in: Capsule())
                }
                .buttonStyle(.plain)

            case .analyzing:
                ProgressView()
                    .controlSize(.small)
                Text(l.t("videoWatch.statusAnalyzing"))
                    .font(Theme.TypeScale.toolbarAction)
                    .foregroundStyle(pal.secondaryText)
                    .lineLimit(1)
                Spacer(minLength: 0)

            default:
                Image(systemName: "play.rectangle.fill")
                    .font(Theme.TypeScale.toolbarActionRegular)
                    .foregroundStyle(pal.accentText)
                Text(l.t("videoWatch.startCTA"))
                    .font(Theme.TypeScale.toolbarAction)
                    .foregroundStyle(pal.primaryText)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button {
                    videoWatch.startVideoWatch(autoPlayIfSilent: true)
                } label: {
                    Image(systemName: "record.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(pal.sendFill, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(appState.session.isActive || appState.session.isFinalizing)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(pal.chipFill.opacity(0.5))
    }

    private func send() {
        let question = draft.trimmingCharacters(
            in: .whitespacesAndNewlines)
        guard !question.isEmpty, !running else { return }
        if perception.isAttached,
           !videoWatch.isActive,
           !appState.session.isActive,
           !appState.session.isFinalizing,
           BrowserWatchTargetPolicy.isWatchVideoIntent(question) {
            let key = appState.currentPetChatContextKey
            intelligence.appendPetChatUserMessage(question, contextKey: key)
            intelligence.appendPetChatAssistantMessage(l.t("videoWatch.chatAck"), contextKey: key)
            videoWatch.startVideoWatch(autoPlayIfSilent: true)
            draft = ""
            copiedID = nil
            controller.focusChatInput()
            return
        }
        // Only clear the draft once the turn is accepted; a
        // busy Copilot used to silently swallow the question
        // after the input had already been wiped.
        guard appState.askPetAboutAttachedWindow(question)
        else { return }
        draft = ""
        copiedID = nil
        controller.focusChatInput()
    }
}

/// Chat input: NSTextView so Return sends, Shift+Return inserts
/// a newline, and Chinese IME composition keeps its Return
/// (candidate confirm never sends half-composed text).
private struct PetChatInputView: NSViewRepresentable {
    @Binding var text: String
    var focusSeq: Int
    var onSend: () -> Void
    var onEscape: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, onSend: onSend,
                    onEscape: onEscape)
    }

    func sizeThatFits(_ proposal: ProposedViewSize,
                      nsView: NSScrollView,
                      context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 240, height: 40)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        let textView = NSTextView()
        textView.delegate = context.coordinator
        textView.font = Theme.TypeScale.petInputNS
        textView.textColor = .labelColor
        textView.insertionPointColor =
            NSColor(red: 0.36, green: 0.32, blue: 0.95, alpha: 1)
        textView.drawsBackground = false
        textView.isRichText = false
        textView.allowsUndo = true
        textView.textContainerInset = NSSize(width: 2, height: 3)
        // Fixed geometry inside the fixed-size panel: a
        // vertically-resizable text view growing with typed
        // lines feeds SwiftUI/AppKit size negotiation (the
        // constraint-recursion crash family). The scroll
        // view scrolls; the text view never resizes.
        textView.frame = NSRect(x: 0, y: 0, width: 240, height: 40)
        textView.autoresizingMask = [.width, .height]
        textView.minSize = NSSize(width: 0, height: 40)
        textView.maxSize = NSSize(width: 10_000, height: 40)
        textView.isVerticallyResizable = false
        textView.isHorizontallyResizable = false
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.heightTracksTextView = true
        scroll.documentView = textView
        context.coordinator.textView = textView
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.onSend = onSend
        context.coordinator.onEscape = onEscape
        guard let textView = context.coordinator.textView else {
            return
        }
        // Never overwrite the text view while the user is
        // typing/composing: this view re-evaluates on every
        // pet tick (gaze/strand @Published), and writing the
        // binding back wiped IME marked text mid-composition
        // (Chinese input never landed) and could recurse
        // through textDidChange. External changes (send
        // clears the draft, example chips fill it) apply
        // only when not composing.
        if textView.string != text, !textView.hasMarkedText(),
           text.isEmpty
            || textView.string == context.coordinator.lastSyncedText
            || textView.window?.firstResponder !== textView {
            textView.string = text
        }
        context.coordinator.lastSyncedText = textView.string
        if context.coordinator.lastFocusSeq != focusSeq {
            context.coordinator.lastFocusSeq = focusSeq
            DispatchQueue.main.async {
                textView.window?.makeFirstResponder(textView)
            }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        @Binding var text: String
        var onSend: () -> Void
        var onEscape: () -> Void
        weak var textView: NSTextView?
        var lastFocusSeq = -1
        var lastSyncedText = ""

        init(text: Binding<String>, onSend: @escaping () -> Void,
             onEscape: @escaping () -> Void) {
            _text = text
            self.onSend = onSend
            self.onEscape = onEscape
        }

        func textDidChange(_ notification: Notification) {
            guard let textView else { return }
            lastSyncedText = textView.string
            if text != textView.string {
                text = textView.string
            }
        }

        func textView(_ textView: NSTextView,
                      doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector
                == #selector(NSResponder.cancelOperation(_:)) {
                onEscape()
                return true
            }
            guard commandSelector
                    == #selector(NSResponder.insertNewline(_:))
            else { return false }
            // IME composing: Return confirms the candidate.
            if textView.hasMarkedText() { return false }
            // Sync the binding from the text view first: the
            // draft may lag the final keystrokes.
            if text != textView.string {
                text = textView.string
            }
            if NSApp.currentEvent?.modifierFlags
                .contains(.shift) == true {
                textView.insertNewline(nil)
                return true
            }
            onSend()
            return true
        }
    }
}

/// Transparent header drag grip so dragging empty header space moves the
/// chat panel (and seated octopus synchronously) while leaving buttons clickable.
private struct PetChatHeaderDragArea: NSViewRepresentable {
    @ObservedObject var controller: OctopusPetController

    func makeNSView(context: Context) -> DragGripNSView {
        let view = DragGripNSView()
        view.controller = controller
        return view
    }

    func updateNSView(_ nsView: DragGripNSView, context: Context) {
        nsView.controller = controller
    }

    final class DragGripNSView: NSView {
        weak var controller: OctopusPetController?
        private var lastMouse: NSPoint = .zero

        override func mouseDown(with event: NSEvent) {
            lastMouse = NSEvent.mouseLocation
        }

        override func mouseDragged(with event: NSEvent) {
            guard controller?.appState?.perception.isAttached != true else { return }
            let current = NSEvent.mouseLocation
            let dx = current.x - lastMouse.x
            let dy = current.y - lastMouse.y
            lastMouse = current
            Task { @MainActor [weak controller] in
                controller?.dragChatBy(dx: Double(dx), dy: Double(dy))
            }
        }
    }
}

/// Left-seam horizontal drag grip for attached chat drawer width (keeps right scrollbar free).
private struct PetChatLeftEdgeGrip: NSViewRepresentable {
    @ObservedObject var controller: OctopusPetController

    func makeNSView(context: Context) -> LeftGripNSView {
        let view = LeftGripNSView()
        view.controller = controller
        return view
    }

    func updateNSView(_ nsView: LeftGripNSView, context: Context) {
        nsView.controller = controller
    }

    final class LeftGripNSView: NSView {
        weak var controller: OctopusPetController?
        private var lastMouseX: CGFloat = 0

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .resizeLeftRight)
        }

        override func mouseDown(with event: NSEvent) {
            lastMouseX = NSEvent.mouseLocation.x
        }

        override func mouseDragged(with event: NSEvent) {
            let currentX = NSEvent.mouseLocation.x
            let dx = currentX - lastMouseX
            lastMouseX = currentX
            Task { @MainActor [weak controller] in
                controller?.dragAttachedChatWidthBy(deltaWidth: Double(-dx))
            }
        }

        override func mouseUp(with event: NSEvent) {
            Task { @MainActor [weak controller] in
                controller?.finishAttachedChatWidthDrag()
            }
        }
    }
}
