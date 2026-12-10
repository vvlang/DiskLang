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
    public var downloadProgress: Double = 0
    public var downloadedBytes: Int64 = 0
    public var totalBytes: Int64 = 0
    public var downloadedDMGURL: URL?
    public var availableRelease: ReleaseUpdateInfo?
    public var statusText: String?
    public var errorText: String?

    public var currentVersion: String { AppUpdateService.currentAppVersion }
    public var hasUpdate: Bool { availableRelease != nil }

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

    public func startDownload() {
        guard let release = availableRelease, let url = release.dmgDownloadURL else { return }
        let fileName = release.dmgFileName ?? "DiskLang-\(release.version)-macOS-universal.dmg"
        downloadTask?.cancel()
        isDownloading = true
        downloadProgress = 0
        downloadedBytes = 0
        totalBytes = Int64(release.dmgSizeBytes ?? 0)
        downloadedDMGURL = nil
        errorText = nil

        let svc = service
        downloadTask = Task {
            do {
                let savedURL = try await svc.downloadDMG(from: url, fileName: fileName) { frac, recv, total in
                    Task { @MainActor in
                        self.downloadProgress = frac
                        self.downloadedBytes = recv
                        if total > 0 { self.totalBytes = total }
                    }
                }
                self.downloadedDMGURL = savedURL
                self.isDownloading = false
                self.downloadProgress = 1.0
                // Automatically mount/open the downloaded DMG installer
                NSWorkspace.shared.open(savedURL)
            } catch is CancellationError {
                self.isDownloading = false
            } catch {
                self.isDownloading = false
                self.errorText = error.localizedDescription
            }
        }
    }

    public func cancelDownload() {
        downloadTask?.cancel()
        isDownloading = false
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
                    Text(settings.t("当前版本：v\(updater.currentVersion)", "Current Version: v\(updater.currentVersion)"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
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
                    Label(settings.t("检查或下载失败", "Update Failed"), systemImage: "exclamationmark.triangle.fill")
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

                    if updater.isDownloading {
                        VStack(alignment: .leading, spacing: 4) {
                            ProgressView(value: updater.downloadProgress)
                            HStack {
                                Text(settings.t("正在下载安装包…", "Downloading installer…"))
                                Spacer()
                                Text("\(ByteFormat.string(from: UInt64(max(0, updater.downloadedBytes)))) / \(ByteFormat.string(from: UInt64(max(0, updater.totalBytes))))")
                                    .monospacedDigit()
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                    } else if let dmg = updater.downloadedDMGURL {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            Text(settings.t("已下载并打开安装包：\(dmg.lastPathComponent)", "Downloaded & opened: \(dmg.lastPathComponent)"))
                                .font(.caption)
                            Spacer()
                            Button(settings.t("在访达中显示", "Reveal")) {
                                NSWorkspace.shared.activateFileViewerSelecting([dmg])
                            }
                            .controlSize(.small)
                        }
                        .padding(8)
                        .background(Color.green.opacity(0.1))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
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
                    Button(settings.t("在浏览器打开 Release", "Open in Browser")) {
                        NSWorkspace.shared.open(release.htmlURL)
                    }
                } else {
                    Button(settings.t("重新检查", "Check Again")) {
                        Task { await updater.checkForUpdates(presentSheet: true) }
                    }
                    .disabled(updater.isChecking)
                }

                Spacer()

                if updater.isDownloading {
                    Button(settings.t("取消下载", "Cancel Download"), role: .cancel) {
                        updater.cancelDownload()
                    }
                } else {
                    Button(settings.t("关闭", "Close")) { dismiss() }
                    if updater.availableRelease?.dmgDownloadURL != nil {
                        Button(settings.t("立即下载并打开 (.dmg)", "Download & Open (.dmg)")) {
                            updater.startDownload()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}
