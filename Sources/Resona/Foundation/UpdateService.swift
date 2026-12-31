import AppKit
import Foundation

/// Checks GitHub Releases for newer versions, downloads `.dmg`/`.zip` assets
/// with live percentage progress, and performs in-place `.app` replacement.
@MainActor
final class UpdateService: ObservableObject {
    static let repoSlug = "CarltonXu/Resona"
    static let repoURL = URL(string: "https://github.com/CarltonXu/Resona")!
    static let releasesPageURL = URL(string: "https://github.com/CarltonXu/Resona/releases")!
    static let issuesURL = URL(string: "https://github.com/CarltonXu/Resona/issues")!
    static let latestReleaseAPI = URL(string: "https://api.github.com/repos/CarltonXu/Resona/releases/latest")!

    static var currentVersion: String {
        let info = Bundle.main.infoDictionary
        if let v = info?["CFBundleShortVersionString"] as? String,
           !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return v
        }
        return "0.7.1"
    }

    @Published var state: UpdateState = .idle
    @Published private(set) var restartDidNotFinish = false

    /// Identifies the current verify/mount round. Starting a check, a
    /// download, or a new verification supersedes earlier rounds; their
    /// completions must not touch state (or another round's file).
    private var operationGeneration = UUID()

    private var downloadSession: URLSession?
    private var downloadTask: URLSessionDownloadTask?
    private var downloadDelegate: DownloadDelegate?
    private var activeMountPoint: URL?
    private var activeDownloadRoundDir: URL?
    private var pendingRestartMarker: URL?
    private var restartProcess: Process?

    var isRestartPending: Bool { pendingRestartMarker != nil }

    deinit {
        if let mount = activeMountPoint {
            Self.detachDMG(at: mount)
        }
    }

    var availableRelease: AppReleaseInfo? { state.availableRelease }

    /// Fetch `/releases/latest` from GitHub. When `manual == false`, returns
    /// silently if already up to date or if `skippedVersion` matches.
    @discardableResult
    func checkForUpdates(manual: Bool, skippedVersion: String = "") async -> AppReleaseInfo? {
        guard state.canStartCheck else {
            return availableRelease
        }
        cleanupMountedDMGAndStaleCache(keeping: nil)
        operationGeneration = UUID()
        state = .checking
        var request = URLRequest(url: Self.latestReleaseAPI)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Resona/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                state = manual ? .failed(.message("Invalid server response")) : .idle
                return nil
            }
            if http.statusCode == 404 {
                state = manual ? .upToDate(checkedAt: Date()) : .idle
                return nil
            }
            guard (200..<300).contains(http.statusCode) else {
                state = manual ? .failed(.message("HTTP \(http.statusCode)")) : .idle
                return nil
            }
            guard let release = UpdateReleaseParser.parse(data) else {
                state = manual ? .failed(.message("Failed to parse release metadata")) : .idle
                return nil
            }

            switch UpdateCheckDecision.decide(
                releaseVersion: release.version,
                currentVersion: Self.currentVersion,
                manual: manual,
                skippedVersion: skippedVersion
            ) {
            case .available:
                state = .available(release)
                return release
            case .skipped:
                state = .idle
                return nil
            case .upToDate:
                state = manual ? .upToDate(checkedAt: Date()) : .idle
                return nil
            }
        } catch {
            state = manual ? .failed(.message(error.localizedDescription)) : .idle
            return nil
        }
    }

    func downloadUpdate(_ info: AppReleaseInfo, useMirrorFallback: Bool = false) {
        guard !isRestartPending else { return }
        guard let rawURL = info.downloadURL else {
            NSWorkspace.shared.open(info.htmlURL)
            return
        }
        let downloadURL: URL
        if useMirrorFallback,
           rawURL.host?.lowercased() == "github.com",
           let mirrored = URL(string: "https://gh-proxy.com/\(rawURL.absoluteString)") {
            downloadURL = mirrored
        } else {
            downloadURL = rawURL
        }
        cancelDownload(resetState: false)
        operationGeneration = UUID()

        let expectedTotal = max(info.assetSize, 0)
        state = .downloading(info: info, progress: 0, received: 0, total: expectedTotal)

        let delegate = DownloadDelegate(
            onProgress: { [weak self] received, total in
                Task { @MainActor in
                    guard let self else { return }
                    let effectiveTotal = total > 0 ? total : expectedTotal
                    let progress = effectiveTotal > 0
                        ? min(max(Double(received) / Double(effectiveTotal), 0), 1)
                        : 0
                    self.state = .downloading(
                        info: info,
                        progress: progress,
                        received: received,
                        total: effectiveTotal
                    )
                }
            },
            onFinish: { [weak self] result in
                Task { @MainActor in
                    guard let self else { return }
                    self.cleanupDownloadSession()
                    switch result {
                    case .success(let tempURL):
                        do {
                            let destURL = try Self.persistDownloadedFile(tempURL, assetName: info.assetName ?? "Resona-Update.dmg")
                            self.verifyThenPrepare(info: info, fileURL: destURL)
                        } catch {
                            self.state = .failed(.message(error.localizedDescription))
                        }
                    case .failure(let error):
                        let nsError = error as NSError
                        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                            self.state = .available(info)
                        } else if !useMirrorFallback && rawURL.host?.lowercased() == "github.com" {
                            self.downloadUpdate(info, useMirrorFallback: true)
                        } else {
                            self.state = .failed(.message(error.localizedDescription))
                        }
                    }
                }
            }
        )

        let config = URLSessionConfiguration.default
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        let task = session.downloadTask(with: downloadURL)
        self.downloadDelegate = delegate
        self.downloadSession = session
        self.downloadTask = task
        task.resume()
    }

    func cancelDownload(resetState: Bool = true) {
        guard !isRestartPending else { return }
        let info = availableRelease
        downloadTask?.cancel()
        cleanupDownloadSession()
        cleanupMountedDMGAndStaleCache(keeping: nil)
        if resetState, let info {
            state = .available(info)
        }
    }

    private func prepareUpdate(info: AppReleaseInfo, fileURL: URL, generation: UUID) {
        let currentBundleURL = Bundle.main.bundleURL
        let canSelfReplace = fileURL.pathExtension.lowercased() == "dmg"
            && currentBundleURL.pathExtension == "app"
            && FileManager.default.isWritableFile(atPath: currentBundleURL.deletingLastPathComponent().path)

        guard canSelfReplace else {
            state = .downloaded(info: info, fileURL: fileURL)
            return
        }

        state = .preparing(info)
        Task.detached(priority: .userInitiated) {
            do {
                let mountPoint = try Self.attachDMG(at: fileURL)
                let appInDMG = mountPoint.appendingPathComponent("Resona.app")
                guard FileManager.default.fileExists(atPath: appInDMG.path) else {
                    Self.detachDMG(at: mountPoint)
                    await MainActor.run {
                        guard self.operationGeneration == generation else { return }
                        self.state = .downloaded(info: info, fileURL: fileURL)
                    }
                    return
                }
                await MainActor.run {
                    guard self.operationGeneration == generation else {
                        Self.detachDMG(at: mountPoint)
                        return
                    }
                    self.activeMountPoint = mountPoint
                    self.activeDownloadRoundDir = fileURL.deletingLastPathComponent()
                    self.cleanupMountedDMGAndStaleCache(keeping: fileURL.deletingLastPathComponent(), keepMountPoint: mountPoint)
                    self.state = .readyToRestart(
                        info: info,
                        appInDMG: appInDMG,
                        mountPoint: mountPoint,
                        dmgURL: fileURL
                    )
                }
            } catch {
                await MainActor.run {
                    guard self.operationGeneration == generation else { return }
                    self.state = .downloaded(info: info, fileURL: fileURL)
                }
            }
        }
    }

    func confirmRestartAndApply(canRestart: Bool) {
        guard canRestart,
              case .readyToRestart(let info, let appInDMG, let mountPoint, let dmgURL) = state else { return }
        let readyState = state
        let marker = dmgURL.deletingLastPathComponent().appendingPathComponent(".quit-\(UUID().uuidString)")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c", Self.replacementScript, "sh", Bundle.main.bundlePath, appInDMG.path,
            mountPoint.path, dmgURL.path, String(ProcessInfo.processInfo.processIdentifier), marker.path
        ]
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/usr/bin:/bin"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] _ in
            Task { @MainActor in
                guard let self, self.pendingRestartMarker == marker else { return }
                self.restartProcess = nil
                self.pendingRestartMarker = nil
                self.restartDidNotFinish = true
                self.state = readyState
            }
        }
        do {
            try process.run()
            restartProcess = process
            pendingRestartMarker = marker
            restartDidNotFinish = false
            state = .installing(info)
            for window in NSApplication.shared.windows {
                window.preventsApplicationTerminationWhenModal = false
                window.attachedSheet?.preventsApplicationTerminationWhenModal = false
            }
            NSApplication.shared.modalWindow?.preventsApplicationTerminationWhenModal = false
            DispatchQueue.main.async {
                NSApplication.shared.terminate(nil)
            }
        } catch {
            restartDidNotFinish = true
        }
    }

    func authorizeReplacementOnTermination() {
        guard restartProcess?.isRunning == true, let marker = pendingRestartMarker else { return }
        do {
            try Data().write(to: marker, options: .atomic)
            activeMountPoint = nil
        } catch {
            return
        }
    }

    nonisolated static let replacementScript = """
    trap 'rm -f "$6"' EXIT
    attempts=0
    while kill -0 "$5" 2>/dev/null; do
      [ "$attempts" -lt 75 ] || exit 75
      sleep 0.2
      attempts=$((attempts + 1))
    done
    [ -f "$6" ] || exit 76

    if work=$(mktemp -d "$1.update.XXXXXX"); then
      if ditto "$2" "$work/next.app" && mv -h "$1" "$work/previous.app"; then
        if mv -h "$work/next.app" "$1"; then
          rm -rf "$work"
          hdiutil detach "$3" -quiet || true
          open -n "$1"
          exit $?
        fi
        mv -h "$work/previous.app" "$1" || exit 77
      fi
      rm -rf "$work"
    fi
    hdiutil detach "$3" -quiet || true
    open "$4"
    exit 1
    """

    func installDownloadedUpdate() {
        guard case .downloaded(let info, let fileURL) = state else { return }
        verifyThenPrepare(info: info, fileURL: fileURL)
    }

    /// Clear the available release (user skipped this version). The
    /// skipped-version preference itself is written by the composition
    /// root, which owns settings; update state stays owned here.
    func dismissAvailable() {
        guard case .available = state else { return }
        cleanupMountedDMGAndStaleCache(keeping: nil)
        operationGeneration = UUID()
        state = .idle
    }

    private func cleanupMountedDMGAndStaleCache(keeping roundDir: URL?, keepMountPoint: URL? = nil) {
        if let mount = activeMountPoint, mount != keepMountPoint {
            Self.detachDMG(at: mount)
            activeMountPoint = keepMountPoint
        }
        let fm = FileManager.default
        let base = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Resona/Updates", isDirectory: true)
        guard let children = try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil) else { return }
        for dir in children where dir != roundDir {
            try? fm.removeItem(at: dir)
        }
    }

    // MARK: - Integrity verification (P1-9)

    /// The downloaded package is mounted and swapped in only after its
    /// SHA-256 matches the checksum asset published with the release.
    /// Any failure — missing checksum asset, fetch/parse error, hash
    /// mismatch — aborts before mounting, discards the file, and surfaces
    /// `.integrityCheckFailed`. Fail closed: an unverifiable package is
    /// treated exactly like a corrupted one.
    private func verifyThenPrepare(info: AppReleaseInfo, fileURL: URL) {
        let generation = UUID()
        operationGeneration = generation
        restartDidNotFinish = false
        state = .preparing(info)
        Task { @MainActor [weak self] in
            guard let self else { return }
            let verified = await Self.verifyPackage(info: info, fileURL: fileURL)
            // A check/download/skip may have superseded this round while
            // verification ran (the preparing window now spans a network
            // fetch plus hashing). A superseded round never touches state
            // and always discards its own package — verified or not, it
            // must not linger as an installable file. Each round owns a
            // unique download path, so this cannot delete a newer round's
            // package.
            guard self.operationGeneration == generation,
                  case .preparing(let current) = self.state, current == info
            else {
                try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent())
                return
            }
            if verified {
                self.prepareUpdate(info: info, fileURL: fileURL, generation: generation)
            } else {
                try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent())
                self.state = .failed(.integrityCheckFailed)
            }
        }
    }

    private static func verifyPackage(info: AppReleaseInfo, fileURL: URL) async -> Bool {
        guard let checksumURL = info.checksumURL else { return false }
        var request = URLRequest(url: checksumURL)
        request.setValue("Resona/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let text = String(data: data, encoding: .utf8),
              let expected = UpdateChecksum.parse(text)
        else { return false }
        return await Task.detached(priority: .userInitiated) {
            (try? UpdateChecksum.verifyFile(at: fileURL, expectedHex: expected)) ?? false
        }.value
    }

    func openDownloadedInstaller() {
        switch state {
        case .downloaded(_, let fileURL),
             .readyToRestart(_, _, _, let fileURL):
            NSWorkspace.shared.open(fileURL)
        default:
            break
        }
    }

    private func cleanupDownloadSession() {
        downloadSession?.invalidateAndCancel()
        downloadSession = nil
        downloadTask = nil
        downloadDelegate = nil
    }

    // MARK: - Helpers

    private static func persistDownloadedFile(_ tempURL: URL, assetName: String) throws -> URL {
        let fm = FileManager.default
        // One directory per download round: a superseded verification
        // deleting its package can never remove a newer round's file.
        let cacheDir = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Resona/Updates/\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let dest = cacheDir.appendingPathComponent(assetName)
        try fm.moveItem(at: tempURL, to: dest)
        return dest
    }

    nonisolated private static func attachDMG(at dmgURL: URL) throws -> URL {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        proc.arguments = ["attach", dmgURL.path, "-nobrowse", "-noautoopen", "-noidme", "-readonly", "-plist"]
        let out = Pipe()
        proc.standardOutput = out
        try proc.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0,
              let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let entities = plist["system-entities"] as? [[String: Any]],
              let mountPath = entities.compactMap({ $0["mount-point"] as? String }).first
        else {
            throw CaptureError.message("Failed to mount update disk image")
        }
        return URL(fileURLWithPath: mountPath)
    }

    nonisolated private static func detachDMG(at mountPoint: URL) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        proc.arguments = ["detach", mountPoint.path, "-quiet"]
        try? proc.run()
        proc.waitUntilExit()
    }

}

private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate {
    private let onProgress: (Int64, Int64) -> Void
    private let onFinish: (Result<URL, Error>) -> Void
    private var completed = false

    init(
        onProgress: @escaping (Int64, Int64) -> Void,
        onFinish: @escaping (Result<URL, Error>) -> Void
    ) {
        self.onProgress = onProgress
        self.onFinish = onFinish
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        onProgress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        // Move out of URLSession's ephemeral temp location immediately before returning.
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("resona-dl-\(UUID().uuidString)")
        do {
            try FileManager.default.moveItem(at: location, to: tmp)
            completed = true
            onFinish(.success(tmp))
        } catch {
            completed = true
            onFinish(.failure(error))
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard !completed, let error else { return }
        completed = true
        onFinish(.failure(error))
    }
}
