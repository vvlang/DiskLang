import Foundation

/// Detailed metadata extracted from `diskutil info -plist <device>`.
public struct DiskInfoMetadata: Sendable {
    public let deviceIdentifier: String
    public let mediaName: String?
    public let busProtocol: String?
    public let filesystemName: String?
    public let totalSize: UInt64?
    public let freeSpace: UInt64?
    public let blockSize: UInt32?
    public let isInternal: Bool
    public let isRemovable: Bool
    public let isVirtualOrWholeImage: Bool
    public let mountPoint: String?
    public let volumeUUID: String?
    public let diskUUID: String?

    public init(
        deviceIdentifier: String,
        mediaName: String? = nil,
        busProtocol: String? = nil,
        filesystemName: String? = nil,
        totalSize: UInt64? = nil,
        freeSpace: UInt64? = nil,
        blockSize: UInt32? = nil,
        isInternal: Bool = false,
        isRemovable: Bool = false,
        isVirtualOrWholeImage: Bool = false,
        mountPoint: String? = nil,
        volumeUUID: String? = nil,
        diskUUID: String? = nil
    ) {
        self.deviceIdentifier = deviceIdentifier
        self.mediaName = mediaName
        self.busProtocol = busProtocol
        self.filesystemName = filesystemName
        self.totalSize = totalSize
        self.freeSpace = freeSpace
        self.blockSize = blockSize
        self.isInternal = isInternal
        self.isRemovable = isRemovable
        self.isVirtualOrWholeImage = isVirtualOrWholeImage
        self.mountPoint = mountPoint
        self.volumeUUID = volumeUUID
        self.diskUUID = diskUUID
    }
}

