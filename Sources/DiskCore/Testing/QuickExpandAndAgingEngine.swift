import Foundation

public enum ExpandCellState: String, Sendable, Codable {
    case untested = "未测"
    case written = "已写待校"
    case good = "正常"
    case slow = "慢速预警"
    case bad = "坏块/黑洞"
    case wrapped = "扩容回绕"
}

public struct ExpandBlockCell: Identifiable, Sendable, Codable {
    public let id: Int
    public let offsetBytes: UInt64
    public var state: ExpandCellState
    public var writeMBps: Double
    public var readMBps: Double
    public var note: String?

    public init(id: Int, offsetBytes: UInt64, state: ExpandCellState = .untested, writeMBps: Double = 0, readMBps: Double = 0, note: String? = nil) {
        self.id = id
        self.offsetBytes = offsetBytes
        self.state = state
        self.writeMBps = writeMBps
        self.readMBps = readMBps
        self.note = note
    }
}

public struct ExpandTestSummary: Sendable, Codable {
    public let passed: Bool
    public let isFakeCapacity: Bool
    public let testedBytes: UInt64
    public let goodCount: Int
    public let slowCount: Int
    public let badCount: Int
    public let wrappedCount: Int
    public let avgWriteMBps: Double
    public let avgReadMBps: Double
    public let verdictTitle: String
    public let verdictDetail: String
}

/// MyDiskTest-style Quick Fake-Capacity / Expansion & Integrity Verification Engine.
/// Writes non-compressible self-verifying 1 MiB blocks with Direct I/O (`F_NOCACHE` + `F_FULLFSYNC`),
/// then reads every block back bypassing cache to detect fake-capacity wrap-around, 0x00/0xFF black holes, and NAND bit-flips.
public struct QuickExpandTester: Sendable {
    public init() {}

