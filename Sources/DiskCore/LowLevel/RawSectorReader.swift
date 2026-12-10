import Foundation

/// Parsed MBR (LBA 0) summary for low-level disk inspection.
public struct MBRHeaderInfo: Sendable, Codable {
    public let bootSignature: UInt16     // Expected 0xAA55
    public let isValidSignature: Bool
    public let isProtectiveGPT: Bool     // Partition type 0xEE
    public let activePartitionCount: Int
}

/// Parsed GPT Header (LBA 1) summary for low-level disk inspection.
public struct GPTHeaderInfo: Sendable, Codable {
    public let signature: String         // Expected "EFI PART"
    public let revision: UInt32
    public let headerSize: UInt32
    public let currentLBA: UInt64
    public let backupLBA: UInt64
    public let firstUsableLBA: UInt64
    public let lastUsableLBA: UInt64
    public let partitionEntryStartLBA: UInt64
    public let numberOfPartitionEntries: UInt32
    public let sizeOfPartitionEntry: UInt32
    public let diskGUID: String
}

/// A single non-empty 128-byte GPT partition entry parsed from LBA 2..33.
public struct GPTPartitionEntry: Identifiable, Sendable, Codable {
    public var id: Int { index }
    public let index: Int
    public let typeGUID: String
    public let typeName: String
    public let uniqueGUID: String
    public let firstLBA: UInt64
    public let lastLBA: UInt64
    public let attributes: UInt64
    public let name: String

    public var sectorCount: UInt64 {
        lastLBA >= firstLBA ? (lastLBA - firstLBA + 1) : 0
    }

    public func sizeBytes(sectorSize: UInt64 = 512) -> UInt64 {
        sectorCount * sectorSize
    }
}

/// Snapshot of a disk's partition table (LBA 0..33 = 17,408 bytes) for DiskGenius-style backup & restore.
public struct PartitionTableBackup: Sendable, Codable {
    public let createdAt: Date
    public let sourceDevice: String
    public let sectorSize: Int
    public let rawHeaderBase64: String   // First 34 sectors (MBR + GPT Header + 128 GPT entries)
    public let mbr: MBRHeaderInfo?
    public let gptHeader: GPTHeaderInfo?
    public let gptEntries: [GPTPartitionEntry]
}

/// Search hit returned by hex/ASCII sector search.
public struct SectorSearchHit: Identifiable, Sendable {
    public let id = UUID()
    public let lba: UInt64
    public let offsetInSector: Int
    public let absoluteOffset: UInt64
    public let preview: String
}

/// Protocol reserved for low-level block/sector access (raw `/dev/rdisk*`, XPC helper, or `.dmg` file).
public protocol RawBlockReadable: Sendable {
    func readSector(path: String, lba: UInt64, sectorSize: Int) throws -> Data
    func readBytes(path: String, offset: UInt64, length: Int) throws -> Data
    func totalSize(path: String) throws -> UInt64
}

/// Standard POSIX file-based sector reader.
/// Works directly on unencrypted raw `.dmg`/`.img` images without root, and on `/dev/rdisk*` when elevated.
public struct FileRawBlockReader: RawBlockReadable {
    /// macOS `<sys/disk.h>` ioctl codes for raw disk geometry.
    private static let dkiocGetBlockSize: UInt = 0x4004_6418   // _IOR('d', 24, uint32_t)
    private static let dkiocGetBlockCount: UInt = 0x4008_6419  // _IOR('d', 25, uint64_t)

    public init() {}

    public func readSector(path: String, lba: UInt64, sectorSize: Int = 512) throws -> Data {
        guard sectorSize > 0 else {
            throw DiskCoreError.invalidInput("无效的扇区大小: \(sectorSize)")
        }
        let (offset, overflow) = lba.multipliedReportingOverflow(by: UInt64(sectorSize))
        guard !overflow else {
            throw DiskCoreError.invalidInput("扇区 LBA 偏移溢出: \(lba)")
        }
        return try readBytes(path: path, offset: offset, length: sectorSize)
    }

