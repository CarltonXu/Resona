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

/// Clean macOS adaptive paper palette (Tako `side.html` inspired):
/// crisp paper card fused cleanly to adjacent app windows in attached mode
/// and a full rounded desktop panel when detached.
private struct PetChatPalette {
    let cardTop: Color
    let cardBottom: Color
    let primaryText: Color
    let secondaryText: Color
    let placeholder: Color
    let assistantBubble: Color
    let assistantBorder: Color
    let inputFill: Color
    let inputBorder: Color
    let divider: Color
    let chipFill: Color
    let chipText: Color
    let accentText: Color
    let cardBorder: Color
    let disabledFill: Color

    init(_ scheme: ColorScheme) {
        if scheme == .dark {
            cardTop = Color(red: 0.11, green: 0.115, blue: 0.135)
            cardBottom = Color(red: 0.10, green: 0.105, blue: 0.125)
            primaryText = Color(white: 0.94)
            secondaryText = Color(white: 0.65)
            placeholder = Color(white: 0.50)
            assistantBubble = Color(red: 0.155, green: 0.16, blue: 0.19)
            assistantBorder = Color.white.opacity(0.08)
            inputFill = Color(red: 0.145, green: 0.15, blue: 0.18)
            inputBorder = Color.white.opacity(0.14)
            divider = Color.white.opacity(0.10)
            chipFill = Color(red: 0.17, green: 0.175, blue: 0.21)
            chipText = Color(red: 0.65, green: 0.85, blue: 1.0)
            accentText = Color(red: 0.55, green: 0.82, blue: 1.0)
            cardBorder = Color.white.opacity(0.12)
            disabledFill = Color(white: 0.30)
        } else {
            cardTop = Color(red: 0.985, green: 0.985, blue: 0.98)
            cardBottom = Color(red: 0.975, green: 0.975, blue: 0.97)
            primaryText = Color(red: 0.086, green: 0.086, blue: 0.09)
            secondaryText = Color(red: 0.46, green: 0.46, blue: 0.48)
            placeholder = Color(red: 0.56, green: 0.56, blue: 0.59)
            assistantBubble = Color(red: 0.945, green: 0.945, blue: 0.937)
            assistantBorder = Color(red: 0.89, green: 0.89, blue: 0.88)
            inputFill = .white
            inputBorder = Color(red: 0.86, green: 0.86, blue: 0.85)
            divider = Color(red: 0.90, green: 0.90, blue: 0.89)
            chipFill = Color(red: 0.945, green: 0.945, blue: 0.937)
            chipText = Color(red: 0.24, green: 0.20, blue: 0.78)
            accentText = Color(red: 0.24, green: 0.20, blue: 0.78)
            cardBorder = Color(red: 0.86, green: 0.86, blue: 0.85)
            disabledFill = Color(red: 0.78, green: 0.78, blue: 0.80)
        }
    }

    /// Indigo -> blue user bubble; white text stays readable
    /// across the whole gradient. Cyan lives in accents.
    var userGradient: LinearGradient {
        LinearGradient(
            colors: [Color(red: 0.31, green: 0.27, blue: 0.90),
                     Color(red: 0.15, green: 0.39, blue: 0.92)],
            startPoint: .topLeading, endPoint: .bottomTrailing)
    }
    var brandGradient: LinearGradient {
        LinearGradient(
            colors: [Color(red: 0.36, green: 0.32, blue: 0.95),
                     Color(red: 0.05, green: 0.65, blue: 0.80)],
            startPoint: .topLeading, endPoint: .bottomTrailing)
    }
    var cardGradient: LinearGradient {
        LinearGradient(colors: [cardTop, cardBottom],
                       startPoint: .top, endPoint: .bottom)
    }
}

