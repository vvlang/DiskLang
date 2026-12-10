import Foundation

public struct BlockLadderRow: Identifiable, Sendable, Codable {
    public var id: Int { blockBytes }
    public let blockBytes: Int
    public let label: String
    public var writeMBps: Double
    public var readMBps: Double
    public var tested: Bool

    public init(blockBytes: Int, label: String, writeMBps: Double = 0, readMBps: Double = 0, tested: Bool = false) {
        self.blockBytes = blockBytes
        self.label = label
        self.writeMBps = writeMBps
        self.readMBps = readMBps
        self.tested = tested
    }
}

public struct BenchmarkReport: Sendable, Codable {
    public var targetVolume: String
    public var testSizeMB: Int
    public var directIOActive: Bool = false
    public var seqWriteMBps: Double = 0
    public var seqWriteMinMBps: Double = 0
    public var seqWriteMaxMBps: Double = 0
    public var seqReadMBps: Double = 0
    public var seqReadMinMBps: Double = 0
    public var seqReadMaxMBps: Double = 0
    public var block64KWriteMBps: Double = 0
    public var block64KReadMBps: Double = 0
    public var rand4KQD1WriteMBps: Double = 0
    public var rand4KQD1WriteIOPS: Double = 0
    public var rand4KQD1WriteLatMs: Double = 0
    public var rand4KQD1ReadMBps: Double = 0
    public var rand4KQD1ReadIOPS: Double = 0
    public var rand4KQD1ReadLatMs: Double = 0
    public var rand4KQD32WriteMBps: Double = 0
    public var rand4KQD32WriteIOPS: Double = 0
    public var rand4KQD32ReadMBps: Double = 0
    public var rand4KQD32ReadIOPS: Double = 0
    public var ladder: [BlockLadderRow]
    public var writeCurve: [Double] = []
    public var readCurve: [Double] = []

    public init(targetVolume: String, testSizeMB: Int) {
        self.targetVolume = targetVolume
        self.testSizeMB = testSizeMB
        self.ladder = DiskBenchmarkEngine.ladderTiers.map {
            BlockLadderRow(blockBytes: $0.0, label: $0.1)
        }
    }
}

public struct BenchmarkProgress: Sendable {
    public let phase: String
    public let progress: Double
    public let currentSpeedMBps: Double
    public let report: BenchmarkReport
}

/// Full disk read/write benchmark engine ported from MyDiskTest (`benchmark.rs`):
/// 1. Sequential 1MB sustained Write & Read (with speed curve for SLC cache drop-off)
/// 2. 4KB .. 4MB 11-tier transfer block-size ladder (ATTO / MyDiskTest style)
/// 3. 4K Random Write & Read (QD1: MB/s, IOPS, latency)
/// 4. 4K Random Write & Read (QD32 concurrent multi-task: MB/s, IOPS)
public struct DiskBenchmarkEngine: Sendable {
    public static let ladderTiers: [(Int, String, UInt64)] = [
        (4 * 1024, "4 KB", 4 * 1024 * 1024),
        (8 * 1024, "8 KB", 8 * 1024 * 1024),
        (16 * 1024, "16 KB", 16 * 1024 * 1024),
        (32 * 1024, "32 KB", 24 * 1024 * 1024),
        (64 * 1024, "64 KB", 32 * 1024 * 1024),
        (128 * 1024, "128 KB", 32 * 1024 * 1024),
        (256 * 1024, "256 KB", 48 * 1024 * 1024),
        (512 * 1024, "512 KB", 48 * 1024 * 1024),
        (1024 * 1024, "1 MB", 64 * 1024 * 1024),
        (2048 * 1024, "2 MB", 64 * 1024 * 1024),
        (4096 * 1024, "4 MB", 64 * 1024 * 1024)
    ]

    public init() {}

