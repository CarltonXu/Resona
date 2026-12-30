import AVFoundation
import Foundation

/// Which track(s) to play back. Meetings keep system + mic as separate
/// audio files; "both" plays the two files in sync so the conversation sounds
/// whole, while single-track modes isolate one side.
enum PlaybackTrack: String, CaseIterable, Identifiable {
    case both, system, mic
    var id: String { rawValue }
}

/// Audio review player for a finished recording. Owns up to two
/// AVAudioPlayers kept in sync by a shared clock; the view highlights
/// the transcript segment under `currentTime` and seeks on tap.
@MainActor
final class PlaybackController: ObservableObject {
    @Published var isPlaying = false
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var rate: Double = 1.0
    @Published var track: PlaybackTrack = .both
    @Published var hasAudio = false
    /// Live normalized audio output level (0...1) for the playback equalizer.
    @Published var playbackLevel: Double = 0
    /// Currently playing segment ID; changes only when crossing sentence boundaries.
    @Published var activeSegmentID: UUID?
    @Published var isFilteredPlaybackActive = false

    private var preloadedPlayers: [Track: AVAudioPlayer] = [:]
    private var players: [Track: AVAudioPlayer] = [:]
    private var urls: [Track: URL] = [:]
    private var segments: [Segment] = []
    private var sortedSegments: [Segment] = []
    private var filterRanges: [PlaybackTimeRange] = []
    private var hasInteracted = false
    private var timer: Timer?

    /// Load the track files of a recording directory (system / mic in `.m4a`
    /// or legacy `.wav`, whichever exist). Opens each audio file at most once.
    func load(directory: URL?, segments: [Segment] = []) {
        stopTimer()
        players.values.forEach { $0.stop() }
        preloadedPlayers.values.forEach { $0.stop() }
        players = [:]
        preloadedPlayers = [:]
        urls = [:]
        self.segments = segments
        self.sortedSegments = segments.sorted { $0.start < $1.start }
        isPlaying = false
        currentTime = 0
        duration = 0
        activeSegmentID = nil
        hasInteracted = false
        filterRanges = []
        isFilteredPlaybackActive = false
        guard let directory else { hasAudio = false; return }
        for track in Track.allCases {
            if let url = RecordingStore.audioFileURL(for: track, in: directory),
               let player = try? AVAudioPlayer(contentsOf: url),
               player.duration >= 0.2 {
                player.enableRate = true
                player.isMeteringEnabled = true
                player.rate = Float(rate)
                player.prepareToPlay()
                urls[track] = url
                preloadedPlayers[track] = player
            }
        }
        hasAudio = !urls.isEmpty
        if hasAudio && urls.count == 1 {
            track = urls.keys.first == .system ? .system : .mic
        } else if hasAudio {
            track = .both
        }
        preparePlayers()
    }

    /// Update transcript segments (after edit, speaker tag, or re-transcription) without reloading audio.
    func updateSegments(_ segments: [Segment]) {
        self.segments = segments
        self.sortedSegments = segments.sorted { $0.start < $1.start }
        syncActiveSegment()
    }

    func hasTrack(_ mode: PlaybackTrack) -> Bool {
        switch mode {
        case .both: return urls.count > 1
        case .system: return urls[.system] != nil
        case .mic: return urls[.mic] != nil
        }
    }

    private func activeTracks() -> [Track] {
        switch track {
        case .both: return Track.allCases.filter { urls[$0] != nil }
        case .system: return urls[.system] != nil ? [.system] : []
        case .mic: return urls[.mic] != nil ? [.mic] : []
        }
    }

    private func preparePlayers() {
        players = [:]
        duration = 0
        for track in activeTracks() {
            guard let player = preloadedPlayers[track] else { continue }
            player.enableRate = true
            player.isMeteringEnabled = true
            player.rate = Float(rate)
            player.currentTime = min(currentTime, player.duration)
            player.prepareToPlay()
            players[track] = player
            duration = max(duration, player.duration)
        }
        hasAudio = !players.isEmpty
        if currentTime > duration { currentTime = 0 }
        applyTime()
    }

    func setTrack(_ newTrack: PlaybackTrack) {
        guard hasTrack(newTrack) else { return }
        let wasPlaying = isPlaying
        pause()
        track = newTrack
        preparePlayers()
        if wasPlaying { play() }
    }

