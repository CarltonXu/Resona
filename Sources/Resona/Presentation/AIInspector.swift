import SwiftUI

/// Side-by-side right inspector panel hosting AI Insight and Recording Q&A
/// at full vertical height alongside the transcript.
struct AIInspectorPanel: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var session: SessionStore
    @EnvironmentObject var settings: AppSettings

    private var l: L10n { settings.l10n }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    tabPill(
                        title: l.t("insight.title"),
                        icon: "sparkles",
                        color: Theme.accent,
                        active: appState.insightExpanded
                    ) {
                        appState.insightExpanded = true
                        appState.qaExpanded = false
                    }
                    tabPill(
                        title: l.t("qa.title"),
                        icon: "questionmark.bubble.fill",
                        color: Theme.memoAccent,
                        active: !appState.insightExpanded && appState.qaExpanded
                    ) {
                        appState.insightExpanded = false
                        appState.qaExpanded = true
                    }
                }
                .padding(3)
                .background(Theme.subtleFill,
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(Theme.hairline, lineWidth: 1)
                )

                Spacer()

                Button {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                        appState.insightExpanded = false
                        appState.qaExpanded = false
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(Theme.TypeScale.toolbarActionSemibold)
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .background(Theme.subtleFill, in: Circle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider().opacity(0.6)

            if appState.insightExpanded {
                InsightCard()
            } else {
                QACard()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .cardStyle()
    }

    private func tabPill(
        title: String,
        icon: String,
        color: Color,
        active: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(active ? Theme.TypeScale.toolbarActionSemibold : Theme.TypeScale.toolbarAction)
                .foregroundStyle(active ? color : .secondary)
                .lineLimit(1)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(
                    active ? Theme.surface : Color.clear,
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
                .shadow(color: active ? .black.opacity(0.06) : .clear, radius: 2, y: 1)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
    }
}

/// Insight ("发芽") content inside the right AI inspector panel.
struct InsightCard: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var session: SessionStore
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var intelligence: IntelligenceStore
    @EnvironmentObject var library: LibraryStore

    private var l: L10n { settings.l10n }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Theme.accentTint)
                            .frame(width: 30, height: 30)
                        Image(systemName: "sparkles")
                            .font(Theme.TypeScale.toolbarActionSemibold)
                            .foregroundStyle(Theme.accent)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(l.t("insight.title"))
                            .font(Theme.TypeScale.sectionTitle)
                        if let insight = library.selectedInsight {
                            Text(l.tf("insight.generatedBy", insight.model))
                                .font(Theme.TypeScale.metaCaption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4)
                    if library.selectedInsights.count > 1 {
                        HStack(spacing: 4) {
                            Button {
                                library.selectedInsightIndex = min(
                                    library.selectedInsights.count - 1,
                                    library.selectedInsightIndex + 1
                                )
                            } label: {
                                Image(systemName: "chevron.left")
                                    .font(Theme.TypeScale.metaCaptionSemibold)
                                    .frame(width: 20, height: 20)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .focusEffectDisabled()
                            .disabled(library.selectedInsightIndex >= library.selectedInsights.count - 1)

                            Text("\(library.selectedInsights.count - library.selectedInsightIndex)/\(library.selectedInsights.count)")
                                .font(Theme.TypeScale.metaMono)
                                .foregroundStyle(.secondary)
                                .fixedSize()

                            Button {
                                library.selectedInsightIndex = max(0, library.selectedInsightIndex - 1)
                            } label: {
                                Image(systemName: "chevron.right")
                                    .font(Theme.TypeScale.metaCaptionSemibold)
                                    .frame(width: 20, height: 20)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .focusEffectDisabled()
                            .disabled(library.selectedInsightIndex <= 0)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Theme.subtleFill, in: Capsule())
                        .overlay(Capsule().stroke(Theme.hairline, lineWidth: 1))
                        .fixedSize()
                    }
                }

                HStack(spacing: 8) {
                    if intelligence.state(for: .insight).isRunning {
                        ProgressView().controlSize(.small)
                        Button {
                            intelligence.cancelTask(.insight)
                        } label: {
                            Label(l.t("askPet.stopReading"), systemImage: "stop.fill")
                                .lineLimit(1)
                        }
                        .buttonStyle(SoftButtonStyle(destructive: true))
                        .controlSize(.small)
                    } else if library.selectedInsight == nil {
                        Button {
                            intelligence.generateInsight()
                        } label: {
                            Label(l.t("insight.generate"), systemImage: "wand.and.stars")
                                .lineLimit(1)
                        }
                        .buttonStyle(PrimaryPillButtonStyle())
                        .focusEffectDisabled()
                        .fixedSize()
                    } else {
                        Button {
                            intelligence.generateInsight()
                        } label: {
                            Label(l.t("insight.regenerate"), systemImage: "arrow.clockwise")
                                .lineLimit(1)
                        }
                        .buttonStyle(SoftButtonStyle())
                        .focusEffectDisabled()
                        .fixedSize()
                    }

                    if let insight = library.selectedInsight, !insight.todos.isEmpty {
                        Button {
                            intelligence.copyTodos()
                        } label: {
                            Label(l.t("action.copyTodos"), systemImage: "checklist")
                                .lineLimit(1)
                        }
                        .buttonStyle(SoftButtonStyle())
                        .focusEffectDisabled()
                        .fixedSize()
                    }
                    Spacer()
                }
            }

            Divider().opacity(0.55).padding(.vertical, 12)
            ScrollView {
                insightBody
            }
            .frame(maxHeight: .infinity)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private var insightBody: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let insight = library.selectedInsight {
                RichMarkdownView(
                    markdown: insight.summary,
                    style: .compact()
                )
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.subtleFill,
                            in: RoundedRectangle(cornerRadius: 11, style: .continuous))

                if !insight.tags.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(insight.tags, id: \.self) { tag in
                                Text("# \(tag)")
                                    .font(Theme.TypeScale.toolbarAction)
                                    .foregroundStyle(Theme.accent)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(Theme.accentTint, in: Capsule())
                                    .overlay(Capsule().stroke(Theme.accentBorder, lineWidth: 0.8))
                            }
                        }
                    }
                }

                if !insight.todos.isEmpty || !insight.ideas.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        if !insight.todos.isEmpty {
                            insightList(title: l.t("insight.todos"), items: insight.todos,
                                        systemImage: "checklist", itemIcon: "checkmark.square",
                                        iconColor: Theme.accent)
                        }
                        if !insight.ideas.isEmpty {
                            insightList(title: l.t("insight.ideas"), items: insight.ideas,
                                        systemImage: "lightbulb.fill", itemIcon: "sparkle",
                                        iconColor: .orange)
                        }
                    }
                }
            } else if intelligence.isConfigured {
                HStack(spacing: 10) {
                    Image(systemName: "wand.and.stars.inverse")
                        .foregroundStyle(Theme.accent)
                    Text(l.t("insight.prompt"))
                        .font(Theme.TypeScale.uiControl)
                        .foregroundStyle(.secondary)
                }
            } else {
                HStack(spacing: 10) {
                    Image(systemName: "info.circle")
                        .foregroundStyle(.secondary)
                    Text(l.t("insight.notConfigured"))
                        .font(Theme.TypeScale.uiControl)
                        .foregroundStyle(.secondary)
                }
            }
            if let error = intelligence.state(for: .insight).errorMessage {
                Text(error).font(Theme.TypeScale.uiControl).foregroundStyle(Theme.recordRed)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func insightList(
        title: String,
        items: [String],
        systemImage: String,
        itemIcon: String,
        iconColor: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: systemImage)
                .font(Theme.TypeScale.sectionTitle)
                .foregroundStyle(iconColor)
            ForEach(items, id: \.self) { item in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: itemIcon)
                        .font(Theme.TypeScale.toolbarActionRegular)
                        .foregroundStyle(iconColor)
                        .padding(.top, 3)
                    RichMarkdownView.inlineText(item)
                        .font(Theme.TypeScale.compactReading)
                        .lineSpacing(2.5)
                        .textSelection(.enabled)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(iconColor.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(iconColor.opacity(0.16), lineWidth: 1)
        )
    }
}