    public func readBytes(path: String, offset: UInt64, length: Int) throws -> Data {
        guard length > 0, length <= 32 * 1024 * 1024 else {
            throw DiskCoreError.invalidInput("无效的读取长度: \(length)")
        }
        guard offset <= UInt64(Int64.max) else {
            throw DiskCoreError.invalidInput("读取偏移超出系统范围: \(offset)")
        }

        let fd = open(path, O_RDONLY)
        if fd < 0 {
            let err = String(cString: strerror(errno))
            throw DiskCoreError.rawAccessDenied("\(path): \(err)（读取物理 /dev/rdisk* 需要管理员权限，虚拟 .dmg/.img 盘可直接读取）")
        }
        defer { close(fd) }

        if lseek(fd, off_t(offset), SEEK_SET) < 0 {
            let err = String(cString: strerror(errno))
            throw DiskCoreError.rawAccessDenied("定位偏移 \(offset) 失败: \(err)")
        }

        var buffer = [UInt8](repeating: 0, count: length)
        var totalRead = 0
        try buffer.withUnsafeMutableBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            while totalRead < length {
                let n = read(fd, base.advanced(by: totalRead), length - totalRead)
                if n == 0 {
                    break
                }
                if n < 0 {
                    if errno == EINTR { continue }
                    let err = String(cString: strerror(errno))
                    throw DiskCoreError.rawAccessDenied("读取偏移 \(offset) 失败: \(err)")
                }
                totalRead += n
            }
        }
        return Data(buffer.prefix(totalRead))
    }

    /// Reads an arbitrary byte range even from sector-aligned raw devices (`/dev/rdisk*`),
    /// rounding the underlying read to `sectorSize` boundaries and slicing the exact requested range.
    public func readBytesAligned(path: String, offset: UInt64, length: Int, sectorSize: Int = 512) throws -> Data {
        let align = UInt64(max(sectorSize, 512))
        let alignedOffset = (offset / align) * align
        let leadingSkip = Int(offset - alignedOffset)
        let needed = leadingSkip + length
        let alignedLength = Int(((UInt64(needed) + align - 1) / align) * align)
        let raw = try readBytes(path: path, offset: alignedOffset, length: alignedLength)
        guard raw.count > leadingSkip else { return Data() }
        let end = min(raw.count, leadingSkip + length)
        return raw.subdata(in: leadingSkip..<end)
    }

    public func totalSize(path: String) throws -> UInt64 {
        let fd = open(path, O_RDONLY)
        if fd < 0 {
            let err = String(cString: strerror(errno))
            throw DiskCoreError.rawAccessDenied("\(path): \(err)")
        }
        defer { close(fd) }
        return Self.queryFileOrDeviceSize(fd: fd)
    }

    public static func queryFileOrDeviceSize(fd: Int32) -> UInt64 {
        var st = stat()
        if fstat(fd, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG {
            return UInt64(max(0, st.st_size))
        }

        // macOS raw/block devices (`/dev/rdisk*`, `/dev/disk*`) require DKIOCGETBLOCKCOUNT + DKIOCGETBLOCKSIZE
        var blockSize: UInt32 = 0
        var blockCount: UInt64 = 0
        if ioctl(fd, dkiocGetBlockSize, &blockSize) == 0,
           ioctl(fd, dkiocGetBlockCount, &blockCount) == 0,
           blockSize > 0, blockCount > 0 {
            let (total, overflow) = blockCount.multipliedReportingOverflow(by: UInt64(blockSize))
            if !overflow {
                return total
            }
        }

        // Fallback via lseek SEEK_END
        let end = lseek(fd, 0, SEEK_END)
        if end > 0 {
            return UInt64(end)
        }
        return 0
    }

    /// Backs up the first 34 sectors (MBR + GPT header + 128 GPT partition entries) into a JSON-encodable backup object.
    public func backupPartitionTable(path: String, deviceName: String, sectorSize: Int = 512) throws -> PartitionTableBackup {
        let headerBytes = try readBytes(path: path, offset: 0, length: sectorSize * 34)
        let s0 = headerBytes.prefix(sectorSize)
        let s1 = headerBytes.count >= sectorSize * 2 ? headerBytes.subdata(in: sectorSize..<(sectorSize * 2)) : Data()
        let mbr = SectorParser.parseMBR(Data(s0))
        let gpt = SectorParser.parseGPTHeader(s1)
        let entriesData = headerBytes.count > sectorSize * 2 ? headerBytes.subdata(in: (sectorSize * 2)..<headerBytes.count) : Data()
        let entries = SectorParser.parseGPTEntries(entriesData, entrySize: Int(gpt?.sizeOfPartitionEntry ?? 128))

        return PartitionTableBackup(
            createdAt: Date(),
            sourceDevice: deviceName,
            sectorSize: sectorSize,
            rawHeaderBase64: headerBytes.base64EncodedString(),
            mbr: mbr,
            gptHeader: gpt,
            gptEntries: entries
        )
    }

    /// Searches sectors for an ASCII or Hex byte pattern (up to `maxSectors` from `startLBA`),
    /// using an overlap window so matches straddling chunk boundaries are never missed.
    public func searchPattern(
        path: String,
        pattern: Data,
        startLBA: UInt64 = 0,
        maxSectors: UInt64 = 4096,
        sectorSize: Int = 512,
        maxHits: Int = 100
    ) throws -> [SectorSearchHit] {
        guard !pattern.isEmpty, sectorSize > 0 else { return [] }
        let chunkSectors = 128
        let chunkBytes = chunkSectors * sectorSize
        let overlap = max(0, pattern.count - 1)
        var hits: [SectorSearchHit] = []
        var seenOffsets = Set<UInt64>()
        var tail = Data()
        var scanned: UInt64 = 0

        while scanned < maxSectors && hits.count < maxHits {
            let currentLBA = startLBA + scanned
            let toRead = min(UInt64(chunkSectors), maxSectors - scanned)
            let chunkOffset = currentLBA * UInt64(sectorSize)
            let data = try readBytes(path: path, offset: chunkOffset, length: Int(toRead) * sectorSize)
            if data.isEmpty { break }

            let combined: Data
            let baseOffset: UInt64
            if !tail.isEmpty {
                var buf = Data()
                buf.reserveCapacity(tail.count + data.count)
                buf.append(tail)
                buf.append(data)
                combined = buf
                baseOffset = chunkOffset - UInt64(tail.count)
            } else {
                combined = data
                baseOffset = chunkOffset
            }

            var searchRange = combined.startIndex..<combined.endIndex
            while let found = combined.range(of: pattern, options: [], in: searchRange), hits.count < maxHits {
                let relOffset = found.lowerBound - combined.startIndex
                let absOffset = baseOffset + UInt64(relOffset)
                if seenOffsets.insert(absOffset).inserted {
                    let hitLBA = absOffset / UInt64(sectorSize)
                    let inSector = Int(absOffset % UInt64(sectorSize))
                    let snippetEnd = min(combined.endIndex, found.lowerBound + 24)
                    let snippet = combined[found.lowerBound..<snippetEnd].map { String(format: "%02X", $0) }.joined(separator: " ")

                    hits.append(SectorSearchHit(
                        lba: hitLBA,
                        offsetInSector: inSector,
                        absoluteOffset: absOffset,
                        preview: snippet
                    ))
                }
                searchRange = (found.lowerBound + 1)..<combined.endIndex
            }

            if overlap > 0 {
                tail = Data(combined.suffix(min(overlap, combined.count)))
            }
            if data.count < chunkBytes { break }
            scanned += toRead
        }
        return hits
    }
}

