import Foundation

func runTranscriptPerformanceTests() {
    func search(_ document: TranscriptDocument, query: String) -> TranscriptSearchMatches {
        if let cached = document.cachedMatches(query: query) { return cached }
        let matches = TranscriptSearchMatches.collect(in: document.segments, query: query)
        document.cacheMatches(matches, query: query)
        return matches
    }

    let count = 40_000
    var segments = (0..<count).map { index in
        let start = Double(index) * 3
        let speaker = (index / 4).isMultiple(of: 2) ? "speaker-a" : "speaker-b"
        let text = index.isMultiple(of: 997) ? "Café follow-up \(index)" : "会议逐字稿，项目进度与下一步安排 \(index)"
        return Segment(track: .mic, start: start, end: start + 1, language: "zh",
                       rawText: text, text: text, translation: index == 1 ? "CAFÉ action item" : nil,
                       speakerID: speaker)
    }
    let cache = TranscriptDetailCache()
    let warmupStart = ProcessInfo.processInfo.systemUptime
    let document = cache.historySnapshot(segments: segments)
    let layout = document.layout(filter: nil)
    let filtered = document.layout(filter: "speaker-a")
    let searchStart = ProcessInfo.processInfo.systemUptime
    let matches = search(document, query: "cafe")
    let layoutMillis = (searchStart - warmupStart) * 1_000
    let searchMillis = (ProcessInfo.processInfo.systemUptime - searchStart) * 1_000
    let first = segments[0].id
    let lastIndex = count - 1
    let last = segments[lastIndex].id
    checkEqual(layout.groups.count, count / 4, "long transcript: grouped turns")
    checkEqual(layout.turnBySegmentID[last], segments[lastIndex - 3].id, "long transcript: non-lead segment maps to its turn")
    check(filtered.turnBySegmentID[last] == nil && layout.turnBySegmentID[last] != nil,
          "long transcript: a hidden jump resolves in the unfiltered layout")
    checkEqual(matches.ids.prefix(2).map { $0 }, [first, segments[1].id],
               "long transcript: case/diacritic-insensitive text and translation both match")
    checkEqual(matches.ids.count, lastIndex / 997 + 2, "long transcript: search hit count")
    checkEqual(TranscriptDisplayPolicy.matchIndex(current: matches.ids.count - 1, delta: 1, count: matches.ids.count),
               0, "long transcript: next wraps")
    checkEqual(TranscriptDisplayPolicy.matchIndex(current: nil, delta: -1, count: matches.ids.count),
               matches.ids.count - 1, "long transcript: previous without a selection starts at the end")

    let live = cache.liveSnapshot(committed: segments)
    let liveLayout = live.layout(filter: nil)
    let liveMatches = search(live, query: "cafe")
    let sharesLiveStorage = live.segments.withUnsafeBufferPointer { snapshot in
        segments.withUnsafeBufferPointer { source in snapshot.baseAddress == source.baseAddress }
    }
    check(!sharesLiveStorage, "live transcript: cached document does not retain the recording array's buffer")
    var reusedAll = true
    var preview = Segment(track: .mic, start: segments[lastIndex].end, end: segments[lastIndex].end + 1,
                          language: "zh", rawText: "", text: "", isPartial: true, speakerID: "speaker-a")
    let refreshStart = ProcessInfo.processInfo.systemUptime
    for index in 0..<1_000 {
        preview.text = "实时预览 \(index)"
        let previewGroups = TranscriptDisplayPolicy.previewGroups([.mic: preview], filter: "speaker-a")
        let history = cache.historySnapshot(segments: segments)
        let liveUpdate = cache.liveSnapshot(committed: segments)
        let liveResult = liveUpdate.cachedMatches(query: "cafe")
        reusedAll = reusedAll && previewGroups.first?.firstSegment.text == preview.text
            && history === document && history.layout(filter: nil) === layout
            && history.layout(filter: "speaker-a") === filtered
            && liveUpdate === live && liveUpdate.layout(filter: nil) === liveLayout
            && liveResult?.ids.withUnsafeBufferPointer { result in
                liveMatches.ids.withUnsafeBufferPointer { cached in result.baseAddress == cached.baseAddress }
            } == true
            && layout.turnBySegmentID[segments[(index * 397) % count].id] != nil
    }
    let refreshMillis = (ProcessInfo.processInfo.systemUptime - refreshStart) * 1_000
    check(reusedAll, "long transcript: 1,000 redraws reuse layout, filter and live search storage")

    let profiles = [SpeakerProfile(id: "speaker-a", name: "A", role: "", relationship: "", notes: "",
                                   centroid: [1, 0], sampleCount: 1)]
    let before = document.speakers(embeddings: [:], profiles: [], isChinese: false).first { $0.id == "speaker-a" }
    cache.invalidateHistorySpeakers()
    let after = document.speakers(embeddings: [first: [1, 0]], profiles: profiles, isChinese: false)
        .first { $0.id == "speaker-a" }
    check(before?.hasVoiceprint == false && after?.hasVoiceprint == true && after?.isEnrolledProfile == true,
          "long transcript: embedding updates preserve speaker summary flags")
    let withoutProfile = document.speakers(embeddings: [first: [1, 0]], profiles: [], isChinese: false)
        .first { $0.id == "speaker-a" }
    checkEqual(withoutProfile?.isEnrolledProfile, false, "long transcript: profile removal invalidates summary")

    segments[0].text = "edited"
    segments[1].translation = nil
    segments[lastIndex].translation = "New café translation"
    segments[lastIndex].speakerID = "speaker-a"
    let edited = cache.historySnapshot(segments: segments)
    let editedMatches = search(edited, query: "cafe")
    check(edited.revision != document.revision && edited.segment(id: first)?.text == "edited",
          "long transcript: same-size edit with unchanged IDs invalidates document")
    check(editedMatches.positions[first] == nil && editedMatches.positions[segments[1].id] == nil
          && editedMatches.ids.last == last && matches.positions[first] == 0,
          "long transcript: same-query results reflect text and translation edits without mutating cached snapshots")
    check(edited.layout(filter: "speaker-a").turnBySegmentID[last] != nil,
          "long transcript: changing speaker updates visible jump targets")
    cache.invalidateLive()
    let updatedLive = cache.liveSnapshot(committed: segments)
    check(updatedLive !== live && search(updatedLive, query: "cafe").ids.last == last,
          "live transcript: committed publication refreshes search")
    checkEqual(cache.matchedMinutes(markdown: "Decision\nDECISION", query: "decision"), 2,
               "detail search: count matching minutes lines")
    checkEqual(cache.matchedMinutes(markdown: "Changed", query: "decision"), 0,
               "detail search: editing minutes invalidates same-query results")

    let ranges = PlaybackFilterWindow.mergedRanges(from: segments)
    let lastRange = ranges[ranges.count - 1]
    let samples = [-1.0, 0.0, 1.15, 1.16, 2.85, lastRange.start - 0.15,
                   lastRange.start, lastRange.end, lastRange.end + 1]
    for time in samples {
        checkEqual(TranscriptPlaybackLookup.filterStep(at: time, in: ranges),
                   PlaybackFilterWindow.nextStep(at: time, in: ranges), "filtered playback: boundary parity at \(time)")
    }
    var maxProbes = 0
    var allLocated = true
    let lookupStart = ProcessInfo.processInfo.systemUptime
    for index in 0..<10_000 {
        let target = (index * 397) % count
        let time = segments[target].start + 0.5
        var probes = 0
        let rangeIndex = TranscriptPlaybackLookup.partitionIndex(in: ranges) { range in
            probes += 1
            return range.end < time
        }
        maxProbes = max(maxProbes, probes)
        allLocated = allLocated && rangeIndex == target
            && TranscriptPlaybackLookup.filterStep(at: time, in: ranges) == .stay
            && TranscriptPlaybackLookup.activeSegmentID(at: time, in: segments) == segments[target].id
    }
    let lookupMillis = (ProcessInfo.processInfo.systemUptime - lookupStart) * 1_000
    check(allLocated && maxProbes <= 16, "long transcript: 10,000 random seeks use at most 16 probes over 40,000 ranges")
    checkEqual(TranscriptPlaybackLookup.activeSegmentID(at: -1, in: segments), nil, "playback: before first segment")
    checkEqual(TranscriptPlaybackLookup.activeSegmentID(at: segments[lastIndex].end, in: segments), last,
               "playback: end position retains last segment")
    print(String(format: "Transcript performance (%d segments): cold layouts %.1f ms, cold search %.1f ms; 1,000 cached refreshes %.1f ms; 10,000 seek checks %.1f ms (max %d range probes).",
                 count, layoutMillis, searchMillis, refreshMillis, lookupMillis, maxProbes))
}
