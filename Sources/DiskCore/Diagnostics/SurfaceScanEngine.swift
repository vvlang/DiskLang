import Foundation

/// Health grade of a scanned surface block (DiskGenius color grid).
public enum SurfaceBlockGrade: String, Sendable, CaseIterable {
    case pending = "未检测"
    case excellent = "优秀 (<10ms)"
    case good = "良好 (<50ms)"
    case normal = "一般 (<150ms)"
    case slow = "较慢 (<500ms)"
    case bad = "严重慢/坏道"
}

/// Result of scanning a single surface block.
public struct SurfaceBlockResult: Identifiable, Sendable {
    public let id: Int
    public let startLBA: UInt64
    public let latencyMs: Double
    public let grade: SurfaceBlockGrade
    public let errorMessage: String?

    public init(id: Int, startLBA: UInt64, latencyMs: Double, grade: SurfaceBlockGrade, errorMessage: String? = nil) {
        self.id = id
        self.startLBA = startLBA
        self.latencyMs = latencyMs
        self.grade = grade
        self.errorMessage = errorMessage
    }
}

/// Summary statistics of a surface scan session.
public struct SurfaceScanSummary: Sendable {
    public let totalBlocks: Int
    public let scannedBlocks: Int
    public let excellentCount: Int
    public let goodCount: Int
    public let normalCount: Int
    public let slowCount: Int
    public let badCount: Int
    public let averageSpeedMBps: Double

    public init(totalBlocks: Int, scannedBlocks: Int, excellentCount: Int, goodCount: Int, normalCount: Int, slowCount: Int, badCount: Int, averageSpeedMBps: Double) {
        self.totalBlocks = totalBlocks
        self.scannedBlocks = scannedBlocks
        self.excellentCount = excellentCount
        self.goodCount = goodCount
        self.normalCount = normalCount
        self.slowCount = slowCount
        self.badCount = badCount
        self.averageSpeedMBps = averageSpeedMBps
    }
}

/// Sequential surface & bad-sector scanner (DiskGenius "坏道检测与修复").
public struct SurfaceScanEngine: Sendable {
    public init() {}

    public func scan(
        path: String,
        gridBlockCount: Int = 300,
        sectorSize: Int = 512,
        maxScanBytes: UInt64 = 256 * 1024 * 1024,
        onBlockScanned: @escaping @Sendable (SurfaceBlockResult, Double) -> Void
    ) throws -> SurfaceScanSummary {
        let fd = open(path, O_RDONLY)
        if fd < 0 {
            let err = String(cString: strerror(errno))
            throw DiskCoreError.rawAccessDenied("\(path): \(err)")
        }
        defer { close(fd) }

        // Bypass macOS Unified Buffer Cache so repeated surface scans measure real media latency
        _ = fcntl(fd, F_NOCACHE, 1)
        _ = fcntl(fd, F_RDAHEAD, 0)

        let detectedSize = FileRawBlockReader.queryFileOrDeviceSize(fd: fd)
        let totalBytes: UInt64 = detectedSize > 0 ? min(detectedSize, maxScanBytes) : maxScanBytes
        guard totalBytes > 0 else {
            throw DiskCoreError.invalidInput("目标磁盘或镜像大小为 0")
        }

        let align = UInt64(max(sectorSize, 512))
        let blockCount = max(1, gridBlockCount)
        // Align both stride and read length to exact multiples of `sectorSize` so `/dev/rdisk*` never fails with EINVAL
        let rawBytesPerBlock = max(align, totalBytes / UInt64(blockCount))
        let bytesPerBlock = max(align, (rawBytesPerBlock / align) * align)
        let maxChunk = (UInt64(1024 * 1024) / align) * align
        let readChunkSize = Int(min(bytesPerBlock, maxChunk)) // Up to 1 MB per grid cell, sector-aligned
        var buffer = [UInt8](repeating: 0, count: readChunkSize)

        var excellent = 0, good = 0, normal = 0, slow = 0, bad = 0
        var scanned = 0
        var totalBytesRead: UInt64 = 0
        let clock = ContinuousClock()
        let scanStart = clock.now

        for idx in 0..<blockCount {
            if Task.isCancelled { break }
            let offset = UInt64(idx) * bytesPerBlock
            if offset >= totalBytes { break }
            let startLBA = offset / UInt64(max(sectorSize, 1))

            let blockStart = clock.now
            let seekRes = lseek(fd, off_t(offset), SEEK_SET)
            var blockResult: SurfaceBlockResult

            if seekRes < 0 {
                let err = String(cString: strerror(errno))
                bad += 1
                blockResult = SurfaceBlockResult(id: idx, startLBA: startLBA, latencyMs: 999, grade: .bad, errorMessage: err)
            } else {
                let n = read(fd, &buffer, readChunkSize)
                let elapsed = blockStart.duration(to: clock.now)
                let ms = Double(elapsed.components.seconds) * 1000.0
                    + Double(elapsed.components.attoseconds) / 1e15

                if n < 0 {
                    let err = String(cString: strerror(errno))
                    bad += 1
                    blockResult = SurfaceBlockResult(id: idx, startLBA: startLBA, latencyMs: ms, grade: .bad, errorMessage: err)
                } else {
                    totalBytesRead += UInt64(n)
                    let grade = Self.classify(latencyMs: ms)
                    switch grade {
                    case .excellent: excellent += 1
                    case .good: good += 1
                    case .normal: normal += 1
                    case .slow: slow += 1
                    case .bad, .pending: bad += 1
                    }
                    blockResult = SurfaceBlockResult(id: idx, startLBA: startLBA, latencyMs: ms, grade: grade)
                }
            }

            scanned += 1
            let progress = Double(scanned) / Double(blockCount)
            onBlockScanned(blockResult, progress)
        }

        let totalDuration = scanStart.duration(to: clock.now)
        let totalSecs = max(
            0.001,
            Double(totalDuration.components.seconds) + Double(totalDuration.components.attoseconds) / 1e18
        )
        let speedMBps = (Double(totalBytesRead) / (1024.0 * 1024.0)) / totalSecs

        return SurfaceScanSummary(
            totalBlocks: blockCount,
            scannedBlocks: scanned,
            excellentCount: excellent,
            goodCount: good,
            normalCount: normal,
            slowCount: slow,
            badCount: bad,
            averageSpeedMBps: speedMBps
        )
    }

    public static func classify(latencyMs: Double) -> SurfaceBlockGrade {
        switch latencyMs {
        case ..<10: return .excellent
        case 10..<50: return .good
        case 50..<150: return .normal
        case 150..<500: return .slow
        default: return .bad
        }
    }
}