    func setRate(_ newRate: Double) {
        rate = newRate
        players.values.forEach { $0.rate = Float(newRate) }
    }

    func toggle() {
        if isPlaying && players.values.allSatisfy({ !$0.isPlaying }) {
            isPlaying = false
            stopTimer()
        }
        isPlaying ? pause() : play()
    }

    func setFilterSegments(_ filtered: [Segment]?) {
        if let filtered {
            filterRanges = PlaybackFilterWindow.mergedRanges(from: filtered)
            isFilteredPlaybackActive = !filterRanges.isEmpty
        } else {
            filterRanges = []
            isFilteredPlaybackActive = false
        }
    }

    func play() {
        guard hasAudio, !players.isEmpty else { return }
        hasInteracted = true
        if !filterRanges.isEmpty {
            let lastEnd = filterRanges.last?.end ?? 0
            if currentTime >= lastEnd - 0.05 {
                currentTime = min(filterRanges[0].start, duration)
                applyTime()
            } else if case .jumpTo(let nextStart) = PlaybackFilterWindow.nextStep(at: currentTime, in: filterRanges) {
                currentTime = min(nextStart, duration)
                applyTime()
            }
        } else if duration > 0 && currentTime >= duration - 0.05 {
            currentTime = 0
            applyTime()
        }
        players.values.forEach { $0.play() }
        isPlaying = true
        syncActiveSegment()
        startTimer()
    }

    func pause() {
        players.values.forEach { $0.pause() }
        isPlaying = false
        playbackLevel = 0
        stopTimer()
        syncTime()
    }

    func seek(to time: Double) {
        hasInteracted = true
        currentTime = min(max(time, 0), duration)
        applyTime()
        syncActiveSegment()
    }

    func skip(by delta: Double) {
        seek(to: currentTime + delta)
    }

    private func applyTime() {
        players.values.forEach { $0.currentTime = currentTime }
    }

    private func syncTime() {
        guard let primary = players.values.max(by: { $0.duration < $1.duration }) else {
            playbackLevel = 0
            return
        }
        currentTime = primary.currentTime
        var peakLinear: Double = 0
        for player in players.values {
            if player.isPlaying {
                player.updateMeters()
                let db = Double(player.averagePower(forChannel: 0))
                let linear = max(0, min(1, pow(10.0, db / 24.0)))
                peakLinear = max(peakLinear, linear)
            }
        }
        playbackLevel = peakLinear
        // Keep dual-track AVAudioPlayers aligned without letting a shorter track
        // stall or reset the longer master clock.
        for other in players.values where other !== primary {
            guard currentTime <= other.duration - 0.05 else { continue }
            if abs(other.currentTime - currentTime) > 0.08 {
                other.currentTime = currentTime
            }
        }
        if isPlaying && !filterRanges.isEmpty {
            switch PlaybackFilterWindow.nextStep(at: currentTime, in: filterRanges) {
            case .stay:
                break
            case .jumpTo(let nextStart):
                currentTime = min(nextStart, duration)
                applyTime()
            case .finishAt(let endTime):
                currentTime = min(endTime, duration)
                applyTime()
                syncActiveSegment()
                players.values.forEach { $0.pause() }
                isPlaying = false
                playbackLevel = 0
                stopTimer()
                return
            }
        }
        syncActiveSegment()
    }

    private func syncActiveSegment() {
        let nextID: UUID?
        if (isPlaying || currentTime > 0 || hasInteracted), !sortedSegments.isEmpty {
            // Binary search for the last segment with start <= currentTime.
            var lo = 0
            var hi = sortedSegments.count - 1
            var found: Int? = nil
            while lo <= hi {
                let mid = (lo + hi) / 2
                if sortedSegments[mid].start <= currentTime {
                    found = mid
                    lo = mid + 1
                } else {
                    hi = mid - 1
                }
            }
            nextID = found.map { sortedSegments[$0].id }
        } else {
            nextID = nil
        }
        if activeSegmentID != nextID {
            activeSegmentID = nextID
        }
    }

    private func startTimer() {
        stopTimer()
        timer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.syncTime()
                if self.duration > 0 && self.currentTime >= self.duration - 0.05 {
                    self.pause()
                    self.currentTime = self.duration
                }
            }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    var timeLabel: String {
        "\(Self.clock(currentTime)) / \(Self.clock(duration))"
    }

    static func clock(_ seconds: Double) -> String {
        let total = Int(seconds)
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
        }
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
