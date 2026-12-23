import AppKit
import Foundation

/// GitHub Release metadata parsed from `/repos/.../releases/latest`.
struct AppReleaseInfo: Equatable, Identifiable {
    let tagName: String
    let version: String
    let title: String
    let notes: String
    let publishedAt: Date?
    let htmlURL: URL
    let downloadURL: URL?
    let assetName: String?
    let assetSize: Int64

    var id: String { tagName }
}

enum UpdateState: Equatable {
    case idle
    case checking
    case upToDate(checkedAt: Date)
    case available(AppReleaseInfo)
    case downloading(info: AppReleaseInfo, progress: Double, received: Int64, total: Int64)
    case downloaded(info: AppReleaseInfo, fileURL: URL)
    case preparing(AppReleaseInfo)
    case readyToRestart(info: AppReleaseInfo, appInDMG: URL, mountPoint: URL, dmgURL: URL)
    case installing(AppReleaseInfo)
    case failed(String)
}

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

    private var downloadSession: URLSession?
    private var downloadTask: URLSessionDownloadTask?
    private var downloadDelegate: DownloadDelegate?

    var availableRelease: AppReleaseInfo? {
        switch state {
        case .available(let info),
             .downloading(let info, _, _, _),
             .downloaded(let info, _),
             .preparing(let info),
             .readyToRestart(let info, _, _, _),
             .installing(let info):
            return info
        default:
            return nil
        }
    }

    /// Fetch `/releases/latest` from GitHub. When `manual == false`, returns
    /// silently if already up to date or if `skippedVersion` matches.
    @discardableResult
    func checkForUpdates(manual: Bool, skippedVersion: String = "") async -> AppReleaseInfo? {
        if case .checking = state { return nil }
        if case .downloading = state { return availableRelease }
        if case .installing = state { return availableRelease }

        state = .checking
        var request = URLRequest(url: Self.latestReleaseAPI)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Resona/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                state = manual ? .failed("Invalid server response") : .idle
                return nil
            }
            if http.statusCode == 404 {
                state = manual ? .upToDate(checkedAt: Date()) : .idle
                return nil
            }
            guard (200..<300).contains(http.statusCode) else {
                state = manual ? .failed("HTTP \(http.statusCode)") : .idle
                return nil
            }
            guard let release = Self.parseRelease(data) else {
                state = manual ? .failed("Failed to parse release metadata") : .idle
                return nil
            }

            let isNewer = Self.compareVersions(release.version, Self.currentVersion) == .orderedDescending
            if isNewer {
                if !manual && !skippedVersion.isEmpty
                    && Self.normalizeVersion(skippedVersion) == Self.normalizeVersion(release.version) {
                    state = .idle
                    return nil
                }
                state = .available(release)
                return release
            } else {
                state = manual ? .upToDate(checkedAt: Date()) : .idle
                return nil
            }
        } catch {
            state = manual ? .failed(error.localizedDescription) : .idle
            return nil
        }
    }

    func downloadUpdate(_ info: AppReleaseInfo) {
        guard let downloadURL = info.downloadURL else {
            NSWorkspace.shared.open(info.htmlURL)
            return
        }
        cancelDownload(resetState: false)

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
                            self.prepareUpdate(info: info, fileURL: destURL)
                        } catch {
                            self.state = .failed(error.localizedDescription)
                        }
                    case .failure(let error):
                        let nsError = error as NSError
                        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                            self.state = .available(info)
                        } else {
                            self.state = .failed(error.localizedDescription)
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
        let info = availableRelease
        downloadTask?.cancel()
        cleanupDownloadSession()
        if resetState, let info {
            state = .available(info)
        }
    }

    private func prepareUpdate(info: AppReleaseInfo, fileURL: URL) {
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
                        self.state = .downloaded(info: info, fileURL: fileURL)
                    }
                    return
                }
                await MainActor.run {
                    self.state = .readyToRestart(
                        info: info,
                        appInDMG: appInDMG,
                        mountPoint: mountPoint,
                        dmgURL: fileURL
                    )
                }
            } catch {
                await MainActor.run {
                    self.state = .downloaded(info: info, fileURL: fileURL)
                }
            }
        }
    }

    func confirmRestartAndApply() {
        guard case .readyToRestart(let info, let appInDMG, let mountPoint, let dmgURL) = state else {
            installDownloadedUpdate()
            return
        }
        state = .installing(info)
        let currentBundleURL = Bundle.main.bundleURL
        let pid = ProcessInfo.processInfo.processIdentifier
        let script = """
        i=0
        while kill -0 \(pid) 2>/dev/null && [ $i -lt 15 ]; do
          sleep 0.2
          i=$((i + 1))
        done
        if kill -0 \(pid) 2>/dev/null; then
          kill -9 \(pid) 2>/dev/null || true
          sleep 0.2
        fi
        if rm -rf "$1" && ditto "$2" "$1"; then
          hdiutil detach "$3" -quiet || true
          open -n "$1"
        else
          hdiutil detach "$3" -quiet || true
          open "$4"
        fi
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c", script, "sh",
            currentBundleURL.path, appInDMG.path, mountPoint.path, dmgURL.path
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            NSApplication.shared.terminate(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                exit(0)
            }
        } catch {
            NSWorkspace.shared.open(dmgURL)
            state = .downloaded(info: info, fileURL: dmgURL)
        }
    }

    func installDownloadedUpdate() {
        guard case .downloaded(let info, let fileURL) = state else { return }
        prepareUpdate(info: info, fileURL: fileURL)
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
        let cacheDir = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Resona/Updates", isDirectory: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let dest = cacheDir.appendingPathComponent(assetName)
        if fm.fileExists(atPath: dest.path) {
            try fm.removeItem(at: dest)
        }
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

    private static func parseRelease(_ data: Data) -> AppReleaseInfo? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tagName = json["tag_name"] as? String,
              let htmlString = json["html_url"] as? String,
              let htmlURL = URL(string: htmlString)
        else { return nil }

        let version = normalizeVersion(tagName)
        let title = (json["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? tagName
        let notes = (json["body"] as? String) ?? ""

        var publishedAt: Date?
        if let iso = json["published_at"] as? String {
            publishedAt = ISO8601DateFormatter().date(from: iso)
        }

        let assets = (json["assets"] as? [[String: Any]]) ?? []
        let chosen = assets.first(where: { ($0["name"] as? String)?.lowercased().hasSuffix(".dmg") == true })
            ?? assets.first(where: { ($0["name"] as? String)?.lowercased().hasSuffix(".zip") == true })

        let downloadURL = (chosen?["browser_download_url"] as? String).flatMap(URL.init(string:))
        let assetName = chosen?["name"] as? String
        let assetSize = (chosen?["size"] as? NSNumber)?.int64Value ?? 0

        return AppReleaseInfo(
            tagName: tagName,
            version: version,
            title: title,
            notes: notes,
            publishedAt: publishedAt,
            htmlURL: htmlURL,
            downloadURL: downloadURL,
            assetName: assetName,
            assetSize: assetSize
        )
    }

    static func normalizeVersion(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") || s.hasPrefix("V") {
            s.removeFirst()
        }
        if let dash = s.firstIndex(of: "-") {
            s = String(s[..<dash])
        }
        return s
    }

    static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let a = normalizeVersion(lhs).split(separator: ".").map { Int($0) ?? 0 }
        let b = normalizeVersion(rhs).split(separator: ".").map { Int($0) ?? 0 }
        let count = max(a.count, b.count)
        for idx in 0..<count {
            let va = idx < a.count ? a[idx] : 0
            let vb = idx < b.count ? b[idx] : 0
            if va < vb { return .orderedAscending }
            if va > vb { return .orderedDescending }
        }
        return .orderedSame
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
