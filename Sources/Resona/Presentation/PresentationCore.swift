import Foundation

// MARK: - Presentation slice pure logic (blueprint §2.6 / §5.3 slice 5)
//
// Everything in this file is Foundation-only so Tests/CoreTests can cover
// it without AppKit/SwiftUI: multi-screen window clamping, overlay content
// geometry, subtitle scroll-follow policy and main-window layout.
// Desktop-pet pure logic lives in Pet/Pet*Core.swift. The AppKit /
// SwiftUI layer (OctopusPet.swift, SubtitleOverlay.swift) only interprets
// these values; it owns no copies of the rules.

// MARK: Geometry primitives (screen coordinates, y-up like AppKit)

struct PetPoint: Equatable {
    var x: Double
    var y: Double
    static let zero = PetPoint(x: 0, y: 0)

    static func + (a: PetPoint, b: PetPoint) -> PetPoint {
        PetPoint(x: a.x + b.x, y: a.y + b.y)
    }
    static func - (a: PetPoint, b: PetPoint) -> PetPoint {
        PetPoint(x: a.x - b.x, y: a.y - b.y)
    }
    static func * (a: PetPoint, k: Double) -> PetPoint {
        PetPoint(x: a.x * k, y: a.y * k)
    }
    var length: Double { hypot(x, y) }
    var unit: PetPoint {
        let l = length
        return l < 0.001 ? PetPoint(x: 1, y: 0) : PetPoint(x: x / l, y: y / l)
    }
    /// Left-hand normal (rotate 90 degrees counter-clockwise, y-up).
    var normal: PetPoint { PetPoint(x: -y, y: x) }
}

func petMix(_ a: Double, _ b: Double, _ t: Double) -> Double {
    a + (b - a) * t
}
func petMix(_ a: PetPoint, _ b: PetPoint, _ t: Double) -> PetPoint {
    PetPoint(x: petMix(a.x, b.x, t), y: petMix(a.y, b.y, t))
}
func petClamp(_ x: Double, _ lo: Double, _ hi: Double) -> Double {
    min(hi, max(lo, x))
}

struct PetSize: Equatable {
    var width: Double
    var height: Double
}

struct PetRect: Equatable {
    var origin: PetPoint
    var size: PetSize
    var minX: Double { origin.x }
    var minY: Double { origin.y }
    var maxX: Double { origin.x + size.width }
    var maxY: Double { origin.y + size.height }
    var midX: Double { origin.x + size.width / 2 }
    var midY: Double { origin.y + size.height / 2 }

    func intersection(_ other: PetRect) -> PetRect {
        let x0 = max(minX, other.minX)
        let y0 = max(minY, other.minY)
        let x1 = min(maxX, other.maxX)
        let y1 = min(maxY, other.maxY)
        return PetRect(
            origin: PetPoint(x: x0, y: y0),
            size: PetSize(width: max(0, x1 - x0), height: max(0, y1 - y0)))
    }

    func intersectionArea(with other: PetRect) -> Double {
        let inter = intersection(other)
        return inter.size.width * inter.size.height
    }

    func contains(_ point: PetPoint) -> Bool {
        point.x >= minX && point.x <= maxX && point.y >= minY && point.y <= maxY
    }
}

enum PresentationGeometry {
    /// Clamp a window frame into the visible area of the screen it overlaps
    /// most. If it overlaps no screen (display unplugged, stale restored
    /// origin), pick the screen whose centre is nearest so the window comes
    /// back on-screen instead of staying lost. A frame larger than the
    /// screen is pinned to the screen's min edge (never pushed negative).
    static func clamp(frame: PetRect, into screens: [PetRect],
                      margin: Double = 8) -> PetRect {
        guard let screen = bestScreen(for: frame, in: screens) else { return frame }
        var out = frame
        out.origin.x = clampAxis(origin: frame.origin.x, length: frame.size.width,
                                 screenMin: screen.minX, screenMax: screen.maxX,
                                 margin: margin)
        out.origin.y = clampAxis(origin: frame.origin.y, length: frame.size.height,
                                 screenMin: screen.minY, screenMax: screen.maxY,
                                 margin: margin)
        return out
    }

