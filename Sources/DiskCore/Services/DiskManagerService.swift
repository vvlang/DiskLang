import Foundation
import CSMARTBridge

/// High-level disk discovery and partition management engine.
public final class DiskManagerService: Sendable {
    public let runner: CommandRunner

    public init(runner: CommandRunner = CommandRunner()) {
        self.runner = runner
    }

    // MARK: - Discovery

    /// Fetches all disks and enriches them with `diskutil info -plist`.
    public func listDisks(virtualImagePaths: [String: String] = [:]) async throws -> [DiskDevice] {
        let listOutput = try await runner.run(
            executable: "/usr/sbin/diskutil",
            arguments: ["list", "-plist"],
            recordLog: false
        )

        // First pass to discover identifiers
        let initialDisks = try DiskUtilParser.parseDiskList(
            plistData: listOutput.stdoutData,
            virtualImagePaths: virtualImagePaths
        )

        var identifiers: [String] = []
        for disk in initialDisks {
            identifiers.append(disk.deviceIdentifier)
            for part in disk.partitions { identifiers.append(part.deviceIdentifier) }
            for vol in disk.apfsVolumes { identifiers.append(vol.deviceIdentifier) }
        }

        // Enrich with `diskutil info -plist` concurrently
        var infoMap: [String: DiskInfoMetadata] = [:]
        await withTaskGroup(of: (String, DiskInfoMetadata?).self) { group in
            for id in identifiers {
                group.addTask { [runner] in
                    do {
                        let out = try await runner.run(
                            executable: "/usr/sbin/diskutil",
                            arguments: ["info", "-plist", id],
                            recordLog: false
                        )
                        let meta = try DiskUtilParser.parseDiskInfo(plistData: out.stdoutData)
                        return (id, meta)
                    } catch {
                        return (id, nil)
                    }
                }
            }

            for await (id, meta) in group {
                if let meta { infoMap[id] = meta }
            }
        }

        let parsed = try DiskUtilParser.parseDiskList(
            plistData: listOutput.stdoutData,
            infoByDevice: infoMap,
            virtualImagePaths: virtualImagePaths
        )

        // Enrich each disk with fast native IOKit TRIM / UNMAP capability
        return parsed.map { disk in
            let trimStatus: Bool?
            if disk.isVirtual {
                trimStatus = nil
            } else {
                let code = disk.deviceIdentifier.withCString { diskcraft_check_trim_support($0) }
                trimStatus = (code == 1) ? true : (code == 0 ? false : nil)
            }
            return DiskDevice(
                deviceIdentifier: disk.deviceIdentifier,
                mediaName: disk.mediaName,
                sizeBytes: disk.sizeBytes,
                content: disk.content,
                isInternal: disk.isInternal,
                isVirtual: disk.isVirtual,
                isSynthesizedAPFS: disk.isSynthesizedAPFS,
                isWholeDisk: disk.isWholeDisk,
                isRemovable: disk.isRemovable,
                isSystemDisk: disk.isSystemDisk,
                busProtocol: disk.busProtocol,
                blockSize: disk.blockSize,
                partitions: disk.partitions,
                apfsVolumes: disk.apfsVolumes,
                backingImagePath: disk.backingImagePath,
                trimSupported: trimStatus
            )
        }
    }

    // MARK: - Command Builders (for Dry-Run Preview & Execution)

    public func previewEraseVolume(
        partition: PartitionItem,
        format: FileSystemFormat,
        newName: String
    ) -> [String] {
        ["/usr/sbin/diskutil", "eraseVolume", format.diskutilToken, newName, partition.deviceIdentifier]
    }

    public func previewSplitPartition(
        partition: PartitionItem,
        firstSizeSpec: String,
        newFormat: FileSystemFormat,
        newName: String
    ) -> [String] {
        [
            "/usr/sbin/diskutil", "splitPartition", partition.deviceIdentifier,
            "2",
            partition.filesystemType ?? "JHFS+", partition.volumeName.isEmpty ? "Primary" : partition.volumeName, firstSizeSpec,
            newFormat.diskutilToken, newName, "R"
        ]
    }

    public func previewResizeVolume(
        partition: PartitionItem,
        newSizeSpec: String
    ) -> [String] {
        ["/usr/sbin/diskutil", "resizeVolume", partition.deviceIdentifier, newSizeSpec]
    }

    public func previewDeletePartition(partition: PartitionItem) -> [String] {
        if partition.isAPFSVolume {
            return ["/usr/sbin/diskutil", "apfs", "deleteVolume", partition.deviceIdentifier]
        }
        return ["/usr/sbin/diskutil", "eraseVolume", "free", "none", partition.deviceIdentifier]
    }

