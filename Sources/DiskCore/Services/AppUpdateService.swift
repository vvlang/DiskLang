import Foundation

/// Semantic version parser & comparator (e.g. "v0.2.6" vs "0.2.0").
public struct SemVer: Comparable, Equatable, Sendable {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let raw: String

    public init(_ string: String) {
        self.raw = string
        let cleaned = string.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        let core = cleaned.split(separator: "-", maxSplits: 1).first.map(String.init) ?? cleaned
        let parts = core.split(separator: ".").compactMap { Int($0) }
        self.major = parts.count > 0 ? parts[0] : 0
        self.minor = parts.count > 1 ? parts[1] : 0
        self.patch = parts.count > 2 ? parts[2] : 0
    }

    public static func == (lhs: SemVer, rhs: SemVer) -> Bool {
        lhs.major == rhs.major && lhs.minor == rhs.minor && lhs.patch == rhs.patch
    }

    public static func < (lhs: SemVer, rhs: SemVer) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}

public struct ReleaseUpdateInfo: Sendable {
    public let tagName: String
    public let version: String
    public let title: String
    public let releaseNotes: String
    public let htmlURL: URL
    public let publishedAt: String?
    public let dmgDownloadURL: URL?
    public let dmgFileName: String?
    public let dmgSizeBytes: UInt64?
}

public enum UpdateCheckResult: Sendable {
    case upToDate(currentVersion: String, latestVersion: String)
    case updateAvailable(currentVersion: String, release: ReleaseUpdateInfo)
}

/// Checks GitHub Releases (`vvlang/DiskLang`) for newer versions and downloads the `.dmg` installer with live progress.
public final class AppUpdateService: Sendable {
    public static let defaultRepo = "vvlang/DiskLang"
    private let repo: String

    public init(repo: String = AppUpdateService.defaultRepo) {
        self.repo = repo
    }

    public static var currentAppVersion: String {
        if let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String, !v.isEmpty {
            return v
        }
        return "0.2.0"
    }

    /// Queries GitHub Releases `/releases/latest` API.
    public func checkForUpdates(currentVersion: String = AppUpdateService.currentAppVersion) async throws -> UpdateCheckResult {
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else {
            throw DiskCoreError.invalidInput("无效的更新仓库地址")
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("DiskLang-Updater/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw DiskCoreError.invalidInput("检查更新失败 (HTTP \(http.statusCode))")
        }

        let release = try Self.parseGitHubReleaseJSON(data)
        if SemVer(release.version) > SemVer(currentVersion) {
            return .updateAvailable(currentVersion: currentVersion, release: release)
        }
        return .upToDate(currentVersion: currentVersion, latestVersion: release.version)
    }

    /// Pure JSON parser for GitHub `/releases/latest` response (unit-testable).
    public static func parseGitHubReleaseJSON(_ data: Data) throws -> ReleaseUpdateInfo {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tagName = root["tag_name"] as? String,
              let htmlURLString = root["html_url"] as? String,
              let htmlURL = URL(string: htmlURLString) else {
            throw DiskCoreError.parseFailed("无法解析 GitHub Release JSON 数据")
        }

        let version = tagName.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        let title = (root["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "DiskLang \(tagName)"
        let body = (root["body"] as? String) ?? ""
        let publishedAt = root["published_at"] as? String

        var dmgURL: URL?
        var dmgName: String?
        var dmgSize: UInt64?

        if let assets = root["assets"] as? [[String: Any]] {
            // Prefer universal .dmg, fallback to any .dmg
            let dmgAsset = assets.first(where: {
                let n = ($0["name"] as? String ?? "").lowercased()
                return n.hasSuffix(".dmg") && n.contains("universal")
            }) ?? assets.first(where: {
                ($0["name"] as? String ?? "").lowercased().hasSuffix(".dmg")
            })

            if let asset = dmgAsset,
               let urlStr = asset["browser_download_url"] as? String,
               let url = URL(string: urlStr) {
                dmgURL = url
                dmgName = asset["name"] as? String
                if let sz = asset["size"] as? Int, sz >= 0 {
                    dmgSize = UInt64(sz)
                } else if let sz = asset["size"] as? UInt64 {
                    dmgSize = sz
                }
            }
        }

        return ReleaseUpdateInfo(
            tagName: tagName,
            version: version,
            title: title,
            releaseNotes: body,
            htmlURL: htmlURL,
            publishedAt: publishedAt,
            dmgDownloadURL: dmgURL,
            dmgFileName: dmgName,
            dmgSizeBytes: dmgSize
        )
    }

    /// Streams the `.dmg` installer into `~/Downloads` with live byte progress.
    public func downloadDMG(
        from url: URL,
        fileName: String,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void
    ) async throws -> URL {
        let downloadsDir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let destination = downloadsDir.appendingPathComponent(fileName)

        var request = URLRequest(url: url)
        request.setValue("DiskLang-Updater", forHTTPHeaderField: "User-Agent")

        let (asyncBytes, response) = try await URLSession.shared.bytes(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw DiskCoreError.invalidInput("下载安装包失败 (HTTP \(http.statusCode))")
        }

        let expectedLength = response.expectedContentLength
        let tmpDest = destination.appendingPathExtension("download")
        FileManager.default.createFile(atPath: tmpDest.path, contents: nil)
        let handle = try FileHandle(forWritingTo: tmpDest)
        defer { try? handle.close() }

        var buffer = Data()
        buffer.reserveCapacity(64 * 1024)
        var received: Int64 = 0

        for try await byte in asyncBytes {
            if Task.isCancelled {
                try? FileManager.default.removeItem(at: tmpDest)
                throw CancellationError()
            }
            buffer.append(byte)
            received += 1
            if buffer.count >= 64 * 1024 {
                try handle.write(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
                let fraction = expectedLength > 0 ? min(1.0, Double(received) / Double(expectedLength)) : 0
                onProgress(fraction, received, expectedLength)
            }
        }
        if !buffer.isEmpty {
            try handle.write(contentsOf: buffer)
        }
        try handle.close()

        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: tmpDest, to: destination)
        onProgress(1.0, received, expectedLength > 0 ? expectedLength : received)
        return destination
    }
}
