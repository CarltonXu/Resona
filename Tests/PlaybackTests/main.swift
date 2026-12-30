import AVFoundation
import Combine
import Foundation

@main
@MainActor
struct PlaybackTests {
    private struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func main() async {
        do {
            let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            try await run(in: root)
            print("PASS: real silent WAV playback, pause, dual-track scrub, track changes, speaker filtering, replay, and recording replacement")
        } catch {
            FileHandle.standardError.write(Data("FAIL: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    private static func run(in root: URL) async throws {
        let firstDirectory = root.appendingPathComponent("first", isDirectory: true)
        let secondDirectory = root.appendingPathComponent("second", isDirectory: true)
        for directory in [firstDirectory, secondDirectory] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try writeSilence(seconds: 0.9, track: .mic, in: firstDirectory)
        try writeSilence(seconds: 2.8, track: .system, in: firstDirectory)
        try writeSilence(seconds: 1.4, track: .system, in: secondDirectory)

        let early = segment(track: .mic, start: 0.2, end: 0.55, speaker: "speaker-a")
        let middle = segment(track: .system, start: 1.05, end: 1.4, speaker: "speaker-b")
        let late = segment(track: .system, start: 1.85, end: 2.15, speaker: "speaker-a")
        let replacement = segment(track: .system, start: 0.1, end: 1.25, speaker: "replacement")
        let player = PlaybackController()
        defer { player.pause() }
        player.load(directory: firstDirectory, segments: [late, early, middle])
        try expect(player.track == .both && player.hasTrack(.both) && near(player.duration, 2.8),
                   "Both WAV tracks should load with the longer duration")

        var pausedSeeks: [UUID] = []
        let observation = player.didSeek.sink { pausedSeeks.append($0) }
        defer { observation.cancel() }
        player.seek(to: 1.2)
        player.seek(to: 1.2)
        try expect(!player.isPlaying && player.activeSegmentID == middle.id && pausedSeeks == [middle.id, middle.id],
                   "Both paused seeks to the same position should locate the same segment without playing")

        player.seek(to: 0.2)
        player.play()
        try await wait("Both real audio players should start and the clock should advance", player: player) {
            audioPlayer(.mic, in: player)?.isPlaying == true
                && audioPlayer(.system, in: player)?.isPlaying == true && player.currentTime > 0.28
        }
        try expect(player.playbackLevel < 0.001, "Generated fixture should produce only silence")
        player.pause()
        let pausedTime = player.currentTime
        try await Task.sleep(for: .milliseconds(250))
        try expect(!player.isPlaying && near(player.currentTime, pausedTime)
                   && audioPlayer(.mic, in: player)?.isPlaying == false
                   && audioPlayer(.system, in: player)?.isPlaying == false,
                   "Pausing should stop both AVAudioPlayers and freeze the public clock")

        player.play()
        try await wait("Short track should reach EOF while long track keeps playing", player: player) {
            player.currentTime > 0.95 && audioPlayer(.mic, in: player)?.isPlaying == false
                && audioPlayer(.system, in: player)?.isPlaying == true
        }
        player.seek(to: 1.35)
        try expect(audioPlayer(.mic, in: player)?.isPlaying == false && player.activeSegmentID == middle.id,
                   "Scrubbing beyond short-track EOF should only leave the long player running")
        player.seek(to: 0.2)
        try await wait("Scrubbing backward should actually restart the short AVAudioPlayer", player: player) {
            audioPlayer(.mic, in: player)?.isPlaying == true
                && audioPlayer(.system, in: player)?.isPlaying == true && player.currentTime > 0.28
        }
        try expect(player.activeSegmentID == early.id, "Backward scrub should restore the earlier transcript segment")

        player.setTrack(.mic)
        try expect(player.track == .mic && player.isPlaying && near(player.duration, 0.9)
                   && player.currentTime >= 0.2 && player.currentTime < 0.9,
                   "Switching to the short track within its duration should preserve position and playing state")
        player.pause()
        player.setTrack(.system)
        player.seek(to: 1.35)
        player.setTrack(.mic)
        try expect(!player.isPlaying && near(player.currentTime, 0.9),
                   "Switching to the short track beyond its end should clamp the paused clock")
        player.setTrack(.both)

        player.seek(to: 1.2)
        player.setSpeakerFilter("speaker-a")
        try expect(player.isFilteredPlaybackActive && player.activeSegmentID == early.id,
                   "Filtered highlighting should not point at a hidden speaker")
        player.play()
        try expect(player.isPlaying && near(player.currentTime, late.start) && player.activeSegmentID == late.id,
                   "Filtered playback started in a gap should jump to the next visible segment")
        try await wait("Filtered playback should stop at its final padded boundary", player: player) { !player.isPlaying }
        try expect(near(player.currentTime, late.end + 0.15) && player.activeSegmentID == late.id,
                   "Filtered playback should retain its final visible segment and position")
        player.toggle()
        try expect(player.isPlaying && near(player.currentTime, early.start),
                   "Replaying a completed filter should restart at its first range")
        player.pause()
        player.setSpeakerFilter(nil)

        player.seek(to: 2.35)
        player.play()
        try await wait("Unfiltered playback should reach actual EOF", player: player) { !player.isPlaying }
        try expect(near(player.currentTime, player.duration) && player.activeSegmentID == late.id,
                   "Natural EOF should keep full duration and the last transcript highlight")
        player.toggle()
        try expect(player.isPlaying && near(player.currentTime, 0), "Replaying after EOF should start at zero")
        player.setSpeakerFilter("speaker-a")

        player.load(directory: secondDirectory, segments: [replacement])
        try await Task.sleep(for: .milliseconds(250))
        try expect(!player.isPlaying && !player.isFilteredPlaybackActive && player.activeSegmentID == nil
                   && near(player.currentTime, 0) && near(player.duration, 1.4)
                   && player.track == .system && !player.hasTrack(.mic),
                   "Replacing audio while playing should clear old clock, timer, filter, tracks and highlight")
        player.seek(to: 0.3)
        try expect(player.activeSegmentID == replacement.id && pausedSeeks.last == replacement.id,
                   "Seeking after replacement should locate only the new recording")
    }

    private static func segment(track: Track, start: Double, end: Double, speaker: String) -> Segment {
        Segment(track: track, start: start, end: end, language: "en", rawText: speaker, text: speaker,
                speakerID: speaker)
    }

    private static func audioPlayer(_ track: Track, in controller: PlaybackController) -> AVAudioPlayer? {
        let players = Mirror(reflecting: controller).descendant("players") as? [Track: AVAudioPlayer]
        return players?[track]
    }

    private static func writeSilence(seconds: Double, track: Track, in directory: URL) throws {
        let url = directory.appendingPathComponent("\(track.rawValue).wav")
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1) else {
            throw Failure(message: "Could not create the WAV format")
        }
        let frames = AVAudioFrameCount(seconds * format.sampleRate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let channel = buffer.floatChannelData?[0] else {
            throw Failure(message: "Could not allocate the silent WAV buffer")
        }
        buffer.frameLength = frames
        memset(channel, 0, Int(frames) * MemoryLayout<Float>.size)
        let audioFile = try AVAudioFile(forWriting: url, settings: format.settings)
        try audioFile.write(from: buffer)
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw Failure(message: message) }
    }

    private static func near(_ actual: Double, _ expected: Double) -> Bool {
        abs(actual - expected) < 0.01
    }

    private static func wait(_ message: String, player: PlaybackController, until condition: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(4)
        while !condition() {
            guard clock.now < deadline else {
                throw Failure(message: "\(message) (time=\(player.currentTime), duration=\(player.duration), playing=\(player.isPlaying))")
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
