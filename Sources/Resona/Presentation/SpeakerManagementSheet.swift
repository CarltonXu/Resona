import SwiftUI

struct SpeakerManagementSheet: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var session: SessionStore
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss

    @Binding var speakerFilterKey: String?
    let onTag: (Segment) -> Void
    let onRecluster: (() -> Void)?

    @State private var batchMergeMode = false
    @State private var selectedForMerge: Set<String> = []
    @State private var mergeTargetID = ""
    @State private var selectedSpeakerID: String?
    @State private var selectedSegmentIDs: Set<UUID> = []
    @State private var destinationSpeakerID = ""
    @State private var newSpeakerName = ""
    @State private var hideSingleLineUnknown = false
    @State private var utteranceQuery = ""
    @State private var inlineNameDraft = ""
    @FocusState private var inlineNameFocused: Bool

    private var l: L10n { settings.l10n }

    private var segments: [Segment] { appState.displayedSegments.filter { !$0.isPartial } }

    private var speakers: [SpeakerSummary] {
        VoiceprintTagPlanner.summarizeSpeakers(
            in: appState.displayedSegments,
            embeddingsBySegmentID: session.isActive && session.viewingLiveSession
                ? session.currentSessionEmbeddings : library.selectedEmbeddings,
            profiles: appState.voiceprints.profiles,
            isChinese: l.isChinese
        )
    }

    private var selectedSpeakers: [SpeakerSummary] {
        speakers.filter { selectedForMerge.contains($0.id) }
    }

    private var mergeTargets: [SpeakerSummary] {
        speakers.filter { $0.speakerID != nil }
    }

    private var singleLineUnknownCount: Int {
        speakers.filter { !$0.isEnrolledProfile && $0.speakerID != nil && $0.segmentCount == 1 }.count
    }

    private var speakerContextKey: String {
        if session.viewingLiveSession && (session.isActive || session.isFinalizing) {
            return "live:\(session.currentRecording?.id ?? "")"
        }
        return "recording:\(library.selectedRecording?.id ?? "")"
    }

    private var activeSpeaker: SpeakerSummary? {
        guard let selectedSpeakerID else { return nil }
        return speakers.first { $0.id == selectedSpeakerID }
    }

    private var activeSegments: [Segment] {
        guard let activeSpeaker else { return [] }
        let base = segments.filter { speakerKey(for: $0) == activeSpeaker.id }
        let q = utteranceQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return base }
        return base.filter { $0.text.localizedCaseInsensitiveContains(q) }
    }

    private var visibleSpeakers: [SpeakerSummary] {
        guard hideSingleLineUnknown else { return speakers }
        let visible = speakers.filter { $0.isEnrolledProfile || $0.segmentCount > 1 || $0.id == selectedSpeakerID }
        return visible.isEmpty ? speakers : visible
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().opacity(0.6)

            SpeakerMergeSuggestions(
                speakers: speakers,
                segments: segments,
                onReview: { ids in
                    batchMergeMode = true
                    selectedForMerge = ids.intersection(Set(mergeTargets.map(\.id)))
                    setDefaultMergeTarget()
                }
            )
            .padding(.horizontal, 16)
            .padding(.top, 10)

            HStack(alignment: .top, spacing: 14) {
                leftMasterPane
                    .frame(width: 300)
                    .frame(maxHeight: .infinity)
                rightDetailPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(16)
        }
        .frame(width: 860, height: 590)
        .background(Theme.window)
        .onAppear {
            if selectedSpeakerID == nil { selectedSpeakerID = speakers.first?.id }
            syncInlineNameDraft()
            setDefaultMergeTarget()
        }
        .onChange(of: selectedSpeakerID) { _, _ in
            syncInlineNameDraft()
        }
        .onChange(of: speakers.map(\.id)) { _, ids in
            let valid = Set(ids)
            selectedForMerge = selectedForMerge.intersection(valid)
            if let selectedSpeakerID, !valid.contains(selectedSpeakerID) {
                self.selectedSpeakerID = ids.first
                selectedSegmentIDs.removeAll()
            }
            if !valid.contains(mergeTargetID) { mergeTargetID = "" }
            syncInlineNameDraft()
            setDefaultMergeTarget()
        }
        .onChange(of: activeSegments.map(\.id)) { _, ids in
            selectedSegmentIDs = selectedSegmentIDs.intersection(Set(ids))
        }
        .onChange(of: speakerContextKey) { _, _ in
            batchMergeMode = false
            selectedForMerge.removeAll()
            selectedSegmentIDs.removeAll()
            selectedSpeakerID = nil
            mergeTargetID = ""
            destinationSpeakerID = ""
            newSpeakerName = ""
            utteranceQuery = ""
            speakerFilterKey = nil
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Theme.accentTint)
                    .frame(width: 38, height: 38)
                Image(systemName: "person.2.fill")
                    .font(Theme.TypeScale.pageSubtitleTitle)
                    .foregroundStyle(Theme.accent)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(l.t("speaker.manageTitle"))
                    .font(Theme.TypeScale.pageTitle)
                Text(l.tf("speaker.manageSummary", speakers.count, segments.count))
                    .font(Theme.TypeScale.uiControl)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let onRecluster, speakers.count > 1 {
                Button {
                    onRecluster()
                } label: {
                    Label(l.t("speaker.recluster"), systemImage: "wand.and.stars")
                }
                .buttonStyle(SoftButtonStyle())
            }
            if appState.canUndoSpeakerEdit {
                Button {
                    _ = appState.undoSpeakerEdit()
                } label: {
                    Label(l.t("speaker.undoAction"), systemImage: "arrow.uturn.backward")
                }
                .buttonStyle(SoftButtonStyle())
                .keyboardShortcut("z", modifiers: .command)
                .help(l.t("speaker.undoHelp"))
            }
            Button(l.t("speaker.doneAction")) { dismiss() }
                .buttonStyle(PrimaryPillButtonStyle())
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .background(Theme.window)
    }

    // MARK: - Left Master Pane

    private var leftMasterPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(l.t("speaker.participantsTitle"))
                    .font(Theme.TypeScale.sectionTitle)
                Spacer()
                if singleLineUnknownCount > 0 {
                    Toggle(l.tf("speaker.hideFragments", singleLineUnknownCount), isOn: $hideSingleLineUnknown)
                        .toggleStyle(.checkbox)
                        .font(Theme.TypeScale.metaCaption)
                }
                if mergeTargets.count >= 2 {
                    Button(l.t(batchMergeMode ? "speaker.exitBatchMerge" : "speaker.batchMerge")) {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            batchMergeMode.toggle()
                            if !batchMergeMode { selectedForMerge.removeAll() }
                        }
                    }
                    .buttonStyle(SoftButtonStyle())
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider().opacity(0.55)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(visibleSpeakers) { speaker in
                        speakerRow(speaker)
                    }
                }
                .padding(8)
            }

            if batchMergeMode {
                mergeFooter
            }
        }
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Theme.hairline, lineWidth: 1)
        )
    }

    private func speakerRow(_ speaker: SpeakerSummary) -> some View {
        let isActive = selectedSpeakerID == speaker.id
        let isSelected = selectedForMerge.contains(speaker.id)
        let rep = representativeSegment(for: speaker)
        let color = speakerColor(for: speaker, rep: rep)
        let share = segments.isEmpty ? 0.0 : Double(speaker.segmentCount) / Double(segments.count)
        let others = mergeTargets.filter { $0.id != speaker.id }

        return HStack(spacing: 9) {
            if batchMergeMode {
                Button {
                    if isSelected { selectedForMerge.remove(speaker.id) }
                    else { selectedForMerge.insert(speaker.id) }
                    setDefaultMergeTarget()
                } label: {
                    Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                        .foregroundStyle(isSelected ? Theme.accent : .secondary)
                }
                .buttonStyle(.plain)
                .disabled(speaker.speakerID == nil)
                .accessibilityLabel(l.isChinese ? "选择合并 \(speaker.displayName)" : "Select \(speaker.displayName) to merge")
            }

            Button {
                selectedSpeakerID = speaker.id
                selectedSegmentIDs.removeAll()
                destinationSpeakerID = ""
            } label: {
                HStack(spacing: 9) {
                    Text(SpeakerAvatarFormatter.badgeText(
                        speakerName: speaker.displayName,
                        speakerID: speaker.speakerID,
                        track: speaker.track,
                        isChinese: l.isChinese
                    ))
                    .font(Theme.TypeScale.microBadgeBold)
                    .foregroundStyle(color)
                    .frame(width: 28, height: 28)
                    .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .stroke(color.opacity(0.28), lineWidth: 1)
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(speaker.displayName)
                                .font(Theme.TypeScale.listTitle)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(l.t(speaker.isEnrolledProfile ? "speaker.enrolledBadge" : "speaker.localBadge"))
                                .font(Theme.TypeScale.microBadge)
                                .foregroundStyle(speaker.isEnrolledProfile ? Theme.accent : .secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(
                                    speaker.isEnrolledProfile ? Theme.accentTint : Theme.subtleFill,
                                    in: Capsule()
                                )
                        }
                        Text(l.isChinese
                             ? "\(speaker.segmentCount) 条 · \(duration(for: speaker))"
                             : "\(speaker.segmentCount) · \(duration(for: speaker))")
                            .font(Theme.TypeScale.metaMono)
                            .foregroundStyle(.secondary)
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Theme.hairline)
                                Capsule().fill(color)
                                    .frame(width: max(4, geo.size.width * share))
                            }
                        }
                        .frame(height: 2.5)
                        .padding(.top, 2)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer(minLength: 4)

            if let rep {
                SpeakerPreviewButton(segment: rep)
                    .accessibilityLabel(l.isChinese ? "试听\(speaker.displayName)" : "Preview \(speaker.displayName)")
            }

            Menu {
                if !others.isEmpty && speaker.speakerID != nil {
                    Menu(l.t("speaker.mergeIntoShort")) {
                        ForEach(others) { target in
                            Button(target.displayName) {
                                _ = appState.mergeRecordingSpeakers(from: [speaker], to: target)
                                clearInvalidFilter()
                            }
                        }
                    }
                }
                Button {
                    speakerFilterKey = speakerFilterKey == speaker.id ? nil : speaker.id
                } label: {
                    Label(
                        l.t(speakerFilterKey == speaker.id ? "transcript.clearFilter" : "transcript.filterSpeaker"),
                        systemImage: "line.3.horizontal.decrease.circle"
                    )
                }
                if let rep {
                    Divider()
                    Button {
                        dismiss()
                        DispatchQueue.main.async { onTag(rep) }
                    } label: {
                        Label(l.t("voiceprint.tagTitle"), systemImage: "person.crop.circle.badge.plus")
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(Theme.TypeScale.metaCaptionSemibold)
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(9)
        .background(isActive ? Theme.accentTint : Theme.subtleFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(isActive ? Theme.accentBorder : Color.clear, lineWidth: 1)
        )
    }

    private var mergeFooter: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider().opacity(0.55)
            HStack(spacing: 8) {
                Text(l.tf("speaker.selectedPeopleCount", selectedForMerge.count))
                    .font(Theme.TypeScale.metaCaptionSemibold)
                    .foregroundStyle(Theme.accent)
                Spacer()
                Picker("", selection: $mergeTargetID) {
                    ForEach(mergeTargets) { speaker in
                        Text(speaker.displayName).tag(speaker.id)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: 130)

                Button(l.t("speaker.mergeAction")) {
                    guard let target = speakers.first(where: { $0.id == mergeTargetID }) else { return }
                    let sources = selectedSpeakers.filter { $0.id != target.id }
                    guard selectedSpeakers.count >= 2, !sources.isEmpty else { return }
                    if appState.mergeRecordingSpeakers(from: sources, to: target) {
                        selectedForMerge.removeAll()
                        batchMergeMode = false
                        mergeTargetID = ""
                        setDefaultMergeTarget()
                        clearInvalidFilter()
                    }
                }
                .buttonStyle(PrimaryPillButtonStyle())
                .controlSize(.small)
                .disabled(selectedForMerge.count < 2 || mergeTargetID.isEmpty)
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 10)
        }
        .background(Theme.accentTint.opacity(0.5))
    }

    // MARK: - Right Detail Pane

    @ViewBuilder
    private var rightDetailPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let activeSpeaker {
                identityCard(for: activeSpeaker)
                Divider().opacity(0.55)
                utteranceToolbar(for: activeSpeaker)
                Divider().opacity(0.45)
                utteranceList
                if !selectedSegmentIDs.isEmpty {
                    floatingMoveBar
                }
            } else {
                Text(l.t("speaker.selectPrompt"))
                    .font(Theme.TypeScale.uiControl)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }
        }
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Theme.hairline, lineWidth: 1)
        )
    }

    private func identityCard(for speaker: SpeakerSummary) -> some View {
        let rep = representativeSegment(for: speaker)
        let color = speakerColor(for: speaker, rep: rep)
        let others = mergeTargets.filter { $0.id != speaker.id }
        let isFiltered = speakerFilterKey == speaker.id

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text(SpeakerAvatarFormatter.badgeText(
                    speakerName: speaker.displayName,
                    speakerID: speaker.speakerID,
                    track: speaker.track,
                    isChinese: l.isChinese
                ))
                .font(Theme.TypeScale.uiControlSemibold)
                .foregroundStyle(color)
                .frame(width: 34, height: 34)
                .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        TextField(l.t("voiceprint.name"), text: $inlineNameDraft)
                            .textFieldStyle(.plain)
                            .font(Theme.TypeScale.pageSubtitleTitle)
                            .focused($inlineNameFocused)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(inlineNameFocused ? Theme.window : Theme.subtleFill,
                                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(inlineNameFocused ? Theme.accent : Color.clear, lineWidth: 1)
                            )
                            .onSubmit { commitInlineRename(for: speaker, rep: rep) }
                            .frame(maxWidth: 200)

                        Text(l.t(speaker.isEnrolledProfile ? "speaker.enrolledBadge" : "speaker.localBadge"))
                            .font(Theme.TypeScale.microBadge)
                            .foregroundStyle(speaker.isEnrolledProfile ? Theme.accent : .secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                speaker.isEnrolledProfile ? Theme.accentTint : Theme.subtleFill,
                                in: Capsule()
                            )
                    }
                    Text("\(speaker.track.displayName(l)) · \(speaker.segmentCount) \(l.isChinese ? "条" : "lines") · \(duration(for: speaker))")
                        .font(Theme.TypeScale.metaCaption)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 6)
                }

                Spacer()

                Button {
                    speakerFilterKey = isFiltered ? nil : speaker.id
                } label: {
                    Label(
                        l.t(isFiltered ? "speaker.filteredInTranscript" : "speaker.filterInTranscript"),
                        systemImage: isFiltered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle"
                    )
                }
                .buttonStyle(SoftButtonStyle())
                .controlSize(.small)
                .foregroundStyle(isFiltered ? Theme.accent : .primary)
            }

            HStack(spacing: 8) {
                if !appState.voiceprints.profiles.isEmpty, let rep {
                    Menu {
                        ForEach(appState.voiceprints.profiles) { profile in
                            Button(profile.name) {
                                appState.tagSpeaker(
                                    for: rep,
                                    existingProfileID: profile.id,
                                    name: profile.name,
                                    role: profile.role,
                                    relationship: profile.relationship,
                                    notes: profile.notes,
                                    applyToCluster: true
                                )
                            }
                        }
                    } label: {
                        Label(l.t("speaker.linkProfilePrompt"), systemImage: "person.crop.circle.badge.checkmark")
                            .font(Theme.TypeScale.toolbarAction)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Theme.subtleFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Theme.hairline, lineWidth: 1))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }

                if !speaker.isEnrolledProfile, speaker.hasVoiceprint, let rep {
                    Button {
                        appState.tagSpeaker(
                            for: rep,
                            existingProfileID: nil,
                            name: speaker.displayName,
                            role: speaker.role ?? "",
                            relationship: "",
                            notes: "",
                            applyToCluster: true,
                            enrollSingleSegment: true
                        )
                    } label: {
                        Label(l.t("speaker.saveToVoiceprint"), systemImage: "waveform.badge.plus")
                    }
                    .buttonStyle(SoftButtonStyle())
                    .controlSize(.small)
                }

                if !others.isEmpty && speaker.speakerID != nil {
                    Menu {
                        ForEach(others) { target in
                            Button(target.displayName) {
                                _ = appState.mergeRecordingSpeakers(from: [speaker], to: target)
                                clearInvalidFilter()
                            }
                        }
                    } label: {
                        Label(l.t("speaker.mergeIntoShort"), systemImage: "arrow.triangle.merge")
                            .font(Theme.TypeScale.toolbarAction)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Theme.subtleFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Theme.hairline, lineWidth: 1))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
                Spacer()
            }
        }
        .padding(14)
    }

    private func utteranceToolbar(for speaker: SpeakerSummary) -> some View {
        let allSelected = !activeSegments.isEmpty && activeSegments.allSatisfy { selectedSegmentIDs.contains($0.id) }
        return HStack(spacing: 10) {
            Button {
                if allSelected {
                    selectedSegmentIDs.removeAll()
                } else {
                    selectedSegmentIDs = Set(activeSegments.map(\.id))
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: allSelected ? "checkmark.square.fill" : "square")
                        .foregroundStyle(allSelected ? Theme.accent : .secondary)
                    Text(l.t(allSelected ? "speaker.deselectAll" : "speaker.selectAll"))
                        .font(Theme.TypeScale.metaCaptionMedium)
                }
            }
            .buttonStyle(.plain)

            Text("(\(activeSegments.count))")
                .font(Theme.TypeScale.metaMono)
                .foregroundStyle(.secondary)

            Spacer()

            TextField(l.t("speaker.filterUtterancesPlaceholder"), text: $utteranceQuery)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .frame(width: 190)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Theme.subtleFill.opacity(0.5))
    }

    private var utteranceList: some View {
        let others = speakers.filter { $0.id != selectedSpeakerID && $0.speakerID != nil }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(activeSegments) { segment in
                    let isChecked = selectedSegmentIDs.contains(segment.id)
                    HStack(alignment: .top, spacing: 8) {
                        Button {
                            if isChecked { selectedSegmentIDs.remove(segment.id) }
                            else { selectedSegmentIDs.insert(segment.id) }
                        } label: {
                            Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                                .foregroundStyle(isChecked ? Theme.accent : .secondary)
                                .padding(.top, 2)
                        }
                        .buttonStyle(.plain)

                        SpeakerPreviewButton(segment: segment)
                            .padding(.top, 1)

                        Text(segment.timeLabel)
                            .font(Theme.TypeScale.metaMono)
                            .foregroundStyle(.tertiary)
                            .padding(.top, 2)

                        Text(segment.text)
                            .font(Theme.TypeScale.compactReading)
                            .lineSpacing(2.5)
                            .lineLimit(3)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        if !others.isEmpty {
                            Menu {
                                ForEach(others) { target in
                                    Button(target.displayName) {
                                        _ = appState.moveSpeakerSegments([segment.id], to: target, newName: nil)
                                        selectedSegmentIDs.remove(segment.id)
                                        clearInvalidFilter()
                                    }
                                }
                                Divider()
                                Button(l.t("speaker.markUnidentified")) {
                                    _ = appState.moveSpeakerSegments([segment.id], to: nil, newName: nil)
                                    selectedSegmentIDs.remove(segment.id)
                                    clearInvalidFilter()
                                }
                            } label: {
                                Text(l.t("speaker.reassignTo"))
                                    .font(Theme.TypeScale.metaCaption)
                                    .foregroundStyle(.secondary)
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(isChecked ? Theme.accentTint : Color.clear,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
            .padding(10)
        }
        .frame(maxHeight: .infinity)
    }

    private var floatingMoveBar: some View {
        VStack(spacing: 0) {
            Divider().opacity(0.55)
            HStack(spacing: 8) {
                Text(l.tf("speaker.selectedLinesCount", selectedSegmentIDs.count))
                    .font(Theme.TypeScale.metaCaptionSemibold)
                    .foregroundStyle(Theme.accent)

                Picker("", selection: $destinationSpeakerID) {
                    Text(l.t("speaker.moveToExisting")).tag("")
                    ForEach(speakers.filter { $0.id != selectedSpeakerID && $0.speakerID != nil }) { speaker in
                        Text(speaker.displayName).tag(speaker.id)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: 130)

                Button(l.t("speaker.moveAction")) {
                    guard let target = speakers.first(where: { $0.id == destinationSpeakerID }) else { return }
                    if appState.moveSpeakerSegments(selectedSegmentIDs, to: target, newName: nil) {
                        selectedSegmentIDs.removeAll()
                        clearInvalidFilter()
                    }
                }
                .buttonStyle(PrimaryPillButtonStyle())
                .controlSize(.small)
                .disabled(destinationSpeakerID.isEmpty)

                TextField(l.t("speaker.orNewName"), text: $newSpeakerName)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .frame(width: 110)

                if !newSpeakerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button(l.t("speaker.createAction")) {
                        let name = newSpeakerName.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !name.isEmpty else { return }
                        if appState.moveSpeakerSegments(selectedSegmentIDs, to: nil, newName: name) {
                            selectedSegmentIDs.removeAll()
                            newSpeakerName = ""
                            clearInvalidFilter()
                        }
                    }
                    .buttonStyle(SoftButtonStyle())
                    .controlSize(.small)
                }

                Spacer()

                Button(l.t("speaker.unidentifiedShort")) {
                    if appState.moveSpeakerSegments(selectedSegmentIDs, to: nil, newName: nil) {
                        selectedSegmentIDs.removeAll()
                        clearInvalidFilter()
                    }
                }
                .buttonStyle(SoftButtonStyle())
                .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Theme.accentTint.opacity(0.6))
        }
    }

    // MARK: - Helpers

    private func speakerKey(for segment: Segment) -> String {
        segment.speakerID ?? "__track_\(segment.track.rawValue)"
    }

    private func speakerColor(for speaker: SpeakerSummary, rep: Segment?) -> Color {
        if let rep { return Theme.speakerColor(for: rep) }
        return speaker.track == .mic ? Theme.memoAccent : Theme.accent
    }

    private func representativeSegment(for speaker: SpeakerSummary) -> Segment? {
        segments.filter { speakerKey(for: $0) == speaker.id }.max { $0.text.count < $1.text.count }
    }

    private func duration(for speaker: SpeakerSummary) -> String {
        let seconds = durationSeconds(for: speaker)
        return seconds >= 60 ? String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60) : String(format: "%.1fs", seconds)
    }

    private func durationSeconds(for speaker: SpeakerSummary) -> Double {
        segments.filter { speakerKey(for: $0) == speaker.id }
            .reduce(0) { $0 + max(0, $1.end - $1.start) }
    }

    private func syncInlineNameDraft() {
        inlineNameDraft = activeSpeaker?.displayName ?? ""
    }

    private func commitInlineRename(for speaker: SpeakerSummary, rep: Segment?) {
        let trimmed = inlineNameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != speaker.displayName, let rep else {
            syncInlineNameDraft()
            return
        }
        appState.tagSpeaker(
            for: rep,
            existingProfileID: speaker.isEnrolledProfile ? speaker.speakerID : nil,
            name: trimmed,
            role: speaker.role ?? "",
            relationship: "",
            notes: "",
            applyToCluster: true
        )
    }

    private func setDefaultMergeTarget() {
        guard !selectedForMerge.isEmpty else { mergeTargetID = ""; return }
        if speakers.contains(where: { $0.id == mergeTargetID && $0.speakerID != nil }) {
            return
        }
        let chosen = selectedSpeakers
        let preferred = chosen
            .filter(\.isEnrolledProfile)
            .max { durationSeconds(for: $0) < durationSeconds(for: $1) }
        mergeTargetID = (preferred ?? chosen.max { durationSeconds(for: $0) < durationSeconds(for: $1) })?.id ?? ""
    }

    private func clearInvalidFilter() {
        if let speakerFilterKey,
           !speakers.contains(where: { $0.id == speakerFilterKey }) {
            self.speakerFilterKey = nil
        }
    }
}
