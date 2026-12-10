import Foundation

/// A potential lost partition discovered by scanning raw sectors for filesystem superblocks/VBRs.
public struct RecoveredPartitionCandidate: Identifiable, Hashable, Sendable {
    public let id = UUID()
    public let lba: UInt64
    public let byteOffset: UInt64
    public let detectedType: String
    public let detail: String
}

/// Scans raw sectors for filesystem boot sectors and superblocks (DiskGenius "搜索已丢失分区").
public struct PartitionRecoveryScanner: Sendable {
    public init() {}

    public func scan(
        path: String,
        sectorSize: Int = 512,
        maxScanBytes: UInt64 = 128 * 1024 * 1024,
        maxHits: Int = 100,
        onProgress: (@Sendable (Double, Int) -> Void)? = nil
    ) throws -> [RecoveredPartitionCandidate] {
        let fd = open(path, O_RDONLY)
        if fd < 0 {
            let err = String(cString: strerror(errno))
            throw DiskCoreError.rawAccessDenied("\(path): \(err)")
        }
        defer { close(fd) }

        let detectedSize = FileRawBlockReader.queryFileOrDeviceSize(fd: fd)
        let totalToScan: UInt64 = detectedSize > 0 ? min(detectedSize, maxScanBytes) : maxScanBytes
        guard totalToScan > 0 else { return [] }
        lseek(fd, 0, SEEK_SET)

        let chunkSize = 1024 * 1024
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        var offset: UInt64 = 0
        var hits: [RecoveredPartitionCandidate] = []
        let step = max(sectorSize, 512)

        let efiPart = Array("EFI PART".utf8)
        let exfatSig = Array("EXFAT   ".utf8)
        let ntfsSig = Array("NTFS    ".utf8)
        let fat32Sig = Array("FAT32   ".utf8)
        let apfsSig = Array("NXSB".utf8)

        while offset < totalToScan && hits.count < maxHits {
            if Task.isCancelled { break }
            let toRead = Int(min(UInt64(chunkSize), totalToScan - offset))
            let bytesRead = read(fd, &buffer, toRead)
            if bytesRead <= 0 { break }

            for rel in stride(from: 0, to: bytesRead - step + 1, by: step) {
                if hits.count >= maxHits { break }
                let absOffset = offset + UInt64(rel)
                let lba = absOffset / UInt64(step)

                // 1. GPT Header (Primary or Backup)
                if match(buffer, rel, efiPart) {
                    hits.append(RecoveredPartitionCandidate(
                        lba: lba,
                        byteOffset: absOffset,
                        detectedType: "GPT 分区表头",
                        detail: lba == 1 ? "主 GPT 表头 (EFI PART)" : "备份或残留 GPT 表头 (EFI PART)"
                    ))
                    continue
                }

                // 2. APFS Container Superblock ("NXSB" at offset +32)
                if match(buffer, rel + 32, apfsSig) {
                    hits.append(RecoveredPartitionCandidate(
                        lba: lba,
                        byteOffset: absOffset,
                        detectedType: "APFS 容器 (NXSB)",
                        detail: "发现 APFS 容器超级块特征"
                    ))
                    continue
                }

                // 3. Boot sector signatures ending with 0x55 0xAA
                if buffer[rel + 510] == 0x55 && buffer[rel + 511] == 0xAA {
                    if match(buffer, rel + 3, exfatSig) {
                        hits.append(RecoveredPartitionCandidate(
                            lba: lba,
                            byteOffset: absOffset,
                            detectedType: "ExFAT 分区",
                            detail: "发现 ExFAT 引导扇区 (VBR)"
                        ))
                    } else if match(buffer, rel + 3, ntfsSig) {
                        hits.append(RecoveredPartitionCandidate(
                            lba: lba,
                            byteOffset: absOffset,
                            detectedType: "NTFS 分区",
                            detail: "发现 NTFS 引导扇区 (VBR)"
                        ))
                    } else if match(buffer, rel + 82, fat32Sig) {
                        hits.append(RecoveredPartitionCandidate(
                            lba: lba,
                            byteOffset: absOffset,
                            detectedType: "FAT32 分区",
                            detail: "发现 FAT32 引导扇区 (VBR)"
                        ))
                    }
                }

                // 4. HFS+ Volume Header ("H+" or "HX" at +1024 bytes from partition start)
                let hfsRel = (step >= 4096) ? (rel + 1024) : rel
                if hfsRel + 4 <= bytesRead,
                   (buffer[hfsRel] == 0x48 && (buffer[hfsRel + 1] == 0x2B || buffer[hfsRel + 1] == 0x58))
                    && buffer[hfsRel + 2] == 0x00 && (buffer[hfsRel + 3] == 0x04 || buffer[hfsRel + 3] == 0x05) {
                    let partByteOffset = (step >= 4096)
                        ? absOffset
                        : (absOffset >= 1024 ? absOffset - 1024 : absOffset)
                    let partLBA = partByteOffset / UInt64(step)
                    hits.append(RecoveredPartitionCandidate(
                        lba: partLBA,
                        byteOffset: partByteOffset,
                        detectedType: "HFS+ 分区",
                        detail: "发现 HFS+ 卷头特征 (位于 LBA \(lba))"
                    ))
                }
            }

            offset += UInt64(bytesRead)
            onProgress?(Double(offset) / Double(totalToScan), hits.count)
        }

        onProgress?(1.0, hits.count)
        return hits
    }

    private func match(_ buffer: [UInt8], _ offset: Int, _ pattern: [UInt8]) -> Bool {
        guard offset >= 0, offset + pattern.count <= buffer.count else { return false }
        for i in 0..<pattern.count {
            if buffer[offset + i] != pattern[i] { return false }
        }
        return true
    }
}