    public func previewAddAPFSVolume(
        containerDisk: DiskDevice,
        format: FileSystemFormat,
        name: String
    ) -> [String] {
        ["/usr/sbin/diskutil", "apfs", "addVolume", containerDisk.deviceIdentifier, format.diskutilToken, name]
    }

    public func previewEraseDisk(
        disk: DiskDevice,
        scheme: PartitionScheme,
        format: FileSystemFormat,
        name: String,
        noEFI: Bool = false
    ) -> [String] {
        if scheme == .superfloppy {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let dev = CommandRunner.shellEscape(disk.deviceNode)
            let rdev = CommandRunner.shellEscape(disk.rawDeviceNode)
            let vol = CommandRunner.shellEscape(trimmed.isEmpty ? "Untitled" : trimmed)
            let formatCmd = (format == .fat32)
                ? "/sbin/newfs_msdos -F 32 -v \(vol) \(rdev)"
                : "/sbin/newfs_exfat -R -v \(vol) \(rdev)"
            return [
                "/usr/sbin/diskutil unmountDisk force \(dev)",
                "&&",
                "/bin/dd if=/dev/zero of=\(rdev) bs=1m count=1",
                "&&",
                formatCmd,
                "&&",
                "(/usr/sbin/diskutil mount \(dev) || true)"
            ]
        }
        let schemeToken = (scheme == .mbr) ? "MBRFormat" : "GPTFormat"
        if noEFI && scheme == .gpt {
            return ["/usr/sbin/diskutil", "eraseDisk", "-noEFI", format.diskutilToken, name, schemeToken, disk.deviceIdentifier]
        }
        return ["/usr/sbin/diskutil", "eraseDisk", format.diskutilToken, name, schemeToken, disk.deviceIdentifier]
    }

    public func previewRenameVolume(partition: PartitionItem, newName: String) -> [String] {
        ["/usr/sbin/diskutil", "rename", partition.deviceIdentifier, newName]
    }

    public func previewVerifyVolume(partition: PartitionItem) -> [String] {
        ["/usr/sbin/diskutil", "verifyVolume", partition.deviceIdentifier]
    }

    public func previewRepairVolume(partition: PartitionItem) -> [String] {
        ["/usr/sbin/diskutil", "repairVolume", partition.deviceIdentifier]
    }

    public func previewQuickPartition(
        disk: DiskDevice,
        scheme: PartitionScheme,
        specs: [QuickPartitionSpec]
    ) -> [String] {
        let schemeToken = (scheme == .mbr) ? "MBR" : "GPT"
        var args = ["/usr/sbin/diskutil", "partitionDisk", disk.deviceIdentifier, "\(specs.count)", schemeToken]
        for spec in specs {
            args.append(spec.format.diskutilToken)
            args.append(spec.name)
            args.append(spec.sizeSpec)
        }
        return args
    }

    public func previewZeroDisk(disk: DiskDevice) -> [String] {
        ["/usr/sbin/diskutil", "zeroDisk", disk.deviceIdentifier]
    }

    // MARK: - Execution

    public func mount(partition: PartitionItem) async throws {
        _ = try await runner.run(executable: "/usr/sbin/diskutil", arguments: ["mount", partition.deviceIdentifier])
    }

    public func unmount(partition: PartitionItem, force: Bool = false) async throws {
        guard !partition.isSystemProtected else {
            throw DiskCoreError.systemDiskProtected(partition.deviceIdentifier)
        }
        let args = force ? ["unmount", "force", partition.deviceIdentifier] : ["unmount", partition.deviceIdentifier]
        _ = try await runner.run(executable: "/usr/sbin/diskutil", arguments: args)
    }

    public func eject(disk: DiskDevice) async throws {
        guard !disk.isSystemDisk else {
            throw DiskCoreError.systemDiskProtected(disk.deviceIdentifier)
        }
        _ = try await runner.run(executable: "/usr/sbin/diskutil", arguments: ["eject", disk.deviceIdentifier])
    }