/// Pure binary parsers for MBR (LBA 0), GPT Header (LBA 1), GPT Entries (LBA 2..33), and Hex+ASCII formatting.
public enum SectorParser {
    public static let knownGPTTypeGUIDs: [String: String] = [
        "C12A7328-F81F-11D2-BA4B-00A0C93EC93B": "EFI System Partition",
        "7C3457EF-0000-11AA-AA11-00306543ECAC": "Apple APFS Container",
        "48465300-0000-11AA-AA11-00306543ECAC": "Apple HFS/HFS+",
        "426F6F74-0000-11AA-AA11-00306543ECAC": "Apple Boot / Recovery",
        "EBD0A0A2-B9E5-4433-87C0-68B6B72699C7": "Microsoft Basic Data (NTFS/ExFAT/FAT)",
        "E3C9E316-0B5C-4DB8-817D-F92DF00215AE": "Microsoft Reserved (MSR)",
        "0FC63DAF-8483-4772-8E79-3D69D8477DE4": "Linux Filesystem",
        "0657FD6D-A4AB-43C4-84E5-0933C84B4F4F": "Linux Swap"
    ]

    public static func parseMBR(_ sector0: Data) -> MBRHeaderInfo? {
        guard sector0.count >= 512 else { return nil }
        let start = sector0.startIndex
        let sig = readUInt16LE(sector0, offset: 510)
        var protective = false
        var activeCount = 0

        for i in 0..<4 {
            let base = start + 446 + i * 16
            let partitionType = sector0[base + 4]
            if partitionType != 0 {
                activeCount += 1
            }
            if partitionType == 0xEE {
                protective = true
            }
        }

        return MBRHeaderInfo(
            bootSignature: sig,
            isValidSignature: sig == 0xAA55,
            isProtectiveGPT: protective,
            activePartitionCount: activeCount
        )
    }

