import SwiftUI
import AppKit
import DiskCore

/// Merged MyDiskTest Next workspace inside DiskLang:
/// 1. Full Read/Write Speed Benchmark (Seq 1MB + 4KB..4MB 11-tier ladder + 4K QD1/QD32)
/// 2. Quick Fake-Capacity / Expansion & Integrity Verification Grid
/// 3. Multi-Round Direct I/O Aging Stress Test + Markdown Report Export
struct DiskTestView: View {
    @Environment(AppSettings.self) private var settings
    @Bindable var viewModel: DiskViewModel
    @State private var subTab = 0
    @State private var benchmarkSizeMB = 128
    @State private var expandSizeMB = 64
    @State private var agingRounds = 3
    @State private var agingSizeMB = 32

    private let gridColumns = Array(repeating: GridItem(.flexible(), spacing: 3), count: 20)

    private var targetMountPoint: String? {
        if let partMount = viewModel.selectedPartition?.mountPoint {
            return partMount
        }
        return viewModel.selectedDisk?.displayEntries.first(where: { $0.isMounted })?.mountPoint
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Picker("", selection: $subTab) {
                    Text(settings.t("🚀 读写速度基准", "🚀 Speed Benchmark")).tag(0)
                    Text(settings.t("⚡ 扩容与完整性校验", "⚡ Capacity & Verify")).tag(1)
                    Text(settings.t("🔥 老化拷机测试", "🔥 Aging Stress")).tag(2)
                }
                .pickerStyle(.segmented)
                .frame(width: 440)

                Spacer()

                if let mount = targetMountPoint {
                    Label(settings.t("目标卷：\(mount)", "Volume: \(mount)"), systemImage: "externaldrive.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Label(settings.t("请先选择一个已挂载的分区或虚拟测试盘", "Select a mounted volume first"), systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                Button {
                    exportReport()
                } label: {
                    Label(settings.t("导出报告", "Export"), systemImage: "square.and.arrow.up")
                }
                .controlSize(.small)
                .disabled(viewModel.benchmarkReport == nil && viewModel.expandSummary == nil && viewModel.agingResults.isEmpty)
            }

            switch subTab {
            case 0: benchmarkPane
            case 1: expandPane
            default: agingPane
            }
        }
        .padding(14)
    }

    // MARK: - 1. Speed Benchmark Pane

    private var benchmarkPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Picker(settings.t("测速数据量:", "Test Size:"), selection: $benchmarkSizeMB) {
                    Text(settings.t("64 MB (极速)", "64 MB (Quick)")).tag(64)
                    Text(settings.t("128 MB (推荐)", "128 MB (Default)")).tag(128)
                    Text("256 MB").tag(256)
                    Text("512 MB").tag(512)
                    Text("1 GB").tag(1024)
                }
                .frame(width: 200)

                if viewModel.isRunningDiskTest {
                    Button(settings.t("停止测试", "Stop"), role: .destructive) {
                        viewModel.cancelDiskTest()
                    }
                    ProgressView(value: viewModel.diskTestProgress)
                        .frame(maxWidth: 220)
                    Text(viewModel.diskTestPhase)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Button {
                        if let mount = targetMountPoint {
                            viewModel.startBenchmark(mountPoint: mount, sizeMB: benchmarkSizeMB)
                        }
                    } label: {
                        Label(settings.t("开始全项基准测速 (Direct I/O)", "Start Benchmark (Direct I/O)"), systemImage: "speedometer")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(targetMountPoint == nil)
                }
                Spacer()
            }

            if let b = viewModel.benchmarkReport {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    metricCard(
                        settings.t("顺序 1MB 持续", "Seq 1MB Sustained"),
                        write: b.seqWriteMBps, read: b.seqReadMBps,
                        subtitle: b.directIOActive ? settings.t("F_NOCACHE 直连", "F_NOCACHE Direct") : settings.t("标准 I/O", "Standard I/O")
                    )
                    metricCard(
                        settings.t("64KB 中小块", "64KB Medium Block"),
                        write: b.block64KWriteMBps, read: b.block64KReadMBps,
                        subtitle: settings.t("日常文件传输", "Everyday Transfers")
                    )
                    metricCard(
                        settings.t("4K 随机 (QD1)", "4K Random (QD1)"),
                        write: b.rand4KQD1WriteMBps, read: b.rand4KQD1ReadMBps,
                        subtitle: String(format: settings.t("写 %.0f / 读 %.0f IOPS", "W %.0f / R %.0f IOPS"), b.rand4KQD1WriteIOPS, b.rand4KQD1ReadIOPS)
                    )
                    metricCard(
                        settings.t("4K 随机 (QD32)", "4K Random (QD32)"),
                        write: b.rand4KQD32WriteMBps, read: b.rand4KQD32ReadMBps,
                        subtitle: String(format: settings.t("写 %.0f / 读 %.0f IOPS", "W %.0f / R %.0f IOPS"), b.rand4KQD32WriteIOPS, b.rand4KQD32ReadIOPS)
                    )
                }

                let maxSpeed = max(10.0, b.ladder.map { max($0.writeMBps, $0.readMBps) }.max() ?? 100.0)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(settings.t("4KB ~ 4MB 十一档传输块梯级测速", "4KB – 4MB 11-Tier Block-Size Ladder"))
                            .font(.caption.bold())
                        Spacer()
                        HStack(spacing: 10) {
                            Label(settings.t("写入", "Write"), systemImage: "circle.fill").foregroundStyle(.blue)
                            Label(settings.t("读取", "Read"), systemImage: "circle.fill").foregroundStyle(.green)
                        }
                        .font(.caption2)
                    }

                    ScrollView {
                        VStack(spacing: 5) {
                            ForEach(b.ladder) { row in
                                HStack(spacing: 8) {
                                    Text(row.label)
                                        .font(.system(.caption2, design: .monospaced).bold())
                                        .frame(width: 44, alignment: .trailing)

                                    VStack(alignment: .leading, spacing: 2) {
                                        speedBar(value: row.writeMBps, max: maxSpeed, color: .blue)
                                        speedBar(value: row.readMBps, max: maxSpeed, color: .green)
                                    }

                                    Text(String(format: settings.t("写 %6.1f / 读 %6.1f MB/s", "W %6.1f / R %6.1f MB/s"), row.writeMBps, row.readMBps))
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 175, alignment: .trailing)
                                }
                            }
                        }
                    }
                }
                .padding(10)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                ContentUnavailableView(
                    settings.t("MyDiskTest 全项读写基准测速", "Full Read/Write Speed Benchmark"),
                    systemImage: "speedometer",
                    description: Text(settings.t(
                        "启用 macOS F_NOCACHE + F_FULLFSYNC 绕过系统缓存，测量顺序 1MB、4KB~4MB 十一档梯级以及 4K 随机 QD1/QD32 并发读写速率与 IOPS。",
                        "Uses macOS F_NOCACHE + F_FULLFSYNC to bypass buffer cache and measure Seq 1MB, 4KB–4MB 11-tier ladder, and 4K QD1/QD32 IOPS."
                    ))
                )
            }
        }
    }

    // MARK: - 2. Quick Expand & Integrity Verification Pane

    private var expandPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Picker(settings.t("校验容量:", "Verify Size:"), selection: $expandSizeMB) {
                    Text(settings.t("32 MB (快速)", "32 MB (Quick)")).tag(32)
                    Text("64 MB").tag(64)
                    Text(settings.t("128 MB (推荐)", "128 MB (Default)")).tag(128)
                    Text("256 MB").tag(256)
                    Text("512 MB").tag(512)
                }
                .frame(width: 190)

                if viewModel.isRunningDiskTest {
                    Button(settings.t("停止校验", "Stop"), role: .destructive) {
                        viewModel.cancelDiskTest()
                    }
                    ProgressView(value: viewModel.diskTestProgress)
                        .frame(maxWidth: 220)
                    Text(viewModel.diskTestPhase)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Button {
                        if let mount = targetMountPoint {
                            viewModel.startQuickExpandTest(mountPoint: mount, sizeMB: expandSizeMB)
                        }
                    } label: {
                        Label(settings.t("开始扩容与完整性校验", "Start Capacity & Integrity Check"), systemImage: "checkmark.shield.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(targetMountPoint == nil)
                }
                Spacer()
            }

            if let summary = viewModel.expandSummary {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(summary.verdictTitle)
                            .font(.headline)
                            .foregroundStyle(summary.passed ? .green : .red)
                        Text(summary.verdictDetail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(settings.t(
                        "正常 \(summary.goodCount) · 慢速 \(summary.slowCount) · 坏块 \(summary.badCount) · 回绕 \(summary.wrappedCount)",
                        "OK \(summary.goodCount) · Slow \(summary.slowCount) · Bad \(summary.badCount) · Wrap \(summary.wrappedCount)"
                    ))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(10)
                .background((summary.passed ? Color.green : Color.red).opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            if viewModel.expandCells.isEmpty {
                ContentUnavailableView(
                    settings.t("MyDiskTest 扩容盘检测与数据完整性校验", "Fake-Capacity & Data Integrity Verification"),
                    systemImage: "externaldrive.badge.checkmark",
                    description: Text(settings.t(
                        "写入带唯一批次 ID、逻辑偏移与 64 位校验和的非压缩数据，绕过缓存回读比对，精准识别扩容回绕（🟣）、全零黑洞（🔴）与闪存位翻转，测试完毕自动清理临时文件。",
                        "Writes uncompressible self-verifying blocks with Direct I/O and reads back to catch wrap-around fake flash, 0x00/0xFF black holes, and bit flips."
                    ))
                )
            } else {
                ScrollView {
                    LazyVGrid(columns: gridColumns, spacing: 3) {
                        ForEach(viewModel.expandCells) { cell in
                            RoundedRectangle(cornerRadius: 2)
                                .fill(expandColor(cell.state))
                                .frame(height: 16)
                                .help("#\(cell.id) · \(ByteFormat.string(from: cell.offsetBytes)) · \(cell.state.rawValue)" + (cell.note.map { " · \($0)" } ?? ""))
                        }
                    }
                    .padding(10)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }

    // MARK: - 3. Aging Stress Test Pane

    private var agingPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Picker(settings.t("循环轮次:", "Rounds:"), selection: $agingRounds) {
                    Text(settings.t("3 轮", "3 Rounds")).tag(3)
                    Text(settings.t("5 轮", "5 Rounds")).tag(5)
                    Text(settings.t("10 轮", "10 Rounds")).tag(10)
                }
                .frame(width: 145)

                Picker(settings.t("每轮数据量:", "Per Round:"), selection: $agingSizeMB) {
                    Text("16 MB").tag(16)
                    Text("32 MB").tag(32)
                    Text("64 MB").tag(64)
                    Text("128 MB").tag(128)
                }
                .frame(width: 155)

                if viewModel.isRunningDiskTest {
                    Button(settings.t("停止拷机", "Stop"), role: .destructive) {
                        viewModel.cancelDiskTest()
                    }
                    ProgressView(value: viewModel.diskTestProgress)
                        .frame(maxWidth: 200)
                } else {
                    Button {
                        if let mount = targetMountPoint {
                            viewModel.startAgingTest(mountPoint: mount, rounds: agingRounds, sizeMB: agingSizeMB)
                        }
                    } label: {
                        Label(settings.t("开始老化拷机测试", "Start Aging Stress Test"), systemImage: "flame.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(targetMountPoint == nil)
                }
                Spacer()
            }

            if viewModel.agingResults.isEmpty {
                ContentUnavailableView(
                    settings.t("多轮持续读写老化 / 拷机测试", "Multi-Round Direct I/O Aging Stress Test"),
                    systemImage: "flame",
                    description: Text(settings.t(
                        "连续执行多轮 Direct I/O 写入与完整字节校验，用于观察发热掉速与长期稳定性。",
                        "Runs repeated Direct I/O write & byte-verified read cycles to check thermal throttling and reliability."
                    ))
                )
            } else {
                Table(viewModel.agingResults) {
                    TableColumn(settings.t("轮次", "Round")) { r in
                        Text(settings.t("第 \(r.id) 轮", "Round \(r.id)")).bold()
                    }
                    TableColumn(settings.t("写入速度", "Write Speed")) { r in
                        Text(String(format: "%.2f MB/s", r.writeMBps)).monospacedDigit()
                    }
                    TableColumn(settings.t("读取速度", "Read Speed")) { r in
                        Text(String(format: "%.2f MB/s", r.readMBps)).monospacedDigit()
                    }
                    TableColumn(settings.t("校验错误", "Errors")) { r in
                        Text("\(r.errorCount)")
                            .foregroundStyle(r.errorCount == 0 ? .green : .red)
                            .bold()
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    // MARK: - Helpers

    private func metricCard(_ title: String, write: Double, read: Double, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.bold()).foregroundStyle(.secondary)
            HStack {
                Text(String(format: settings.t("写 %.1f", "W %.1f"), write)).foregroundStyle(.blue)
                Text("/")
                Text(String(format: settings.t("读 %.1f", "R %.1f"), read)).foregroundStyle(.green)
            }
            .font(.subheadline.bold().monospacedDigit())
            Text("\(subtitle) · MB/s").font(.caption2).foregroundStyle(.secondary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func speedBar(value: Double, max: Double, color: Color) -> some View {
        GeometryReader { geo in
            let ratio = CGFloat(Swift.min(1.0, Swift.max(0.02, value / max)))
            RoundedRectangle(cornerRadius: 2)
                .fill(color.gradient)
                .frame(width: geo.size.width * ratio, height: 6)
        }
        .frame(height: 6)
    }

    private func expandColor(_ state: ExpandCellState) -> Color {
        switch state {
        case .untested: return Color.secondary.opacity(0.18)
        case .written: return .blue.opacity(0.7)
        case .good: return .green
        case .slow: return .yellow
        case .bad: return .red
        case .wrapped: return .purple
        }
    }

    private func exportReport() {
        let md = DiskTestReportExporter.formatMarkdown(
            targetPath: targetMountPoint ?? "Unknown",
            benchmark: viewModel.benchmarkReport,
            expand: viewModel.expandSummary,
            aging: viewModel.agingResults
        )
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "DiskLang_Test_Report.md"
        panel.title = settings.t("导出磁盘测试报告 (Markdown)", "Export Disk Test Report (Markdown)")
        if panel.runModal() == .OK, let url = panel.url {
            try? md.write(to: url, atomically: true, encoding: .utf8)
            viewModel.statusMessage = settings.t("已导出测试报告：\(url.lastPathComponent)", "Exported report: \(url.lastPathComponent)")
        }
    }
}