    public func run(
        mountPoint: String,
        testSizeMB: Int = 128,
        slowThresholdMBps: Double = 10.0,
        onUpdate: @escaping @Sendable ([ExpandBlockCell], Double, String) -> Void
    ) throws -> ExpandTestSummary {
        let clampedMB = max(8, min(testSizeMB, 4096))
        let totalBlocks = clampedMB // 1 MiB per block
        let runID = TestPatternEngine.generateRunID()

        let tempDir = URL(fileURLWithPath: mountPoint)
            .appendingPathComponent(".DiskLang_Expand_\(runID & 0xFFFF_FFFF)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("expand_verify.bin")
        var cells = (0..<totalBlocks).map {
            ExpandBlockCell(id: $0, offsetBytes: UInt64($0) * 1024 * 1024)
        }
        onUpdate(cells, 0.0, "阶段 1/2：无缓冲写入自校验指纹数据…")

        let ioSize = 1024 * 1024
        var wBuf = [UInt8](repeating: 0, count: ioSize)
        let clock = ContinuousClock()
        let writeStart = clock.now
        var writtenBlocks = 0

        do {
            let wf = try DirectIOFile(path: fileURL.path, create: true, readWrite: true)
            for idx in 0..<totalBlocks {
                if Task.isCancelled { break }
                let offset = UInt64(idx) * UInt64(ioSize)
                TestPatternEngine.fillBuffer(&wBuf, runID: runID, baseOffset: offset)
                let t0 = clock.now
                do {
                    try wf.writeAll(wBuf)
                    let dt = Self.seconds(from: t0.duration(to: clock.now))
                    cells[idx].state = .written
                    cells[idx].writeMBps = 1.0 / dt
                    writtenBlocks += 1
                } catch {
                    cells[idx].state = .bad
                    cells[idx].note = "写入失败: \(error.localizedDescription)"
                    break
                }
                if idx % 4 == 0 || idx == totalBlocks - 1 {
                    onUpdate(cells, 0.5 * Double(idx + 1) / Double(totalBlocks), "阶段 1/2：正在写入 \(idx + 1)/\(totalBlocks) MB…")
                }
            }
            wf.flushToMedia()
        }

        let avgWrite = Double(writtenBlocks) / Self.seconds(from: writeStart.duration(to: clock.now))

        // Phase 2: Unbuffered read-back verification
        onUpdate(cells, 0.5, "阶段 2/2：绕过缓存逐块回读校验…")
        var rBuf = [UInt8](repeating: 0, count: ioSize)
        let readStart = clock.now
        var good = 0, slow = 0, bad = 0, wrapped = 0
        var firstIssue: String?

        if writtenBlocks > 0 {
            let rf = try DirectIOFile(path: fileURL.path, create: false, readWrite: false)
            for idx in 0..<writtenBlocks {
                if Task.isCancelled { break }
                let offset = UInt64(idx) * UInt64(ioSize)
                let t0 = clock.now
                do {
                    try rf.readExact(into: &rBuf)
                    let dt = Self.seconds(from: t0.duration(to: clock.now))
                    let speed = 1.0 / dt
                    cells[idx].readMBps = speed

                    switch TestPatternEngine.verifyBuffer(rBuf, runID: runID, baseOffset: offset) {
                    case .ok:
                        if speed < slowThresholdMBps {
                            cells[idx].state = .slow
                            cells[idx].note = String(format: "校验通过但读取偏慢 (%.1f MB/s)", speed)
                            slow += 1
                        } else {
                            cells[idx].state = .good
                            good += 1
                        }
                    case .wrapped(let exp, let found):
                        cells[idx].state = .wrapped
                        let msg = "偏移 \(ByteFormat.string(from: exp)) 读回 \(ByteFormat.string(from: found)) 的数据（扩容回绕！）"
                        cells[idx].note = msg
                        if firstIssue == nil { firstIssue = msg }
                        wrapped += 1
                    case .zeroFilled:
                        cells[idx].state = .bad
                        let msg = "偏移 \(ByteFormat.string(from: offset)) 读回全 0x00（疑似扩容黑洞）"
                        cells[idx].note = msg
                        if firstIssue == nil { firstIssue = msg }
                        bad += 1
                    case .ffFilled:
                        cells[idx].state = .bad
                        let msg = "偏移 \(ByteFormat.string(from: offset)) 读回全 0xFF（未映射闪存区）"
                        cells[idx].note = msg
                        if firstIssue == nil { firstIssue = msg }
                        bad += 1
                    case .corrupted(let reason):
                        cells[idx].state = .bad
                        cells[idx].note = reason
                        if firstIssue == nil { firstIssue = reason }
                        bad += 1
                    }
                } catch {
                    cells[idx].state = .bad
                    cells[idx].note = "读取失败: \(error.localizedDescription)"
                    bad += 1
                }

                if idx % 4 == 0 || idx == writtenBlocks - 1 {
                    onUpdate(cells, 0.5 + 0.5 * Double(idx + 1) / Double(writtenBlocks), "阶段 2/2：正在校验 \(idx + 1)/\(writtenBlocks) MB…")
                }
            }
        }

        let avgRead = Double(writtenBlocks) / Self.seconds(from: readStart.duration(to: clock.now))
        let wasCancelled = Task.isCancelled
        let isFake = wrapped > 0 || bad >= 3
        let passed = (!wasCancelled && wrapped == 0 && bad == 0 && writtenBlocks == totalBlocks)
        let title: String
        let detail: String
        if wasCancelled {
            title = "⏹ 已取消扩容校验"
            detail = String(format: "任务在完成前被取消（已写入 %d / %d MB，正常 %d / 坏块 %d / 回绕 %d）。", writtenBlocks, totalBlocks, good + slow, bad, wrapped)
        } else if passed {
            title = "✅ 校验通过：未发现扩容或坏块"
            detail = String(format: "共写入并校验 %d MB，全部通过（平均写 %.1f MB/s，读 %.1f MB/s）。", writtenBlocks, avgWrite, avgRead)
        } else if isFake {
            title = "🚨 警告：疑似扩容盘或严重坏块！"
            detail = firstIssue ?? "发现 \(wrapped) 处扩容回绕、\(bad) 处数据校验失败。"
        } else {
            title = "⚠️ 发现少量坏块或读取异常"
            detail = firstIssue ?? "共发现 \(bad) 个校验失败块。"
        }

        return ExpandTestSummary(
            passed: passed,
            isFakeCapacity: isFake,
            testedBytes: UInt64(writtenBlocks) * UInt64(ioSize),
            goodCount: good,
            slowCount: slow,
            badCount: bad,
            wrappedCount: wrapped,
            avgWriteMBps: avgWrite,
            avgReadMBps: avgRead,
            verdictTitle: title,
            verdictDetail: detail
        )
    }

    private static func seconds(from duration: Duration) -> Double {
        max(1e-6, Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18)
    }
}

public struct AgingRoundResult: Identifiable, Sendable, Codable {
    public let id: Int
    public let writeMBps: Double
    public let readMBps: Double
    public let errorCount: Int
}

/// Multi-round Direct I/O Aging / Stress Tester ported from MyDiskTest (`aging.rs`).
public struct DiskAgingTester: Sendable {
    public init() {}

