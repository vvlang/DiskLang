import Foundation

/// Known file signatures for raw sector file carving (DiskGenius "按文件类型恢复").
public enum CarvableFileType: String, CaseIterable, Identifiable, Sendable, Codable {
    case jpeg = "JPEG 图片"
    case png = "PNG 图片"
    case gif = "GIF 动图"
    case pdf = "PDF 文档"
    case zip = "ZIP / Office 文档"
    case mp4 = "MP4 / MOV 视频"
    case mp3 = "MP3 音频"
    case sqlite = "SQLite 数据库"

    public var id: String { rawValue }

    public var fileExtension: String {
        switch self {
        case .jpeg: return "jpg"
        case .png: return "png"
        case .gif: return "gif"
        case .pdf: return "pdf"
        case .zip: return "zip"
        case .mp4: return "mp4"
        case .mp3: return "mp3"
        case .sqlite: return "sqlite"
        }
    }

    public var headerBytes: [UInt8] {
        switch self {
        case .jpeg: return [0xFF, 0xD8, 0xFF]
        case .png: return [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        case .gif: return [0x47, 0x49, 0x46, 0x38, 0x39, 0x61] // GIF89a
        case .pdf: return [0x25, 0x50, 0x44, 0x46, 0x2D]       // %PDF-
        case .zip: return [0x50, 0x4B, 0x03, 0x04]             // PK..
        case .mp4: return [0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70] // ....ftyp
        case .mp3: return [0x49, 0x44, 0x33]                   // ID3
        case .sqlite: return Array("SQLite format 3\0".utf8)
        }
    }

    public var footerBytes: [UInt8]? {
        switch self {
        case .jpeg: return [0xFF, 0xD9]
        case .png: return [0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82] // IEND + CRC
        case .gif: return [0x00, 0x3B]
        case .pdf: return Array("%%EOF".utf8)
        default: return nil
        }
    }

    /// Maximum carved file size cap when no footer is found.
    public var maxCarveSizeBytes: Int {
        switch self {
        case .jpeg, .png, .gif: return 8 * 1024 * 1024
        case .pdf, .zip, .sqlite: return 16 * 1024 * 1024
        case .mp4, .mp3: return 32 * 1024 * 1024
        }
    }
}

/// A file candidate discovered during raw sector carving.
public struct CarvedFileHit: Identifiable, Hashable, Sendable {
    public let id = UUID()
    public let type: CarvableFileType
    public let startOffset: UInt64
    public let startLBA: UInt64
    public let estimatedSize: Int
    public let headerPreviewHex: String

    public var suggestedFileName: String {
        String(format: "recovered_LBA%llu_%08llX.%@", startLBA, startOffset, type.fileExtension)
    }

    public init(type: CarvableFileType, startOffset: UInt64, startLBA: UInt64, estimatedSize: Int, headerPreviewHex: String) {
        self.type = type
        self.startOffset = startOffset
        self.startLBA = startLBA
        self.estimatedSize = estimatedSize
        self.headerPreviewHex = headerPreviewHex
    }
}

/// Streaming signature-based file carving engine.
public struct FileCarvingEngine: Sendable {
    public init() {}

    /// Scans a raw image or device path for deleted/embedded files by magic signatures.
    public func scan(
        path: String,
        types: Set<CarvableFileType> = Set(CarvableFileType.allCases),
        sectorSize: Int = 512,
        maxScanBytes: UInt64 = 128 * 1024 * 1024,
        maxHits: Int = 500,
        onProgress: (@Sendable (Double, Int) -> Void)? = nil
    ) throws -> [CarvedFileHit] {
        guard !types.isEmpty else { return [] }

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

        let chunkSize = 1024 * 1024 // 1 MB streaming buffer
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        var offset: UInt64 = 0
        var hits: [CarvedFileHit] = []
        let activeTypes = Array(types)

        while offset < totalToScan && hits.count < maxHits {
            if Task.isCancelled { break }
            let toRead = Int(min(UInt64(chunkSize), totalToScan - offset))
            let bytesRead = read(fd, &buffer, toRead)
            if bytesRead <= 0 { break }

            // Check sector-aligned offsets (512-byte boundaries) for fast & accurate carving
            let strideStep = max(sectorSize, 512)
            for rel in stride(from: 0, to: bytesRead, by: strideStep) {
                if hits.count >= maxHits { break }
                for fileType in activeTypes {
                    let sig = fileType.headerBytes
                    guard rel + sig.count <= bytesRead else { continue }
                    if matches(buffer, at: rel, pattern: sig) {
                        let absOffset = offset + UInt64(rel)
                        let estSize = estimateSize(
                            buffer: buffer,
                            validCount: bytesRead,
                            startRel: rel,
                            fileType: fileType
                        )
                        let previewEnd = min(bytesRead, rel + 16)
                        let hex = buffer[rel..<previewEnd].map { String(format: "%02X", $0) }.joined(separator: " ")
                        hits.append(CarvedFileHit(
                            type: fileType,
                            startOffset: absOffset,
                            startLBA: absOffset / UInt64(strideStep),
                            estimatedSize: estSize,
                            headerPreviewHex: hex
                        ))
                        break
                    }
                }
            }

            offset += UInt64(bytesRead)
            onProgress?(Double(offset) / Double(totalToScan), hits.count)
        }

        onProgress?(1.0, hits.count)
        return hits
    }

    /// Exports a carved file hit from the source disk/image to `outputDirectory`.
    public func exportHit(
        _ hit: CarvedFileHit,
        from sourcePath: String,
        toDirectory outputDirectory: URL,
        sectorSize: Int = 512
    ) throws -> URL {
        let reader = FileRawBlockReader()
        let data = try reader.readBytesAligned(
            path: sourcePath,
            offset: hit.startOffset,
            length: hit.estimatedSize,
            sectorSize: sectorSize
        )
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let dest = outputDirectory.appendingPathComponent(hit.suggestedFileName)
        try data.write(to: dest, options: .atomic)
        return dest
    }

    private func matches(_ buffer: [UInt8], at offset: Int, pattern: [UInt8]) -> Bool {
        for i in 0..<pattern.count {
            if buffer[offset + i] != pattern[i] { return false }
        }
        return true
    }

    internal func estimateSize(
        buffer: [UInt8],
        validCount: Int,
        startRel: Int,
        fileType: CarvableFileType
    ) -> Int {
        if let footer = fileType.footerBytes {
            let searchLimit = min(validCount, startRel + fileType.maxCarveSizeBytes)
            let lower = startRel + fileType.headerBytes.count
            let upper = searchLimit - footer.count
            if lower <= upper {
                for pos in lower...upper {
                    if matches(buffer, at: pos, pattern: footer) {
                        return (pos + footer.count) - startRel
                    }
                }
            }
        }
        return max(fileType.headerBytes.count, min(validCount - startRel, min(fileType.maxCarveSizeBytes, 512 * 1024)))
    }
}
