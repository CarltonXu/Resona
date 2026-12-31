import SwiftUI

struct SpeakerTagSheet: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var session: SessionStore
    @EnvironmentObject var voiceprints: VoiceprintStore
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let segment: Segment

    private enum ExistingSampleMode: String, CaseIterable {
        case keep, append, rebuild
    }

    @State private var selectedProfileID: String = ""
    @State private var inputText: String = ""
    @State private var role: String = ""
    @State private var relationship: String = ""
    @State private var notes: String = ""
    @State private var applyToWholeCluster: Bool = true
    @State private var propagateSimilar: Bool = false
    @State private var enrollNewVoiceprint: Bool = true
    @State private var existingSampleMode: ExistingSampleMode = .keep
    @State private var showAdvanced = false
    @State private var showRebuildConfirmation = false
    @State private var previewPlan: VoiceprintTagPlan?
    @State private var targetSegments: [Segment] = []
    @State private var embeddingsBySegmentID: [UUID: [Float]] = [:]
    @State private var quoteIndex: Int = 0
    @FocusState private var inputFocused: Bool

    private var l: L10n { settings.l10n }

    private var trimmedInput: String {
        inputText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var groupSegments: [Segment] {
        let key = segment.speakerID ?? "__track_\(segment.track.rawValue)"
        let matches = targetSegments.filter {
            !$0.isPartial && ($0.speakerID ?? "__track_\($0.track.rawValue)") == key
        }
        return matches.isEmpty ? [segment] : matches
    }

    private var activeQuoteSegment: Segment {
        let list = groupSegments
        let idx = max(0, min(quoteIndex, list.count - 1))
        return list[idx]
    }

    private var similarProfiles: [SpeakerProfile] {
        guard let embedding = embeddingsBySegmentID[segment.id] else { return [] }
        let decision = VoiceprintPolicy.explainProfileMatch(
            embedding: embedding, profiles: voiceprints.profiles,
            threshold: VoiceprintPolicy.profileThreshold(for: segment)
        )
        guard let profile = decision.acceptedProfile,
              trimmedInput.isEmpty || profile.name.localizedCaseInsensitiveContains(trimmedInput) else { return [] }
        return [profile]
    }

    private var matchingProfiles: [SpeakerProfile] {
        let suggestedIDs = Set(similarProfiles.map(\.id))
        let all = voiceprints.profiles
            .sorted { $0.updatedAt > $1.updatedAt }
            .filter { !suggestedIDs.contains($0.id) }
            .filter { trimmedInput.isEmpty || $0.name.localizedCaseInsensitiveContains(trimmedInput) }
        return trimmedInput.isEmpty ? Array(all.prefix(5)) : all
    }

    private var localSpeakers: [SpeakerSummary] {
        let currentKey = segment.speakerID ?? "__track_\(segment.track.rawValue)"
        return VoiceprintTagPlanner.summarizeSpeakers(
            in: targetSegments,
            embeddingsBySegmentID: embeddingsBySegmentID,
            profiles: voiceprints.profiles,
            isChinese: l.isChinese
        ).filter {
            $0.id != currentKey
                && !$0.isEnrolledProfile
                && $0.speakerID != nil
                && (trimmedInput.isEmpty || $0.displayName.localizedCaseInsensitiveContains(trimmedInput))
        }
    }

    private var matchedCount: Int {
        previewPlan?.matchedSegmentIDs.count ?? 1
    }

    private var hasEmbeddings: Bool {
        !(previewPlan?.collectedEmbeddings.isEmpty ?? true)
    }

    private var canCreateNewName: Bool {
        !trimmedInput.isEmpty
            && selectedProfileID.isEmpty
            && !voiceprints.profiles.contains { $0.name.caseInsensitiveCompare(trimmedInput) == .orderedSame }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    headerSection
                    quotePreviewCard
                    unifiedInputSection
                    candidateListSection
                    scopeSection
                    persistenceSection
                    advancedSection
                }
                .padding(18)
            }
            Divider().opacity(0.55)
            footerBar
        }
        .frame(width: 440, height: 560)
        .background(Theme.window)
        .confirmationDialog(
            l.t("voiceprint.rebuildConfirmTitle"),
            isPresented: $showRebuildConfirmation,
            titleVisibility: .visible
        ) {
            Button(l.t("voiceprint.rebuildConfirmAction"), role: .destructive) { applyTag() }
            Button(l.t("action.cancel"), role: .cancel) {}
        } message: {
            Text(l.t("voiceprint.rebuildConfirmBody"))
        }
        .onAppear {
            let inLive = session.isActive && session.viewingLiveSession
            targetSegments = inLive ? session.segments : library.selectedSegments
            embeddingsBySegmentID = inLive ? session.currentSessionEmbeddings : library.selectedEmbeddings
            if let idx = groupSegments.firstIndex(where: { $0.id == segment.id }) {
                quoteIndex = idx
            }
            if let sid = segment.speakerID,
               let existing = voiceprints.profiles.first(where: { $0.id == sid }) {
                selectProfile(existing)
            } else {
                inputText = ""
                if let segRole = segment.speakerRole, !segRole.isEmpty {
                    role = segRole
                }
            }
            refreshPreview()
            inputFocused = true
        }
        .onChange(of: hasEmbeddings) { _, available in
            if !available {
                enrollNewVoiceprint = false
                existingSampleMode = .keep
            }
        }
    }

    // MARK: - Sections

    private var headerSection: some View {
        HStack(spacing: 10) {
            let color = Theme.speakerColor(for: segment)
            Text(SpeakerAvatarFormatter.badgeText(
                speakerName: segment.speakerName,
                speakerID: segment.speakerID,
                track: segment.track,
                isChinese: l.isChinese
            ))
            .font(Theme.TypeScale.uiControlSemibold)
            .foregroundStyle(color)
            .frame(width: 32, height: 32)
            .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(l.t("voiceprint.whoIsThis"))
                    .font(Theme.TypeScale.pageTitle)
                Text(segment.speakerName ?? segment.track.displayName(l))
                    .font(Theme.TypeScale.uiControl)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private var quotePreviewCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                SpeakerPreviewButton(segment: activeQuoteSegment)
                Text(activeQuoteSegment.timeLabel)
                    .font(Theme.TypeScale.metaMono)
                    .foregroundStyle(.secondary)
                if groupSegments.count > 1 {
                    Text("· \(quoteIndex + 1)/\(groupSegments.count)")
                        .font(Theme.TypeScale.metaMono)
                        .foregroundStyle(.tertiary)
                    Spacer()
                    Button {
                        quoteIndex = max(0, quoteIndex - 1)
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(Theme.TypeScale.metaCaptionSemibold)
                    }
                    .buttonStyle(.plain)
                    .disabled(quoteIndex <= 0)

                    Button {
                        quoteIndex = min(groupSegments.count - 1, quoteIndex + 1)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(Theme.TypeScale.metaCaptionSemibold)
                    }
                    .buttonStyle(.plain)
                    .disabled(quoteIndex >= groupSegments.count - 1)
                } else {
                    Spacer()
                }
            }
            Text("“\(activeQuoteSegment.text)”")
                .font(Theme.TypeScale.compactReading)
                .lineSpacing(2.5)
                .foregroundStyle(.secondary)
                .lineLimit(3)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Theme.hairline, lineWidth: 1)
        )
    }

    private var unifiedInputSection: some View {
        Group {
            if !selectedProfileID.isEmpty,
               let profile = voiceprints.profiles.first(where: { $0.id == selectedProfileID }) {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Theme.accent)
                    Text(profile.name)
                        .font(Theme.TypeScale.listTitleSemibold)
                    if !profile.role.isEmpty {
                        Text("· \(profile.role)")
                            .font(Theme.TypeScale.metaCaption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(l.t("voiceprint.changeProfile")) {
                        clearSelectedProfile()
                        inputFocused = true
                    }
                    .buttonStyle(.link)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Theme.accentTint, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(Theme.accentBorder, lineWidth: 1)
                )
            } else {
                TextField(l.t("voiceprint.comboPlaceholder"), text: $inputText)
                    .textFieldStyle(.roundedBorder)
                    .focused($inputFocused)
                    .onSubmit {
                        if !trimmedInput.isEmpty { saveTag() }
                    }
            }
        }
    }

    @ViewBuilder
    private var candidateListSection: some View {
        if selectedProfileID.isEmpty && (!similarProfiles.isEmpty || !matchingProfiles.isEmpty || !localSpeakers.isEmpty || canCreateNewName) {
            VStack(alignment: .leading, spacing: 6) {
                if canCreateNewName {
                    HStack(spacing: 8) {
                        Image(systemName: "plus.circle.fill")
                            .foregroundStyle(Theme.accent)
                        Text(l.tf("voiceprint.createNewOption", trimmedInput))
                            .font(Theme.TypeScale.uiControlMedium)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Theme.accentTint, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }

                if !similarProfiles.isEmpty {
                    candidateHeader(l.t("voiceprint.similarCandidates"))
                    ForEach(similarProfiles) { profile in
                        profileRow(profile, isRecommended: true)
                    }
                }

                if !matchingProfiles.isEmpty {
                    candidateHeader(l.t("voiceprint.recentProfiles"))
                    ForEach(matchingProfiles) { profile in
                        profileRow(profile, isRecommended: false)
                    }
                }

                if !localSpeakers.isEmpty {
                    candidateHeader(l.t("voiceprint.otherLocalSpeakers"))
                    ForEach(localSpeakers) { speaker in
                        Button {
                            let targetSummary = SpeakerSummary(
                                id: segment.speakerID ?? "__track_\(segment.track.rawValue)",
                                speakerID: segment.speakerID,
                                track: segment.track,
                                displayName: segment.speakerName ?? segment.track.displayName(l),
                                role: segment.speakerRole,
                                segmentCount: groupSegments.count,
                                firstSegmentID: segment.id,
                                hasVoiceprint: hasEmbeddings,
                                isEnrolledProfile: false
                            )
                            if applyToWholeCluster, targetSummary.speakerID != nil {
                                if appState.mergeRecordingSpeakers(from: [targetSummary], to: speaker) {
                                    dismiss()
                                }
                            } else {
                                if appState.moveSpeakerSegments([segment.id], to: speaker, newName: nil) {
                                    dismiss()
                                }
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Text(l.tf("voiceprint.mergeLocalOption", speaker.displayName))
                                    .font(Theme.TypeScale.uiControl)
                                    .foregroundStyle(.primary)
                                Spacer()
                                Text("\(speaker.segmentCount)")
                                    .font(Theme.TypeScale.metaMono)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func candidateHeader(_ title: String) -> some View {
        Text(title)
            .font(Theme.TypeScale.metaCaption)
            .foregroundStyle(.secondary)
            .padding(.top, 2)
    }

    private func profileRow(_ profile: SpeakerProfile, isRecommended: Bool) -> some View {
        Button {
            selectProfile(profile)
        } label: {
            HStack(spacing: 8) {
                Text(SpeakerAvatarFormatter.badgeText(
                    speakerName: profile.name,
                    speakerID: profile.id,
                    track: segment.track,
                    isChinese: l.isChinese
                ))
                .font(Theme.TypeScale.microBadgeBold)
                .foregroundStyle(Theme.accent)
                .frame(width: 22, height: 22)
                .background(Theme.accentTint, in: RoundedRectangle(cornerRadius: 6, style: .continuous))

                Text(profile.name)
                    .font(Theme.TypeScale.listTitle)
                    .foregroundStyle(.primary)
                if !profile.role.isEmpty {
                    Text("· \(profile.role)")
                        .font(Theme.TypeScale.metaCaption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if isRecommended {
                    Text(l.t("voiceprint.voiceMatchBadge"))
                        .font(Theme.TypeScale.microBadge)
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Theme.accentTint, in: Capsule())
                } else {
                    Text(l.tf("voiceprint.sampleCount", profile.sampleCount))
                        .font(Theme.TypeScale.metaMono)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(isRecommended ? Theme.accentBorder : Theme.hairline, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private var scopeSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("", selection: $applyToWholeCluster) {
                Text(l.t("voiceprint.scopeCluster")).tag(true)
                Text(l.t("voiceprint.scopeSingle")).tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .onChange(of: applyToWholeCluster) { _, _ in
                refreshPreview()
            }

            if let plan = previewPlan {
                Label(
                    plan.similarPropagatedCount > 0
                        ? l.tf("voiceprint.previewMatchSimilar", matchedCount, plan.similarPropagatedCount)
                        : l.tf("voiceprint.previewMatchCount", matchedCount),
                    systemImage: "person.2"
                )
                .font(Theme.TypeScale.metaCaption)
                .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var persistenceSection: some View {
        if !hasEmbeddings {
            Label(l.t("voiceprint.noEmbeddingHint"), systemImage: "info.circle")
                .font(Theme.TypeScale.metaCaption)
                .foregroundStyle(.orange)
        } else if !selectedProfileID.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Picker("", selection: $existingSampleMode) {
                    Text(l.t("voiceprint.sampleKeep")).tag(ExistingSampleMode.keep)
                    Text(l.t("voiceprint.sampleAppend")).tag(ExistingSampleMode.append)
                    Text(l.t("voiceprint.sampleRebuild")).tag(ExistingSampleMode.rebuild)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    enrollNewVoiceprint = true
                } label: {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: enrollNewVoiceprint ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(enrollNewVoiceprint ? Theme.accent : .secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(l.t("voiceprint.rememberVoiceTitle"))
                                .font(Theme.TypeScale.uiControlMedium)
                                .foregroundStyle(.primary)
                            Text(l.t("voiceprint.rememberVoiceSub"))
                                .font(Theme.TypeScale.metaCaption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    enrollNewVoiceprint = false
                } label: {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: !enrollNewVoiceprint ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(!enrollNewVoiceprint ? Theme.accent : .secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(l.t("voiceprint.localOnlyTitle"))
                                .font(Theme.TypeScale.uiControlMedium)
                                .foregroundStyle(.primary)
                            Text(l.t("voiceprint.localOnlySub"))
                                .font(Theme.TypeScale.metaCaption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(10)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Theme.hairline, lineWidth: 1)
            )
        }
    }

    private var advancedSection: some View {
        DisclosureGroup(l.t("voiceprint.advancedOptions"), isExpanded: $showAdvanced) {
            VStack(alignment: .leading, spacing: 8) {
                TextField(l.t("voiceprint.role"), text: $role)
                    .textFieldStyle(.roundedBorder)
                TextField(l.t("voiceprint.relationship"), text: $relationship)
                    .textFieldStyle(.roundedBorder)
                TextField(l.t("voiceprint.notes"), text: $notes)
                    .textFieldStyle(.roundedBorder)
                if applyToWholeCluster {
                    Toggle(l.t("voiceprint.propagateSimilar"), isOn: $propagateSimilar)
                        .font(Theme.TypeScale.uiControl)
                        .onChange(of: propagateSimilar) { _, _ in refreshPreview() }
                }
            }
            .padding(.top, 8)
        }
        .font(Theme.TypeScale.metaCaptionMedium)
        .foregroundStyle(.secondary)
    }

    private var footerBar: some View {
        HStack {
            Spacer()
            Button(l.t("action.cancel")) { dismiss() }
                .buttonStyle(SoftButtonStyle())
            Button(l.t(applyToWholeCluster ? "voiceprint.saveTag" : "action.save")) { saveTag() }
                .buttonStyle(PrimaryPillButtonStyle())
                .disabled(trimmedInput.isEmpty && selectedProfileID.isEmpty)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(Theme.window)
    }

    // MARK: - Actions

    private func selectProfile(_ profile: SpeakerProfile) {
        selectedProfileID = profile.id
        inputText = profile.name
        role = profile.role
        relationship = profile.relationship
        notes = profile.notes
        existingSampleMode = .keep
    }

    private func clearSelectedProfile() {
        selectedProfileID = ""
        inputText = ""
        role = segment.speakerRole ?? ""
        relationship = ""
        notes = ""
        existingSampleMode = .keep
    }

    private func saveTag() {
        if !selectedProfileID.isEmpty && existingSampleMode == .rebuild {
            showRebuildConfirmation = true
        } else {
            applyTag()
        }
    }

    private func applyTag() {
        let resolvedName = selectedProfileID.isEmpty
            ? trimmedInput
            : (voiceprints.profiles.first(where: { $0.id == selectedProfileID })?.name ?? trimmedInput)
        appState.tagSpeaker(
            for: segment,
            existingProfileID: selectedProfileID.isEmpty ? nil : selectedProfileID,
            name: resolvedName,
            role: role,
            relationship: relationship,
            notes: notes,
            applyToCluster: applyToWholeCluster,
            propagateSimilar: propagateSimilar,
            replaceExistingVoiceprint: !selectedProfileID.isEmpty && existingSampleMode == .rebuild && hasEmbeddings,
            enrollSingleSegment: selectedProfileID.isEmpty && enrollNewVoiceprint && hasEmbeddings,
            appendExistingVoiceprint: !selectedProfileID.isEmpty && existingSampleMode == .append && hasEmbeddings
        )
    }

    private func refreshPreview() {
        if !applyToWholeCluster {
            let collected = embeddingsBySegmentID[segment.id].map { VoiceprintVector.l2Normalize($0) }
                .map { $0.isEmpty ? [] : [$0] }
                ?? []
            previewPlan = VoiceprintTagPlan(
                matchedSegmentIDs: [segment.id],
                collectedEmbeddings: collected,
                similarPropagatedCount: 0
            )
            return
        }
        previewPlan = VoiceprintTagPlanner.plan(
            for: segment,
            in: targetSegments,
            embeddingsBySegmentID: embeddingsBySegmentID,
            enrolledProfileIDs: Set(voiceprints.profiles.map(\.id)),
            includeSimilarClusters: propagateSimilar
        )
    }
}