struct PetChatContainerView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var intelligence: IntelligenceStore
    @ObservedObject var controller: OctopusPetController
    @ObservedObject var settings: AppSettings
    @ObservedObject var perception: PerceptionStore
    @ObservedObject var voice: PetVoiceStore

    @Environment(\.colorScheme) private var colorScheme
    @State private var draft = ""
    @State private var copiedID: UUID?
    @State private var filledID: UUID?

    private var pal: PetChatPalette { PetChatPalette(colorScheme) }

    private var l: L10n { settings.l10n }
    private var running: Bool {
        intelligence.state(for: .copilot).isRunning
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
        ZStack(alignment: .trailing) {
            VStack(spacing: 0) {
                header
                Rectangle().fill(pal.divider).frame(height: 1)
                messageStream
                if voice.continuousVoiceMode {
                    Rectangle().fill(pal.divider).frame(height: 1)
                    continuousVoiceBanner
                }
                Rectangle().fill(pal.divider).frame(height: 1)
                inputBar
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(pal.cardGradient)
            .clipShape(cardShape)
            .overlay(cardShape.stroke(pal.cardBorder, lineWidth: 1))

            if perception.isAttached {
                PetChatRightEdgeGrip(controller: controller)
                    .frame(width: 8)
                    .frame(maxHeight: .infinity)
            }
        }
        .scaleEffect(
            controller.chatCardRevealed ? 1.0 : 0.06,
            anchor: UnitPoint(x: 0.08, y: 0.05)
        )
        .opacity(controller.chatCardRevealed ? 1.0 : 0.0)
        .onExitCommand { controller.closeChat() }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 6) {
            if controller.petChatSeated {
                // Leading slot reserved strictly for the live corner-seated octopus (`Tako 54pt`).
                Spacer().frame(width: CGFloat(PetDesktopChatPlacement.headerLeadingReserve - 12))
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(perception.attached?.sourceLabel ?? l.tf("askPet.title", voice.petName))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(pal.primaryText)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Circle()
                        .fill(contextLive
                              ? Color(red: 0.05, green: 0.72, blue: 0.56)
                              : pal.placeholder)
                        .frame(width: 6, height: 6)
                    Text(statusText)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(pal.secondaryText)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            // Compact execution backend switcher (Built-in Hub vs External Local Agent)
            Button {
                let isExt = settings.agentExecutionMode == AgentExecutionMode.externalAgent.rawValue
                settings.agentExecutionMode = isExt
                    ? AgentExecutionMode.builtIn.rawValue
                    : AgentExecutionMode.externalAgent.rawValue
            } label: {
                let isExt = settings.agentExecutionMode == AgentExecutionMode.externalAgent.rawValue
                HStack(spacing: 4) {
                    Image(systemName: isExt ? "terminal.fill" : "cpu.fill")
                        .font(.system(size: 10, weight: .semibold))
                    Text(l.t(isExt ? "agent.pillExternal" : "agent.pillBuiltIn"))
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .foregroundStyle(isExt ? Color.orange : pal.accentText)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(pal.chipFill, in: Capsule())
                .overlay(Capsule().stroke(pal.divider, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .help(l.t("agent.pillHelp"))
            // Spoken-reply switch, synced with Settings
            // (settings.petSpeechEnabled): off = text only.
            // Turning it off mid-answer interrupts speech via
            // the settings sink in PetVoiceWiring.
            Button {
                settings.petSpeechEnabled.toggle()
            } label: {
                Image(systemName: settings.petSpeechEnabled
                      ? "speaker.wave.2.fill"
                      : "speaker.slash.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(settings.petSpeechEnabled
                                     ? pal.accentText
                                     : pal.secondaryText)
                    .frame(width: 26, height: 26)
                    .background(pal.chipFill, in: Circle())
                    .overlay(Circle().stroke(pal.divider,
                                             lineWidth: 1))
            }
            .buttonStyle(.plain)
            .help(l.t(settings.petSpeechEnabled
                      ? "askPet.speechOn" : "askPet.speechOff"))
            if !controller.petChatSeated {
                Button {
                    controller.recallPetToChatSeat()
                } label: {
                    Image(systemName: "arrow.down.to.line.compact")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(pal.accentText)
                        .frame(width: 24, height: 24)
                        .background(pal.chipFill, in: Circle())
                        .overlay(Circle().stroke(pal.divider,
                                                 lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help(l.t("askPet.recallPet"))
            }
            if perception.isAttached && controller.chatUserOffset != nil {
                Button {
                    controller.resetChatOffset()
                } label: {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(pal.accentText)
                        .frame(width: 26, height: 26)
                        .background(pal.chipFill, in: Circle())
                        .overlay(Circle().stroke(pal.divider,
                                                 lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help(l.t("askPet.snapBack"))
            }
            if !intelligence.petChatMessages.isEmpty {
                Button {
                    intelligence.clearPetChat()
                    copiedID = nil
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(pal.secondaryText)
                        .frame(width: 26, height: 26)
                        .background(pal.chipFill, in: Circle())
                        .overlay(Circle().stroke(pal.divider,
                                                 lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help(l.t("askPet.clear"))
            }
            Button {
                controller.closeChat()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(pal.secondaryText)
                    .frame(width: 26, height: 26)
                    .background(pal.chipFill, in: Circle())
                    .overlay(Circle().stroke(pal.divider,
                                             lineWidth: 1))
            }
            .buttonStyle(.plain)
            .help(l.t("askPet.close"))
        }
        .padding(.horizontal, 10)
        .frame(height: CGFloat(PetDesktopChatPlacement.headerBarHeight))
        .background(PetChatHeaderDragArea(controller: controller))
    }

    private var messageStream: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(spacing: 10) {
                    if intelligence.petChatMessages.isEmpty {
                        emptyState
                    }
                    ForEach(intelligence.petChatMessages) { message in
                        bubble(message).id(message.id)
                    }
                    if let streaming = intelligence.streamingPetChatAnswer,
                       !streaming.isEmpty {
                        bubble(PetChatMessage(role: .assistant, text: streaming))
                            .id("pet-chat-streaming")
                    } else if running {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text(intelligence.agentHub.activeToolStatus ?? l.t("askPet.thinking"))
                                .font(.caption.weight(.medium))
                                .foregroundStyle(pal.secondaryText)
                            Spacer(minLength: 0)
                        }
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
                if let streaming = intelligence.streamingPetChatAnswer,
                   !streaming.isEmpty {
                    proxy.scrollTo("pet-chat-streaming", anchor: .bottom)
                } else if running {
                    proxy.scrollTo("pet-chat-thinking",
                                   anchor: .bottom)
                } else if let last =
                    intelligence.petChatMessages.last {
                    proxy.scrollTo(last.id, anchor: .bottom)
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(pal.brandGradient, in: Circle())
            Text(l.t("askPet.emptyTitle"))
                .font(.callout.weight(.semibold))
                .foregroundStyle(pal.primaryText)
            HStack(spacing: 6) {
                exampleChip(l.t("askPet.example1"))
                exampleChip(l.t("askPet.example2"))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 72)
    }

    private func exampleChip(_ text: String) -> some View {
        Button {
            draft = text
            controller.focusChatInput()
        } label: {
            Text(text)
                .font(.caption.weight(.semibold))
                .foregroundStyle(pal.chipText)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(pal.chipFill, in: Capsule())
                .overlay(Capsule()
                    .stroke(pal.inputBorder, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func bubble(_ message: PetChatMessage) -> some View {
        switch message.role {
        case .user:
            HStack {
                Spacer(minLength: 36)
                Text(message.text)
                    .font(.callout)
                    .lineSpacing(2)
                    .foregroundStyle(.white)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(pal.userGradient,
                                in: RoundedRectangle(
                                    cornerRadius: 16,
                                    style: .continuous))
                    .shadow(color: Color(red: 0.31, green: 0.27,
                                         blue: 0.90).opacity(0.30),
                            radius: 6, y: 2)
            }
        case .assistant, .error:
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: message.role == .error
                      ? "exclamationmark.triangle.fill"
                      : "sparkles")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(
                        message.role == .error
                            ? AnyShapeStyle(Color.orange)
                            : AnyShapeStyle(pal.brandGradient),
                        in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Group {
                        if message.role == .error {
                            Text(message.text)
                                .font(.callout)
                                .lineSpacing(2)
                                .foregroundStyle(pal.primaryText)
                                .textSelection(.enabled)
                        } else {
                            RichMarkdownView(
                                markdown: message.text,
                                style: .compact(
                                    primaryText: pal.primaryText,
                                    secondaryText: pal.secondaryText,
                                    accent: pal.accentText,
                                    surfaceTint: pal.primaryText.opacity(0.06),
                                    hairline: pal.divider
                                )
                            )
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                        .background(
                            message.role == .error
                                ? Color.orange.opacity(0.16)
                                : pal.assistantBubble,
                            in: RoundedRectangle(
                                cornerRadius: 16,
                                style: .continuous))
                        .overlay(RoundedRectangle(
                            cornerRadius: 16, style: .continuous)
                            .stroke(message.role == .error
                                    ? Color.orange.opacity(0.55)
                                    : pal.assistantBorder,
                                    lineWidth: 1))
                    if message.role == .assistant {
                        let isReadingThis = voice.isSpeaking && voice.speakingMessageID == message.id
                        HStack(spacing: 12) {
                            Button {
                                copy(message)
                            } label: {
                                Label(
                                    copiedID == message.id
                                        ? l.t("reply.copied")
                                        : l.t("reply.copy"),
                                    systemImage: copiedID == message.id
                                        ? "checkmark" : "doc.on.doc")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(pal.accentText)
                            }
                            .buttonStyle(.plain)

                            Button {
                                voice.toggleSpeakMessage(id: message.id, text: message.text)
                            } label: {
                                Label(
                                    l.t(isReadingThis ? "askPet.stopReading" : "askPet.readAloud"),
                                    systemImage: isReadingThis
                                        ? "stop.circle.fill" : "speaker.wave.2")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(isReadingThis ? Color.orange : pal.accentText)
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
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(pal.accentText)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.leading, 4)
                    }
                }
                Spacer(minLength: 24)
            }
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
                .font(.caption.weight(.semibold))
                .foregroundStyle(voice.isCommandListening ? Color.red : pal.accentText)
            Text(continuousBannerLabel)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 4)
            if voice.isCommandListening && !voice.partialText.isEmpty {
                Text(voice.partialText)
                    .font(.caption)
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
                        .font(.caption2.weight(.medium))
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
            .font(.caption.weight(.semibold))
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
            return l.t(isWakeOnly ? "voice.continuousWakeOnlyHint" : "voice.continuousBargeInHint")
        }
        if running {
            return l.t("voice.continuousThinking")
        }
        return l.t("voice.continuousWaiting")
    }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            ZStack(alignment: .topLeading) {
                if draft.isEmpty {
                    Text(l.t("askPet.placeholder"))
                        .font(.callout)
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
                    .frame(height: 40)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(pal.inputFill,
                        in: RoundedRectangle(cornerRadius: 14,
                                             style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14,
                                      style: .continuous)
                .stroke(pal.inputBorder, lineWidth: 1.5))
            Button {
                if voice.isCommandListening {
                    voice.cancelVoiceInput()
                } else {
                    voice.beginVoiceInput()
                }
            } label: {
                Image(systemName: voice.isCommandListening
                      ? "waveform" : "mic.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(voice.isCommandListening
                                     ? Color.red : pal.accentText)
                    .frame(width: 34, height: 34)
                    .background(pal.chipFill, in: Circle())
                    .overlay(Circle()
                        .stroke(pal.inputBorder, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .help(l.tf("voice.talk", voice.petName))
            Button {
                voice.toggleContinuousVoiceMode()
            } label: {
                Image(systemName: voice.continuousVoiceMode
                      ? "waveform.circle.fill" : "waveform.circle")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(voice.continuousVoiceMode
                                     ? .white : pal.accentText)
                    .frame(width: 34, height: 34)
                    .background(
                        voice.continuousVoiceMode
                            ? AnyShapeStyle(pal.brandGradient)
                            : AnyShapeStyle(pal.chipFill),
                        in: Circle())
                    .overlay(Circle()
                        .stroke(pal.inputBorder, lineWidth: voice.continuousVoiceMode ? 0 : 1))
            }
            .buttonStyle(.plain)
            .help(l.t("voice.continuousToggle"))
            Button(action: send) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(
                        canSend
                            ? AnyShapeStyle(pal.brandGradient)
                            : AnyShapeStyle(pal.disabledFill),
                        in: Circle())
                    .shadow(color: canSend
                            ? Color(red: 0.36, green: 0.32,
                                    blue: 0.95).opacity(0.35)
                            : .clear,
                            radius: 6, y: 2)
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .help(l.t("askPet.send"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
    }

    private func send() {
        let question = draft.trimmingCharacters(
            in: .whitespacesAndNewlines)
        guard !question.isEmpty, !running else { return }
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
        textView.font = .systemFont(ofSize: 13)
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

/// Right-edge horizontal drag grip for attached chat drawer width (`Tako side.html #grip`).
private struct PetChatRightEdgeGrip: NSViewRepresentable {
    @ObservedObject var controller: OctopusPetController

    func makeNSView(context: Context) -> RightGripNSView {
        let view = RightGripNSView()
        view.controller = controller
        return view
    }

    func updateNSView(_ nsView: RightGripNSView, context: Context) {
        nsView.controller = controller
    }

    final class RightGripNSView: NSView {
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
                controller?.dragAttachedChatWidthBy(deltaX: Double(dx))
            }
        }
    }
}
