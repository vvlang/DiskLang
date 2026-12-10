import SwiftUI
import AppKit
import DiskCore

@MainActor
@Observable
public final class UpdateController {
    public static let shared = UpdateController()

    private let service = AppUpdateService()
    private var downloadTask: Task<Void, Never>?

    public var isSheetPresented = false
    public var isChecking = false
    public var isDownloading = false
    public var isInstalling = false
    public var downloadProgress: Double = 0
    public var downloadedBytes: Int64 = 0
    public var totalBytes: Int64 = 0
    public var installStageText: String = ""
    public var availableRelease: ReleaseUpdateInfo?
    public var statusText: String?
    public var errorText: String?

    public var currentVersion: String { AppUpdateService.currentAppVersion }
    public var hasUpdate: Bool { availableRelease != nil }

    /// Resolves the target `.app` bundle path to replace in-place.
    public var targetInstallAppURL: URL {
        let bundleURL = Bundle.main.bundleURL
        if bundleURL.pathExtension == "app" {
            return bundleURL
        }
        return URL(fileURLWithPath: "/Applications/DiskLang.app")
    }

    public func checkSilentlyOnLaunch() {
        Task {
            try? await Task.sleep(for: .seconds(2))
            await checkForUpdates(presentSheet: false)
        }
    }

    public func checkForUpdates(presentSheet: Bool = true) async {
        if presentSheet { isSheetPresented = true }
        isChecking = true
        errorText = nil
        statusText = nil

        do {
            let result = try await service.checkForUpdates(currentVersion: currentVersion)
            switch result {
            case .updateAvailable(_, let release):
                self.availableRelease = release
                self.statusText = nil
            case .upToDate(let cur, let latest):
                self.availableRelease = nil
                self.statusText = AppSettings.shared.t(
                    "当前已是最新版本 (v\(cur)，最新 v\(latest))",
                    "You're up to date (v\(cur), latest v\(latest))"
                )
            }
        } catch {
            if presentSheet {
                self.errorText = error.localizedDescription
            }
        }
        isChecking = false
    }

    /// Downloads the latest DMG, silently mounts it, swaps the `.app` bundle, and relaunches DiskLang automatically.
    public func downloadInstallAndRelaunch() {
        guard let release = availableRelease, let url = release.dmgDownloadURL else { return }
        let fileName = release.dmgFileName ?? "DiskLang-\(release.version)-macOS-universal.dmg"
        downloadTask?.cancel()
        isDownloading = true
        isInstalling = false
        downloadProgress = 0
        downloadedBytes = 0
        totalBytes = Int64(release.dmgSizeBytes ?? 0)
        errorText = nil
        installStageText = AppSettings.shared.t("正在下载更新包…", "Downloading update…")

        let svc = service
        let targetApp = targetInstallAppURL
        let shaURL = release.sha256URL

        downloadTask = Task {
            do {
                let savedURL = try await svc.downloadDMG(from: url, fileName: fileName, sha256URL: shaURL) { frac, recv, total in
                    Task { @MainActor in
                        self.downloadProgress = frac
                        self.downloadedBytes = recv
                        if total > 0 { self.totalBytes = total }
                    }
                }
                self.isDownloading = false
                self.isInstalling = true
                self.downloadProgress = 1.0
                self.installStageText = AppSettings.shared.t(
                    "正在挂载镜像并准备重启自动安装到 \(targetApp.path)…",
                    "Mounting image and preparing auto-install & relaunch…"
                )

                try await svc.prepareInstallAndRelaunch(
                    dmgURL: savedURL,
                    targetAppURL: targetApp
                )

                // Dismiss modal sheet and exit immediately so macOS never blocks termination
                self.isSheetPresented = false
                try? await Task.sleep(for: .milliseconds(150))
                Foundation.exit(0)
            } catch is CancellationError {
                self.isDownloading = false
                self.isInstalling = false
            } catch {
                self.isDownloading = false
                self.isInstalling = false
                self.errorText = error.localizedDescription
            }
        }
    }

    public func cancelDownload() {
        downloadTask?.cancel()
        isDownloading = false
        isInstalling = false
    }
}

struct UpdateSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppSettings.self) private var settings
    @Bindable var updater: UpdateController

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: updater.hasUpdate ? "arrow.down.circle.fill" : "checkmark.seal.fill")
                    .font(.largeTitle)
                    .foregroundStyle(updater.hasUpdate ? .blue : .green)

                VStack(alignment: .leading, spacing: 2) {
                    Text(settings.t("DiskLang 在线更新", "DiskLang Software Update"))
                        .font(.title3.bold())
                    Text(settings.t(
                        "当前版本：v\(updater.currentVersion) · 安装路径：\(updater.targetInstallAppURL.path)",
                        "Current: v\(updater.currentVersion) · Install Path: \(updater.targetInstallAppURL.path)"
                    ))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }

            Divider()

            if updater.isChecking {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(settings.t("正在连接 GitHub Releases 检查最新版本…", "Checking GitHub Releases for updates…"))
                        .font(.subheadline)
                }
                .frame(maxWidth: .infinity, minHeight: 110)
            } else if let error = updater.errorText {
                VStack(alignment: .leading, spacing: 8) {
                    Label(settings.t("检查或安装失败", "Update Failed"), systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .font(.headline)
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Color.red.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            } else if let release = updater.availableRelease {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(settings.t("发现新版本：\(release.tagName)", "New Version Available: \(release.tagName)"))
                            .font(.headline)
                            .foregroundStyle(.blue)
                        Spacer()
                        if let sz = release.dmgSizeBytes {
                            Text(ByteFormat.string(from: sz))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }

                    ScrollView {
                        Text(release.releaseNotes.isEmpty ? settings.t("包含最新功能改进与问题修复。", "Includes latest improvements and bug fixes.") : release.releaseNotes)
                            .font(.caption)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .padding(8)
                    }
                    .frame(height: 130)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                    if updater.isDownloading || updater.isInstalling {
                        VStack(alignment: .leading, spacing: 5) {
                            if updater.isInstalling {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                ProgressView(value: updater.downloadProgress)
                            }
                            HStack {
                                Text(updater.installStageText)
                                Spacer()
                                if updater.isDownloading {
                                    Text("\(ByteFormat.string(from: UInt64(max(0, updater.downloadedBytes)))) / \(ByteFormat.string(from: UInt64(max(0, updater.totalBytes))))")
                                        .monospacedDigit()
                                }
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                    }
                }
            } else if let status = updater.statusText {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.green)
                    Text(status)
                        .font(.subheadline)
                }
                .frame(maxWidth: .infinity, minHeight: 90)
            }

            HStack {
                if let release = updater.availableRelease {
                    Button(settings.t("在浏览器查看 Release", "View on GitHub")) {
                        NSWorkspace.shared.open(release.htmlURL)
                    }
                    .disabled(updater.isInstalling)
                } else {
                    Button(settings.t("重新检查", "Check Again")) {
                        Task { await updater.checkForUpdates(presentSheet: true) }
                    }
                    .disabled(updater.isChecking)
                }

                Spacer()

                if updater.isDownloading {
                    Button(settings.t("取消下载", "Cancel"), role: .cancel) {
                        updater.cancelDownload()
                    }
                } else if !updater.isInstalling {
                    Button(settings.t("稍后", "Later")) { dismiss() }
                    if updater.availableRelease?.dmgDownloadURL != nil {
                        Button(settings.t("下载并重启自动安装", "Install & Relaunch")) {
                            updater.downloadInstallAndRelaunch()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 500)
    }
}