    public static func parseGPTHeader(_ sector1: Data) -> GPTHeaderInfo? {
        guard sector1.count >= 92 else { return nil }
        let start = sector1.startIndex
        let sigData = sector1[start..<(start + 8)]
        let sig = String(data: sigData, encoding: .ascii) ?? ""
        guard sig == "EFI PART" else { return nil }

        let revision = readUInt32LE(sector1, offset: 8)
        let headerSize = readUInt32LE(sector1, offset: 12)
        let currentLBA = readUInt64LE(sector1, offset: 24)
        let backupLBA = readUInt64LE(sector1, offset: 32)
        let firstUsableLBA = readUInt64LE(sector1, offset: 40)
        let lastUsableLBA = readUInt64LE(sector1, offset: 48)
        let diskGUID = formatMixedEndianGUID(sector1[(start + 56)..<(start + 72)])
        let entryStartLBA = readUInt64LE(sector1, offset: 72)
        let numEntries = readUInt32LE(sector1, offset: 80)
        let entrySize = readUInt32LE(sector1, offset: 84)

        return GPTHeaderInfo(
            signature: sig,
            revision: revision,
            headerSize: headerSize,
            currentLBA: currentLBA,
            backupLBA: backupLBA,
            firstUsableLBA: firstUsableLBA,
            lastUsableLBA: lastUsableLBA,
            partitionEntryStartLBA: entryStartLBA,
            numberOfPartitionEntries: numEntries,
            sizeOfPartitionEntry: entrySize,
            diskGUID: diskGUID
        )
    }

    /// Parses 128-byte GPT partition entries from raw entry array bytes (LBA 2..33).
    public static func parseGPTEntries(_ data: Data, entrySize: Int = 128) -> [GPTPartitionEntry] {
        guard entrySize >= 128 else { return [] }
        let start = data.startIndex
        let count = data.count / entrySize
        var entries: [GPTPartitionEntry] = []

        for i in 0..<count {
            let relBase = i * entrySize
            let absBase = start + relBase
            let typeBytes = data[absBase..<(absBase + 16)]
            // All-zero Type GUID means unused entry
            if typeBytes.allSatisfy({ $0 == 0 }) { continue }

            let typeGUID = formatMixedEndianGUID(typeBytes)
            let uniqueGUID = formatMixedEndianGUID(data[(absBase + 16)..<(absBase + 32)])
            let firstLBA = readUInt64LE(data, offset: relBase + 32)
            let lastLBA = readUInt64LE(data, offset: relBase + 40)
            let attributes = readUInt64LE(data, offset: relBase + 48)
            let nameData = data[(absBase + 56)..<(absBase + 128)]
            let name = decodeUTF16LE(nameData)

            entries.append(GPTPartitionEntry(
                index: i + 1,
                typeGUID: typeGUID,
                typeName: knownGPTTypeGUIDs[typeGUID] ?? "未知分区类型",
                uniqueGUID: uniqueGUID,
                firstLBA: firstLBA,
                lastLBA: lastLBA,
                attributes: attributes,
                name: name
            ))
        }
        return entries
    }

