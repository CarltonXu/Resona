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

    @State private var selectedForMerge: Set<String> = []
    @State private var mergeTargetID = ""
    @State private var showingMergeConfirmation = false
    @State private var selectedSpeakerID: String?
    @State private var selectedSegmentIDs: Set<UUID> = []
    @State private var destinationSpeakerID = ""
    @State private var newSpeakerName = ""
    @State private var hideSingleLineUnknown = false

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

    private var mergeSegmentCount: Int {
        let keys = Set(selectedSpeakers.filter { $0.id != mergeTargetID }.map(\.id))
        return segments.filter { keys.contains(speakerKey(for: $0)) }.count
    }

    private var activeSpeaker: SpeakerSummary? {
        guard let selectedSpeakerID else { return nil }
        return speakers.first { $0.id == selectedSpeakerID }
    }

    private var activeSegments: [Segment] {
        guard let activeSpeaker else { return [] }
        return segments.filter { speakerKey(for: $0) == activeSpeaker.id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    SpeakerMergeSuggestions(
                        speakers: speakers,
                        segments: segments,
                        onReview: { ids in
                            showingMergeConfirmation = false
                            mergeTargetID = ""
                            selectedForMerge = ids.intersection(Set(speakers.filter { $0.speakerID != nil }.map(\.id)))
                            setDefaultMergeTarget()
                            showingMergeConfirmation = !selectedForMerge.isEmpty
                        }
                    )
                    mergeSection
                    Divider()
                    HStack(alignment: .top, spacing: 16) {
                        speakerList
                            .frame(width: 300, alignment: .topLeading)
                        Divider()
                        if activeSpeaker != nil {
                            utteranceSection
                        } else {
                            Text(l.isChinese ? "选择参会人查看发言" : "Select a participant to view utterances")
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, minHeight: 180, alignment: .topLeading)
                        }
                    }
                }
                .padding(20)
            }
        }
        .frame(width: 760, height: 560)
        .background(Theme.window)
        .onAppear {
            if selectedSpeakerID == nil { selectedSpeakerID = speakers.first?.id }
            setDefaultMergeTarget()
        }
        .onChange(of: speakers.map(\.id)) { _, ids in
            let valid = Set(ids)
            selectedForMerge = selectedForMerge.intersection(valid)
            if let selectedSpeakerID, !valid.contains(selectedSpeakerID) {
                self.selectedSpeakerID = ids.first
                selectedSegmentIDs.removeAll()
            }
            if !valid.contains(mergeTargetID) { mergeTargetID = "" }
            setDefaultMergeTarget()
        }
        .onChange(of: activeSegments.map(\.id)) { _, ids in
            selectedSegmentIDs = selectedSegmentIDs.intersection(Set(ids))
        }
        .onChange(of: speakerContextKey) { _, _ in
            selectedForMerge.removeAll()
            selectedSegmentIDs.removeAll()
            selectedSpeakerID = nil
            mergeTargetID = ""
            showingMergeConfirmation = false
            destinationSpeakerID = ""
            newSpeakerName = ""
            speakerFilterKey = nil
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "person.2.fill")
                .foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(l.isChinese ? "管理参会人" : "Manage participants")
                    .font(Theme.TypeScale.pageTitle)
                Text(l.isChinese ? "本场 · \(speakers.count) 人 · \(segments.count) 条发言" : "This recording · \(speakers.count) participants · \(segments.count) utterances")
                    .font(Theme.TypeScale.metaCaption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if appState.canUndoSpeakerEdit {
                Button {
                    _ = appState.undoSpeakerEdit()
                } label: {
                    Label(l.isChinese ? "撤销" : "Undo", systemImage: "arrow.uturn.backward")
                }
                .buttonStyle(SoftButtonStyle())
            .help(l.isChinese ? "撤销最近一次参会人修改" : "Undo the latest participant edit")
            .accessibilityLabel(l.isChinese ? "撤销参会人修改" : "Undo participant edit")
            }
            Button(l.isChinese ? "完成" : "Done") { dismiss() }
                .buttonStyle(SoftButtonStyle())
        }
        .padding(20)
    }

    @ViewBuilder
    private var mergeSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(l.isChinese ? "合并参会人" : "Merge participants")
                    .font(Theme.TypeScale.sectionTitle)
                Spacer()
                if !selectedForMerge.isEmpty {
                    Text(l.isChinese ? "已选 \(selectedForMerge.count) 人" : "\(selectedForMerge.count) selected")
                        .font(Theme.TypeScale.metaCaption)
                        .foregroundStyle(.secondary)
                }
            }
            if showingMergeConfirmation && !selectedForMerge.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text(l.isChinese ? "确认时选择保留者；未勾选的人也可以作为目标。" : "Choose the person to keep; an unselected person can also be the target.")
                        .font(Theme.TypeScale.toolbarActionRegular)
                        .foregroundStyle(.secondary)
                    Picker(l.isChinese ? "保留为" : "Keep as", selection: $mergeTargetID) {
                        ForEach(mergeTargets) { speaker in
                            Text(speaker.displayName).tag(speaker.id)
                        }
                    }
                    .pickerStyle(.menu)
                    HStack(spacing: 12) {
                        Label(l.isChinese ? "影响 \(mergeSegmentCount) 条" : "Affects \(mergeSegmentCount) utterances", systemImage: "arrow.triangle.merge")
                        Label(l.isChinese ? "仅本场" : "This recording only", systemImage: "rectangle.inset.filled")
                    }
                    .font(Theme.TypeScale.metaCaption)
                    .foregroundStyle(.secondary)
                    HStack {
                        Button(l.t("action.cancel")) {
                            showingMergeConfirmation = false
                            mergeTargetID = ""
                            setDefaultMergeTarget()
                        }
                        .buttonStyle(SoftButtonStyle())
                        Spacer()
                        Button(l.isChinese ? "确认合并" : "Confirm merge") {
                            guard let target = speakers.first(where: { $0.id == mergeTargetID }) else { return }
                            let sources = selectedSpeakers.filter { $0.id != target.id }
                            guard selectedSpeakers.count >= 2 else { return }
                            if sources.count >= 1,
                               appState.mergeRecordingSpeakers(from: sources, to: target) {
                                selectedForMerge.removeAll()
                                showingMergeConfirmation = false
                                mergeTargetID = ""
                                setDefaultMergeTarget()
                                clearInvalidFilter()
                            }
                        }
                        .buttonStyle(PrimaryPillButtonStyle())
                        .disabled(mergeTargetID.isEmpty || mergeSegmentCount == 0)
                    }
                }
                .padding(12)
                .background(Theme.accentTint, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                HStack {
                    Text(l.isChinese ? "勾选来源后开始合并；列表会随逐字稿实时更新。" : "Select source speakers to start a merge; the list updates with the transcript.")
                        .font(Theme.TypeScale.metaCaption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(l.isChinese ? "合并所选" : "Merge selected") {
                        mergeTargetID = ""
                        setDefaultMergeTarget()
                        showingMergeConfirmation = true
                    }
                    .buttonStyle(PrimaryPillButtonStyle())
                    .disabled(selectedForMerge.count < 2)
                }
            }
        }
    }

    private var speakerList: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(l.isChinese ? "参会人" : "Participants")
                    .font(Theme.TypeScale.sectionTitle)
                Spacer()
                if singleLineUnknownCount > 0 {
                    Toggle(l.tf("speaker.hideFragments", singleLineUnknownCount), isOn: $hideSingleLineUnknown)
                        .toggleStyle(.checkbox)
                        .font(Theme.TypeScale.metaCaption)
                }
            }
            HStack(spacing: 8) {
                if singleLineUnknownCount > 0 {
                    Button(l.t("speaker.selectFragments")) {
                        selectedForMerge.formUnion(speakers.filter { $0.speakerID != nil && !$0.isEnrolledProfile && $0.segmentCount == 1 }.map(\.id))
                        setDefaultMergeTarget()
                    }
                    .buttonStyle(SoftButtonStyle())
                    .controlSize(.small)
                }
                if let onRecluster, speakers.count > 1 {
                    Button {
                        onRecluster()
                    } label: {
                        Label(l.t("speaker.recluster"), systemImage: "wand.and.stars")
                    }
                    .buttonStyle(SoftButtonStyle())
                }
            }
            if activeSpeaker?.speakerID == nil {
                Text(l.isChinese ? "待识别人物请在发言列表多选后单独移动" : "Move unidentified utterances individually from the utterance list")
                    .font(Theme.TypeScale.metaCaption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(visibleSpeakers) { speaker in
                speakerRow(speaker)
            }
        }
    }

    private var visibleSpeakers: [SpeakerSummary] {
        guard hideSingleLineUnknown else { return speakers }
        let visible = speakers.filter { $0.isEnrolledProfile || $0.segmentCount > 1 || $0.id == selectedSpeakerID }
        return visible.isEmpty ? speakers : visible
    }

    private func speakerRow(_ speaker: SpeakerSummary) -> some View {
        let isActive = selectedSpeakerID == speaker.id
        let isSelected = selectedForMerge.contains(speaker.id)
        let representative = representativeSegment(for: speaker)
        return HStack(spacing: 10) {
            Button {
                showingMergeConfirmation = false
                mergeTargetID = ""
                if isSelected { selectedForMerge.remove(speaker.id) }
                else { selectedForMerge.insert(speaker.id) }
                setDefaultMergeTarget()
            } label: {
                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                    .foregroundStyle(isSelected ? Theme.accent : .secondary)
            }
            .buttonStyle(.plain)
            .help(speakerFilterKey == speaker.id
                  ? (l.isChinese ? "清除筛选" : "Clear filter")
                  : (l.isChinese ? "筛选此参会人" : "Filter this participant"))
            .accessibilityLabel(speakerFilterKey == speaker.id
                                ? (l.isChinese ? "清除参会人筛选" : "Clear participant filter")
                                : (l.isChinese ? "筛选\(speaker.displayName)" : "Filter \(speaker.displayName)"))
            .disabled(speaker.speakerID == nil)
            .help(speaker.speakerID == nil
                 ? (l.isChinese ? "待识别人物请在发言列表多选后移动" : "Move unidentified utterances from the utterance list")
                 : "")
            Button {
                selectedSpeakerID = speaker.id
                selectedSegmentIDs.removeAll()
                destinationSpeakerID = ""
            } label: {
                HStack(spacing: 8) {
                    Text(SpeakerAvatarFormatter.badgeText(speakerName: speaker.displayName, speakerID: speaker.speakerID, track: speaker.track, isChinese: l.isChinese))
                        .font(Theme.TypeScale.microBadgeBold)
                        .foregroundStyle(.white)
                        .frame(width: 24, height: 24)
                        .background(Theme.accent, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(speaker.displayName).font(Theme.TypeScale.listTitle)
                        Text(l.isChinese ? "\(speaker.segmentCount) 条 · \(duration(for: speaker))" : "\(speaker.segmentCount) utterances · \(duration(for: speaker))")
                            .font(Theme.TypeScale.metaMono)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .buttonStyle(.plain)
            Spacer()
            if let representative {
                SpeakerPreviewButton(segment: representative)
                    .accessibilityLabel(l.isChinese ? "试听\(speaker.displayName)" : "Preview \(speaker.displayName)")
            }
            Button {
                speakerFilterKey = speakerFilterKey == speaker.id ? nil : speaker.id
            } label: {
                Image(systemName: speakerFilterKey == speaker.id ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    .foregroundStyle(speakerFilterKey == speaker.id ? Theme.accent : .secondary)
            }
            .buttonStyle(.plain)
            if let representative {
                Button {
                    dismiss()
                    DispatchQueue.main.async { onTag(representative) }
                } label: {
                    Image(systemName: "pencil")
                }
                .buttonStyle(.plain)
                .help(l.isChinese ? "编辑\(speaker.displayName)" : "Edit \(speaker.displayName)")
                .accessibilityLabel(l.isChinese ? "编辑\(speaker.displayName)" : "Edit \(speaker.displayName)")
            }
        }
        .padding(10)
        .background(isActive ? Theme.accentTint : Theme.subtleFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder
    private var utteranceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(l.isChinese ? "发言列表" : "Utterances")
                    .font(Theme.TypeScale.sectionTitle)
                Spacer()
                Text(l.isChinese ? "已选 \(selectedSegmentIDs.count) 条" : "\(selectedSegmentIDs.count) selected")
                    .font(Theme.TypeScale.metaCaption)
                    .foregroundStyle(.secondary)
            }
            batchMoveBar
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(activeSegments) { segment in
                        HStack(spacing: 8) {
                            Button {
                                if selectedSegmentIDs.contains(segment.id) { selectedSegmentIDs.remove(segment.id) }
                                else { selectedSegmentIDs.insert(segment.id) }
                            } label: {
                                Image(systemName: selectedSegmentIDs.contains(segment.id) ? "checkmark.square.fill" : "square")
                                    .foregroundStyle(selectedSegmentIDs.contains(segment.id) ? Theme.accent : .secondary)
                            }
                            .buttonStyle(.plain)
                            SpeakerPreviewButton(segment: segment)
                            Text("\(segment.timeLabel)  \(segment.text)")
                                .font(Theme.TypeScale.toolbarActionRegular)
                                .lineLimit(2)
                            Spacer()
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
            .frame(height: 300)
        }
    }

    @ViewBuilder
    private var batchMoveBar: some View {
        if !selectedSegmentIDs.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Picker(l.isChinese ? "移到" : "Move to", selection: $destinationSpeakerID) {
                        Text(l.isChinese ? "选择人物" : "Choose person").tag("")
                        ForEach(speakers.filter { $0.id != selectedSpeakerID && $0.speakerID != nil }) { speaker in
                            Text(speaker.displayName).tag(speaker.id)
                        }
                    }
                    .pickerStyle(.menu)
                    HStack {
                        TextField(l.isChinese ? "输入新名字" : "New name", text: $newSpeakerName)
                            .textFieldStyle(.roundedBorder)
                        Button(l.isChinese ? "移到所选人物" : "Move to person") {
                            guard let target = speakers.first(where: { $0.id == destinationSpeakerID }) else { return }
                            if appState.moveSpeakerSegments(selectedSegmentIDs, to: target, newName: nil) {
                                selectedSegmentIDs.removeAll()
                                clearInvalidFilter()
                            }
                        }
                        .buttonStyle(SoftButtonStyle())
                        .disabled(destinationSpeakerID.isEmpty)
                        .help(l.isChinese ? "将选中发言移到所选人物" : "Move selected utterances to the chosen person")
                    }
                    HStack {
                        Button(l.isChinese ? "新建本场人物" : "Create local person") {
                            let name = newSpeakerName.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !name.isEmpty else { return }
                            if appState.moveSpeakerSegments(selectedSegmentIDs, to: nil, newName: name) {
                                selectedSegmentIDs.removeAll()
                                newSpeakerName = ""
                                clearInvalidFilter()
                            }
                        }
                        .buttonStyle(SoftButtonStyle())
                        Button(l.isChinese ? "设为待识别" : "Mark unidentified") {
                            if appState.moveSpeakerSegments(selectedSegmentIDs, to: nil, newName: nil) {
                                selectedSegmentIDs.removeAll()
                                clearInvalidFilter()
                            }
                        }
                        .buttonStyle(SoftButtonStyle())
                    }
                }
                .padding(12)
                .background(Theme.subtleFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    private func speakerKey(for segment: Segment) -> String {
        segment.speakerID ?? "__track_\(segment.track.rawValue)"
    }

    private func representativeSegment(for speaker: SpeakerSummary) -> Segment? {
        segments.filter { speakerKey(for: $0) == speaker.id }.max { $0.text.count < $1.text.count }
    }

    private func duration(for speaker: SpeakerSummary) -> String {
        let seconds = segments.filter { speakerKey(for: $0) == speaker.id }
            .reduce(0) { $0 + max(0, $1.end - $1.start) }
        return seconds >= 60 ? String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60) : String(format: "%.1fs", seconds)
    }

    private func setDefaultMergeTarget() {
        guard !selectedForMerge.isEmpty else { mergeTargetID = ""; return }
        if showingMergeConfirmation,
           speakers.contains(where: { $0.id == mergeTargetID && $0.speakerID != nil }) {
            return
        }
        let chosen = selectedSpeakers
        let preferred = chosen
            .filter(\.isEnrolledProfile)
            .max { durationSeconds(for: $0) < durationSeconds(for: $1) }
        mergeTargetID = (preferred ?? chosen.max { durationSeconds(for: $0) < durationSeconds(for: $1) })?.id ?? ""
    }

    private func durationSeconds(for speaker: SpeakerSummary) -> Double {
        segments.filter { speakerKey(for: $0) == speaker.id }
            .reduce(0) { $0 + max(0, $1.end - $1.start) }
    }

    private func clearInvalidFilter() {
        if let speakerFilterKey,
           !speakers.contains(where: { $0.id == speakerFilterKey }) {
            self.speakerFilterKey = nil
        }
    }
}
