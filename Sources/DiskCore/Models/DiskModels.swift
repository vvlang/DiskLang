import Foundation

/// Partition table scheme of a physical or virtual disk.
public enum PartitionScheme: String, Sendable, Codable, CaseIterable {
    case gpt = "GUID_partition_scheme"
    case mbr = "FDisk_partition_scheme"
    case apm = "Apple_partition_scheme"
    case superfloppy = "Superfloppy"
    case unknown = "Unknown"

    public var displayName: String {
        switch self {
        case .gpt: return "GPT (GUID)"
        case .mbr: return "MBR (FDisk)"
        case .apm: return "APM"
        case .superfloppy: return "无分区表 (Superfloppy)"
        case .unknown: return "未知"
        }
    }

    public init(contentString: String?) {
        guard let content = contentString else {
            self = .unknown
            return
        }
        if content.contains("GUID") {
            self = .gpt
        } else if content.contains("FDisk") || content.contains("MBR") {
            self = .mbr
        } else if content.contains("Apple_partition") {
            self = .apm
        } else if content.contains("Windows_FAT") || content.contains("DOS_FAT") || content.contains("ExFAT") || content.contains("Windows_NTFS") || content.contains("Apple_HFS") {
            self = .superfloppy
        } else {
            self = .unknown
        }
    }
}

/// Supported file systems for formatting and partitioning via diskutil.
public enum FileSystemFormat: String, Sendable, Codable, CaseIterable, Identifiable {
    case apfs = "APFS"
    case apfsCaseSensitive = "Case-sensitive APFS"
    case exFAT = "ExFAT"
    case fat32 = "MS-DOS FAT32"
    case jhfsPlus = "JHFS+"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .apfs: return "APFS (macOS 推荐)"
        case .apfsCaseSensitive: return "APFS (区分大小写)"
        case .exFAT: return "ExFAT (Mac/Windows 通用)"
        case .fat32: return "FAT32 (兼容性最好)"
        case .jhfsPlus: return "Mac OS 扩展 (日志式 HFS+)"
        }
    }

    /// The format token accepted by `diskutil eraseVolume` / `diskutil partitionDisk`.
    public var diskutilToken: String {
        switch self {
        case .apfs: return "APFS"
        case .apfsCaseSensitive: return "APFSX"
        case .exFAT: return "ExFAT"
        case .fat32: return "FAT32"
        case .jhfsPlus: return "JHFS+"
        }
    }
}

/// High-level visual category for color-coding partitions (DiskGenius style).
public enum PartitionCategory: String, Sendable, Codable {
    case efi
    case apfsContainer
    case apfsVolume
    case hfs
    case exfatOrFat
    case ntfs
    case linux
    case freeSpace
    case other

    public static func from(content: String, filesystem: String?) -> PartitionCategory {
        let lowerContent = content.lowercased()
        let lowerFS = (filesystem ?? "").lowercased()

        if lowerContent.contains("efi") { return .efi }
        if lowerContent.contains("apple_apfs") && !lowerContent.contains("volume") { return .apfsContainer }
        if lowerFS.contains("apfs") { return .apfsVolume }
        if lowerContent.contains("hfs") || lowerFS.contains("hfs") { return .hfs }
        if lowerFS.contains("ntfs") || lowerContent.contains("ntfs") { return .ntfs }
        if lowerFS.contains("exfat") || lowerFS.contains("msdos") || lowerFS.contains("fat")
            || lowerContent.contains("microsoft basic data") || lowerContent.contains("dos_fat")
            || lowerContent.contains("windows_fat") || lowerContent.contains("exfat") {
            return .exfatOrFat
        }
        if lowerContent.contains("linux") || lowerFS.contains("ext") { return .linux }
        if lowerContent.contains("free") { return .freeSpace }
        return .other
    }
}

/// Represents a single partition or APFS volume on a disk.
public struct PartitionItem: Identifiable, Hashable, Sendable, Codable {
    public let id: String                // e.g. "disk4s1" or "disk3s1s1"
    public let deviceIdentifier: String  // e.g. "disk4s1"
    public let volumeName: String
    public let content: String           // e.g. "EFI", "Apple_APFS", "Microsoft Basic Data"
    public let filesystemType: String?   // e.g. "APFS", "ExFAT", "MS-DOS FAT32"
    public let sizeBytes: UInt64
    public let freeBytes: UInt64?
    public let mountPoint: String?
    public let diskUUID: String?
    public let volumeUUID: String?
    public let isInternal: Bool
    public let isSystemProtected: Bool
    public let isAPFSVolume: Bool
    public let apfsRoles: [String]

    public var deviceNode: String { "/dev/\(deviceIdentifier)" }
    public var rawDeviceNode: String { "/dev/r\(deviceIdentifier)" }
    public var isMounted: Bool { mountPoint != nil && !(mountPoint?.isEmpty ?? true) }

    public var usedBytes: UInt64? {
        guard let free = freeBytes, sizeBytes >= free else { return nil }
        return sizeBytes - free
    }

    public var category: PartitionCategory {
        if isAPFSVolume { return .apfsVolume }
        return PartitionCategory.from(content: content, filesystem: filesystemType)
    }