    static func bestScreen(for frame: PetRect, in screens: [PetRect]) -> PetRect? {
        guard !screens.isEmpty else { return nil }
        var best: PetRect?
        var bestArea = 0.0
        for screen in screens {
            let area = frame.intersectionArea(with: screen)
            if area > bestArea {
                bestArea = area
                best = screen
            }
        }
        if let best { return best }
        // No overlap at all: nearest centre wins.
        return screens.min { a, b in
            distanceSquared(frame, a) < distanceSquared(frame, b)
        }
    }

    private static func distanceSquared(_ frame: PetRect, _ screen: PetRect) -> Double {
        let dx = frame.midX - screen.midX
        let dy = frame.midY - screen.midY
        return dx * dx + dy * dy
    }

    private static func clampAxis(origin: Double, length: Double,
                                  screenMin: Double, screenMax: Double,
                                  margin: Double) -> Double {
        let low = screenMin + margin
        let high = screenMax - length - margin
        if high <= low { return screenMin + margin }
        return min(max(origin, low), high)
    }

    /// Overlay compact content width. The panel is exactly `panelWidth`
    /// wide and the SwiftUI content carries `padding` on both sides, so the
    /// content frame must be panelWidth - 2*padding. (The old code framed
    /// content at the full panel width and then padded it, making the
    /// content 16pt wider than the window and clipping both edges.)
    static func overlayContentWidth(panelWidth: Double, padding: Double = 8) -> Double {
        max(0, panelWidth - 2 * padding)
    }
}

// MARK: - Subtitle scroll-follow policy
//
// Auto-scroll only while the reader is pinned to the bottom. Scrolling up
// to re-read pauses following; returning to (near) the bottom resumes it.
// Content growth alone never re-pins a reader who scrolled away.

struct ScrollFollowState: Equatable {
    private(set) var isPinnedToBottom = true
    /// Distance from the bottom (pt) still counted as "at the bottom".
    static let pinThreshold: Double = 28

    /// Feed the current distance between the content's bottom edge and the
    /// viewport's bottom edge. Negative/zero means the bottom is visible.
    mutating func observe(distanceFromBottom: Double) {
        isPinnedToBottom = distanceFromBottom <= Self.pinThreshold
    }

    func shouldAutoScroll(autoScrollEnabled: Bool) -> Bool {
        autoScrollEnabled && isPinnedToBottom
    }

    mutating func reset() { isPinnedToBottom = true }
}

/// Grace window after content growth during which distance
/// *increases* are ignored (growth inflates distance before the
/// follow-scroll lands). The window is anchored at the first
/// change and is NOT extended by later changes: continuous
/// partial updates used to renew it forever, starving the
/// re-observation that honours a reader who scrolled up
/// (PR #7 review). Times are seconds on any monotonic clock.
struct ScrollGraceWindow: Equatable {
    static let duration: Double = 0.45
    private(set) var until: Double = -Double.infinity

    func isActive(now: Double) -> Bool { now < until }

    /// Record a content change. Returns true when a new window
    /// opened (caller should schedule one re-observation at
    /// `until`); changes inside an active window change nothing.
    @discardableResult
    mutating func contentChanged(now: Double) -> Bool {
        guard now >= until else { return false }
        until = now + Self.duration
        return true
    }
}

/// Accidental-stop confirmation lifetime (PR #7 review): the
/// confirm menu must never outlive the session it was opened
/// for, nor linger indefinitely — a stale confirmation could
/// stop the *next* recording.
enum ConfirmStopPolicy {
    static let timeout: Double = 10

    static func shouldClear(isActive: Bool, elapsed: Double) -> Bool {
        !isActive || elapsed >= timeout
    }
}

// MARK: - Main window responsive layout
//
// Carlton (2026-12-25): in a small main window the four edges
// clipped and the middle content / input boxes squeezed and
// deformed. Root cause: sidebar min 250 + fixed 330/356 side
// panels + fixed 20pt padding left the detail column a few
// hundred points, and SwiftUI compressed/clipped instead of
// reflowing. Policy: a real minimum window, a narrower
// flexible sidebar that auto-collapses when narrow, tighter
// padding when narrow, and side panels that overlay (never
// squeeze) when the detail column cannot give the main
// column its minimum readable width.