/// Dedicated Q&A card for asking questions grounded in the selected recording.
struct QACard: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var session: SessionStore
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var intelligence: IntelligenceStore
    @EnvironmentObject var library: LibraryStore

    private var l: L10n { settings.l10n }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Button {
                    intelligence.qaScopeAll = false
                } label: {
                    Text(l.t("qa.scopeCurrent"))
                        .font(!intelligence.qaScopeAll ? Theme.TypeScale.metaCaptionSemibold : Theme.TypeScale.metaCaptionMedium)
                        .foregroundStyle(!intelligence.qaScopeAll ? Theme.memoAccent : .secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(!intelligence.qaScopeAll ? Theme.memoAccent.opacity(0.14) : Theme.subtleFill,
                                    in: Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    intelligence.qaScopeAll = true
                    if intelligence.libraryQAs.isEmpty {
                        intelligence.loadLibraryQAs()
                    }
                } label: {
                    Text(l.t("qa.scopeLibrary"))
                        .font(intelligence.qaScopeAll ? Theme.TypeScale.metaCaptionSemibold : Theme.TypeScale.metaCaptionMedium)
                        .foregroundStyle(intelligence.qaScopeAll ? Theme.memoAccent : .secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(intelligence.qaScopeAll ? Theme.memoAccent.opacity(0.14) : Theme.subtleFill,
                                    in: Capsule())
                }
                .buttonStyle(.plain)
                Spacer()
                Button {
                    let isExt = settings.agentExecutionMode == AgentExecutionMode.externalAgent.rawValue
                    settings.agentExecutionMode = isExt
                        ? AgentExecutionMode.builtIn.rawValue
                        : AgentExecutionMode.externalAgent.rawValue
                } label: {
                    let isExt = settings.agentExecutionMode == AgentExecutionMode.externalAgent.rawValue
                    HStack(spacing: 4) {
                        Image(systemName: isExt ? "terminal.fill" : "cpu.fill")
                            .font(Theme.TypeScale.metaCaptionSemibold)
                        Text(l.t(isExt ? "agent.pillExternal" : "agent.pillBuiltIn"))
                            .font(Theme.TypeScale.metaCaptionSemibold)
                    }
                    .foregroundStyle(isExt ? Color.orange : Theme.memoAccent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Theme.subtleFill, in: Capsule())
                    .overlay(Capsule().stroke(Theme.hairline, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help(l.t("agent.pillHelp"))
            }

            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(Theme.TypeScale.toolbarActionRegular)
                        .foregroundStyle(Theme.memoAccent)
                    TextField(l.t(intelligence.qaScopeAll ? "qa.libraryPlaceholder" : "qa.placeholder"),
                              text: $intelligence.qaQuestion)
                        .textFieldStyle(.plain)
                        .onSubmit { intelligence.askActiveQAScope() }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Theme.subtleFill,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Theme.hairline, lineWidth: 1)
                )

                if intelligence.state(for: .questionAnswer).isRunning {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Button {
                            intelligence.cancelTask(.questionAnswer)
                        } label: {
                            Image(systemName: "stop.fill")
                                .font(Theme.TypeScale.metaCaptionSemibold)
                        }
                        .buttonStyle(SoftButtonStyle(destructive: true))
                        .controlSize(.small)
                        .help(l.t("askPet.stopReading"))
                    }
                } else {
                    Button {
                        intelligence.askActiveQAScope()
                    } label: {
                        Image(systemName: "paperplane.fill")
                            .font(Theme.TypeScale.uiControlSemibold)
                    }
                    .buttonStyle(PrimaryPillButtonStyle(
                        tint: LinearGradient(
                            colors: [Theme.memoAccent, Theme.accent],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        )
                    ))
                    .help(l.t("qa.ask"))
                }
            }

            if let err = intelligence.state(for: .questionAnswer).errorMessage {
                Text(err)
                    .font(Theme.TypeScale.toolbarActionRegular)
                    .foregroundStyle(Theme.recordRed)
            }

            let activeQAs = intelligence.qaScopeAll ? intelligence.libraryQAs : library.selectedQAs
            if !activeQAs.isEmpty || intelligence.streamingQAAnswer != nil {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if let streamingAnswer = intelligence.streamingQAAnswer,
                           let streamingQ = intelligence.streamingQAQuestion {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    Image(systemName: "person.fill")
                                        .font(Theme.TypeScale.metaCaption)
                                        .foregroundStyle(.secondary)
                                    Text(streamingQ)
                                        .font(Theme.TypeScale.listTitleSemibold)
                                    Spacer()
                                    ProgressView().controlSize(.mini)
                                }
                                HStack(alignment: .top, spacing: 8) {
                                    Image(systemName: "quote.bubble.fill")
                                        .font(Theme.TypeScale.toolbarActionRegular)
                                        .foregroundStyle(Theme.memoAccent)
                                        .padding(.top, 2)
                                    if streamingAnswer.isEmpty {
                                        Text(intelligence.agentHub.activeToolStatus ?? "…")
                                            .font(Theme.TypeScale.compactReading)
                                            .foregroundStyle(.secondary)
                                    } else {
                                        RichMarkdownView(
                                            markdown: streamingAnswer,
                                            style: .compact(accent: Theme.memoAccent)
                                        )
                                    }
                                }
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Theme.memoAccent.opacity(0.07),
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(Theme.memoAccent.opacity(0.28), lineWidth: 1)
                            )
                        }

                        ForEach(activeQAs) { entry in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 8) {
                                    Image(systemName: "person.fill")
                                        .font(Theme.TypeScale.metaCaption)
                                        .foregroundStyle(.secondary)
                                    Text(entry.question)
                                        .font(Theme.TypeScale.listTitleSemibold)
                                    Spacer()
                                    if !intelligence.qaScopeAll && library.selectedRecording != nil {
                                        Button {
                                            intelligence.appendTextToScratchpad(
                                                "Q: \(entry.question)\n\(entry.answer)",
                                                forRecordingID: library.selectedRecordingID
                                            )
                                            appState.showTranscriptNotice(l.t("qa.appendedScratchpad"))
                                        } label: {
                                            Image(systemName: "note.text.badge.plus")
                                                .font(Theme.TypeScale.metaCaption)
                                                .foregroundStyle(.secondary)
                                        }
                                        .buttonStyle(.plain)
                                        .help(l.t("qa.appendScratchpad"))

                                        Button {
                                            appState.appendQAAnswerToMinutes(entry.answer, question: entry.question)
                                        } label: {
                                            Image(systemName: "doc.badge.plus")
                                                .font(Theme.TypeScale.metaCaption)
                                                .foregroundStyle(.secondary)
                                        }
                                        .buttonStyle(.plain)
                                        .help(l.t("qa.appendMinutes"))
                                    }
                                    Button {
                                        appState.copyText(entry.answer)
                                    } label: {
                                        Image(systemName: "doc.on.doc")
                                            .font(Theme.TypeScale.metaCaption)
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .help(l.t("qa.copyAnswer"))

                                    Button {
                                        intelligence.deleteQA(entry)
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(Theme.TypeScale.metaCaption)
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .help(l.t("qa.delete"))
                                }
                                HStack(alignment: .top, spacing: 8) {
                                    Image(systemName: "quote.bubble.fill")
                                        .font(Theme.TypeScale.toolbarActionRegular)
                                        .foregroundStyle(Theme.memoAccent)
                                        .padding(.top, 2)
                                    RichMarkdownView(
                                        markdown: entry.answer,
                                        style: .compact(accent: Theme.memoAccent)
                                    )
                                }
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Theme.memoAccent.opacity(0.07),
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(Theme.memoAccent.opacity(0.20), lineWidth: 1)
                            )
                        }
                    }
                }
                .frame(maxHeight: .infinity)
            } else {
                Spacer()
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}


