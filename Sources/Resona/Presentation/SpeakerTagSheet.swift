import SwiftUI

struct SpeakerTagSheet: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var session: SessionStore
    @EnvironmentObject var voiceprints: VoiceprintStore
    @EnvironmentObject var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    let segment: Segment

    @State private var selectedProfileID: String = ""
    @State private var name: String = ""
    @State private var role: String = ""
    @State private var relationship: String = ""
    @State private var notes: String = ""
    @State private var applyToWholeCluster: Bool = true
    @State private var propagateSimilar: Bool = false
    @State private var rebuildVoiceprint: Bool = false
    @State private var enrollSingleLine: Bool = true
    @State private var previewPlan: VoiceprintTagPlan?
    @State private var confirmDeleteProfile = false

    private var l: L10n { settings.l10n }

    private var matchedCount: Int {
        previewPlan?.matchedSegmentIDs.count ?? 1
    }

    private var hasEmbeddings: Bool {
        !(previewPlan?.collectedEmbeddings.isEmpty ?? true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(l.t("voiceprint.tagTitle"))
                .font(Theme.TypeScale.pageTitle)

            Text("“\(segment.text)”")
                .font(Theme.TypeScale.uiControl)
                .foregroundStyle(.secondary)
                .lineLimit(2)

            if !voiceprints.profiles.isEmpty {
                HStack(spacing: 8) {
                    Picker(l.t("voiceprint.selectExisting"), selection: $selectedProfileID) {
                        Text(l.t("voiceprint.orCreate")).tag("")
                        ForEach(voiceprints.profiles) { p in
                            let suffix = p.role.isEmpty ? "" : " (\(p.role))"
                            Text("\(p.name)\(suffix)").tag(p.id)
                        }
                    }
                    .onChange(of: selectedProfileID) { _, newID in
                        if let p = voiceprints.profiles.first(where: { $0.id == newID }) {
                            name = p.name
                            role = p.role
                            relationship = p.relationship
                            notes = p.notes
                            rebuildVoiceprint = false
                        } else {
                            name = ""
                            role = segment.speakerRole ?? ""
                            relationship = ""
                            notes = ""
                            rebuildVoiceprint = false
                            if let sid = segment.speakerID,
                               voiceprints.profiles.contains(where: { $0.id == sid }) {
                                // Separating/re-creating from an already-enrolled speaker defaults to
                                // this utterance only so other utterances of that speaker stay intact.
                                applyToWholeCluster = false
                                enrollSingleLine = true
                            }
                        }
                        refreshPreview()
                    }
                    if !selectedProfileID.isEmpty {
                        Button(role: .destructive) {
                            confirmDeleteProfile = true
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .help(l.t("voiceprint.deleteProfile"))
                    }
                }
                Text(selectedProfileID.isEmpty
                     ? l.t("voiceprint.modeCreate")
                     : l.tf("voiceprint.modeUpdate",
                            voiceprints.profiles.first { $0.id == selectedProfileID }?.name ?? ""))
                    .font(Theme.TypeScale.metaCaption)
                    .foregroundStyle(selectedProfileID.isEmpty ? Color.secondary : Theme.accent)
            } else {
                Text(l.t("voiceprint.modeCreate"))
                    .font(Theme.TypeScale.metaCaption)
                    .foregroundStyle(.secondary)
            }

            TextField(l.t("voiceprint.name"), text: $name)
                .textFieldStyle(.roundedBorder)
            TextField(l.t("voiceprint.role"), text: $role)
                .textFieldStyle(.roundedBorder)
            TextField(l.t("voiceprint.relationship"), text: $relationship)
                .textFieldStyle(.roundedBorder)
            TextField(l.t("voiceprint.notes"), text: $notes)
                .textFieldStyle(.roundedBorder)

            Picker("", selection: $applyToWholeCluster) {
                Text(l.t("voiceprint.scopeCluster")).tag(true)
                Text(l.t("voiceprint.scopeSingle")).tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .onChange(of: applyToWholeCluster) { _, _ in
                refreshPreview()
            }

            if applyToWholeCluster {
                Toggle(l.t("voiceprint.propagateSimilar"), isOn: $propagateSimilar)
                    .font(Theme.TypeScale.uiControl)
                    .onChange(of: propagateSimilar) { _, _ in
                        refreshPreview()
                    }
            } else if selectedProfileID.isEmpty && hasEmbeddings {
                Toggle(l.t("voiceprint.enrollSingleLine"), isOn: $enrollSingleLine)
                    .font(Theme.TypeScale.uiControl)
            }

            if !selectedProfileID.isEmpty && hasEmbeddings {
                Toggle(l.t("voiceprint.rebuildExisting"), isOn: $rebuildVoiceprint)
                    .font(Theme.TypeScale.uiControl)
            }

            VStack(alignment: .leading, spacing: 4) {
                if !applyToWholeCluster {
                    Label(
                        selectedProfileID.isEmpty && enrollSingleLine && hasEmbeddings
                            ? l.t("voiceprint.modeCreate")
                            : l.t("voiceprint.singleLineHint"),
                        systemImage: "text.line.first.and.arrowtriangle.forward"
                    )
                    .font(Theme.TypeScale.toolbarActionRegular)
                    .foregroundStyle(.secondary)
                } else if let plan = previewPlan {
                    if plan.similarPropagatedCount > 0 {
                        Label(
                            l.tf("voiceprint.previewMatchSimilar", matchedCount, plan.similarPropagatedCount),
                            systemImage: "waveform.and.person.filled"
                        )
                        .font(Theme.TypeScale.toolbarActionRegular)
                        .foregroundStyle(Theme.accent)
                    } else {
                        Label(
                            l.tf("voiceprint.previewMatchCount", matchedCount),
                            systemImage: "person.wave.2"
                        )
                        .font(Theme.TypeScale.toolbarActionRegular)
                        .foregroundStyle(.secondary)
                    }
                    if !hasEmbeddings && selectedProfileID.isEmpty {
                        Label(l.t("voiceprint.noEmbeddingHint"), systemImage: "info.circle")
                            .font(Theme.TypeScale.toolbarActionRegular)
                            .foregroundStyle(.orange)
                    }
                }
            }

            HStack {
                Spacer()
                Button(l.t("action.cancel")) { dismiss() }
                    .buttonStyle(SoftButtonStyle())
                Button(l.t("voiceprint.saveTag")) {
                    appState.tagSpeaker(
                        for: segment,
                        existingProfileID: selectedProfileID.isEmpty ? nil : selectedProfileID,
                        name: name,
                        role: role,
                        relationship: relationship,
                        notes: notes,
                        applyToCluster: applyToWholeCluster,
                        propagateSimilar: propagateSimilar,
                        replaceExistingVoiceprint: rebuildVoiceprint,
                        enrollSingleSegment: enrollSingleLine
                    )
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .disabled(selectedProfileID.isEmpty && name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 450)
        .onAppear {
            if let sid = segment.speakerID,
               let existing = voiceprints.profiles.first(where: { $0.id == sid }) {
                selectedProfileID = existing.id
                name = existing.name
                role = existing.role
                relationship = existing.relationship
                notes = existing.notes
            } else {
                if let segRole = segment.speakerRole, !segRole.isEmpty {
                    role = segRole
                }
            }
            refreshPreview()
        }
        .confirmationDialog(
            l.t("voiceprint.deleteConfirmTitle"),
            isPresented: $confirmDeleteProfile,
            titleVisibility: .visible
        ) {
            Button(l.t("action.delete"), role: .destructive) {
                appState.deleteVoiceprintProfile(
                    id: selectedProfileID,
                    clearCurrentSelection: true
                )
                dismiss()
            }
            Button(l.t("action.cancel"), role: .cancel) {}
        } message: {
            Text(l.t("voiceprint.deleteConfirmBody"))
        }
    }

    private func refreshPreview() {
        previewPlan = appState.speakerTagPreview(
            for: segment,
            applyToCluster: applyToWholeCluster,
            propagateSimilar: propagateSimilar
        )
    }
}