enum MainWindowLayoutPolicy {
    static let minWindowWidth: Double = 720
    static let minWindowHeight: Double = 520
    static let sidebarMinWidth: Double = 210
    static let sidebarIdealWidth: Double = 252
    static let sidebarMaxWidth: Double = 300
    /// Below this window width the sidebar auto-collapses so
    /// the detail column keeps a usable width; crossing back
    /// restores it. Manual toggles inside a band are kept.
    static let sidebarCollapseBelow: Double = 840
    /// Minimum width the main detail column must keep; a side
    /// panel only sits beside it when both fit.
    static let mainColumnMinWidth: Double = 520

    static func sidebarCollapsed(windowWidth: Double) -> Bool {
        windowWidth < sidebarCollapseBelow
    }

    static func detailPadding(detailWidth: Double) -> Double {
        detailWidth < 640 ? 12 : 20
    }

    enum PanelPlacement: Equatable {
        case side
        case overlay
    }

    static func panelPlacement(detailWidth: Double,
                               panelWidth: Double) -> PanelPlacement {
        let needed = mainColumnMinWidth + panelWidth + 14
            + detailPadding(detailWidth: detailWidth) * 2
        return detailWidth >= needed ? .side : .overlay
    }

    /// Overlay panel width: full panel width when it fits with
    /// a margin, never wider than the detail column minus a
    /// sliver of content showing behind it.
    static func overlayPanelWidth(detailWidth: Double,
                                  panelWidth: Double) -> Double {
        min(panelWidth, max(280, detailWidth - 32))
    }
}

enum TranscriptDisplayPolicy {
    static func speakerKey(for segment: Segment) -> String {
        segment.speakerID ?? "__track_\(segment.track.rawValue)"
    }

    static func matches(_ text: String, query: String) -> Bool {
        text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    static func previewGroups(_ previews: [Track: Segment], filter: String?) -> [TranscriptTurnGroup] {
        TranscriptTurnGrouper.group(previews.values.filter {
            filter == nil || speakerKey(for: $0) == filter
        }.sorted { $0.start < $1.start })
    }

    static func matchIndex(current: Int?, delta: Int, count: Int) -> Int? {
        guard count > 0 else { return nil }
        guard delta != 0, let current else { return delta < 0 ? count - 1 : 0 }
        return (current + delta + count) % count
    }
}

struct TranscriptSearchMatches {
    var ids: [UUID] = []
    var positions: [UUID: Int] = [:]

    static func collect(in segments: [Segment], query: String) -> Self {
        guard !query.isEmpty else { return Self() }
        var result = Self()
        for (index, segment) in segments.enumerated() {
            if index.isMultiple(of: 64), Task.isCancelled { return Self() }
            let matches = TranscriptDisplayPolicy.matches(segment.text, query: query)
                || segment.translation.map { TranscriptDisplayPolicy.matches($0, query: query) } == true
            if matches && result.positions[segment.id] == nil {
                result.positions[segment.id] = result.ids.count
                result.ids.append(segment.id)
            }
        }
        return result
    }
}

final class TranscriptDetailCache {
    private var historyDocument = TranscriptDocument(segments: [])
    private var liveDocument: TranscriptDocument?
    private var minutesMarkdown = ""
    private var minutesLines: [Substring]?
    private var minutesQuery = ""
    private var minutesCount = 0

    func historySnapshot(segments: [Segment]) -> TranscriptDocument {
        let cachedSegments = historyDocument.segments
        let sameStorage = segments.count == cachedSegments.count &&
            segments.withUnsafeBufferPointer { incoming in
                cachedSegments.withUnsafeBufferPointer { cached in
                    segments.isEmpty || (incoming.baseAddress != nil && incoming.baseAddress == cached.baseAddress)
                }
            }
        if !sameStorage {
            historyDocument = TranscriptDocument(segments: segments)
        }
        return historyDocument
    }

    func invalidateLive() {
        liveDocument = nil
    }

    func invalidateHistorySpeakers() {
        historyDocument.invalidateSpeakers()
    }

    func liveSnapshot(committed: [Segment]) -> TranscriptDocument {
        if let liveDocument { return liveDocument }
        var segments = committed.map { $0 }
        segments.sort { $0.start < $1.start }
        let snapshot = TranscriptDocument(segments: segments)
        liveDocument = snapshot
        return snapshot
    }