struct LiveSproutPanel: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var session: SessionStore
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var intelligence: IntelligenceStore

    private var l: L10n { settings.l10n }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "leaf.fill")
                    .foregroundStyle(.green)
                Text(l.t("copilot.sproutsTitle"))
                    .font(Theme.TypeScale.sectionTitle)
                Spacer()
                if intelligence.state(for: .copilot).isRunning {
                    ProgressView().controlSize(.small)
                    Button {
                        intelligence.cancelTask(.copilot)
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(Theme.TypeScale.metaCaptionSemibold)
                    }
                    .buttonStyle(SoftButtonStyle(destructive: true))
                    .controlSize(.small)
                    .help(l.t("askPet.stopReading"))
                }
                Button {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                        appState.closeLiveCopilotPanel()
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(Theme.TypeScale.toolbarActionSemibold)
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .background(Theme.subtleFill, in: Circle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
            }

            if intelligence.state(for: .copilot).isRunning {
                Text(intelligence.agentHub.activeToolStatus ?? l.t("copilot.thinking"))
                    .font(Theme.TypeScale.toolbarActionRegular)
                    .foregroundStyle(.secondary)
            }

            if let notice = intelligence.scoutFailureNotice {
                Label(notice, systemImage: "exclamationmark.triangle.fill")
                    .font(Theme.TypeScale.toolbarActionRegular)
                    .foregroundStyle(.orange)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let partial = intelligence.streamingCopilotAnswer,
                       !partial.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.mini)
                                Text(l.t("copilot.thinking"))
                                    .font(Theme.TypeScale.toolbarActionSemibold)
                                    .foregroundStyle(Theme.accent)
                            }
                            RichMarkdownView(
                                markdown: partial,
                                style: .compact()
                            )
                        }
                        .padding(11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.accentTint,
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

                    ForEach(Array(intelligence.liveSprouts)) { item in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Image(systemName: item.isCopilotAnswer ? "sparkles" : "lightbulb.fill")
                                    .font(Theme.TypeScale.metaCaptionSemibold)
                                    .foregroundStyle(item.isCopilotAnswer ? Theme.accent : .orange)
                                Text(item.title)
                                    .font(Theme.TypeScale.listTitleSemibold)
                                    .lineLimit(2)
                            }
                            RichMarkdownView(
                                markdown: item.answer,
                                style: .compact()
                            )

                            if let failureNote = item.failureNote {
                                Label(failureNote, systemImage: "exclamationmark.triangle.fill")
                                    .font(Theme.TypeScale.toolbarActionRegular)
                                    .foregroundStyle(.orange)
                            }

                            if !item.sources.isEmpty {
                                FlowLayoutSources(hits: item.sources)
                            }
                        }
                        .padding(11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.subtleFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            }

            HStack(spacing: 6) {
                TextField(l.t("copilot.askPlaceholder"), text: $intelligence.copilotInput)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        let q = intelligence.copilotInput
                        intelligence.copilotInput = ""
                        appState.askCopilot(q)
                    }
                Button {
                    let q = intelligence.copilotInput
                    intelligence.copilotInput = ""
                    appState.askCopilot(q)
                } label: {
                    Image(systemName: "paperplane.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .disabled(intelligence.copilotInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || intelligence.state(for: .copilot).isRunning)
            }
        }
        .padding(14)
        .modifier(CardBackground())
    }
}

private struct FlowLayoutSources: View {
    let hits: [SourceHit]

    var body: some View {
        WrappingFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
            ForEach(hits) { hit in
                    Button {
                        if let url = hit.url {
                            NSWorkspace.shared.open(url)
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Text(hit.sourceName)
                                .font(Theme.TypeScale.metaCaptionSemibold)
                            Text("· \(hit.title)")
                                .font(Theme.TypeScale.metaCaption)
                                .lineLimit(1)
                        }
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Theme.accentTint, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(hit.url == nil)
                    .fixedSize()
                }
        }
    }
}
