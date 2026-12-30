import AppKit
import SwiftUI

/// Grouped same-speaker turn rendering one shared avatar, inline header status
/// (speaker icon + jump badge), continuous full-width flowing original prose,
/// and continuous flowing translation below when enabled.
struct TranscriptTurnView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var session: SessionStore
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var library: LibraryStore
    let group: TranscriptTurnGroup
    var searchQuery: String = ""

    @State private var editingSegmentID: UUID?
    @State private var editDraft = ""

    private var l: L10n { settings.l10n }
    private var leadSegment: Segment { group.firstSegment }
    private var trackColor: Color { Theme.speakerColor(for: leadSegment) }
    private var isPartialTurn: Bool {
        group.segments.count == 1 && leadSegment.isPartial
    }
    private var activeSegment: Segment? {
        guard !isPartialTurn, let id = library.activePlaybackSegmentID else { return nil }
        return group.segments.first { $0.id == id }
    }
    private var jumpedSegment: Segment? {
        guard !isPartialTurn, let id = appState.jumpedSegmentID else { return nil }
        return group.segments.first { $0.id == id }
    }
    private var editingSegment: Segment? {
        guard let editingSegmentID else { return nil }
        return group.segments.first { $0.id == editingSegmentID }
    }
    private var canInteractiveSeek: Bool {
        !session.isActive && library.playback.hasAudio && !isPartialTurn
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            SpeakerTurnAvatar(
                segment: leadSegment,
                trackColor: trackColor,
                isChinese: l.isChinese,
                onTag: {
                    if !leadSegment.isPartial {
                        appState.taggingSegment = leadSegment
                    }
                }
            )
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 6) {
                SpeakerTurnHeader(
                    segment: leadSegment,
                    timeText: turnTimeLabel,
                    trackColor: trackColor,
                    isChinese: l.isChinese,
                    isPlayingActive: activeSegment != nil,
                    isJumpedTarget: jumpedSegment != nil,
                    locatedLabel: l.t("transcript.locatedBadge"),
                    onTag: {
                        if !leadSegment.isPartial {
                            appState.taggingSegment = leadSegment
                        }
                    },
                    onDismissJump: {
                        appState.clearJumpedSegmentHighlight()
                    }
                )

                if isPartialTurn {
                    partialBody
                } else {
                    finalizedBody
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var turnTimeLabel: String {
        guard group.segments.count > 1, let last = group.segments.last else {
            return group.startLabel
        }
        let endLabel = last.timeLabel
        return endLabel == group.startLabel
            ? group.startLabel
            : "\(group.startLabel)–\(endLabel)"
    }

    @ViewBuilder
    private var partialBody: some View {
        if settings.showOriginal {
            HStack(spacing: 4) {
                Text(leadSegment.text)
                    .font(Theme.TypeScale.readingItalic)
                    .foregroundStyle(.secondary)
                Text("…").foregroundStyle(.secondary)
            }
        }
        if settings.showTranslation,
           let translation = leadSegment.translation,
           !translation.isEmpty {
            translationContainer {
                Text(translation)
                    .font(Theme.TypeScale.uiControl)
                    .foregroundStyle(.secondary)
                    .lineSpacing(3.5)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private var finalizedBody: some View {
        let originalComposed = TranscriptParagraphComposer.composeOriginal(from: group.segments)
        let translationComposed = TranscriptParagraphComposer.composeTranslation(from: group.segments)
        let firstError = group.segments.compactMap(\.translationError).first(where: { !$0.isEmpty })

        if settings.showOriginal && !originalComposed.text.isEmpty {
            if canInteractiveSeek {
                TurnParagraphSection(
                    composed: originalComposed,
                    segments: group.segments,
                    activeSegment: activeSegment,
                    jumpedSegmentID: jumpedSegment?.id,
                    searchQuery: searchQuery,
                    playback: library.playback,
                    highlightColor: trackColor,
                    textColor: .labelColor,
                    font: Theme.TypeScale.readingBodyNS,
                    fillAlpha: 0.20,
                    headAlpha: 0.36,
                    menuStrings: menuStrings,
                    onSeekTime: { library.playback.seek(to: $0) },
                    onCopyLine: { appState.copyText($0.text) },
                    onCopyTurn: { appState.copyText(originalComposed.text) },
                    onEditSegment: { beginEditing($0) },
                    onRestoreOriginal: { appState.restoreSegmentOriginalText(segmentID: $0.id) },
                    onTagSpeaker: { appState.taggingSegment = $0 },
                    onPlayFromHere: {
                        library.playback.seek(to: $0.start)
                        library.playback.play()
                    }
                )
            } else {
                Text(liveAttributedParagraph(
                    composed: originalComposed,
                    jumpedID: jumpedSegment?.id,
                    searchQuery: searchQuery,
                    baseColor: .primary
                ))
                .font(Theme.TypeScale.readingBody)
                .lineSpacing(4.5)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contextMenu { liveContextMenu(fullText: originalComposed.text) }
            }
        }

        if let target = editingSegment {
            SegmentInlineEditor(
                originalText: target.text,
                draft: $editDraft,
                saveTitle: l.t("action.save"),
                cancelTitle: l.t("action.cancel"),
                l: l,
                onSave: { pair in
                    appState.updateSegmentText(
                        segmentID: target.id,
                        newText: editDraft,
                        addToGlossaryPair: pair
                    )
                    editingSegmentID = nil
                },
                onCancel: {
                    editingSegmentID = nil
                }
            )
            .padding(.top, 2)
        }

        if settings.showTranslation {
            if !translationComposed.text.isEmpty {
                translationContainer {
                    if canInteractiveSeek {
                        TurnParagraphSection(
                            composed: translationComposed,
                            segments: group.segments,
                            activeSegment: activeSegment,
                            jumpedSegmentID: jumpedSegment?.id,
                            searchQuery: searchQuery,
                            playback: library.playback,
                            highlightColor: trackColor,
                            textColor: .secondaryLabelColor,
                            font: Theme.TypeScale.translationNS,
                            fillAlpha: 0.14,
                            headAlpha: 0.26,
                            menuStrings: menuStrings,
                            onSeekTime: { library.playback.seek(to: $0) },
                            onCopyLine: { appState.copyText($0.translation ?? $0.text) },
                            onCopyTurn: { appState.copyText(translationComposed.text) },
                            onEditSegment: { beginEditing($0) },
                            onRestoreOriginal: { appState.restoreSegmentOriginalText(segmentID: $0.id) },
                            onTagSpeaker: { appState.taggingSegment = $0 },
                            onPlayFromHere: {
                                library.playback.seek(to: $0.start)
                                library.playback.play()
                            }
                        )
                    } else {
                        Text(liveAttributedParagraph(
                            composed: translationComposed,
                            jumpedID: jumpedSegment?.id,
                            searchQuery: searchQuery,
                            baseColor: .secondary
                        ))
                        .font(Theme.TypeScale.uiControl)
                        .lineSpacing(3.5)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contextMenu { liveContextMenu(fullText: translationComposed.text) }
                    }
                }
            } else if let error = firstError {
                Text(l.tf("transcript.translationFailed", error))
                    .font(Theme.TypeScale.metaCaption)
                    .foregroundStyle(Theme.recordRed)
            }
        }
    }

    private func beginEditing(_ seg: Segment) {
        editDraft = seg.text
        editingSegmentID = seg.id
    }

    private var menuStrings: TurnMenuStrings {
        TurnMenuStrings(
            copySelected: l.t("transcript.copySelected"),
            copyLine: l.t("transcript.copyLine"),
            copyTurn: l.t("transcript.copyTurn"),
            editLine: l.t("transcript.editLine"),
            restoreOriginal: l.t("transcript.restoreOriginalLine"),
            tagSpeaker: l.t("voiceprint.tagTitle"),
            playFromHere: l.t("transcript.playFromHere")
        )
    }

    @ViewBuilder
    private func liveContextMenu(fullText: String) -> some View {
        Button {
            appState.copyText(fullText)
        } label: {
            Label(
                group.segments.count > 1 ? l.t("transcript.copyTurn") : l.t("transcript.copyLine"),
                systemImage: "doc.on.doc"
            )
        }
        Button {
            beginEditing(leadSegment)
        } label: {
            Label(l.t("transcript.editLine"), systemImage: "pencil")
        }
        if group.segments.count == 1,
           !leadSegment.rawText.isEmpty,
           leadSegment.rawText != leadSegment.text {
            Button {
                appState.restoreSegmentOriginalText(segmentID: leadSegment.id)
            } label: {
                Label(l.t("transcript.restoreOriginalLine"), systemImage: "arrow.uturn.backward")
            }
        }
        Button {
            appState.taggingSegment = leadSegment
        } label: {
            Label(l.t("voiceprint.tagTitle"), systemImage: "person.crop.circle.badge.plus")
        }
    }

    private func translationContainer<Content: View>(
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(trackColor.opacity(0.65))
                .frame(width: 3)
            content()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.subtleFill,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func liveAttributedParagraph(
        composed: TranscriptComposedParagraph,
        jumpedID: UUID?,
        searchQuery: String,
        baseColor: Color
    ) -> AttributedString {
        var attr = AttributedString(composed.text)
        attr.foregroundColor = baseColor
        if let jumpedID,
           let run = composed.run(forSegmentID: jumpedID),
           let swiftRange = Range(run.range, in: composed.text),
           let attrRange = Range(swiftRange, in: attr) {
            attr[attrRange].backgroundColor = Color.orange.opacity(0.18)
        }
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty {
            var cursor = composed.text.startIndex
            while cursor < composed.text.endIndex,
                  let hit = composed.text.range(
                    of: q, options: [.caseInsensitive, .diacriticInsensitive],
                    range: cursor..<composed.text.endIndex
                  ) {
                if let attrHit = Range(hit, in: attr) {
                    attr[attrHit].backgroundColor = Color.yellow.opacity(0.40)
                }
                cursor = hit.upperBound
            }
        }
        return attr
    }
}

private struct SpeakerTurnAvatar: View {
    let segment: Segment
    let trackColor: Color
    let isChinese: Bool
    let onTag: () -> Void

    var body: some View {
        let badgeText = SpeakerAvatarFormatter.badgeText(
            speakerName: segment.speakerName,
            speakerID: segment.speakerID,
            track: segment.track,
            isChinese: isChinese
        )
        Button(action: onTag) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(trackColor.opacity(0.14))
                    .frame(width: 28, height: 28)
                Text(badgeText)
                    .font(badgeText.count > 1
                          ? Theme.TypeScale.microBadgeBold
                          : Theme.TypeScale.toolbarActionBold)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .foregroundStyle(trackColor)
            }
        }
        .buttonStyle(.plain)
        .disabled(segment.isPartial)
    }
}

private struct SpeakerTurnHeader: View {
    let segment: Segment
    let timeText: String
    let trackColor: Color
    let isChinese: Bool
    var isPlayingActive: Bool = false
    var isJumpedTarget: Bool = false
    var locatedLabel: String = ""
    let onTag: () -> Void
    var onDismissJump: () -> Void = {}

    var body: some View {
        let l = L10n(mode: isChinese ? "zh" : "en")
        HStack(alignment: .center, spacing: 8) {
            Button(action: onTag) {
                HStack(spacing: 4) {
                    Text(segment.speakerName ?? segment.track.displayName(l))
                        .font(Theme.TypeScale.toolbarActionSemibold)
                        .foregroundStyle(trackColor)
                    if let role = segment.speakerRole, !role.isEmpty {
                        Text("· \(role)")
                            .font(Theme.TypeScale.metaCaption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(trackColor.opacity(0.08), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(segment.isPartial)

            Text(timeText)
                .font(Theme.TypeScale.metaMono)
                .foregroundStyle(.tertiary)

            if isPlayingActive {
                Image(systemName: "speaker.wave.2.fill")
                    .font(Theme.TypeScale.metaCaption)
                    .foregroundStyle(Theme.accent)
                    .transition(.opacity)
            }

            if isJumpedTarget {
                Button(action: onDismissJump) {
                    HStack(spacing: 4) {
                        Image(systemName: "scope")
                            .font(Theme.TypeScale.metaCaptionSemibold)
                        Text(locatedLabel)
                            .font(Theme.TypeScale.metaCaptionSemibold)
                        Image(systemName: "xmark")
                            .font(Theme.TypeScale.microBadgeBold)
                            .opacity(0.75)
                    }
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.orange.opacity(0.16), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct SegmentRow: View {
    let segment: Segment
    var searchQuery: String = ""

    var body: some View {
        TranscriptTurnView(
            group: TranscriptTurnGroup(
                id: segment.id,
                track: segment.track,
                speakerID: segment.speakerID,
                speakerName: segment.speakerName,
                speakerRole: segment.speakerRole,
                segments: [segment]
            ),
            searchQuery: searchQuery
        )
    }
}

/// Inline editor for fixing a misrecognized segment's text.
private struct SegmentInlineEditor: View {
    let originalText: String
    @Binding var draft: String
    let saveTitle: String
    let cancelTitle: String
    let l: L10n
    let onSave: ((wrong: String, right: String)?) -> Void
    let onCancel: () -> Void

    @State private var rememberInGlossary = false

    private var detectedPair: (wrong: String, right: String)? {
        GlossaryDiffHelper.extractPair(original: originalText, edited: draft)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("", text: $draft, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .font(Theme.TypeScale.readingBody)
            if let pair = detectedPair {
                Toggle(isOn: $rememberInGlossary) {
                    Text(l.tf("transcript.addToGlossary", pair.wrong, pair.right))
                        .font(Theme.TypeScale.metaCaption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .toggleStyle(.checkbox)
            }
            HStack(spacing: 8) {
                Button(saveTitle) {
                    onSave(rememberInGlossary ? detectedPair : nil)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .controlSize(.small)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Button(cancelTitle, action: onCancel)
                    .buttonStyle(SoftButtonStyle())
                    .controlSize(.small)
            }
        }
        .onExitCommand { onCancel() }
    }
}

/// Only turns containing the currently playing segment mount `ActiveKaraokeTurnParagraph`
/// (which observes PlaybackController at 12.5 Hz); all other turns stay static.
private struct TurnParagraphSection: View {
    let composed: TranscriptComposedParagraph
    let segments: [Segment]
    let activeSegment: Segment?
    let jumpedSegmentID: UUID?
    let searchQuery: String
    let playback: PlaybackController
    let highlightColor: Color
    let textColor: NSColor
    let font: NSFont
    let fillAlpha: Double
    let headAlpha: Double
    let menuStrings: TurnMenuStrings
    let onSeekTime: (Double) -> Void
    let onCopyLine: (Segment) -> Void
    let onCopyTurn: () -> Void
    let onEditSegment: (Segment) -> Void
    let onRestoreOriginal: (Segment) -> Void
    let onTagSpeaker: (Segment) -> Void
    let onPlayFromHere: ((Segment) -> Void)?

    var body: some View {
        if let activeSegment,
           let activeRun = composed.run(forSegmentID: activeSegment.id) {
            ActiveKaraokeTurnParagraph(
                composed: composed,
                segments: segments,
                activeRun: activeRun,
                jumpedSegmentID: jumpedSegmentID,
                searchQuery: searchQuery,
                playback: playback,
                highlightColor: highlightColor,
                textColor: textColor,
                font: font,
                fillAlpha: fillAlpha,
                headAlpha: headAlpha,
                menuStrings: menuStrings,
                onSeekTime: onSeekTime,
                onCopyLine: onCopyLine,
                onCopyTurn: onCopyTurn,
                onEditSegment: onEditSegment,
                onRestoreOriginal: onRestoreOriginal,
                onTagSpeaker: onTagSpeaker,
                onPlayFromHere: onPlayFromHere
            )
        } else {
            InteractiveTurnParagraphText(
                composed: composed,
                segments: segments,
                activeRun: nil,
                progress: 0,
                jumpedSegmentID: jumpedSegmentID,
                searchQuery: searchQuery,
                highlightColor: highlightColor,
                textColor: textColor,
                font: font,
                fillAlpha: fillAlpha,
                headAlpha: headAlpha,
                menuStrings: menuStrings,
                onSeekTime: onSeekTime,
                onCopyLine: onCopyLine,
                onCopyTurn: onCopyTurn,
                onEditSegment: onEditSegment,
                onRestoreOriginal: onRestoreOriginal,
                onTagSpeaker: onTagSpeaker,
                onPlayFromHere: onPlayFromHere
            )
        }
    }
}

private struct ActiveKaraokeTurnParagraph: View {
    let composed: TranscriptComposedParagraph
    let segments: [Segment]
    let activeRun: TranscriptParagraphRun
    let jumpedSegmentID: UUID?
    let searchQuery: String
    @ObservedObject var playback: PlaybackController
    let highlightColor: Color
    let textColor: NSColor
    let font: NSFont
    let fillAlpha: Double
    let headAlpha: Double
    let menuStrings: TurnMenuStrings
    let onSeekTime: (Double) -> Void
    let onCopyLine: (Segment) -> Void
    let onCopyTurn: () -> Void
    let onEditSegment: (Segment) -> Void
    let onRestoreOriginal: (Segment) -> Void
    let onTagSpeaker: (Segment) -> Void
    let onPlayFromHere: ((Segment) -> Void)?

    var body: some View {
        let span = max(activeRun.end - activeRun.start, 0.2)
        let progress = min(max((playback.currentTime - activeRun.start) / span, 0), 1)
        InteractiveTurnParagraphText(
            composed: composed,
            segments: segments,
            activeRun: activeRun,
            progress: progress,
            jumpedSegmentID: jumpedSegmentID,
            searchQuery: searchQuery,
            highlightColor: highlightColor,
            textColor: textColor,
            font: font,
            fillAlpha: fillAlpha,
            headAlpha: headAlpha,
            menuStrings: menuStrings,
            onSeekTime: onSeekTime,
            onCopyLine: onCopyLine,
            onCopyTurn: onCopyTurn,
            onEditSegment: onEditSegment,
            onRestoreOriginal: onRestoreOriginal,
            onTagSpeaker: onTagSpeaker,
            onPlayFromHere: onPlayFromHere
        )
    }
}

/// Shared weighted character + punctuation timing model used by both
/// word-by-word karaoke highlighting and click-to-seek positioning.
private enum TranscriptTiming {
    private static let pauses = Set("，。！？；：、,.!?;:")

    private static func buildWeights(for text: String) -> [(index: String.Index, cumulative: Double)] {
        var weights: [(index: String.Index, cumulative: Double)] = []
        var total = 0.0
        for idx in text.indices {
            let ch = text[idx]
            let w: Double
            if pauses.contains(ch) {
                w = 2.8
            } else if ch.isWhitespace {
                w = 0.4
            } else {
                w = 1.0
            }
            total += w
            weights.append((idx, total))
        }
        return weights
    }

    static func cutoff(
        forProgress progress: Double,
        in text: String
    ) -> (endIndex: String.Index, headStartIndex: String.Index?)? {
        let weights = buildWeights(for: text)
        guard let total = weights.last?.cumulative, total > 0 else { return nil }
        let target = progress * total
        let offset = weights.firstIndex { $0.cumulative >= target } ?? weights.count - 1
        let endIdx = progress >= 0.99
            ? text.endIndex
            : text.index(after: weights[offset].index)
        let headStart = (offset < weights.count && progress < 0.99)
            ? weights[offset].index : nil
        return (endIdx, headStart)
    }

    static func fraction(atUTF16Offset offset: Int, in text: String) -> Double {
        let weights = buildWeights(for: text)
        guard let total = weights.last?.cumulative, total > 0 else { return 0 }
        let clamped = max(0, min(offset, text.utf16.count))
        let targetIndex = text.utf16.index(text.utf16.startIndex, offsetBy: clamped)
        if let entry = weights.first(where: { $0.index >= targetIndex }) {
            return min(max((entry.cumulative - 0.5) / total, 0), 1)
        }
        return 1.0
    }
}

private struct TurnMenuStrings: Equatable {
    let copySelected: String
    let copyLine: String
    let copyTurn: String
    let editLine: String
    let restoreOriginal: String
    let tagSpeaker: String
    let playFromHere: String
}

private struct TurnParagraphRenderKey: Equatable {
    let text: String
    let activeSegmentID: UUID?
    let bucket: Int
    let jumpedSegmentID: UUID?
    let searchQuery: String
}

/// Read-only full-width flowing paragraph NSTextView supporting:
/// - Click (< 4pt travel) -> exact sub-segment + clicked character -> audio seek
/// - Drag (>= 4pt travel) -> native cross-sentence selection & copy
/// - Right-click -> sentence-aware context menu targeting the sub-segment under cursor
private struct InteractiveTurnParagraphText: NSViewRepresentable {
    let composed: TranscriptComposedParagraph
    let segments: [Segment]
    let activeRun: TranscriptParagraphRun?
    let progress: Double
    let jumpedSegmentID: UUID?
    let searchQuery: String
    let highlightColor: Color
    let textColor: NSColor
    let font: NSFont
    let fillAlpha: Double
    let headAlpha: Double
    let menuStrings: TurnMenuStrings
    let onSeekTime: (Double) -> Void
    let onCopyLine: (Segment) -> Void
    let onCopyTurn: () -> Void
    let onEditSegment: (Segment) -> Void
    let onRestoreOriginal: (Segment) -> Void
    let onTagSpeaker: (Segment) -> Void
    let onPlayFromHere: ((Segment) -> Void)?

    func makeNSView(context: Context) -> ClickableTurnTextView {
        let view = ClickableTurnTextView()
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        syncCallbacks(to: view)
        let bucket = activeRun != nil && progress > 0 ? Int((progress * 100).rounded()) : 0
        let stateKey = renderKey(bucket: bucket)
        applyText(to: view, stateKey: stateKey)
        return view
    }

    func updateNSView(_ nsView: ClickableTurnTextView, context: Context) {
        syncCallbacks(to: nsView)
        let bucket = activeRun != nil && progress > 0 ? Int((progress * 100).rounded()) : 0
        let stateKey = renderKey(bucket: bucket)
        if nsView.cachedState == stateKey {
            return
        }
        applyText(to: nsView, stateKey: stateKey)
    }

    private func syncCallbacks(to view: ClickableTurnTextView) {
        view.composed = composed
        view.segments = segments
        view.menuStrings = menuStrings
        view.onSeekTime = onSeekTime
        view.onCopyLine = onCopyLine
        view.onCopyTurn = onCopyTurn
        view.onEditSegment = onEditSegment
        view.onRestoreOriginal = onRestoreOriginal
        view.onTagSpeaker = onTagSpeaker
        view.onPlayFromHere = onPlayFromHere
    }

    private func renderKey(bucket: Int) -> TurnParagraphRenderKey {
        TurnParagraphRenderKey(
            text: composed.text,
            activeSegmentID: activeRun?.segmentID,
            bucket: bucket,
            jumpedSegmentID: jumpedSegmentID,
            searchQuery: searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    private func applyText(to view: ClickableTurnTextView, stateKey: TurnParagraphRenderKey) {
        view.cachedState = stateKey
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4.5
        let result = NSMutableAttributedString(
            string: composed.text,
            attributes: [
                .font: font,
                .foregroundColor: textColor,
                .paragraphStyle: paragraph,
            ]
        )
        let totalLen = result.length

        if let jumpedSegmentID,
           let jRun = composed.run(forSegmentID: jumpedSegmentID),
           jRun.range.location >= 0,
           jRun.range.location + jRun.range.length <= totalLen {
            result.addAttribute(
                .backgroundColor,
                value: NSColor.systemOrange.withAlphaComponent(0.16),
                range: jRun.range
            )
        }

        let trimmedQuery = stateKey.searchQuery
        if !trimmedQuery.isEmpty {
            let nsString = composed.text as NSString
            var searchRange = NSRange(location: 0, length: nsString.length)
            while searchRange.location < nsString.length {
                let hit = nsString.range(
                    of: trimmedQuery,
                    options: [.caseInsensitive, .diacriticInsensitive],
                    range: searchRange
                )
                if hit.location == NSNotFound { break }
                result.addAttribute(
                    .backgroundColor,
                    value: NSColor.systemYellow.withAlphaComponent(0.40),
                    range: hit
                )
                let nextLoc = hit.location + max(hit.length, 1)
                searchRange = NSRange(location: nextLoc, length: nsString.length - nextLoc)
            }
        }

        if let activeRun,
           activeRun.range.location >= 0,
           activeRun.range.location + activeRun.range.length <= totalLen {
            let nsHighlight = NSColor(highlightColor)
            result.addAttribute(
                .backgroundColor,
                value: nsHighlight.withAlphaComponent(0.09),
                range: activeRun.range
            )
            if progress > 0 {
                let subText = (composed.text as NSString).substring(with: activeRun.range)
                if !subText.isEmpty,
                   let cutoff = TranscriptTiming.cutoff(forProgress: progress, in: subText) {
                    let endUTF16 = subText.utf16.distance(from: subText.startIndex, to: cutoff.endIndex)
                    if endUTF16 > 0, activeRun.range.location + endUTF16 <= totalLen {
                        result.addAttribute(
                            .backgroundColor,
                            value: nsHighlight.withAlphaComponent(fillAlpha),
                            range: NSRange(location: activeRun.range.location, length: endUTF16)
                        )
                        if let headStart = cutoff.headStartIndex {
                            let headLoc = subText.utf16.distance(from: subText.startIndex, to: headStart)
                            let headLen = endUTF16 - headLoc
                            if headLen > 0, activeRun.range.location + headLoc + headLen <= totalLen {
                                result.addAttribute(
                                    .backgroundColor,
                                    value: nsHighlight.withAlphaComponent(headAlpha),
                                    range: NSRange(location: activeRun.range.location + headLoc, length: headLen)
                                )
                            }
                        }
                    }
                }
            }
        }

        let selected = view.selectedRange()
        view.textStorage?.setAttributedString(result)
        if selected.location != NSNotFound,
           selected.length > 0,
           selected.location + selected.length <= result.length {
            view.setSelectedRange(selected)
        }
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        nsView: ClickableTurnTextView,
        context: Context
    ) -> CGSize? {
        let width = max(proposal.width ?? 400, 60)
        guard let container = nsView.textContainer,
              let layoutManager = nsView.layoutManager else {
            return CGSize(width: width, height: 20)
        }
        container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: container)
        let rect = layoutManager.usedRect(for: container)
        return CGSize(width: width, height: ceil(max(rect.height, 16)))
    }

    final class ClickableTurnTextView: NSTextView {
        var composed = TranscriptComposedParagraph(text: "", runs: [])
        var segments: [Segment] = []
        var menuStrings = TurnMenuStrings(
            copySelected: "", copyLine: "", copyTurn: "", editLine: "",
            restoreOriginal: "", tagSpeaker: "", playFromHere: ""
        )
        var cachedState: TurnParagraphRenderKey?
        var onSeekTime: ((Double) -> Void)?
        var onCopyLine: ((Segment) -> Void)?
        var onCopyTurn: (() -> Void)?
        var onEditSegment: ((Segment) -> Void)?
        var onRestoreOriginal: ((Segment) -> Void)?
        var onTagSpeaker: ((Segment) -> Void)?
        var onPlayFromHere: ((Segment) -> Void)?

        private var menuTargetSegment: Segment?

        override func mouseDown(with event: NSEvent) {
            let downPt = event.locationInWindow
            super.mouseDown(with: event)
            let upPt = NSApp.currentEvent?.locationInWindow ?? downPt
            if hypot(upPt.x - downPt.x, upPt.y - downPt.y) < 4 {
                setSelectedRange(NSRange(location: 0, length: 0))
                guard !string.isEmpty else { return }
                let localPt = convert(downPt, from: nil)
                let idx = characterIndexForInsertion(at: localPt)
                guard let run = composed.run(atUTF16Offset: idx) else { return }
                let nsText = composed.text as NSString
                guard run.range.location >= 0,
                      run.range.location + run.range.length <= nsText.length else { return }
                let subText = nsText.substring(with: run.range)
                let localOffset = max(0, min(idx - run.range.location, run.range.length))
                let fraction = TranscriptTiming.fraction(atUTF16Offset: localOffset, in: subText)
                let span = max(run.end - run.start, 0.2)
                onSeekTime?(run.start + fraction * span)
            }
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            guard !segments.isEmpty else { return nil }
            let localPt = convert(event.locationInWindow, from: nil)
            let idx = string.isEmpty ? 0 : characterIndexForInsertion(at: localPt)
            let run = composed.run(atUTF16Offset: idx)
            let target = run.flatMap { r in segments.first(where: { $0.id == r.segmentID }) }
                ?? segments.first
            guard let target, !target.isPartial else { return nil }
            menuTargetSegment = target

            let menu = NSMenu()
            menu.autoenablesItems = false

            if selectedRange().length > 0 {
                let copySel = NSMenuItem(
                    title: menuStrings.copySelected,
                    action: #selector(NSText.copy(_:)),
                    keyEquivalent: ""
                )
                copySel.target = self
                menu.addItem(copySel)
            }

            let copyLine = NSMenuItem(
                title: menuStrings.copyLine,
                action: #selector(handleCopyLine),
                keyEquivalent: ""
            )
            copyLine.target = self
            menu.addItem(copyLine)

            if segments.count > 1 {
                let copyTurn = NSMenuItem(
                    title: menuStrings.copyTurn,
                    action: #selector(handleCopyTurn),
                    keyEquivalent: ""
                )
                copyTurn.target = self
                menu.addItem(copyTurn)
            }

            let editItem = NSMenuItem(
                title: menuStrings.editLine,
                action: #selector(handleEditLine),
                keyEquivalent: ""
            )
            editItem.target = self
            menu.addItem(editItem)

            if !target.rawText.isEmpty && target.rawText != target.text {
                let restoreItem = NSMenuItem(
                    title: menuStrings.restoreOriginal,
                    action: #selector(handleRestoreLine),
                    keyEquivalent: ""
                )
                restoreItem.target = self
                menu.addItem(restoreItem)
            }

            let tagItem = NSMenuItem(
                title: menuStrings.tagSpeaker,
                action: #selector(handleTagSpeaker),
                keyEquivalent: ""
            )
            tagItem.target = self
            menu.addItem(tagItem)

            if onPlayFromHere != nil {
                menu.addItem(.separator())
                let playItem = NSMenuItem(
                    title: menuStrings.playFromHere,
                    action: #selector(handlePlayFromHere),
                    keyEquivalent: ""
                )
                playItem.target = self
                menu.addItem(playItem)
            }

            return menu
        }

        @objc private func handleCopyLine() {
            if let seg = menuTargetSegment { onCopyLine?(seg) }
        }

        @objc private func handleCopyTurn() {
            onCopyTurn?()
        }

        @objc private func handleEditLine() {
            if let seg = menuTargetSegment { onEditSegment?(seg) }
        }

        @objc private func handleRestoreLine() {
            if let seg = menuTargetSegment { onRestoreOriginal?(seg) }
        }

        @objc private func handleTagSpeaker() {
            if let seg = menuTargetSegment { onTagSpeaker?(seg) }
        }

        @objc private func handlePlayFromHere() {
            if let seg = menuTargetSegment { onPlayFromHere?(seg) }
        }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }
}