    public func run(
        mountPoint: String,
        testSizeMB: Int = 256,
        onProgress: @escaping @Sendable (BenchmarkProgress) -> Void
    ) throws -> BenchmarkReport {
        let clampedMB = max(16, min(testSizeMB, 4096))
        let targetBytes = UInt64(clampedMB) * 1024 * 1024
        let runID = TestPatternEngine.generateRunID()

        let tempDir = URL(fileURLWithPath: mountPoint)
            .appendingPathComponent(".DiskLang_Bench_\(runID & 0xFFFF_FFFF)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var report = BenchmarkReport(targetVolume: mountPoint, testSizeMB: clampedMB)
        let seqURL = tempDir.appendingPathComponent("bench_seq.bin")
        let seqBlock = 1024 * 1024
        var buf1M = [UInt8](repeating: 0, count: seqBlock)
        TestPatternEngine.fillBuffer(&buf1M, runID: runID, baseOffset: 0)

        let clock = ContinuousClock()

        // 1. Sequential 1MB Sustained Write (0% -> 25%)
        do {
            let wf = try DirectIOFile(path: seqURL.path, create: true, readWrite: true)
            report.directIOActive = wf.unbufferedActive
            let start = clock.now
            var written: UInt64 = 0
            var minW = Double.greatestFiniteMagnitude
            var maxW = 0.0

            while written < targetBytes {
                if Task.isCancelled { return report }
                let t0 = clock.now
                try wf.writeAll(buf1M)
                let dt = Self.seconds(from: t0.duration(to: clock.now))
                let speed = 1.0 / dt
                minW = min(minW, speed)
                maxW = max(maxW, speed)
                written += UInt64(seqBlock)
                if report.writeCurve.count < 120 {
                    report.writeCurve.append(speed)
                }
                let p = 0.25 * (Double(written) / Double(targetBytes))
                onProgress(BenchmarkProgress(phase: "阶段 1/5：顺序 1MB 持续写入测速…", progress: p, currentSpeedMBps: speed, report: report))
            }
            wf.flushToMedia()
            let totalSecs = Self.seconds(from: start.duration(to: clock.now))
            report.seqWriteMBps = Double(clampedMB) / totalSecs
            report.seqWriteMinMBps = minW < Double.greatestFiniteMagnitude ? minW : 0
            report.seqWriteMaxMBps = maxW
        }

        // 2. Sequential 1MB Sustained Read (25% -> 50%)
        do {
            let rf = try DirectIOFile(path: seqURL.path, create: false, readWrite: false)
            let start = clock.now
            var readTotal: UInt64 = 0
            var minR = Double.greatestFiniteMagnitude
            var maxR = 0.0

            while readTotal < targetBytes {
                if Task.isCancelled { return report }
                let t0 = clock.now
                try rf.readExact(into: &buf1M)
                let dt = Self.seconds(from: t0.duration(to: clock.now))
                let speed = 1.0 / dt
                minR = min(minR, speed)
                maxR = max(maxR, speed)
                readTotal += UInt64(seqBlock)
                if report.readCurve.count < 120 {
                    report.readCurve.append(speed)
                }
                let p = 0.25 + 0.25 * (Double(readTotal) / Double(targetBytes))
                onProgress(BenchmarkProgress(phase: "阶段 2/5：顺序 1MB 无缓冲持续读取测速…", progress: p, currentSpeedMBps: speed, report: report))
            }
            let totalSecs = Self.seconds(from: start.duration(to: clock.now))
            report.seqReadMBps = Double(clampedMB) / totalSecs
            report.seqReadMinMBps = minR < Double.greatestFiniteMagnitude ? minR : 0
            report.seqReadMaxMBps = maxR
        }

        // 3. 4KB .. 4MB 11-tier Transfer Block-Size Ladder (50% -> 75%)
        let ladderURL = tempDir.appendingPathComponent("bench_ladder.bin")
        if let lf = try? DirectIOFile(path: ladderURL.path, create: true, readWrite: true) {
            var bigBuf = [UInt8](repeating: 0, count: 4 * 1024 * 1024)
            TestPatternEngine.fillBuffer(&bigBuf, runID: runID ^ 0xA770, baseOffset: 0)

            for (idx, tier) in Self.ladderTiers.enumerated() {
                if Task.isCancelled { return report }
                let blockBytes = tier.0
                let cap = min(targetBytes, tier.2)
                let maxOps = max(1, cap / UInt64(blockBytes))

                try? lf.seekTo(0)
                let tw = clock.now
                var wOps: UInt64 = 0
                while wOps < maxOps && (wOps < 4 || Self.seconds(from: tw.duration(to: clock.now)) < 0.8) {
                    try lf.writeAll(bigBuf, count: blockBytes)
                    wOps += 1
                }
                lf.flushToMedia()
                let wSecs = Self.seconds(from: tw.duration(to: clock.now))
                let wMBps = (Double(wOps) * Double(blockBytes) / (1024.0 * 1024.0)) / wSecs

                try? lf.seekTo(0)
                var rBuf = [UInt8](repeating: 0, count: blockBytes)
                let tr = clock.now
                var rOps: UInt64 = 0
                while rOps < max(1, wOps) && (rOps < 4 || Self.seconds(from: tr.duration(to: clock.now)) < 0.8) {
                    try lf.readExact(into: &rBuf, count: blockBytes)
                    rOps += 1
                }
                let rSecs = Self.seconds(from: tr.duration(to: clock.now))
                let rMBps = (Double(rOps) * Double(blockBytes) / (1024.0 * 1024.0)) / rSecs

                report.ladder[idx].writeMBps = wMBps
                report.ladder[idx].readMBps = rMBps
                report.ladder[idx].tested = true
                if blockBytes == 64 * 1024 {
                    report.block64KWriteMBps = wMBps
                    report.block64KReadMBps = rMBps
                }

                let p = 0.50 + 0.25 * (Double(idx + 1) / Double(Self.ladderTiers.count))
                onProgress(BenchmarkProgress(phase: "阶段 3/5：十一档梯级测速 (\(tier.1))…", progress: p, currentSpeedMBps: max(wMBps, rMBps), report: report))
            }
            try? FileManager.default.removeItem(at: ladderURL)
        }

        // 4. 4K Random QD1 Write & Read (75% -> 90%)
        let max4KSlots = max(1, targetBytes / 4096)
        var buf4K = [UInt8](repeating: 0, count: 4096)
        TestPatternEngine.fillBuffer(&buf4K, runID: runID ^ 0x4096, baseOffset: 0)
        var rng = runID | 1
        func next4KOffset() -> UInt64 {
            rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17
            return (rng % max4KSlots) * 4096
        }

        if let f4k = try? DirectIOFile(path: seqURL.path, create: false, readWrite: true) {
            let tw = clock.now
            var wOps: UInt64 = 0
            while wOps < 1024 && (wOps < 16 || Self.seconds(from: tw.duration(to: clock.now)) < 1.8) {
                if Task.isCancelled { return report }
                try f4k.writeAt(offset: next4KOffset(), bytes: buf4K)
                wOps += 1
            }
            f4k.flushToMedia()
            let wSecs = Self.seconds(from: tw.duration(to: clock.now))
            report.rand4KQD1WriteIOPS = Double(wOps) / wSecs
            report.rand4KQD1WriteMBps = (Double(wOps) * 4.0 / 1024.0) / wSecs
            report.rand4KQD1WriteLatMs = wOps > 0 ? (wSecs * 1000.0) / Double(wOps) : 0
            onProgress(BenchmarkProgress(phase: "阶段 4/5：4K 随机读写 (QD1)…", progress: 0.83, currentSpeedMBps: report.rand4KQD1WriteMBps, report: report))

            let tr = clock.now
            var rOps: UInt64 = 0
            while rOps < 2048 && (rOps < 32 || Self.seconds(from: tr.duration(to: clock.now)) < 1.8) {
                if Task.isCancelled { return report }
                try f4k.readAt(offset: next4KOffset(), into: &buf4K)
                rOps += 1
            }
            let rSecs = Self.seconds(from: tr.duration(to: clock.now))
            report.rand4KQD1ReadIOPS = Double(rOps) / rSecs
            report.rand4KQD1ReadMBps = (Double(rOps) * 4.0 / 1024.0) / rSecs
            report.rand4KQD1ReadLatMs = rOps > 0 ? (rSecs * 1000.0) / Double(rOps) : 0
            onProgress(BenchmarkProgress(phase: "阶段 4/5：4K 随机读写 (QD1) 完成", progress: 0.90, currentSpeedMBps: report.rand4KQD1ReadMBps, report: report))
        }

        // 5. 4K Random QD32 Concurrent Write & Read (90% -> 100%)
        if Task.isCancelled { return report }
        let (qd32WMB, qd32WIOPS) = runQD32Phase(path: seqURL.path, maxSlots: max4KSlots, seed: runID ^ 0x3232, isWrite: true)
        report.rand4KQD32WriteMBps = qd32WMB
        report.rand4KQD32WriteIOPS = qd32WIOPS
        onProgress(BenchmarkProgress(phase: "阶段 5/5：4K 随机高并发 (QD32)…", progress: 0.95, currentSpeedMBps: qd32WMB, report: report))

        if Task.isCancelled { return report }
        let (qd32RMB, qd32RIOPS) = runQD32Phase(path: seqURL.path, maxSlots: max4KSlots, seed: runID ^ 0x6432, isWrite: false)
        report.rand4KQD32ReadMBps = qd32RMB
        report.rand4KQD32ReadIOPS = qd32RIOPS
        onProgress(BenchmarkProgress(phase: "全项基准测速完成", progress: 1.0, currentSpeedMBps: qd32RMB, report: report))

        return report
    }

    private final class LockedCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value: UInt64 = 0
        func add(_ delta: UInt64) {
            lock.lock(); value += delta; lock.unlock()
        }
        func get() -> UInt64 {
            lock.lock(); defer { lock.unlock() }; return value
        }
    }

