import Foundation

/// Creates and manages safe virtual `.dmg` disks via `hdiutil` so users can test
/// partitioning, formatting, resizing, and raw GPT/MBR inspection without touching real drives.
public actor VirtualDiskSandbox {
    private let runner: CommandRunner
    /// Maps attached whole-disk identifier (e.g. "disk6") to backing `.dmg` file path.
    public private(set) var attachedImages: [String: String] = [:]

    public init(runner: CommandRunner) {
        self.runner = runner
    }

    public struct CreatedVirtualDisk: Sendable {
        public let deviceIdentifier: String
        public let imagePath: String
    }

    /// Creates a raw read/write UDRW `.dmg` image in `~/Library/Caches/DiskLangSandbox`
    /// and attaches it as a real macOS block device.
    public func createAndAttach(
        name: String,
        sizeMB: Int,
        scheme: PartitionScheme = .gpt,
        initialFormat: FileSystemFormat = .exFAT
    ) async throws -> CreatedVirtualDisk {
        guard sizeMB >= 32, sizeMB <= 16384 else {
            throw DiskCoreError.invalidInput("虚拟测试盘大小建议在 32 MB ~ 16384 MB (16 GB) 之间")
        }

        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/DiskLangSandbox", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let sanitized = name.replacingOccurrences(of: "/", with: "_")
        let stamp = Int(Date().timeIntervalSince1970)
        let imageURL = dir.appendingPathComponent("\(sanitized)_\(stamp).dmg")

        let layout = (scheme == .mbr) ? "MBRSPUD" : "GPTSPUD"
        // Create raw UDRW image so FileRawBlockReader can read LBA 0/1 directly!
        _ = try await runner.run(
            executable: "/usr/bin/hdiutil",
            arguments: [
                "create",
                "-size", "\(sizeMB)m",
                "-fs", initialFormat.diskutilToken,
                "-volname", sanitized,
                "-layout", layout,
                "-type", "UDIF",
                "-format", "UDRW",
                imageURL.path
            ]
        )

        let attachOut = try await runner.run(
            executable: "/usr/bin/hdiutil",
            arguments: ["attach", "-plist", imageURL.path]
        )

        let devId = try Self.parseAttachedWholeDiskIdentifier(plistData: attachOut.stdoutData)
        attachedImages[devId] = imageURL.path
        return CreatedVirtualDisk(deviceIdentifier: devId, imagePath: imageURL.path)
    }

    /// Attaches an existing external `.dmg`, `.img`, `.cdr`, or `.iso` image file into DiskLang.
    public func attachExistingImage(at path: String, readOnly: Bool = false) async throws -> CreatedVirtualDisk {
        guard FileManager.default.fileExists(atPath: path) else {
            throw DiskCoreError.invalidInput("镜像文件不存在: \(path)")
        }
        var args = ["attach", "-plist"]
        if readOnly { args.append("-readonly") }
        args.append(path)

        let attachOut = try await runner.run(executable: "/usr/bin/hdiutil", arguments: args)
        let devId = try Self.parseAttachedWholeDiskIdentifier(plistData: attachOut.stdoutData)
        attachedImages[devId] = path
        return CreatedVirtualDisk(deviceIdentifier: devId, imagePath: path)
    }

    /// Detaches a virtual disk and optionally deletes its backing `.dmg` file.
    public func detach(deviceIdentifier: String, deleteImageFile: Bool = false) async throws {
        _ = try await runner.run(
            executable: "/usr/bin/hdiutil",
            arguments: ["detach", "/dev/\(deviceIdentifier)"]
        )
        if let path = attachedImages.removeValue(forKey: deviceIdentifier), deleteImageFile {
            try? FileManager.default.removeItem(atPath: path)
        }
    }

    /// Parses the whole-disk BSD identifier (e.g. `"disk6"`) from `hdiutil attach -plist` output.
    public static func parseAttachedWholeDiskIdentifier(plistData: Data) throws -> String {
        guard let root = try PropertyListSerialization.propertyList(
            from: plistData,
            options: [],
            format: nil
        ) as? [String: Any],
              let entities = root["system-entities"] as? [[String: Any]] else {
            throw DiskCoreError.parseFailed("无法解析 hdiutil attach 输出")
        }

        // First entity matching a whole disk (e.g. "/dev/disk6", without a slice suffix like "s1")
        for entity in entities {
            if let devEntry = entity["dev-entry"] as? String {
                let name = devEntry.replacingOccurrences(of: "/dev/", with: "")
                if isWholeDiskName(name) {
                    return name
                }
            }
        }
        if let first = entities.first?["dev-entry"] as? String {
            let name = first.replacingOccurrences(of: "/dev/", with: "")
            return stripPartitionSlice(name)
        }
        throw DiskCoreError.parseFailed("未找到挂载的虚拟磁盘设备号")
    }

    private static func isWholeDiskName(_ name: String) -> Bool {
        guard name.hasPrefix("disk") else { return false }
        let rest = name.dropFirst(4)
        return !rest.isEmpty && rest.allSatisfy(\.isNumber)
    }

    private static func stripPartitionSlice(_ name: String) -> String {
        guard name.hasPrefix("disk") else { return name }
        let digits = name.dropFirst(4).prefix(while: \.isNumber)
        return digits.isEmpty ? name : "disk\(digits)"
    }
}