    public init(
        deviceIdentifier: String,
        volumeName: String,
        content: String,
        filesystemType: String? = nil,
        sizeBytes: UInt64,
        freeBytes: UInt64? = nil,
        mountPoint: String? = nil,
        diskUUID: String? = nil,
        volumeUUID: String? = nil,
        isInternal: Bool = false,
        isSystemProtected: Bool = false,
        isAPFSVolume: Bool = false,
        apfsRoles: [String] = []
    ) {
        self.id = deviceIdentifier
        self.deviceIdentifier = deviceIdentifier
        self.volumeName = volumeName
        self.content = content
        self.filesystemType = filesystemType
        self.sizeBytes = sizeBytes
        self.freeBytes = freeBytes
        self.mountPoint = mountPoint
        self.diskUUID = diskUUID
        self.volumeUUID = volumeUUID
        self.isInternal = isInternal
        self.isSystemProtected = isSystemProtected
        self.isAPFSVolume = isAPFSVolume
        self.apfsRoles = apfsRoles
    }
}

/// Represents a physical disk, synthesized APFS container disk, or attached virtual disk image.
public struct DiskDevice: Identifiable, Hashable, Sendable, Codable {
    public let id: String                // e.g. "disk0", "disk4"
    public let deviceIdentifier: String  // e.g. "disk0"
    public let mediaName: String         // e.g. "APPLE SSD AP1024Z Media" or "Apple UDIF Disk Image"
    public let sizeBytes: UInt64
    public let content: String           // e.g. "GUID_partition_scheme"
    public let scheme: PartitionScheme
    public let isInternal: Bool
    public let isVirtual: Bool
    public let isSynthesizedAPFS: Bool
    public let isWholeDisk: Bool
    public let isRemovable: Bool
    public let isSystemDisk: Bool
    public let busProtocol: String       // e.g. "Apple Fabric", "USB", "Disk Image"
    public let blockSize: UInt32
    public let partitions: [PartitionItem]
    public let apfsVolumes: [PartitionItem]
    public let backingImagePath: String? // Non-nil for virtual .dmg disks
    public let trimSupported: Bool?      // macOS IOKit IOStorageFeatures["Unmap"] (TRIM)

    public var deviceNode: String { "/dev/\(deviceIdentifier)" }
    public var rawDeviceNode: String { "/dev/r\(deviceIdentifier)" }

    /// All child entries shown in the sidebar tree and partition table.
    public var displayEntries: [PartitionItem] {
        isSynthesizedAPFS ? apfsVolumes : partitions
    }

    /// Unallocated space calculated by subtracting allocated partitions from whole disk size.
    public var unallocatedBytes: UInt64 {
        let allocated = partitions.reduce(UInt64(0)) { $0 + $1.sizeBytes }
        return sizeBytes > allocated ? sizeBytes - allocated : 0
    }

    public init(
        deviceIdentifier: String,
        mediaName: String,
        sizeBytes: UInt64,
        content: String,
        isInternal: Bool = false,
        isVirtual: Bool = false,
        isSynthesizedAPFS: Bool = false,
        isWholeDisk: Bool = true,
        isRemovable: Bool = false,
        isSystemDisk: Bool = false,
        busProtocol: String = "Unknown",
        blockSize: UInt32 = 512,
        partitions: [PartitionItem] = [],
        apfsVolumes: [PartitionItem] = [],
        backingImagePath: String? = nil,
        trimSupported: Bool? = nil
    ) {
        self.id = deviceIdentifier
        self.deviceIdentifier = deviceIdentifier
        self.mediaName = mediaName
        self.sizeBytes = sizeBytes
        self.content = content
        self.scheme = PartitionScheme(contentString: content)
        self.isInternal = isInternal
        self.isVirtual = isVirtual
        self.isSynthesizedAPFS = isSynthesizedAPFS
        self.isWholeDisk = isWholeDisk
        self.isRemovable = isRemovable
        self.isSystemDisk = isSystemDisk
        self.busProtocol = busProtocol
        self.blockSize = blockSize
        self.partitions = partitions
        self.apfsVolumes = apfsVolumes
        self.backingImagePath = backingImagePath
        self.trimSupported = trimSupported
    }
}

/// Record of an executed disk command for the built-in Operation Log panel.
public struct CommandLogEntry: Identifiable, Sendable {
    public let id = UUID()
    public let timestamp: Date
    public let command: String
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String
    public let requiresPrivilege: Bool

    public var isSuccess: Bool { exitCode == 0 }

    public init(
        timestamp: Date = Date(),
        command: String,
        exitCode: Int32,
        stdout: String,
        stderr: String,
        requiresPrivilege: Bool = false
    ) {
        self.timestamp = timestamp
        self.command = command
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.requiresPrivilege = requiresPrivilege
    }
}

/// Specification for a single partition row in DiskGenius-style "Quick Partition".
public struct QuickPartitionSpec: Identifiable, Sendable, Hashable {
    public let id: UUID
    public var name: String
    public var format: FileSystemFormat
    public var sizeSpec: String // e.g., "100G", "256M", "50%", "R" (remaining)

    public init(id: UUID = UUID(), name: String, format: FileSystemFormat, sizeSpec: String) {
        self.id = id
        self.name = name
        self.format = format
        self.sizeSpec = sizeSpec
    }
}

/// Formatting helper for byte sizes.
public enum ByteFormat {
    public static func string(from bytes: UInt64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB, .useTB]
        formatter.countStyle = .decimal
        formatter.includesUnit = true
        return formatter.string(fromByteCount: Int64(min(bytes, UInt64(Int64.max))))
    }
}
