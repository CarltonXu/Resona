import AppKit
import Combine
import QuartzCore
import SwiftUI

/// Chat panel: key-capable (typing) but never main, and
/// nonactivating so opening it does not pull Resona in front
/// of the window being discussed.
final class PetChatPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// "问问它" chat panel content: a small chat window beside the
/// pet — message stream with Q&A bubbles, context status line
/// (what it is watching / whether screen text may go to the
/// model), copy on every answer, input at the bottom (Return
/// sends, Shift+Return newlines, IME composition respected).
/// Fixed card size from PetAuxContentSize.chatCard; appearance
/// follows the system via semantic colours/materials.
/// Suggestion only — nothing is filled into any app or sent.

/// Opaque brand palette for the ask-pet chat card. The old
/// regularMaterial + tertiary/subtleFill styling washed out to
/// grey over arbitrary windows and secondary text was hard to
/// read; every colour here is solid indigo/cyan-tinted with
/// checked contrast in both appearances.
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
            cardTop = Color(red: 0.13, green: 0.13, blue: 0.25)
            cardBottom = Color(red: 0.07, green: 0.07, blue: 0.16)
            primaryText = Color(red: 0.96, green: 0.96, blue: 1.0)
            secondaryText = Color(red: 0.78, green: 0.79, blue: 0.90)
            placeholder = Color(red: 0.68, green: 0.69, blue: 0.84)
            assistantBubble = Color(red: 0.18, green: 0.19, blue: 0.34)
            assistantBorder = Color(red: 0.35, green: 0.75, blue: 0.85)
                .opacity(0.45)
            inputFill = Color(red: 0.15, green: 0.15, blue: 0.29)
            inputBorder = Color(red: 0.45, green: 0.48, blue: 0.95)
                .opacity(0.65)
            divider = Color.white.opacity(0.16)
            chipFill = Color(red: 0.18, green: 0.19, blue: 0.34)
            chipText = Color(red: 0.65, green: 0.95, blue: 1.0)
            accentText = Color(red: 0.55, green: 0.90, blue: 1.0)
            cardBorder = Color(red: 0.35, green: 0.75, blue: 0.85)
                .opacity(0.40)
            disabledFill = Color(red: 0.30, green: 0.31, blue: 0.45)
        } else {
            cardTop = .white
            cardBottom = Color(red: 0.93, green: 0.94, blue: 1.0)
            primaryText = Color(red: 0.09, green: 0.09, blue: 0.20)
            secondaryText = Color(red: 0.27, green: 0.28, blue: 0.44)
            placeholder = Color(red: 0.40, green: 0.41, blue: 0.58)
            assistantBubble = .white
            assistantBorder = Color(red: 0.36, green: 0.32, blue: 0.95)
                .opacity(0.22)
            inputFill = .white
            inputBorder = Color(red: 0.36, green: 0.32, blue: 0.95)
                .opacity(0.45)
            divider = Color(red: 0.36, green: 0.32, blue: 0.95)
                .opacity(0.16)
            chipFill = .white
            chipText = Color(red: 0.24, green: 0.20, blue: 0.78)
            accentText = Color(red: 0.24, green: 0.20, blue: 0.78)
            cardBorder = Color(red: 0.36, green: 0.32, blue: 0.95)
                .opacity(0.35)
            disabledFill = Color(red: 0.72, green: 0.73, blue: 0.85)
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

    var body: some View {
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
        .frame(minWidth: CGFloat(PetDesktopChatPlacement.minSize.width),
               maxWidth: .infinity,
               minHeight: CGFloat(PetDesktopChatPlacement.minSize.height),
               maxHeight: .infinity)
        .background(pal.cardGradient,
                    in: RoundedRectangle(cornerRadius: 20,
                                         style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20,
                                  style: .continuous)
            .stroke(pal.cardBorder, lineWidth: 1))
        .shadow(color: Color(red: 0.10, green: 0.08, blue: 0.35)
                    .opacity(0.30),
                radius: 18, y: 6)
        .padding(CGFloat(PetAuxGeometry.shadowMargin))
        .onExitCommand { controller.closeChat() }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "bubble.left.and.text.bubble.right.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(pal.brandGradient, in: Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text(l.tf("askPet.title", voice.petName))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(pal.primaryText)
                HStack(spacing: 4) {
                    Circle()
                        .fill(contextLive
                              ? Color(red: 0.05, green: 0.75, blue: 0.80)
                              : pal.placeholder)
                        .frame(width: 7, height: 7)
                    Text(statusText)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(pal.secondaryText)
                        .lineLimit(1)
                }
                Text(l.t(contextLive ? "askPet.contextOn"
                         : "askPet.contextOff"))
                    .font(.caption)
                    .foregroundStyle(pal.secondaryText)
                    .lineLimit(2)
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
            if !perception.isAttached && !controller.petSeatedOnDesktopChat {
                Button {
                    controller.recallPetToChatSeat()
                } label: {
                    Image(systemName: "arrow.down.to.line.compact")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(pal.accentText)
                        .frame(width: 26, height: 26)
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
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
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