    public func eraseVolume(
        partition: PartitionItem,
        format: FileSystemFormat,
        newName: String,
        usePrivilege: Bool = false
    ) async throws {
        guard !partition.isSystemProtected else {
            throw DiskCoreError.systemDiskProtected(partition.deviceIdentifier)
        }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw DiskCoreError.invalidInput("卷标名称不能为空")
        }
        let args = ["eraseVolume", format.diskutilToken, trimmed, partition.deviceIdentifier]
        try await execute(arguments: args, usePrivilege: usePrivilege)
    }

    public func splitPartition(
        partition: PartitionItem,
        firstSizeSpec: String,
        newFormat: FileSystemFormat,
        newName: String,
        usePrivilege: Bool = false
    ) async throws {
        guard !partition.isSystemProtected else {
            throw DiskCoreError.systemDiskProtected(partition.deviceIdentifier)
        }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !firstSizeSpec.isEmpty else {
            throw DiskCoreError.invalidInput("分区大小和名称不能为空")
        }
        let args = [
            "splitPartition", partition.deviceIdentifier,
            "2",
            partition.filesystemType ?? "JHFS+",
            partition.volumeName.isEmpty ? "Primary" : partition.volumeName,
            firstSizeSpec,
            newFormat.diskutilToken, trimmed, "R"
        ]
        try await execute(arguments: args, usePrivilege: usePrivilege)
    }

    public func resizeVolume(
        partition: PartitionItem,
        newSizeSpec: String,
        usePrivilege: Bool = false
    ) async throws {
        guard !partition.isSystemProtected else {
            throw DiskCoreError.systemDiskProtected(partition.deviceIdentifier)
        }
        guard !newSizeSpec.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DiskCoreError.invalidInput("目标容量不能为空，例如 500M、10G 或 R")
        }
        let args = ["resizeVolume", partition.deviceIdentifier, newSizeSpec]
        try await execute(arguments: args, usePrivilege: usePrivilege)
    }

    public func deletePartition(
        partition: PartitionItem,
        usePrivilege: Bool = false
    ) async throws {
        guard !partition.isSystemProtected else {
            throw DiskCoreError.systemDiskProtected(partition.deviceIdentifier)
        }
        let args: [String]
        if partition.isAPFSVolume {
            args = ["apfs", "deleteVolume", partition.deviceIdentifier]
        } else {
            args = ["eraseVolume", "free", "none", partition.deviceIdentifier]
        }
        try await execute(arguments: args, usePrivilege: usePrivilege)
    }

    public func addAPFSVolume(
        containerDisk: DiskDevice,
        format: FileSystemFormat,
        name: String,
        usePrivilege: Bool = false
    ) async throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw DiskCoreError.invalidInput("APFS 宗卷名称不能为空")
        }
        let args = ["apfs", "addVolume", containerDisk.deviceIdentifier, format.diskutilToken, trimmed]
        try await execute(arguments: args, usePrivilege: usePrivilege)
    }

    public func eraseDisk(
        disk: DiskDevice,
        scheme: PartitionScheme,
        format: FileSystemFormat,
        name: String,
        noEFI: Bool = false,
        usePrivilege: Bool = false
    ) async throws {
        guard !disk.isSystemDisk else {
            throw DiskCoreError.systemDiskProtected(disk.deviceIdentifier)
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw DiskCoreError.invalidInput("卷标名称不能为空")
        }

        // Partitionless Superfloppy whole-disk volume (just like factory USB flash drives!)
        // Execute unmount + wipe GPT/MBR header + newfs + mount atomically in ONE privileged shell call
        // so macOS diskarbitrationd cannot auto-remount or lock the disk during the password prompt.
        if scheme == .superfloppy {
            guard format == .exFAT || format == .fat32 else {
                throw DiskCoreError.invalidInput("无分区表独立分区 (Superfloppy) 仅支持 ExFAT 或 FAT32 格式")
            }
            let dev = CommandRunner.shellEscape(disk.deviceNode)
            let rdev = CommandRunner.shellEscape(disk.rawDeviceNode)
            let vol = CommandRunner.shellEscape(trimmed)
            let formatCmd: String
            if format == .fat32 {
                formatCmd = "/sbin/newfs_msdos -F 32 -v \(vol) \(rdev)"
            } else {
                formatCmd = "/sbin/newfs_exfat -R -v \(vol) \(rdev)"
            }
            let atomicChain = "/usr/sbin/diskutil unmountDisk force \(dev) && /bin/dd if=/dev/zero of=\(rdev) bs=1m count=1 && \(formatCmd) && (/usr/sbin/diskutil mount \(dev) || true)"
            do {
                _ = try await runner.runPrivilegedShell(command: atomicChain)
            } catch DiskCoreError.commandFailed(_, _, let stderr)
                where stderr.localizedCaseInsensitiveContains("Operation not permitted") {
                throw DiskCoreError.rawAccessDenied(
                    "macOS TCC 拦截了对原始设备 \(disk.rawDeviceNode) 的写入（Operation not permitted）。请在「系统设置 → 隐私与安全性 → 完全磁盘访问权限」中勾选 DiskLang 后重启软件；或改选「MBR」/「GPT + 不创建 EFI (-noEFI)」无需额外权限即可创建单分区。"
                )
            }
            return
        }

        let schemeToken = (scheme == .mbr) ? "MBRFormat" : "GPTFormat"
        var args = ["eraseDisk"]
        if noEFI && scheme == .gpt {
            args.append("-noEFI")
        }
        args.append(contentsOf: [format.diskutilToken, trimmed, schemeToken, disk.deviceIdentifier])
        try await execute(arguments: args, usePrivilege: usePrivilege)
    }

    /// DiskGenius-style "Rename Volume" (`diskutil rename`).
    public func renameVolume(partition: PartitionItem, newName: String, usePrivilege: Bool = false) async throws {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw DiskCoreError.invalidInput("新卷标名称不能为空")
        }
        try await execute(arguments: ["rename", partition.deviceIdentifier, trimmed], usePrivilege: usePrivilege)
    }

    /// DiskGenius-style "Verify File System" (`diskutil verifyVolume`).
    public func verifyVolume(partition: PartitionItem) async throws -> String {
        let out = try await runner.run(executable: "/usr/sbin/diskutil", arguments: ["verifyVolume", partition.deviceIdentifier])
        return out.stdout
    }

    /// DiskGenius-style "Repair File System" (`diskutil repairVolume`).
    public func repairVolume(partition: PartitionItem, usePrivilege: Bool = false) async throws -> String {
        guard !partition.isSystemProtected else {
            throw DiskCoreError.systemDiskProtected(partition.deviceIdentifier)
        }
        let args = ["repairVolume", partition.deviceIdentifier]
        if usePrivilege {
            let out = try await runner.runPrivileged(executable: "/usr/sbin/diskutil", arguments: args)
            return out.stdout
        } else {
            let out = try await runner.run(executable: "/usr/sbin/diskutil", arguments: args)
            return out.stdout
        }
    }

    /// DiskGenius-style "Quick Partition" — creates 1..8 partitions in one shot (`diskutil partitionDisk`).
    public func quickPartition(
        disk: DiskDevice,
        scheme: PartitionScheme,
        specs: [QuickPartitionSpec],
        usePrivilege: Bool = false
    ) async throws {
        guard !disk.isSystemDisk else {
            throw DiskCoreError.systemDiskProtected(disk.deviceIdentifier)
        }
        guard !specs.isEmpty, specs.count <= 8 else {
            throw DiskCoreError.invalidInput("快速分区数量需在 1 ~ 8 个之间")
        }
        let schemeToken = (scheme == .mbr) ? "MBR" : "GPT"
        var args = ["partitionDisk", disk.deviceIdentifier, "\(specs.count)", schemeToken]
        for spec in specs {
            let name = spec.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !spec.sizeSpec.isEmpty else {
                throw DiskCoreError.invalidInput("每个分区必须填写名称与容量")
            }
            args.append(spec.format.diskutilToken)
            args.append(name)
            args.append(spec.sizeSpec)
        }
        try await execute(arguments: args, usePrivilege: usePrivilege)
    }

    /// DiskGenius-style "Erase Sectors / Zero-Fill Disk" (`diskutil zeroDisk`).
    public func zeroDisk(disk: DiskDevice, usePrivilege: Bool = false) async throws {
        guard !disk.isSystemDisk else {
            throw DiskCoreError.systemDiskProtected(disk.deviceIdentifier)
        }
        try await execute(arguments: ["zeroDisk", disk.deviceIdentifier], usePrivilege: usePrivilege)
    }

    private func execute(arguments: [String], usePrivilege: Bool) async throws {
        if usePrivilege {
            _ = try await runner.runPrivileged(executable: "/usr/sbin/diskutil", arguments: arguments)
        } else {
            do {
                _ = try await runner.run(executable: "/usr/sbin/diskutil", arguments: arguments)
            } catch DiskCoreError.commandFailed(_, _, let stderr)
                where stderr.localizedCaseInsensitiveContains("permission")
                || stderr.localizedCaseInsensitiveContains("authorization")
                || stderr.localizedCaseInsensitiveContains("root") {
                // Automatic fallback to privileged execution when permission is required
                _ = try await runner.runPrivileged(executable: "/usr/sbin/diskutil", arguments: arguments)
            }
        }
    }
}