    public func run(
        mountPoint: String,
        rounds: Int = 3,
        sizePerRoundMB: Int = 32,
        onRoundComplete: @escaping @Sendable (AgingRoundResult, Double) -> Void
    ) throws -> [AgingRoundResult] {
        let totalRounds = max(1, min(rounds, 20))
        let mb = max(4, min(sizePerRoundMB, 512))
        let runID = TestPatternEngine.generateRunID()

        let tempDir = URL(fileURLWithPath: mountPoint)
            .appendingPathComponent(".DiskLang_Aging_\(runID & 0xFFFF_FFFF)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("aging.bin")
        let ioSize = 1024 * 1024
        var wBuf = [UInt8](repeating: 0, count: ioSize)
        var rBuf = [UInt8](repeating: 0, count: ioSize)
        var results: [AgingRoundResult] = []
        let clock = ContinuousClock()

        for round in 1...totalRounds {
            if Task.isCancelled { break }
            let roundID = runID ^ UInt64(round)

            let tw = clock.now
            var writtenThisRound = 0
            do {
                let wf = try DirectIOFile(path: fileURL.path, create: true, readWrite: true)
                for idx in 0..<mb {
                    if Task.isCancelled { break }
                    TestPatternEngine.fillBuffer(&wBuf, runID: roundID, baseOffset: UInt64(idx) * UInt64(ioSize))
                    try wf.writeAll(wBuf)
                    writtenThisRound += 1
                }
                wf.flushToMedia()
            }
            if Task.isCancelled { break }
            let wDur = tw.duration(to: clock.now)
            let wMBps = Double(writtenThisRound) / max(1e-6, Double(wDur.components.seconds) + Double(wDur.components.attoseconds) / 1e18)

            let tr = clock.now
            var errors = 0
            var readThisRound = 0
            do {
                let rf = try DirectIOFile(path: fileURL.path, create: false, readWrite: false)
                for idx in 0..<writtenThisRound {
                    if Task.isCancelled { break }
                    try rf.readExact(into: &rBuf)
                    readThisRound += 1
                    if TestPatternEngine.verifyBuffer(rBuf, runID: roundID, baseOffset: UInt64(idx) * UInt64(ioSize)) != .ok {
                        errors += 1
                    }
                }
            }
            if Task.isCancelled { break }
            let rDur = tr.duration(to: clock.now)
            let rMBps = Double(readThisRound) / max(1e-6, Double(rDur.components.seconds) + Double(rDur.components.attoseconds) / 1e18)

            let res = AgingRoundResult(id: round, writeMBps: wMBps, readMBps: rMBps, errorCount: errors)
            results.append(res)
            onRoundComplete(res, Double(round) / Double(totalRounds))
        }

        return results
    }
}

/// Generates shareable Markdown reports for Benchmark & Expansion tests (by DiskLang / AIYeon).
public enum DiskTestReportExporter {
    public static func formatMarkdown(
        targetPath: String,
        benchmark: BenchmarkReport?,
        expand: ExpandTestSummary?,
        aging: [AgingRoundResult]
    ) -> String {
        var lines: [String] = [
            "# DiskLang 磁盘测试报告",
            "",
            "- **软件**: DiskLang (Developer: AIYeon)",
            "- **测试时间**: \(ISO8601DateFormatter().string(from: Date()))",
            "- **目标路径**: `\(targetPath)`",
            ""
        ]

        if let b = benchmark {
            lines.append("## 1. 全项读写速度基准测试 (\(b.testSizeMB) MB, Direct I/O: \(b.directIOActive ? "已启用" : "回退"))")
            lines.append("")
            lines.append("| 测试项目 | 写入速度 | 读取速度 |")
            lines.append("| :--- | ---: | ---: |")
            lines.append(String(format: "| 顺序 1MB 持续 | %.2f MB/s | %.2f MB/s |", b.seqWriteMBps, b.seqReadMBps))
            lines.append(String(format: "| 64KB 中小块 | %.2f MB/s | %.2f MB/s |", b.block64KWriteMBps, b.block64KReadMBps))
            lines.append(String(format: "| 4K 随机 (QD1) | %.2f MB/s (%.0f IOPS) | %.2f MB/s (%.0f IOPS) |", b.rand4KQD1WriteMBps, b.rand4KQD1WriteIOPS, b.rand4KQD1ReadMBps, b.rand4KQD1ReadIOPS))
            lines.append(String(format: "| 4K 随机 (QD32) | %.2f MB/s (%.0f IOPS) | %.2f MB/s (%.0f IOPS) |", b.rand4KQD32WriteMBps, b.rand4KQD32WriteIOPS, b.rand4KQD32ReadMBps, b.rand4KQD32ReadIOPS))
            lines.append("")
        }

        if let e = expand {
            lines.append("## 2. 扩容与完整性校验")
            lines.append("")
            lines.append("- **结论**: \(e.verdictTitle)")
            lines.append("- **详情**: \(e.verdictDetail)")
            lines.append("- **区块统计**: 正常 \(e.goodCount) / 慢速 \(e.slowCount) / 坏块 \(e.badCount) / 扩容回绕 \(e.wrappedCount)")
            lines.append("")
        }

        if !aging.isEmpty {
            lines.append("## 3. 老化 / 拷机测试 (\(aging.count) 轮)")
            lines.append("")
            lines.append("| 轮次 | 写入速度 | 读取速度 | 校验错误 |")
            lines.append("| :---: | ---: | ---: | ---: |")
            for r in aging {
                lines.append(String(format: "| 第 %d 轮 | %.2f MB/s | %.2f MB/s | %d |", r.id, r.writeMBps, r.readMBps, r.errorCount))
            }
            lines.append("")
        }

        return lines.joined(separator: "\n")
    }
}
