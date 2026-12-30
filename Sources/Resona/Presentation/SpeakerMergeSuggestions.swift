import SwiftUI

struct SpeakerMergeSuggestions: View {
    private struct InputID: Hashable {
        let directoryID: String
        let speakerIDs: [String]
        let segmentCount: Int
        let embeddingCount: Int
        let lockedCount: Int
        let lastSegmentID: UUID?
    }

    private struct TaskID: Hashable {
        let input: InputID
        let exclusionRevision: Int
    }

    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var session: SessionStore
    @EnvironmentObject private var settings: AppSettings

    let speakers: [SpeakerSummary]
    let segments: [Segment]
    let onReview: (Set<String>) -> Void

    @State private var suggestion: SpeakerMergeSuggestion?
    @State private var hiddenPairKeys: Set<String> = []
    @State private var hiddenDirectoryID = ""
    @State private var exclusionRevision = 0

    private var l: L10n { settings.l10n }

    private var recordingDirectory: URL? {
        if session.isActive && session.viewingLiveSession {
            return session.currentDirectory
        }
        guard let recording = library.selectedRecording else { return nil }
        return appState.store.directory(for: recording)
    }

    private var embeddings: [UUID: [Float]] {
        if session.isActive && session.viewingLiveSession {
            return session.currentSessionEmbeddings
        }
        return library.selectedEmbeddings
    }

    private var directoryID: String {
        guard let path = recordingDirectory?.path else { return "live" }
        return AITaskInputRevision.fingerprint([path])
    }

    private var inputID: InputID {
        InputID(
            directoryID: directoryID,
            speakerIDs: speakers.map(\.id),
            segmentCount: segments.count,
            embeddingCount: embeddings.count,
            lockedCount: segments.reduce(into: 0) { count, segment in
                if segment.speakerLocked { count += 1 }
            },
            lastSegmentID: segments.last?.id
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            if let suggestion, isCurrentSuggestion(suggestion) {
                suggestionRow(suggestion)
            }
            Color.clear
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        .task(id: TaskID(input: inputID, exclusionRevision: exclusionRevision)) {
            await refreshSuggestion(for: inputID)
        }
        .onChange(of: inputID) { _, _ in
            suggestion = nil
        }
    }

    private func isCurrentSuggestion(_ suggestion: SpeakerMergeSuggestion) -> Bool {
        speakers.contains { $0.id == suggestion.firstSpeakerID }
            && speakers.contains { $0.id == suggestion.secondSpeakerID }
    }

    @ViewBuilder
    private func suggestionRow(_ suggestion: SpeakerMergeSuggestion) -> some View {
        let first = speakers.first { $0.id == suggestion.firstSpeakerID }
        let second = speakers.first { $0.id == suggestion.secondSpeakerID }
        if let first, let second {
            HStack(spacing: 8) {
                Image(systemName: "person.2.wave.2")
                    .foregroundStyle(Theme.accent)
                Text(l.isChinese ? "疑似同一人" : "Possibly the same person")
                    .font(Theme.TypeScale.uiControlMedium)
                Text("\(first.displayName) · \(second.displayName)")
                    .font(Theme.TypeScale.toolbarActionRegular)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button(l.isChinese ? "查看" : "Review") {
                    onReview([first.id, second.id])
                }
                .buttonStyle(.borderless)
                Button(l.isChinese ? "不是同一人" : "Not the same") {
                    exclude(suggestion)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
            }
            .font(Theme.TypeScale.toolbarActionRegular)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Theme.accentTint, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
    }

    @MainActor
    private func refreshSuggestion(for input: InputID) async {
        suggestion = nil
        if hiddenDirectoryID != input.directoryID {
            hiddenDirectoryID = input.directoryID
            hiddenPairKeys = []
        }
        let snapshotSpeakers = speakers
        let snapshotSegments = segments
        let snapshotEmbeddings = embeddings
        let excluded = hiddenPairKeys.union(loadExcludedPairs())
        let result = await Task.detached(priority: .utility) {
            SpeakerMergeSuggestionCore.bestSuggestion(
                speakers: snapshotSpeakers,
                segments: snapshotSegments,
                embeddingsBySegmentID: snapshotEmbeddings,
                excludedPairs: excluded
            )
        }.value
        guard !Task.isCancelled, input == inputID else { return }
        suggestion = result
    }

    private func exclude(_ suggestion: SpeakerMergeSuggestion) {
        let key = suggestion.id
        hiddenPairKeys.insert(key)
        self.suggestion = nil
        exclusionRevision += 1
        if let directory = recordingDirectory {
            var pairs = Set(UserDefaults.standard.stringArray(forKey: defaultsKey(directory)) ?? [])
            if pairs.insert(key).inserted {
                UserDefaults.standard.set(Array(pairs), forKey: defaultsKey(directory))
            }
        }
    }

    private func loadExcludedPairs() -> Set<String> {
        guard let directory = recordingDirectory else { return [] }
        return Set(UserDefaults.standard.stringArray(forKey: defaultsKey(directory)) ?? [])
    }

    private func defaultsKey(_ directory: URL) -> String {
        "resona.speakerMergeSuggestions.excluded.\(AITaskInputRevision.fingerprint([directory.path]))"
    }
}
