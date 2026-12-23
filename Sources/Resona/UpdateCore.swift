import CryptoKit
import Foundation

// Update domain core (platform layer, blueprint §2.7/§5.3 sample slice).
//
// Pure logic only — no AppKit/SwiftUI — so the characterization tests in
// Tests/CoreTests can compile it standalone. The slice inventory:
//
// - State: `UpdateState` (owned solely by `UpdateService`), plus the
//   persisted preferences `autoCheckUpdates` / `skippedUpdateVersion`
//   in `AppSettings`.
// - Commands: `checkForUpdates(manual:skippedVersion:)`,
//   `downloadUpdate(_:)`, `cancelDownload()`, `installDownloadedUpdate()`,
//   `confirmRestartAndApply()`, `openDownloadedInstaller()`,
//   `dismissAvailable()` — all on `UpdateService`.
// - Events: `@Published state` observed directly by the views that render
//   it; the composition root (`AppState`) only schedules checks and owns
//   sheet presentation. No objectWillChange forwarding through AppState.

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
    /// URL of the `<asset>.sha256` checksum asset published alongside the
    /// installer, when the release carries one. The downloaded package is
    /// only mounted/replaced after its SHA-256 matches this file (P1-9).
    let checksumURL: URL?

    var id: String { tagName }
}

/// Why an update operation failed. Integrity failures are a distinct case
/// so the UI can explain them in the user's language instead of surfacing
/// a raw English error string.
enum UpdateFailure: Equatable {
    case message(String)
    /// The downloaded package did not match the release SHA-256 (or the
    /// checksum was missing/unreadable). Installation was aborted and the
    /// downloaded file discarded; the running app was not touched.
    case integrityCheckFailed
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
    case failed(UpdateFailure)

    /// The release attached to the current state, if any. Drives the
    /// toolbar badge and the update sheet.
    var availableRelease: AppReleaseInfo? {
        switch self {
        case .available(let info),
             .downloading(let info, _, _, _),
             .downloaded(let info, _),
             .preparing(let info),
             .readyToRestart(let info, _, _, _),
             .installing(let info):
            return info
        case .idle, .checking, .upToDate, .failed:
            return nil
        }
    }

    /// A new check may start unless one is already running or a download /
    /// install is in flight (those keep their release instead).
    var canStartCheck: Bool {
        switch self {
        case .checking, .downloading, .installing:
            return false
        case .idle, .upToDate, .available, .downloaded, .preparing,
             .readyToRestart, .failed:
            return true
        }
    }
}

/// Version-string handling for release tags (`v1.2.3-beta` → `1.2.3`).
enum UpdateVersion {
    static func normalize(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") || s.hasPrefix("V") {
            s.removeFirst()
        }
        if let dash = s.firstIndex(of: "-") {
            s = String(s[..<dash])
        }
        return s
    }

    static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let a = normalize(lhs).split(separator: ".").map { Int($0) ?? 0 }
        let b = normalize(rhs).split(separator: ".").map { Int($0) ?? 0 }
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

/// What a finished release check means for the UI.
enum UpdateCheckDecision: Equatable {
    case available
    /// Newer release exists but the user skipped this version and the
    /// check was automatic — stay silent.
    case skipped
    case upToDate

    static func decide(
        releaseVersion: String,
        currentVersion: String,
        manual: Bool,
        skippedVersion: String
    ) -> UpdateCheckDecision {
        guard UpdateVersion.compare(releaseVersion, currentVersion) == .orderedDescending else {
            return .upToDate
        }
        if !manual && !skippedVersion.isEmpty
            && UpdateVersion.normalize(skippedVersion) == UpdateVersion.normalize(releaseVersion) {
            return .skipped
        }
        return .available
    }
}

/// Parsing of the GitHub `releases/latest` payload.
enum UpdateReleaseParser {
    static func parse(_ data: Data) -> AppReleaseInfo? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tagName = json["tag_name"] as? String,
              let htmlString = json["html_url"] as? String,
              let htmlURL = URL(string: htmlString)
        else { return nil }

        let version = UpdateVersion.normalize(tagName)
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
        let checksumURL = checksumAssetURL(assets: assets, assetName: assetName)

        return AppReleaseInfo(
            tagName: tagName,
            version: version,
            title: title,
            notes: notes,
            publishedAt: publishedAt,
            htmlURL: htmlURL,
            downloadURL: downloadURL,
            assetName: assetName,
            assetSize: assetSize,
            checksumURL: checksumURL
        )
    }

    /// The checksum asset for the chosen installer: `<assetName>.sha256`
    /// (what the release workflow publishes). Falls back to a lone
    /// `.sha256` asset; ambiguous sets yield nil so verification fails
    /// closed instead of trusting an unrelated checksum.
    private static func checksumAssetURL(assets: [[String: Any]], assetName: String?) -> URL? {
        func url(of asset: [String: Any]) -> URL? {
            (asset["browser_download_url"] as? String).flatMap(URL.init(string:))
        }
        if let assetName {
            let expected = (assetName + ".sha256").lowercased()
            if let match = assets.first(where: {
                ($0["name"] as? String)?.lowercased() == expected
            }) {
                return url(of: match)
            }
        }
        let checksums = assets.filter {
            ($0["name"] as? String)?.lowercased().hasSuffix(".sha256") == true
        }
        guard checksums.count == 1, let only = checksums.first else { return nil }
        return url(of: only)
    }
}

/// SHA-256 integrity verification for the downloaded update package (P1-9).
enum UpdateChecksum {
    /// Extract the expected hash from a checksum file. Accepts the
    /// `shasum -a 256` format (`<hex>  <filename>`) and a bare hex digest.
    /// Returns the lowercased 64-char hex string, or nil if none is present.
    static func parse(_ text: String) -> String? {
        for token in text.split(whereSeparator: { $0.isWhitespace }) {
            let candidate = token.lowercased()
            if candidate.count == 64,
               candidate.allSatisfy({ $0.isHexDigit }) {
                return candidate
            }
        }
        return nil
    }

    static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func verify(data: Data, expectedHex: String) -> Bool {
        sha256Hex(of: data) == expectedHex.lowercased()
    }

    /// Stream the file through the hasher so a large DMG never sits in
    /// memory whole. Throws only on read errors; a hash mismatch is `false`.
    static func verifyFile(at url: URL, expectedHex: String) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return hex == expectedHex.lowercased()
    }
}