    /// Parse a user-entered hex string like `"45 46 49 20"` into `Data`.
    public static func parseHexString(_ hex: String) -> Data? {
        let cleaned = hex.replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "0x", with: "")
            .replacingOccurrences(of: "\n", with: "")
        guard cleaned.count >= 2, cleaned.count % 2 == 0 else { return nil }
        var bytes = [UInt8]()
        var idx = cleaned.startIndex
        while idx < cleaned.endIndex {
            let next = cleaned.index(idx, offsetBy: 2)
            guard let byte = UInt8(cleaned[idx..<next], radix: 16) else { return nil }
            bytes.append(byte)
            idx = next
        }
        return Data(bytes)
    }

    /// Formats raw sector bytes into a classic 16-bytes-per-row Hex + ASCII view.
    public static func formatHexDump(_ data: Data, baseOffset: UInt64 = 0) -> String {
        let bytes = [UInt8](data)
        var lines: [String] = []
        lines.reserveCapacity((bytes.count + 15) / 16)

        for rowStart in stride(from: 0, to: bytes.count, by: 16) {
            let rowEnd = min(rowStart + 16, bytes.count)
            let address = String(format: "%08llX", baseOffset + UInt64(rowStart))

            var hexParts: [String] = []
            var ascii = ""
            for i in rowStart..<(rowStart + 16) {
                if i < rowEnd {
                    let b = bytes[i]
                    hexParts.append(String(format: "%02X", b))
                    ascii.append((32...126).contains(b) ? Character(UnicodeScalar(b)) : ".")
                } else {
                    hexParts.append("  ")
                    ascii.append(" ")
                }
                if i == rowStart + 7 {
                    hexParts.append("")
                }
            }
            lines.append("\(address)  \(hexParts.joined(separator: " "))  |\(ascii)|")
        }
        return lines.joined(separator: "\n")
    }

    private static func decodeUTF16LE(_ data: Data) -> String {
        var units: [UInt16] = []
        let start = data.startIndex
        for i in stride(from: 0, to: data.count - 1, by: 2) {
            let u = UInt16(data[start + i]) | (UInt16(data[start + i + 1]) << 8)
            if u == 0 { break }
            units.append(u)
        }
        return String(decoding: units, as: UTF16.self)
    }

    private static func readUInt16LE(_ data: Data, offset: Int) -> UInt16 {
        let i = data.startIndex + offset
        return UInt16(data[i]) | (UInt16(data[i + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, offset: Int) -> UInt32 {
        let i = data.startIndex + offset
        return UInt32(data[i])
            | (UInt32(data[i + 1]) << 8)
            | (UInt32(data[i + 2]) << 16)
            | (UInt32(data[i + 3]) << 24)
    }

    private static func readUInt64LE(_ data: Data, offset: Int) -> UInt64 {
        let lo = UInt64(readUInt32LE(data, offset: offset))
        let hi = UInt64(readUInt32LE(data, offset: offset + 4))
        return lo | (hi << 32)
    }

    private static func formatMixedEndianGUID(_ data: Data) -> String {
        guard data.count == 16 else { return "Invalid GUID" }
        let start = data.startIndex
        let d1 = readUInt32LE(data, offset: 0)
        let d2 = readUInt16LE(data, offset: 4)
        let d3 = readUInt16LE(data, offset: 6)
        let d4 = String(format: "%02X%02X", data[start + 8], data[start + 9])
        let d5 = (10..<16).map { String(format: "%02X", data[start + $0]) }.joined()
        return String(format: "%08X-%04X-%04X-%@-%@", d1, d2, d3, d4, d5)
    }
}
