import AVFoundation
import SwiftUI

private extension Notification.Name {
    static let speakerPreviewDidStart = Notification.Name("ResonaSpeakerPreviewDidStart")
}

@MainActor
private final class SpeakerPreviewAudioController: NSObject, ObservableObject {
    @Published private(set) var isPlaying = false

    private let id = UUID()
    private var player: AVAudioPlayer?
    private var timer: Timer?
    private var stopAt: TimeInterval = 0
    private var observer: NSObjectProtocol?

    override init() {
        super.init()
    }

    deinit {
        timer?.invalidate()
        player?.stop()
    }

    func toggle(segment: Segment, directory: URL?) {
        if isPlaying {
            stop()
            return
        }
        start(segment: segment, directory: directory)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        endObserving()
        player?.stop()
        player = nil
        stopAt = 0
        if isPlaying {
            isPlaying = false
        }
    }

    private func start(segment: Segment, directory: URL?) {
        stop()
        guard !segment.isPartial,
              segment.end > segment.start,
              let directory,
              let url = RecordingStore.audioFileURL(for: segment.track, in: directory),
              let player = try? AVAudioPlayer(contentsOf: url),
              player.duration > segment.start else { return }

        let previewLength = min(3.0, segment.end - segment.start)
        let startTime = max(0, segment.start)
        let endTime = min(player.duration, startTime + previewLength)
        guard endTime > startTime + 0.03 else { return }

        self.player = player
        stopAt = endTime
        player.currentTime = startTime
        player.prepareToPlay()
        beginObserving()
        NotificationCenter.default.post(name: .speakerPreviewDidStart, object: id)
        guard player.play() else {
            stop()
            return
        }
        isPlaying = true
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard let player = self.player else {
                    self.stop()
                    return
                }
                if !player.isPlaying || player.currentTime >= self.stopAt {
                    self.stop()
                }
            }
        }
    }

    private func beginObserving() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: .speakerPreviewDidStart,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let otherID = notification.object as? UUID else { return }
            Task { @MainActor [weak self] in
                guard let self, otherID != self.id else { return }
                self.stop()
            }
        }
    }

    private func endObserving() {
        guard let observer else { return }
        NotificationCenter.default.removeObserver(observer)
        self.observer = nil
    }
}

struct SpeakerPreviewButton: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var session: SessionStore
    @EnvironmentObject private var settings: AppSettings
    @StateObject private var controller: SpeakerPreviewAudioController

    let segment: Segment

    init(segment: Segment) {
        self.segment = segment
        _controller = StateObject(wrappedValue: SpeakerPreviewAudioController())
    }

    var body: some View {
        Button {
            guard canPreview else {
                controller.stop()
                return
            }
            library.playback.pause()
            controller.toggle(segment: segment, directory: audioDirectory)
        } label: {
            Image(systemName: controller.isPlaying ? "stop.circle.fill" : "play.circle.fill")
                .font(Theme.TypeScale.uiControlSemibold)
                .foregroundStyle(controller.isPlaying ? Theme.recordRed : Theme.accent)
        }
        .buttonStyle(.plain)
        .disabled(!controller.isPlaying && !canPreview)
        .help(controller.isPlaying ? stopLabel : playLabel)
        .accessibilityLabel(controller.isPlaying ? stopLabel : playLabel)
        .accessibilityHint(controller.isPlaying ? "" : durationHint)
        .onDisappear {
            controller.stop()
        }
        .onChange(of: segment.id) { _, _ in
            controller.stop()
        }
        .onChange(of: library.selectedRecordingID) { _, _ in
            controller.stop()
        }
        .onChange(of: session.isActive) { _, isActive in
            if !isActive {
                controller.stop()
            }
        }
        .onChange(of: session.isRecording) { _, isRecording in
            if isRecording {
                controller.stop()
            }
        }
        .onChange(of: library.isLoadingSelection) { _, isLoading in
            if isLoading {
                controller.stop()
            }
        }
        .onChange(of: session.state) { _, state in
            if state == .starting || state == .stopping {
                controller.stop()
            }
        }
    }

    private var audioDirectory: URL? {
        if isLiveContext {
            return session.currentDirectory
        }
        guard !library.isLoadingSelection,
              let recording = library.selectedRecording else { return nil }
        return appState.store.directory(for: recording)
    }

    private var isLiveContext: Bool {
        session.viewingLiveSession && (session.isActive || session.isFinalizing)
    }

    private var isCurrentSegment: Bool {
        if isLiveContext {
            return session.segments.contains { $0.id == segment.id }
        }
        return library.selectedSegments.contains { $0.id == segment.id }
    }

    private var hasTrackAudio: Bool {
        guard let audioDirectory else { return false }
        return RecordingStore.audioFileURL(for: segment.track, in: audioDirectory) != nil
    }

    private var canPreview: Bool {
        !segment.isPartial
            && !session.isRecording
            && !session.isFinalizing
            && !library.isLoadingSelection
            && isCurrentSegment
            && hasTrackAudio
    }

    private var isChinese: Bool { settings.l10n.isChinese }

    private var playLabel: String {
        isChinese ? "播放本句" : "Play this line"
    }

    private var stopLabel: String {
        isChinese ? "停止播放" : "Stop preview"
    }

    private var durationHint: String {
        isChinese ? "播放本句音频几秒" : "Preview this line for a few seconds"
    }
}
