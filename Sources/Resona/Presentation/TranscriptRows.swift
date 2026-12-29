import SwiftUI

/// Grouped same-speaker turn rendering one shared avatar and speaker header
/// while preserving each child segment's exact `[start, end]` karaoke and seek anchor.
struct TranscriptTurnView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var settings: AppSettings
    let group: TranscriptTurnGroup

    private var l: L10n { settings.l10n }
    private var leadSegment: Segment { group.firstSegment }
    private var trackColor: Color { Theme.speakerColor(for: leadSegment) }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            SpeakerTurnAvatar(segment: leadSegment, trackColor: trackColor, isChinese: l.isChinese)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 5) {
                SpeakerTurnHeader(
                    segment: leadSegment,
                    timeText: turnTimeLabel,
                    trackColor: trackColor,
                    isChinese: l.isChinese,
                    onTag: {
                        if !leadSegment.isPartial {
                            appState.taggingSegment = leadSegment
                        }
                    }
                )

                VStack(alignment: .leading, spacing: 3) {
                    ForEach(group.segments) { segment in
                        SegmentSentenceBody(segment: segment, trackColor: trackColor)
                            .id(segment.id)
                    }
                }
            }
            Spacer(minLength: 0)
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
}

private struct SpeakerTurnAvatar: View {
    let segment: Segment
    let trackColor: Color
    let isChinese: Bool

    var body: some View {
        let badgeText = SpeakerAvatarFormatter.badgeText(
            speakerName: segment.speakerName,
            speakerID: segment.speakerID,
            track: segment.track,
            isChinese: isChinese
        )
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(trackColor.opacity(0.14))
                .frame(width: 28, height: 28)
            Text(badgeText)
                .font(badgeText.count > 1
                      ? .system(size: 10, weight: .bold)
                      : .caption.weight(.bold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .foregroundStyle(trackColor)
        }
    }
}

private struct SpeakerTurnHeader: View {
    let segment: Segment
    let timeText: String
    let trackColor: Color
    let isChinese: Bool
    let onTag: () -> Void