/// Pure parser for `diskutil list -plist` and `diskutil info -plist`.
public enum DiskUtilParser {
    /// Parse `diskutil list -plist` XML/binary plist output into `DiskDevice` models.
    public static func parseDiskList(
        plistData: Data,
        infoByDevice: [String: DiskInfoMetadata] = [:],
        virtualImagePaths: [String: String] = [:]
    ) throws -> [DiskDevice] {
        guard let root = try PropertyListSerialization.propertyList(
            from: plistData,
            options: [],
            format: nil
        ) as? [String: Any] else {
            throw DiskCoreError.parseFailed("diskutil list plist 根节点格式错误")
        }

        guard let allDisksAndPartitions = root["AllDisksAndPartitions"] as? [[String: Any]] else {
            return []
        }

        var result: [DiskDevice] = []
        for entry in allDisksAndPartitions {
            guard let devId = entry["DeviceIdentifier"] as? String else { continue }
            let size = uint64Value(entry["Size"]) ?? 0
            let content = entry["Content"] as? String ?? ""
            let info = infoByDevice[devId]

            let rawPartitions = entry["Partitions"] as? [[String: Any]] ?? []
            let rawAPFSVolumes = entry["APFSVolumes"] as? [[String: Any]] ?? []
            let isSynthesizedAPFS = !rawAPFSVolumes.isEmpty || content == "EF57347C-0000-11AA-AA11-00306543ECAC"

            let isVirtual = virtualImagePaths[devId] != nil
                || (info?.isVirtualOrWholeImage ?? false)
                || (info?.busProtocol?.localizedCaseInsensitiveContains("Disk Image") ?? false)

            let isInternal = info?.isInternal ?? false
            let isRemovable = info?.isRemovable ?? false

            var parsedPartitions = rawPartitions.compactMap { dict -> PartitionItem? in
                parsePartitionDict(dict, infoByDevice: infoByDevice, isInternal: isInternal, isAPFSVolume: false)
            }

            let parsedAPFSVolumes = rawAPFSVolumes.compactMap { dict -> PartitionItem? in
                parsePartitionDict(dict, infoByDevice: infoByDevice, isInternal: isInternal, isAPFSVolume: true)
            }

            // Handle "Superfloppy" whole-disk formatted USB drives (no MBR/GPT partition table:
            // `Partitions` is empty, while the whole disk itself holds a mountable FAT32/ExFAT/NTFS/HFS+ volume).
            if parsedPartitions.isEmpty && parsedAPFSVolumes.isEmpty && !isSynthesizedAPFS {
                let wholeMount = (entry["MountPoint"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? info?.mountPoint
                let wholeVolName = (entry["VolumeName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                let wholeFS = info?.filesystemName
                let isSchemeOnly = content.isEmpty || content.contains("partition_scheme")
                if wholeMount != nil || wholeVolName != nil || (wholeFS != nil && !(wholeFS?.isEmpty ?? true)) || !isSchemeOnly {
                    let wholePart = PartitionItem(
                        deviceIdentifier: devId,
                        volumeName: wholeVolName ?? info?.mediaName ?? devId,
                        content: content.isEmpty ? (wholeFS ?? "Whole-Disk Volume") : content,
                        filesystemType: wholeFS ?? (content.isEmpty ? nil : content),
                        sizeBytes: info?.totalSize ?? size,
                        freeBytes: info?.freeSpace,
                        mountPoint: wholeMount,
                        diskUUID: entry["DiskUUID"] as? String ?? info?.diskUUID,
                        volumeUUID: entry["VolumeUUID"] as? String ?? info?.volumeUUID,
                        isInternal: isInternal,
                        isSystemProtected: wholeMount == "/",
                        isAPFSVolume: false,
                        apfsRoles: []
                    )
                    parsedPartitions = [wholePart]
                }
            }

            let isSystemDisk = parsedPartitions.contains(where: { $0.isSystemProtected })
                || parsedAPFSVolumes.contains(where: { $0.isSystemProtected })
                || (devId == "disk0" && isInternal)

            let mediaName = info?.mediaName
                ?? (isSynthesizedAPFS ? "APFS 容器 (\(devId))" : (isVirtual ? "虚拟磁盘镜像 (\(devId))" : "磁盘 \(devId)"))

            let disk = DiskDevice(
                deviceIdentifier: devId,
                mediaName: mediaName,
                sizeBytes: info?.totalSize ?? size,
                content: content.isEmpty && isSynthesizedAPFS ? "Apple_APFS_Container" : content,
                isInternal: isInternal,
                isVirtual: isVirtual,
                isSynthesizedAPFS: isSynthesizedAPFS,
                isWholeDisk: true,
                isRemovable: isRemovable,
                isSystemDisk: isSystemDisk,
                busProtocol: info?.busProtocol ?? (isVirtual ? "Disk Image" : (isSynthesizedAPFS ? "APFS Synthesized" : "Unknown")),
                blockSize: info?.blockSize ?? 512,
                partitions: parsedPartitions,
                apfsVolumes: parsedAPFSVolumes,
                backingImagePath: virtualImagePaths[devId]
            )
            result.append(disk)
        }

        return result
    }

    /// Parse `diskutil info -plist <device>` output.
    public static func parseDiskInfo(plistData: Data) throws -> DiskInfoMetadata {
        guard let dict = try PropertyListSerialization.propertyList(
            from: plistData,
            options: [],
            format: nil
        ) as? [String: Any] else {
            throw DiskCoreError.parseFailed("diskutil info plist 格式错误")
        }

        let devId = dict["DeviceIdentifier"] as? String ?? ""
        let mediaName = (dict["IORegistryEntryName"] as? String)
            ?? (dict["MediaName"] as? String)
        let busProtocol = dict["BusProtocol"] as? String
        let fsName = (dict["FilesystemName"] as? String)
            ?? (dict["FilesystemType"] as? String)
        let totalSize = uint64Value(dict["TotalSize"]) ?? uint64Value(dict["Size"])
        let freeSpace = uint64Value(dict["APFSContainerFree"])
            ?? uint64Value(dict["FreeSpace"])
            ?? uint64Value(dict["VolumeAvailableSpace"])
        let blockSize = uint32Value(dict["DeviceBlockSize"])
        let isInternal = (dict["Internal"] as? Bool) ?? false
        let isRemovable = (dict["RemovableMediaOrExternalDevice"] as? Bool)
            ?? (dict["Removable"] as? Bool)
            ?? false
        let virtualFlag = (dict["VirtualOrPhysical"] as? String)?.lowercased() == "virtual"
            || (busProtocol?.localizedCaseInsensitiveContains("Disk Image") ?? false)
        let mountPoint = dict["MountPoint"] as? String
        let volumeUUID = dict["VolumeUUID"] as? String
        let diskUUID = dict["DiskUUID"] as? String

        return DiskInfoMetadata(
            deviceIdentifier: devId,
            mediaName: mediaName,
            busProtocol: busProtocol,
            filesystemName: fsName,
            totalSize: totalSize,
            freeSpace: freeSpace,
            blockSize: blockSize,
            isInternal: isInternal,
            isRemovable: isRemovable,
            isVirtualOrWholeImage: virtualFlag,
            mountPoint: (mountPoint?.isEmpty ?? true) ? nil : mountPoint,
            volumeUUID: volumeUUID,
            diskUUID: diskUUID
        )
    }

    private static func parsePartitionDict(
        _ dict: [String: Any],
        infoByDevice: [String: DiskInfoMetadata],
        isInternal: Bool,
        isAPFSVolume: Bool
    ) -> PartitionItem? {
        guard let devId = dict["DeviceIdentifier"] as? String else { return nil }
        let info = infoByDevice[devId]
        let volumeName = (dict["VolumeName"] as? String)
            ?? (isAPFSVolume ? "APFS 宗卷" : "未命名分区")
        let content = (dict["Content"] as? String)
            ?? (isAPFSVolume ? "Apple_APFS_Volume" : "")
        let size = uint64Value(dict["Size"]) ?? info?.totalSize ?? 0
        let mountPoint = (dict["MountPoint"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? info?.mountPoint
        let diskUUID = dict["DiskUUID"] as? String ?? info?.diskUUID
        let volumeUUID = dict["VolumeUUID"] as? String ?? info?.volumeUUID
        let roles = dict["APFSVolumeRoles"] as? [String] ?? []

        let isSystemProtected = mountPoint == "/"
            || mountPoint == "/System/Volumes/Data"
            || mountPoint == "/System/Volumes/VM"
            || mountPoint == "/System/Volumes/Preboot"
            || mountPoint == "/System/Volumes/Recovery"
            || roles.contains("System")
            || roles.contains("Preboot")
            || roles.contains("Recovery")
            || roles.contains("VM")

        let fsType = info?.filesystemName ?? (isAPFSVolume ? "APFS" : nil)

        return PartitionItem(
            deviceIdentifier: devId,
            volumeName: volumeName,
            content: content,
            filesystemType: fsType,
            sizeBytes: size,
            freeBytes: info?.freeSpace,
            mountPoint: mountPoint,
            diskUUID: diskUUID,
            volumeUUID: volumeUUID,
            isInternal: isInternal,
            isSystemProtected: isSystemProtected,
            isAPFSVolume: isAPFSVolume,
            apfsRoles: roles
        )
    }

    private static func uint64Value(_ value: Any?) -> UInt64? {
        if let v = value as? UInt64 { return v }
        if let v = value as? Int64, v >= 0 { return UInt64(v) }
        if let v = value as? Int, v >= 0 { return UInt64(v) }
        if let v = value as? NSNumber { return v.uint64Value }
        return nil
    }

    private static func uint32Value(_ value: Any?) -> UInt32? {
        if let v = value as? UInt32 { return v }
        if let v = value as? Int, let exact = UInt32(exactly: v) { return exact }
        if let v = value as? NSNumber { return v.uint32Value }
        return nil
    }
}