    private final class LockedFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        func cancel() {
            lock.lock(); cancelled = true; lock.unlock()
        }
        func isCancelled() -> Bool {
            lock.lock(); defer { lock.unlock() }; return cancelled
        }
    }

    private func runQD32Phase(path: String, maxSlots: UInt64, seed: UInt64, isWrite: Bool) -> (Double, Double) {
        let workers = min(32, max(1, Int(maxSlots / 4)))
        let slotsPerWorker = max(1, maxSlots / UInt64(workers))
        let group = DispatchGroup()
        let queue = DispatchQueue(label: "com.aiyeon.disklang.qd32", attributes: .concurrent)
        let counter = LockedCounter()
        let cancelFlag = LockedFlag()
        let start = ContinuousClock().now

        for w in 0..<workers {
            group.enter()
            queue.async {
                defer { group.leave() }
                guard let file = try? DirectIOFile(path: path, create: false, readWrite: isWrite) else { return }
                var buf = [UInt8](repeating: 0, count: 4096)
                if isWrite {
                    TestPatternEngine.fillBuffer(&buf, runID: seed, baseOffset: UInt64(w) * 4096)
                }
                var rng = (seed ^ (UInt64(w + 1) &* 0x9E37_79B9_7F4A_7C15)) | 1
                var localOps: UInt64 = 0
                let clock = ContinuousClock()
                while localOps < 128 && !cancelFlag.isCancelled() && Self.seconds(from: start.duration(to: clock.now)) < 1.5 {
                    rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17
                    let off = (UInt64(w) * slotsPerWorker + (rng % slotsPerWorker)) * 4096
                    do {
                        if isWrite {
                            try file.writeAt(offset: off, bytes: buf)
                        } else {
                            try file.readAt(offset: off, into: &buf)
                        }
                        localOps += 1
                    } catch {
                        break
                    }
                }
                if isWrite && !cancelFlag.isCancelled() { file.flushToMedia() }
                counter.add(localOps)
            }
        }

        while group.wait(timeout: .now() + .milliseconds(100)) == .timedOut {
            if Task.isCancelled {
                cancelFlag.cancel()
            }
        }
        let secs = Self.seconds(from: start.duration(to: ContinuousClock().now))
        let totalOps = counter.get()
        let iops = Double(totalOps) / secs
        let mbps = (Double(totalOps) * 4.0 / 1024.0) / secs
        return (mbps, iops)
    }

    private static func seconds(from duration: Duration) -> Double {
        max(1e-6, Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18)
    }
}
