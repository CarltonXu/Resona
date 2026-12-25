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

    private var l: L10n { settings.l10n }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(l.t("voiceprint.tagTitle"))
                .font(.title3.weight(.bold))

            Text("“\(segment.text)”")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)

            if !voiceprints.profiles.isEmpty {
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
                    }
                }
            }

            TextField(l.t("voiceprint.name"), text: $name)
                .textFieldStyle(.roundedBorder)
            TextField(l.t("voiceprint.role"), text: $role)
                .textFieldStyle(.roundedBorder)
            TextField(l.t("voiceprint.relationship"), text: $relationship)
                .textFieldStyle(.roundedBorder)
            TextField(l.t("voiceprint.notes"), text: $notes)
                .textFieldStyle(.roundedBorder)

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
                        notes: notes
                    )
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .disabled(selectedProfileID.isEmpty && name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}
