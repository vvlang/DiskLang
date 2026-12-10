import Foundation
import CryptoKit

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
    public let sha256URL: URL?

    public init(
        tagName: String,
        version: String,
        title: String,
        releaseNotes: String,
        htmlURL: URL,
        publishedAt: String?,
        dmgDownloadURL: URL?,
        dmgFileName: String?,
        dmgSizeBytes: UInt64?,
        sha256URL: URL? = nil
    ) {
        self.tagName = tagName
        self.version = version
        self.title = title
        self.releaseNotes = releaseNotes
        self.htmlURL = htmlURL
        self.publishedAt = publishedAt
        self.dmgDownloadURL = dmgDownloadURL
        self.dmgFileName = dmgFileName
        self.dmgSizeBytes = dmgSizeBytes
        self.sha256URL = sha256URL
    }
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
        return "0.2.15"
    }

    /// Queries GitHub Releases `/releases/latest` API, automatically falling back to the
    /// rate-limit-free web redirect (`https://github.com/<repo>/releases/latest`) when
    /// `api.github.com` returns HTTP 403/429 rate-limit errors.
    public func checkForUpdates(currentVersion: String = AppUpdateService.currentAppVersion) async throws -> UpdateCheckResult {
        let release: ReleaseUpdateInfo
        if let apiRelease = try? await fetchViaGitHubAPI(currentVersion: currentVersion) {
            release = apiRelease
        } else {
            release = try await fetchViaWebRedirect(currentVersion: currentVersion)
        }

        if SemVer(release.version) > SemVer(currentVersion) {
            return .updateAvailable(currentVersion: currentVersion, release: release)
        }
        return .upToDate(currentVersion: currentVersion, latestVersion: release.version)
    }

    private func fetchViaGitHubAPI(currentVersion: String) async throws -> ReleaseUpdateInfo {
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else {
            throw DiskCoreError.invalidInput("无效的更新仓库地址")
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("DiskLang-Updater/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw DiskCoreError.invalidInput("GitHub API 返回 HTTP \(code)")
        }
        return try Self.parseGitHubReleaseJSON(data)
    }

    /// Rate-limit-free fallback: follows `https://github.com/<repo>/releases/latest` 302 redirect
    /// to `/releases/tag/<tag>` and resolves the `.dmg` asset URL without hitting `api.github.com`.
    private func fetchViaWebRedirect(currentVersion: String) async throws -> ReleaseUpdateInfo {
        guard let latestURL = URL(string: "https://github.com/\(repo)/releases/latest") else {
            throw DiskCoreError.invalidInput("无效的 GitHub Releases 地址")
        }

        var request = URLRequest(url: latestURL)
        request.timeoutInterval = 15
        request.setValue("DiskLang-Updater/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        let (_, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse,
              (200...399).contains(http.statusCode),
              let finalURL = http.url,
              let tagName = Self.extractTagFromReleaseURL(finalURL) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw DiskCoreError.invalidInput("无法获取最新版本信息 (HTTP \(code))")
        }

        let version = tagName.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        var dmgName = "DiskLang-\(version)-macOS-universal.dmg"
        var dmgURL = URL(string: "https://github.com/\(repo)/releases/download/\(tagName)/\(dmgName)")

        // Try reading expanded_assets HTML to discover exact .dmg filename if it differs
        if let assetsURL = URL(string: "https://github.com/\(repo)/releases/expanded_assets/\(tagName)"),
           let (htmlData, _) = try? await URLSession.shared.data(from: assetsURL),
           let html = String(data: htmlData, encoding: .utf8),
           let discoveredPath = Self.extractDMGPathFromExpandedAssetsHTML(html) {
            dmgURL = URL(string: "https://github.com\(discoveredPath)")
            dmgName = URL(fileURLWithPath: discoveredPath).lastPathComponent
        }

        // Probe Content-Length via HEAD so the progress bar shows exact file size
        var dmgSize: UInt64?
        if let dURL = dmgURL {
            var headReq = URLRequest(url: dURL)
            headReq.httpMethod = "HEAD"
            headReq.timeoutInterval = 10
            if let (_, headResp) = try? await URLSession.shared.data(for: headReq),
               headResp.expectedContentLength > 0 {
                dmgSize = UInt64(headResp.expectedContentLength)
            }
        }

        return ReleaseUpdateInfo(
            tagName: tagName,
            version: version,
            title: "DiskLang \(tagName) (macOS Universal)",
            releaseNotes: "已通过 GitHub Releases 官方直连通道检测到新版本 \(tagName)（Apple Silicon + Intel 通用版）。点击下方「下载并重启自动安装」即可自动完成替换更新。",
            htmlURL: finalURL,
            publishedAt: nil,
            dmgDownloadURL: dmgURL,
            dmgFileName: dmgName,
            dmgSizeBytes: dmgSize,
            sha256URL: URL(string: "https://github.com/\(repo)/releases/download/\(tagName)/SHA256SUMS.txt")
        )
    }

    public static func extractTagFromReleaseURL(_ url: URL) -> String? {
        let components = url.pathComponents
        if let tagIdx = components.firstIndex(of: "tag"), tagIdx + 1 < components.count {
            let tag = components[tagIdx + 1]
            return tag.isEmpty ? nil : tag
        }
        return nil
    }

    public static func extractDMGPathFromExpandedAssetsHTML(_ html: String) -> String? {
        // Matches href="/vvlang/DiskLang/releases/download/v0.2.6/DiskLang-0.2.6-macOS-universal.dmg"
        let pattern = #"href="(/[^"]+/releases/download/[^"]+\.dmg)""#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        let matches = regex.matches(in: html, range: range)
        let paths = matches.compactMap { m -> String? in
            guard let r = Range(m.range(at: 1), in: html) else { return nil }
            return String(html[r])
        }
        return paths.first(where: { $0.lowercased().contains("universal") }) ?? paths.first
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
        var sha256URL: URL?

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

            if let sumAsset = assets.first(where: { ($0["name"] as? String)?.uppercased() == "SHA256SUMS.TXT" }),
               let urlStr = sumAsset["browser_download_url"] as? String {
                sha256URL = URL(string: urlStr)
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
            dmgSizeBytes: dmgSize,
            sha256URL: sha256URL
        )
    }

    /// Sanitizes a remote filename to prevent path traversal (strips directory components without resolving against CWD).
    public static func sanitizeFileName(_ fileName: String) throws -> String {
        let trimmed = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = (trimmed as NSString).lastPathComponent
        guard !base.isEmpty, base != ".", base != "..", !base.contains("/"), !base.contains("\0") else {
            throw DiskCoreError.invalidInput("无效的更新包文件名: \(fileName)")
        }
        return base
    }

    /// Parses a `SHA256SUMS.txt` file (standard `shasum -a 256` format) and returns the expected lowercase hex digest for `fileName`.
    public static func parseExpectedSHA256(from text: String, fileName: String) -> String? {
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard parts.count == 2 else { continue }
            let hash = String(parts[0]).lowercased()
            let candidateName = String(parts[1]).trimmingCharacters(in: CharacterSet(charactersIn: " *"))
            if candidateName == fileName || URL(fileURLWithPath: candidateName).lastPathComponent == fileName {
                if hash.count == 64 && hash.allSatisfy(\.isHexDigit) {
                    return hash
                }
            }
        }
        return nil
    }

    /// Streams a file in 256 KB chunks and returns its lowercase SHA-256 hex digest.
    public static func sha256Hex(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 256 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private final class DMGDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        let destination: URL
        let onProgress: @Sendable (Double, Int64, Int64) -> Void
        private let lock = NSLock()
        private var continuation: CheckedContinuation<URL, Error>?
        private var completed = false

        init(
            destination: URL,
            onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
            continuation: CheckedContinuation<URL, Error>
        ) {
            self.destination = destination
            self.onProgress = onProgress
            self.continuation = continuation
        }

        private func finish(with result: Result<URL, Error>) {
            lock.lock()
            guard !completed, let cont = continuation else {
                lock.unlock()
                return
            }
            completed = true
            continuation = nil
            lock.unlock()
            cont.resume(with: result)
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didWriteData bytesWritten: Int64,
            totalBytesWritten: Int64,
            totalBytesExpectedToWrite: Int64
        ) {
            let fraction = totalBytesExpectedToWrite > 0
                ? min(1.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
                : 0
            onProgress(fraction, totalBytesWritten, totalBytesExpectedToWrite)
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didFinishDownloadingTo location: URL
        ) {
            if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                finish(with: .failure(DiskCoreError.invalidInput("下载安装包失败 (HTTP \(http.statusCode))")))
                return
            }
            do {
                if FileManager.default.fileExists(atPath: destination.path) {
                    try FileManager.default.removeItem(at: destination)
                }
                try FileManager.default.moveItem(at: location, to: destination)
                let size = (try? FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? Int64) ?? 0
                onProgress(1.0, size, size)
                finish(with: .success(destination))
            } catch {
                finish(with: .failure(error))
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            guard let error else { return }
            if (error as NSError).code == NSURLErrorCancelled {
                finish(with: .failure(CancellationError()))
            } else {
                finish(with: .failure(error))
            }
        }
    }

    /// Downloads the `.dmg` installer into the user's private temporary directory (mode 0700, never world-writable `/tmp`)
    /// using native `URLSessionDownloadTask` for high throughput, and verifies SHA-256 against `sha256URL` when available.
    public func downloadDMG(
        from url: URL,
        fileName: String,
        sha256URL: URL? = nil,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void
    ) async throws -> URL {
        let safeFileName = try Self.sanitizeFileName(fileName)
        let updateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DiskLang-Update", isDirectory: true)
        try FileManager.default.createDirectory(
            at: updateDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let destination = updateDir.appendingPathComponent(safeFileName)

        var request = URLRequest(url: url)
        request.setValue("DiskLang-Updater", forHTTPHeaderField: "User-Agent")

        final class SessionHolder: @unchecked Sendable {
            private let lock = NSLock()
            private var session: URLSession?
            private var task: URLSessionDownloadTask?
            func set(session: URLSession, task: URLSessionDownloadTask) {
                lock.lock(); self.session = session; self.task = task; lock.unlock()
            }
            func cancel() {
                lock.lock(); let t = task; let s = session; lock.unlock()
                t?.cancel()
                s?.invalidateAndCancel()
            }
            func finish() {
                lock.lock(); let s = session; session = nil; task = nil; lock.unlock()
                s?.finishTasksAndInvalidate()
            }
        }
        let holder = SessionHolder()

        let downloadedURL: URL = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let delegate = DMGDownloadDelegate(
                    destination: destination,
                    onProgress: onProgress,
                    continuation: continuation
                )
                let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
                let task = session.downloadTask(with: request)
                holder.set(session: session, task: task)
                task.resume()
            }
        } onCancel: {
            holder.cancel()
        }
        holder.finish()

        // Verify SHA-256 checksum when SHA256SUMS.txt is published with the release
        if let sha256URL,
           let (sumData, sumResp) = try? await URLSession.shared.data(from: sha256URL),
           let http = sumResp as? HTTPURLResponse, (200...299).contains(http.statusCode),
           let sumText = String(data: sumData, encoding: .utf8),
           let expectedHash = Self.parseExpectedSHA256(from: sumText, fileName: safeFileName) {
            let actualHash = try Self.sha256Hex(ofFileAt: downloadedURL)
            if actualHash != expectedHash {
                try? FileManager.default.removeItem(at: downloadedURL)
                throw DiskCoreError.invalidInput("安装包 SHA-256 校验失败，文件可能已损坏或被篡改，已中止安装。")
            }
        }

        return downloadedURL
    }

    /// Silently mounts a downloaded `.dmg`, locates `DiskLang.app` inside it, spawns a detached
    /// shell updater in the user's private temporary directory that waits for `currentPID` to exit,
    /// atomically replaces `targetAppURL` (with rollback + safe admin elevation if needed), cleans up, and relaunches DiskLang!
    public func prepareInstallAndRelaunch(
        dmgURL: URL,
        targetAppURL: URL,
        currentPID: Int32 = ProcessInfo.processInfo.processIdentifier
    ) async throws {
        // Clear any quarantine flag on the downloaded DMG so hdiutil attaches instantly without stalling
        _ = try? await Self.runNonBlocking(
            executable: "/usr/bin/xattr",
            arguments: ["-d", "com.apple.quarantine", dmgURL.path],
            timeoutSeconds: 5
        )

        // Use per-user private temporary directory (mode 0700) instead of world-writable /tmp
        let privateTemp = FileManager.default.temporaryDirectory
        let runUUID = UUID().uuidString
        let mountRoot = privateTemp.appendingPathComponent("disklang-mnt-\(currentPID)-\(runUUID)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: mountRoot,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        // 1. Silently attach the DMG with `-noverify` and `-mountrandom`
        let attachOut = try await Self.runNonBlocking(
            executable: "/usr/bin/hdiutil",
            arguments: [
                "attach",
                "-nobrowse",
                "-noautoopen",
                "-noverify",
                "-mountrandom", mountRoot.path,
                "-plist",
                dmgURL.path
            ],
            timeoutSeconds: 25
        )

        guard attachOut.exitCode == 0 else {
            throw DiskCoreError.commandFailed(
                command: "hdiutil attach",
                exitCode: attachOut.exitCode,
                stderr: attachOut.stderr
            )
        }

        guard let mountPoint = Self.parseMountedVolumePath(plistData: attachOut.stdoutData) else {
            throw DiskCoreError.parseFailed("挂载更新镜像失败：未能解析挂载路径")
        }

        let mountURL = URL(fileURLWithPath: mountPoint, isDirectory: true)
        let candidateApp = mountURL.appendingPathComponent("DiskLang.app")
        let sourceAppURL: URL
        if FileManager.default.fileExists(atPath: candidateApp.path) {
            sourceAppURL = candidateApp
        } else if let found = (try? FileManager.default.contentsOfDirectory(at: mountURL, includingPropertiesForKeys: nil))?
            .first(where: { $0.pathExtension == "app" }) {
            sourceAppURL = found
        } else {
            _ = try? await Self.runNonBlocking(executable: "/usr/bin/hdiutil", arguments: ["detach", mountPoint, "-force"], timeoutSeconds: 10)
            throw DiskCoreError.parseFailed("更新镜像中未找到 DiskLang.app")
        }

        // Pre-build a safely escaped privileged shell command using CommandRunner.shellEscape + appleScriptEscape
        let escSrc = CommandRunner.shellEscape(sourceAppURL.path)
        let escDst = CommandRunner.shellEscape(targetAppURL.path)
        let escOld = CommandRunner.shellEscape(targetAppURL.path + ".old")
        let escBin = CommandRunner.shellEscape(targetAppURL.path + "/Contents/MacOS/DiskLang")
        let privilegedChain = "rm -rf \(escOld) && ([ -e \(escDst) ] && mv \(escDst) \(escOld) || true) && ditto \(escSrc) \(escDst) && xattr -cr \(escDst) && chmod 755 \(escBin) && rm -rf \(escOld)"
        let appleScriptFile = privateTemp.appendingPathComponent("disklang_elevate_\(currentPID)_\(runUUID).scpt")
        let appleScriptContent = "do shell script \"\(CommandRunner.appleScriptEscape(privilegedChain))\" with administrator privileges\n"
        try appleScriptContent.write(to: appleScriptFile, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: appleScriptFile.path)

        // 2. Write detached self-updater script into private temp dir (mode 0700)
        let scriptURL = privateTemp.appendingPathComponent("disklang_apply_update_\(currentPID)_\(runUUID).sh")
        let script = """
        #!/usr/bin/env bash
        set -euo pipefail
        OLD_PID="$1"
        SRC_APP="$2"
        DST_APP="$3"
        MOUNT_POINT="$4"
        DMG_PATH="$5"
        MOUNT_ROOT="$6"
        ELEVATE_SCPT="$7"

        # Wait up to 5s for current DiskLang process to exit cleanly, then ensure termination
        for _ in $(seq 1 25); do
          kill -0 "$OLD_PID" 2>/dev/null || break
          sleep 0.2
        done
        if kill -0 "$OLD_PID" 2>/dev/null; then
          kill -TERM "$OLD_PID" 2>/dev/null || true
          sleep 0.5
        fi

        PARENT_DIR="$(dirname "$DST_APP")"
        if [ -w "$PARENT_DIR" ] && { [ ! -e "$DST_APP" ] || [ -w "$DST_APP" ]; }; then
          rm -rf "${DST_APP}.old"
          if [ -e "$DST_APP" ]; then
            mv "$DST_APP" "${DST_APP}.old"
          fi
          if ditto "$SRC_APP" "$DST_APP"; then
            xattr -cr "$DST_APP" 2>/dev/null || true
            chmod 755 "$DST_APP/Contents/MacOS/DiskLang" 2>/dev/null || true
            rm -rf "${DST_APP}.old"
          else
            if [ -e "${DST_APP}.old" ]; then
              mv "${DST_APP}.old" "$DST_APP"
            fi
            hdiutil detach "$MOUNT_POINT" -force >/dev/null 2>&1 || true
            rm -f "$ELEVATE_SCPT" "$0"
            exit 1
          fi
        else
          /usr/bin/osascript "$ELEVATE_SCPT"
        fi

        hdiutil detach "$MOUNT_POINT" -force >/dev/null 2>&1 || true
        rmdir "$MOUNT_ROOT" 2>/dev/null || true
        rm -f "$DMG_PATH" "$ELEVATE_SCPT" "$0"
        open "$DST_APP"
        """

        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

        // 3. Launch detached updater process (survives app termination)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/bash")
        proc.arguments = [
            scriptURL.path,
            "\(currentPID)",
            sourceAppURL.path,
            targetAppURL.path,
            mountPoint,
            dmgURL.path,
            mountRoot.path,
            appleScriptFile.path
        ]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
    }

    /// Runs a subprocess off the cooperative pool with closed stdin, concurrent stdout/stderr draining, and a hard timeout.
    private static func runNonBlocking(
        executable: String,
        arguments: [String],
        timeoutSeconds: Double
    ) async throws -> CommandOutput {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: executable)
                proc.arguments = arguments
                proc.standardInput = FileHandle.nullDevice

                let outPipe = Pipe()
                let errPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = errPipe

                final class Box: @unchecked Sendable {
                    var outData = Data()
                    var errData = Data()
                    var resumed = false
                    let lock = NSLock()
                }
                let box = Box()

                let readGroup = DispatchGroup()
                readGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    box.outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                    readGroup.leave()
                }
                readGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    box.errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    readGroup.leave()
                }

                let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global())
                timer.schedule(deadline: .now() + timeoutSeconds)
                timer.setEventHandler {
                    if proc.isRunning {
                        proc.terminate()
                    }
                    box.lock.lock()
                    let shouldResume = !box.resumed
                    box.resumed = true
                    box.lock.unlock()
                    if shouldResume {
                        continuation.resume(throwing: DiskCoreError.invalidInput("挂载更新镜像超时（\(Int(timeoutSeconds)) 秒），请重试"))
                    }
                }
                timer.resume()

                do {
                    try proc.run()
                    proc.waitUntilExit()
                    timer.cancel()
                    readGroup.wait()

                    box.lock.lock()
                    let shouldResume = !box.resumed
                    box.resumed = true
                    box.lock.unlock()
                    if shouldResume {
                        continuation.resume(returning: CommandOutput(
                            exitCode: proc.terminationStatus,
                            stdoutData: box.outData,
                            stderrData: box.errData
                        ))
                    }
                } catch {
                    timer.cancel()
                    box.lock.lock()
                    let shouldResume = !box.resumed
                    box.resumed = true
                    box.lock.unlock()
                    if shouldResume {
                        continuation.resume(throwing: error)
                    }
                }
            }
        }
    }

    public static func parseMountedVolumePath(plistData: Data) -> String? {
        guard let root = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any],
              let entities = root["system-entities"] as? [[String: Any]] else {
            return nil
        }
        for entity in entities {
            if let mp = entity["mount-point"] as? String, !mp.isEmpty {
                return mp
            }
        }
        return nil
    }
}