    func matchedMinutes(markdown: String, query: String) -> Int {
        guard !query.isEmpty else { return 0 }
        if markdown != minutesMarkdown {
            minutesMarkdown = markdown
            minutesLines = nil
            minutesQuery = ""
        }
        if minutesQuery != query {
            if minutesLines == nil {
                minutesLines = MinutesSourceComposer.strippingManaged(from: markdown).split(separator: "\n")
            }
            minutesCount = minutesLines?.reduce(into: 0) { count, line in
                if line.range(of: query, options: .caseInsensitive) != nil { count += 1 }
            } ?? 0
            minutesQuery = query
        }
        return minutesCount
    }
}

final class TranscriptDocument {
    let revision = UUID()
    let segments: [Segment]
    private lazy var segmentIndex = {
        var index: [UUID: Int] = [:]
        index.reserveCapacity(segments.count)
        for (offset, segment) in segments.enumerated() where index[segment.id] == nil {
            index[segment.id] = offset
        }
        return index
    }()
    lazy var hasUntranslated = segments.contains { !$0.isPartial && ($0.translation ?? "").isEmpty }
    lazy var hasTranslation = segments.contains { !($0.translation ?? "").isEmpty || $0.translationError != nil }
    private var speakerLanguage: Bool?
    private var speakerProfileIDs: [String] = []
    private var speakerSummaries: [SpeakerSummary] = []
    private var unfilteredLayout: TranscriptLayout?
    private var filteredLayout: TranscriptLayout?
    private var searchQuery = ""
    private var searchResults = TranscriptSearchMatches()

    init(segments: [Segment]) {
        self.segments = segments
    }

    func invalidateSpeakers() {
        speakerLanguage = nil
    }

    func speakers(embeddings: [UUID: [Float]], profiles: [SpeakerProfile], isChinese: Bool) -> [SpeakerSummary] {
        let profileIDs = profiles.map(\.id)
        if speakerLanguage != isChinese || speakerProfileIDs != profileIDs {
            speakerSummaries = VoiceprintTagPlanner.summarizeSpeakers(
                in: segments, embeddingsBySegmentID: embeddings, profiles: profiles, isChinese: isChinese)
            speakerLanguage = isChinese
            speakerProfileIDs = profileIDs
        }
        return speakerSummaries
    }

    func segment(id: UUID) -> Segment? {
        segmentIndex[id].map { segments[$0] }
    }

    func layout(filter: String?) -> TranscriptLayout {
        if let filter {
            if let filteredLayout, filteredLayout.filter == filter { return filteredLayout }
            let layout = TranscriptLayout(filter: filter, segments: segments.filter {
                TranscriptDisplayPolicy.speakerKey(for: $0) == filter
            })
            filteredLayout = layout
            return layout
        }
        if let unfilteredLayout { return unfilteredLayout }
        let layout = TranscriptLayout(filter: nil, segments: segments)
        unfilteredLayout = layout
        return layout
    }

    func cachedMatches(query: String) -> TranscriptSearchMatches? {
        query == searchQuery ? searchResults : nil
    }

    func cacheMatches(_ matches: TranscriptSearchMatches, query: String) {
        searchQuery = query
        searchResults = matches
    }
}

final class TranscriptLayout {
    let filter: String?
    let groups: [TranscriptTurnGroup]
    let turnBySegmentID: [UUID: UUID]

    init(filter: String?, segments: [Segment]) {
        self.filter = filter
        groups = TranscriptTurnGrouper.group(segments)
        var index: [UUID: UUID] = [:]
        index.reserveCapacity(segments.count)
        for group in groups {
            for segment in group.segments where index[segment.id] == nil {
                index[segment.id] = group.id
            }
        }
        turnBySegmentID = index
    }
}

enum TranscriptPlaybackLookup {
    static func partitionIndex<Element>(in values: [Element], where predicate: (Element) -> Bool) -> Int {
        var lower = 0
        var upper = values.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if predicate(values[middle]) {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        return lower
    }

    static func activeSegmentID(at time: Double, in sortedSegments: [Segment]) -> UUID? {
        let index = partitionIndex(in: sortedSegments) { $0.start <= time }
        return index > 0 ? sortedSegments[index - 1].id : nil
    }

    static func filterStep(at time: Double, in ranges: [PlaybackTimeRange]) -> PlaybackFilterWindow.StepAction {
        guard let last = ranges.last else { return .stay }
        let index = partitionIndex(in: ranges) { $0.end < time }
        guard index < ranges.count else { return .finishAt(last.end) }
        let next = ranges[index]
        return time < next.start - 0.15 ? .jumpTo(next.start) : .stay
    }
}