    var body: some View {
        let l = L10n(mode: isChinese ? "zh" : "en")
        HStack(spacing: 8) {
            Button(action: onTag) {
                HStack(spacing: 4) {
                    Text(segment.speakerName ?? segment.track.displayName(l))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(trackColor)
                    if let role = segment.speakerRole, !role.isEmpty {
                        Text("· \(role)")
                            .font(.caption2)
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
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.tertiary)
        }
    }
}

struct SegmentRow: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var settings: AppSettings
    let segment: Segment

    private var l: L10n { settings.l10n }
    private var trackColor: Color { Theme.speakerColor(for: segment) }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            SpeakerTurnAvatar(segment: segment, trackColor: trackColor, isChinese: l.isChinese)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 5) {
                SpeakerTurnHeader(
                    segment: segment,
                    timeText: segment.timeLabel,
                    trackColor: trackColor,
                    isChinese: l.isChinese,
                    onTag: {
                        if !segment.isPartial {
                            appState.taggingSegment = segment
                        }
                    }
                )
                SegmentSentenceBody(segment: segment, trackColor: trackColor)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

private struct SegmentSentenceBody: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var session: SessionStore
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var library: LibraryStore
    let segment: Segment
    let trackColor: Color

    @State private var isEditing = false
    @State private var editDraft = ""

    private var l: L10n { settings.l10n }
    private var isActiveLine: Bool {
        library.activePlaybackSegmentID == segment.id
    }
    private var isJumpedTarget: Bool {
        appState.jumpedSegmentID == segment.id
    }
    private var canRestoreOriginal: Bool {
        !segment.isPartial && !segment.rawText.isEmpty && segment.rawText != segment.text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if isActiveLine || isJumpedTarget {
                HStack(spacing: 6) {
                    if isActiveLine {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.caption2)
                            .foregroundStyle(Theme.accent)
                    }
                    if isJumpedTarget {
                        Button {
                            appState.clearJumpedSegmentHighlight()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "scope")
                                    .font(.caption2.weight(.bold))
                                Text(l.t("transcript.locatedBadge"))
                                    .font(.caption2.weight(.semibold))
                                Image(systemName: "xmark")
                                    .font(.system(size: 9, weight: .bold))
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
            if settings.showOriginal {
                originalTextView
            }
            if settings.showTranslation {
                if let translation = segment.translation, !translation.isEmpty {
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(trackColor.opacity(0.65))
                            .frame(width: 3)
                        if !session.isActive && library.playback.hasAudio {
                            if isActiveLine {
                                KaraokeTextLine(
                                    text: translation,
                                    segment: segment,
                                    playback: library.playback,
                                    highlightColor: trackColor,
                                    textColor: .secondaryLabelColor,
                                    font: .systemFont(ofSize: 12),
                                    fillAlpha: 0.14,
                                    headAlpha: 0.26
                                )
                            } else {
                                InteractiveTranscriptText(
                                    text: translation,
                                    progress: 0,
                                    highlightColor: trackColor,
                                    textColor: .secondaryLabelColor,
                                    font: .systemFont(ofSize: 12),
                                    fillAlpha: 0.14,
                                    headAlpha: 0.26
                                ) { utf16Offset in
                                    seekToTextOffset(utf16Offset, in: translation)
                                }
                            }
                        } else {
                            Text(translation)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .lineSpacing(2)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Theme.subtleFill,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else if let error = segment.translationError {
                    Text(l.tf("transcript.translationFailed", error))
                        .font(.caption).foregroundStyle(Theme.recordRed)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, (isActiveLine || isJumpedTarget) ? 8 : 2)
        .padding(.vertical, (isActiveLine || isJumpedTarget) ? 5 : 2)
        .background(
            isJumpedTarget
                ? Color.orange.opacity(0.14)
                : (isActiveLine ? Theme.accentTint : Color.clear),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay(alignment: .leading) {
            if isJumpedTarget {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(Color.orange)
                    .frame(width: 3)
                    .padding(.vertical, 3)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(
                    isJumpedTarget
                        ? Color.orange.opacity(0.8)
                        : (isActiveLine ? Theme.accentBorder : Color.clear),
                    lineWidth: isJumpedTarget ? 1.5 : 1
                )
        )
        .contentShape(Rectangle())
        .onTapGesture {
            guard !isEditing, !session.isActive, !segment.isPartial,
                  library.playback.hasAudio else { return }
            library.playback.seek(to: segment.start)
        }
        .contextMenu {
            if !segment.isPartial {
                Button {
                    appState.copyText(segment.text)
                } label: {
                    Label(l.t("transcript.copyLine"), systemImage: "doc.on.doc")
                }
                Button {
                    editDraft = segment.text
                    isEditing = true
                } label: {
                    Label(l.t("transcript.editLine"), systemImage: "pencil")
                }
                if canRestoreOriginal {
                    Button {
                        appState.restoreSegmentOriginalText(segmentID: segment.id)
                    } label: {
                        Label(l.t("transcript.restoreOriginalLine"), systemImage: "arrow.uturn.backward")
                    }
                }
                Button {
                    appState.taggingSegment = segment
                } label: {
                    Label(l.t("voiceprint.tagTitle"), systemImage: "person.crop.circle.badge.plus")
                }
                if !session.isActive && library.playback.hasAudio {
                    Divider()
                    Button {
                        library.playback.seek(to: segment.start)
                        library.playback.play()
                    } label: {
                        Label(l.t("transcript.playFromHere"), systemImage: "play.fill")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var originalTextView: some View {
        if isEditing {
            SegmentInlineEditor(
                originalText: segment.text,
                draft: $editDraft,
                saveTitle: l.t("action.save"),
                cancelTitle: l.t("action.cancel"),
                l: l,
                onSave: { pair in
                    appState.updateSegmentText(
                        segmentID: segment.id,
                        newText: editDraft,
                        addToGlossaryPair: pair
                    )
                    isEditing = false
                },
                onCancel: {
                    isEditing = false
                }
            )
        } else if segment.isPartial {
            HStack(spacing: 4) {
                Text(segment.text)
                    .font(.body.italic())
                    .foregroundStyle(.secondary)
                Text("…").foregroundStyle(.secondary)
            }
        } else if !session.isActive && library.playback.hasAudio {
            if isActiveLine {
                KaraokeTextLine(
                    text: segment.text,
                    segment: segment,
                    playback: library.playback,
                    highlightColor: trackColor,
                    textColor: .labelColor,
                    font: .systemFont(ofSize: NSFont.systemFontSize),
                    fillAlpha: 0.20,
                    headAlpha: 0.36
                )
            } else {
                InteractiveTranscriptText(
                    text: segment.text,
                    progress: 0,
                    highlightColor: trackColor,
                    textColor: .labelColor,
                    font: .systemFont(ofSize: NSFont.systemFontSize),
                    fillAlpha: 0.20,
                    headAlpha: 0.36
                ) { utf16Offset in
                    seekToTextOffset(utf16Offset, in: segment.text)
                }
            }
        } else {
            Text(segment.text)
                .font(.body)
                .lineSpacing(2)
        }
    }

    private func seekToTextOffset(_ offset: Int, in text: String) {
        let fraction = TranscriptTiming.fraction(atUTF16Offset: offset, in: text)
        let span = max(segment.end - segment.start, 0.2)
        library.playback.seek(to: segment.start + fraction * span)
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
                .font(.body)
            if let pair = detectedPair {
                Toggle(isOn: $rememberInGlossary) {
                    Text(l.tf("transcript.addToGlossary", pair.wrong, pair.right))
                        .font(.caption)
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

/// Only the single currently playing segment observes PlaybackController's
/// 12.5 Hz clock, keeping CPU usage near zero for all other rows.
private struct KaraokeTextLine: View {
    let text: String
    let segment: Segment

    @State private var isEditing = false
    @State private var editDraft = ""
    @ObservedObject var playback: PlaybackController
    let highlightColor: Color
    let textColor: NSColor
    let font: NSFont
    let fillAlpha: Double
    let headAlpha: Double

    var body: some View {
        let span = max(segment.end - segment.start, 0.2)
        let progress = min(max((playback.currentTime - segment.start) / span, 0), 1)
        InteractiveTranscriptText(
            text: text,
            progress: progress,
            highlightColor: highlightColor,
            textColor: textColor,
            font: font,
            fillAlpha: fillAlpha,
            headAlpha: headAlpha
        ) { utf16Offset in
            let fraction = TranscriptTiming.fraction(atUTF16Offset: utf16Offset, in: text)
            playback.seek(to: segment.start + fraction * span)
        }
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

/// Lightweight read-only NSTextView wrapper that supports both:
/// - Click (mouse travel < 4pt) -> exact clicked character index -> audio seek
/// - Drag (mouse travel >= 4pt) -> native text selection for copying
/// Caches the rendered cutoff so inactive rows do zero layout work.
private struct InteractiveTranscriptText: NSViewRepresentable {
    let text: String
    let progress: Double
    let highlightColor: Color
    let textColor: NSColor
    let font: NSFont
    let fillAlpha: Double
    let headAlpha: Double
    let onTapCharacter: (Int) -> Void

    func makeNSView(context: Context) -> ClickableTextView {
        let view = ClickableTextView()
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.onTapCharacter = onTapCharacter
        applyText(to: view)
        return view
    }

    func updateNSView(_ nsView: ClickableTextView, context: Context) {
        nsView.onTapCharacter = onTapCharacter
        let bucket = progress > 0 ? Int((progress * 100).rounded()) : 0
        if nsView.cachedText == text && nsView.cachedBucket == bucket {
            return
        }
        applyText(to: nsView, bucket: bucket)
    }

    private func applyText(to view: ClickableTextView, bucket: Int = 0) {
        view.cachedText = text
        view.cachedBucket = bucket
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        let result = NSMutableAttributedString(
            string: text,
            attributes: [
                .font: font,
                .foregroundColor: textColor,
                .paragraphStyle: paragraph,
            ]
        )
        if !text.isEmpty, progress > 0,
           let cutoff = TranscriptTiming.cutoff(forProgress: progress, in: text) {
            let nsHighlight = NSColor(highlightColor)
            let endUTF16 = text.utf16.distance(from: text.startIndex, to: cutoff.endIndex)
            if endUTF16 > 0 {
                result.addAttribute(
                    .backgroundColor,
                    value: nsHighlight.withAlphaComponent(fillAlpha),
                    range: NSRange(location: 0, length: endUTF16)
                )
                if let headStart = cutoff.headStartIndex {
                    let headLoc = text.utf16.distance(from: text.startIndex, to: headStart)
                    let headLen = endUTF16 - headLoc
                    if headLen > 0 {
                        result.addAttribute(
                            .backgroundColor,
                            value: nsHighlight.withAlphaComponent(headAlpha),
                            range: NSRange(location: headLoc, length: headLen)
                        )
                    }
                }
            }
        }
        let selected = view.selectedRange()
        view.textStorage?.setAttributedString(result)
        if selected.length > 0, selected.location + selected.length <= result.length {
            view.setSelectedRange(selected)
        }
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        nsView: ClickableTextView,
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

    final class ClickableTextView: NSTextView {
        var onTapCharacter: ((Int) -> Void)?
        var cachedText: String = ""
        var cachedBucket: Int = -1

        override func mouseDown(with event: NSEvent) {
            let downPt = event.locationInWindow
            super.mouseDown(with: event)
            let upPt = NSApp.currentEvent?.locationInWindow ?? downPt
            if hypot(upPt.x - downPt.x, upPt.y - downPt.y) < 4 {
                setSelectedRange(NSRange(location: 0, length: 0))
                let localPt = convert(downPt, from: nil)
                let idx = characterIndexForInsertion(at: localPt)
                onTapCharacter?(idx)
            }
        }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }
}
