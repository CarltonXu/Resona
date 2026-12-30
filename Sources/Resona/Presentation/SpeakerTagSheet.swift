import SwiftUI

struct SpeakerTagSheet: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var session: SessionStore
    @EnvironmentObject var voiceprints: VoiceprintStore
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let segment: Segment

    @State private var selectedProfileID: String = ""
    @State private var name: String = ""
    @State private var role: String = ""
    @State private var relationship: String = ""
    @State private var notes: String = ""
    @State private var applyToWholeCluster: Bool = false
    @State private var propagateSimilar: Bool = false
    @State private var rebuildVoiceprint: Bool = false
    @State private var appendVoiceprint: Bool = false
    @State private var enrollSingleLine: Bool = false
    @State private var showAdvanced = false
    @State private var showRebuildConfirmation = false
    @State private var profileQuery = ""
    @State private var previewPlan: VoiceprintTagPlan?
    @State private var targetSegments: [Segment] = []
    @State private var embeddingsBySegmentID: [UUID: [Float]] = [:]

    private var l: L10n { settings.l10n }

    private var recentProfiles: [SpeakerProfile] {
        let matchingProfiles = voiceprints.profiles
            .sorted { $0.updatedAt > $1.updatedAt }
            .filter { profileQuery.isEmpty || $0.name.localizedCaseInsensitiveContains(profileQuery) }
        let visibleProfiles = profileQuery.isEmpty ? Array(matchingProfiles.prefix(5)) : matchingProfiles
        let suggestedIDs = Set(similarProfiles.map(\.id))
        return visibleProfiles.filter { !suggestedIDs.contains($0.id) }
    }

    private var similarProfiles: [SpeakerProfile] {
        guard let embedding = embeddingsBySegmentID[segment.id] else { return [] }
        let decision = VoiceprintPolicy.explainProfileMatch(
            embedding: embedding, profiles: voiceprints.profiles,
            threshold: VoiceprintPolicy.profileThreshold(for: segment)
        )
        guard let profile = decision.acceptedProfile, profile.id != selectedProfileID,
              profileQuery.isEmpty || profile.name.localizedCaseInsensitiveContains(profileQuery) else { return [] }
        return [profile]
    }

    private var matchedCount: Int {
        previewPlan?.matchedSegmentIDs.count ?? 1
    }

    private var hasEmbeddings: Bool {
        !(previewPlan?.collectedEmbeddings.isEmpty ?? true)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(l.t("voiceprint.whoIsThis"))
                        .font(Theme.TypeScale.pageTitle)

                    HStack(alignment: .top, spacing: 10) {
                        Text("“\(segment.text)”")
                            .font(Theme.TypeScale.uiControl)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                        SpeakerPreviewButton(segment: segment)
                    }

                    TextField(l.t("voiceprint.nameSearch"), text: $profileQuery)
                        .textFieldStyle(.roundedBorder)

                    if !similarProfiles.isEmpty {
                        profileSection(title: l.t("voiceprint.similarCandidates"), profiles: similarProfiles)
                    }

                    if !recentProfiles.isEmpty {
                        profileSection(title: l.t("voiceprint.recentProfiles"), profiles: recentProfiles)
                    }

                    if selectedProfileID.isEmpty {
                        TextField(l.t("voiceprint.name"), text: $name)
                            .textFieldStyle(.roundedBorder)
                    } else {
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(Theme.accent)
                            Text(name)
                                .font(Theme.TypeScale.uiControl)
                            Spacer()
                            Button(l.t("voiceprint.changeProfile")) { clearSelectedProfile() }
                                .buttonStyle(.link)
                        }
                    }

                    Picker("", selection: $applyToWholeCluster) {
                        Text(l.t("voiceprint.scopeSingle")).tag(false)
                        Text(l.t("voiceprint.scopeCluster")).tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .onChange(of: applyToWholeCluster) { _, _ in
                        enrollSingleLine = false
                        rebuildVoiceprint = false
                        appendVoiceprint = false
                        refreshPreview()
                    }

                    if let plan = previewPlan {
                        Label(
                            plan.similarPropagatedCount > 0
                                ? l.tf("voiceprint.previewMatchSimilar", matchedCount, plan.similarPropagatedCount)
                                : l.tf("voiceprint.previewMatchCount", matchedCount),
                            systemImage: "person.2"
                        )
                        .font(Theme.TypeScale.toolbarActionRegular)
                        .foregroundStyle(.secondary)
                    }

                    DisclosureGroup(l.t("voiceprint.advancedOptions"), isExpanded: $showAdvanced) {
                        VStack(alignment: .leading, spacing: 10) {
                            TextField(l.t("voiceprint.role"), text: $role)
                                .textFieldStyle(.roundedBorder)

                            if (selectedProfileID.isEmpty && enrollSingleLine) || !selectedProfileID.isEmpty && rebuildVoiceprint {
                                TextField(l.t("voiceprint.relationship"), text: $relationship)
                                    .textFieldStyle(.roundedBorder)
                                TextField(l.t("voiceprint.notes"), text: $notes)
                                    .textFieldStyle(.roundedBorder)
                            }

                            if applyToWholeCluster {
                                Toggle(l.t("voiceprint.propagateSimilar"), isOn: $propagateSimilar)
                                    .onChange(of: propagateSimilar) { _, _ in refreshPreview() }
                            }

                            if selectedProfileID.isEmpty && hasEmbeddings {
                                Toggle(
                                    l.t(applyToWholeCluster ? "voiceprint.enrollForCluster" : "voiceprint.enrollSingleLine"),
                                    isOn: $enrollSingleLine
                                )
                            }

                            if !selectedProfileID.isEmpty && hasEmbeddings {
                                Toggle(l.t("voiceprint.appendExisting"), isOn: Binding(
                                    get: { appendVoiceprint },
                                    set: { value in
                                        appendVoiceprint = value
                                        if value { rebuildVoiceprint = false }
                                    }
                                ))
                                Toggle(l.t("voiceprint.rebuildExisting"), isOn: Binding(
                                    get: { rebuildVoiceprint },
                                    set: { value in
                                        rebuildVoiceprint = value
                                        if value { appendVoiceprint = false }
                                    }
                                ))
                            }

                            if !hasEmbeddings {
                                Label(l.t("voiceprint.noEmbeddingHint"), systemImage: "info.circle")
                                    .font(Theme.TypeScale.toolbarActionRegular)
                                    .foregroundStyle(.orange)
                            }
                        }
                        .padding(.top, 8)
                    }
                }
                .padding(20)
            }

            HStack {
                Spacer()
                Text(l.t(rebuildVoiceprint || appendVoiceprint || enrollSingleLine ? "voiceprint.saveScopeProfile" : "voiceprint.saveScopeRecording"))
                    .font(Theme.TypeScale.metaCaption)
                    .foregroundStyle(.secondary)
                Button(l.t("action.cancel")) { dismiss() }
                    .buttonStyle(SoftButtonStyle())
                Button(l.t(applyToWholeCluster ? "voiceprint.saveTag" : "action.save")) { saveTag() }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && selectedProfileID.isEmpty)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .background(.bar)
            .frame(maxWidth: .infinity)
        }
        .frame(width: 450, height: 540)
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
            if let sid = segment.speakerID,
               let existing = voiceprints.profiles.first(where: { $0.id == sid }) {
                selectProfile(existing)
            } else {
                name = segment.speakerName ?? ""
                if let segRole = segment.speakerRole, !segRole.isEmpty {
                    role = segRole
                }
            }
            refreshPreview()
        }
        .onChange(of: hasEmbeddings) { _, available in
            guard !available else { return }
            appendVoiceprint = false
            rebuildVoiceprint = false
            enrollSingleLine = false
        }
    }

    private func profileSection(title: String, profiles: [SpeakerProfile]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(Theme.TypeScale.metaCaption)
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(profiles) { profile in
                        Button {
                            selectProfile(profile)
                        } label: {
                            Text(profile.name)
                                .lineLimit(1)
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
        }
    }

    private func selectProfile(_ profile: SpeakerProfile) {
        selectedProfileID = profile.id
        name = profile.name
        profileQuery = ""
        role = profile.role
        relationship = profile.relationship
        notes = profile.notes
        enrollSingleLine = false
        rebuildVoiceprint = false
        appendVoiceprint = false
    }

    private func clearSelectedProfile() {
        selectedProfileID = ""
        profileQuery = ""
        name = ""
        role = segment.speakerRole ?? ""
        relationship = ""
        notes = ""
        enrollSingleLine = false
        rebuildVoiceprint = false
        appendVoiceprint = false
    }

    private func saveTag() {
        if rebuildVoiceprint {
            showRebuildConfirmation = true
        } else {
            applyTag()
        }
    }

    private func applyTag() {
        appState.tagSpeaker(
            for: segment,
            existingProfileID: selectedProfileID.isEmpty ? nil : selectedProfileID,
            name: name,
            role: role,
            relationship: relationship,
            notes: notes,
            applyToCluster: applyToWholeCluster,
            propagateSimilar: propagateSimilar,
            replaceExistingVoiceprint: rebuildVoiceprint && hasEmbeddings,
            enrollSingleSegment: enrollSingleLine && hasEmbeddings,
            appendExistingVoiceprint: appendVoiceprint && hasEmbeddings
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
