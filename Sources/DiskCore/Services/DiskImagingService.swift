import Foundation

public enum DiskImageFormat: String, CaseIterable, Identifiable, Sendable {
    case udrw = "UDRW"  // Read/Write raw DMG
    case udzo = "UDZO"  // Compressed read-only DMG
    case udto = "UDTO"  // Raw CD/DVD master (.cdr)

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .udrw: return "读写原始镜像 (UDRW .dmg)"
        case .udzo: return "压缩备份镜像 (UDZO .dmg)"
        case .udto: return "原始光盘/扇区主镜像 (UDTO .cdr)"
        }
    }
}

/// DiskGenius-style disk/partition imaging and volume cloning service built on `hdiutil` & `asr`.
public final class DiskImagingService: Sendable {
    private let runner: CommandRunner

    public init(runner: CommandRunner) {
        self.runner = runner
    }

    public func previewCreateImage(
        sourceDevice: String,
        outputPath: String,
        format: DiskImageFormat
    ) -> [String] {
        ["/usr/bin/hdiutil", "create", "-srcdevice", sourceDevice, "-format", format.rawValue, "-ov", outputPath]
    }

    public func previewCloneVolume(
        sourcePath: String,
        targetDevice: String
    ) -> [String] {
        ["/usr/sbin/asr", "restore", "--source", sourcePath, "--target", targetDevice, "--erase", "--noprompt"]
    }

    /// Creates a backup `.dmg`/`.cdr` image from a disk or partition device (e.g., `/dev/disk6s1`).
    public func createImage(
        sourceDevice: String,
        outputPath: String,
        format: DiskImageFormat,
        usePrivilege: Bool = false
    ) async throws {
        guard !outputPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DiskCoreError.invalidInput("请指定输出镜像保存路径")
        }
        let args = ["create", "-srcdevice", sourceDevice, "-format", format.rawValue, "-ov", outputPath]
        if usePrivilege {
            _ = try await runner.runPrivileged(executable: "/usr/bin/hdiutil", arguments: args)
        } else {
            do {
                _ = try await runner.run(executable: "/usr/bin/hdiutil", arguments: args)
            } catch DiskCoreError.commandFailed(_, _, let stderr)
                where stderr.localizedCaseInsensitiveContains("permission")
                || stderr.localizedCaseInsensitiveContains("busy")
                || stderr.localizedCaseInsensitiveContains("denied") {
                _ = try await runner.runPrivileged(executable: "/usr/bin/hdiutil", arguments: args)
            }
        }
    }

    /// Clones a source volume or `.dmg` image onto a non-system target partition using Apple Software Restore (`asr`).
    public func cloneVolume(
        sourcePath: String,
        targetPartition: PartitionItem,
        usePrivilege: Bool = true
    ) async throws {
        guard !targetPartition.isSystemProtected else {
            throw DiskCoreError.systemDiskProtected(targetPartition.deviceIdentifier)
        }
        let args = [
            "restore",
            "--source", sourcePath,
            "--target", targetPartition.deviceNode,
            "--erase",
            "--noprompt"
        ]
        if usePrivilege {
            _ = try await runner.runPrivileged(executable: "/usr/sbin/asr", arguments: args)
        } else {
            _ = try await runner.run(executable: "/usr/sbin/asr", arguments: args)
        }
    }
}
