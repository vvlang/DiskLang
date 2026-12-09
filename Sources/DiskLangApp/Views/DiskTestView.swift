import SwiftUI
import AppKit
import DiskCore

/// Merged MyDiskTest Next workspace inside DiskLang:
/// 1. Full Read/Write Speed Benchmark (Seq 1MB + 4KB..4MB 11-tier ladder + 4K QD1/QD32)
/// 2. Quick Fake-Capacity / Expansion & Integrity Verification Grid
/// 3. Multi-Round Direct I/O Aging Stress Test + Markdown Report Export
struct DiskTestView: View {
    @Bindable var viewModel: DiskViewModel
    @State private var subTab = 0 // 0 = Speed Benchmark, 1 = Quick Expand, 2 = Aging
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
                Picker("测试模式", selection: $subTab) {
                    Text("🚀 读写速度基准").tag(0)
                    Text("⚡ 扩容与完整性校验").tag(1)
                    Text("🔥 老化拷机测试").tag(2)
                }
                .pickerStyle(.segmented)
                .frame(width: 420)

                Spacer()

                if let mount = targetMountPoint {
                    Label("目标卷：\(mount)", systemImage: "externaldrive.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Label("请先选择一个已挂载的分区或虚拟测试盘", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                Button {
                    exportReport()
                } label: {
                    Label("导出报告", systemImage: "square.and.arrow.up")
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
                Picker("测速数据量:", selection: $benchmarkSizeMB) {
                    Text("64 MB (极速)").tag(64)
                    Text("128 MB (推荐)").tag(128)
                    Text("256 MB").tag(256)
                    Text("512 MB").tag(512)
                    Text("1 GB").tag(1024)
                }
                .frame(width: 190)

                if viewModel.isRunningDiskTest {
                    Button("停止测试", role: .destructive) {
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
                        Label("开始全项基准测速 (Direct I/O)", systemImage: "speedometer")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(targetMountPoint == nil)
                }
                Spacer()
            }

            if let b = viewModel.benchmarkReport {
                // Top KPI cards
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    metricCard("顺序 1MB 持续", write: b.seqWriteMBps, read: b.seqReadMBps, subtitle: b.directIOActive ? "F_NOCACHE 直连" : "标准 I/O")
                    metricCard("64KB 中小块", write: b.block64KWriteMBps, read: b.block64KReadMBps, subtitle: "日常文件传输")
                    metricCard("4K 随机 (QD1)", write: b.rand4KQD1WriteMBps, read: b.rand4KQD1ReadMBps, subtitle: String(format: "写 %.0f / 读 %.0f IOPS", b.rand4KQD1WriteIOPS, b.rand4KQD1ReadIOPS))
                    metricCard("4K 随机 (QD32)", write: b.rand4KQD32WriteMBps, read: b.rand4KQD32ReadMBps, subtitle: String(format: "写 %.0f / 读 %.0f IOPS", b.rand4KQD32WriteIOPS, b.rand4KQD32ReadIOPS))
                }

                // 11-tier ATTO / MyDiskTest Ladder Bars
                let maxSpeed = max(10.0, b.ladder.map { max($0.writeMBps, $0.readMBps) }.max() ?? 100.0)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("4KB ~ 4MB 十一档传输块梯级测速")
                            .font(.caption.bold())
                        Spacer()
                        HStack(spacing: 10) {
                            Label("写入", systemImage: "circle.fill").foregroundStyle(.blue)
                            Label("读取", systemImage: "circle.fill").foregroundStyle(.green)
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

                                    Text(String(format: "写 %6.1f / 读 %6.1f MB/s", row.writeMBps, row.readMBps))
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 170, alignment: .trailing)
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
                    "MyDiskTest 全项读写基准测速",
                    systemImage: "speedometer",
                    description: Text("启用 macOS F_NOCACHE + F_FULLFSYNC 绕过系统缓存，测量顺序 1MB、4KB~4MB 十一档梯级以及 4K 随机 QD1/QD32 并发读写速率与 IOPS。")
                )
            }
        }
    }

    // MARK: - 2. Quick Expand & Integrity Verification Pane

    private var expandPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Picker("校验容量:", selection: $expandSizeMB) {
                    Text("32 MB (快速)").tag(32)
                    Text("64 MB").tag(64)
                    Text("128 MB (推荐)").tag(128)
                    Text("256 MB").tag(256)
                    Text("512 MB").tag(512)
                }
                .frame(width: 180)

                if viewModel.isRunningDiskTest {
                    Button("停止校验", role: .destructive) {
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
                        Label("开始扩容与完整性校验", systemImage: "checkmark.shield.fill")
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
                    Text("正常 \(summary.goodCount) · 慢速 \(summary.slowCount) · 坏块 \(summary.badCount) · 回绕 \(summary.wrappedCount)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(10)
                .background((summary.passed ? Color.green : Color.red).opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            if viewModel.expandCells.isEmpty {
                ContentUnavailableView(
                    "MyDiskTest 扩容盘检测与数据完整性校验",
                    systemImage: "externaldrive.badge.checkmark",
                    description: Text("写入带唯一批次 ID、逻辑偏移与 64 位校验和的非压缩数据，绕过缓存回读比对，精准识别扩容回绕（🟣）、全零黑洞（🔴）与闪存位翻转，测试完毕自动清理临时文件。")
                )
            } else {
                ScrollView {
                    LazyVGrid(columns: gridColumns, spacing: 3) {
                        ForEach(viewModel.expandCells) { cell in
                            RoundedRectangle(cornerRadius: 2)
                                .fill(expandColor(cell.state))
                                .frame(height: 16)
                                .help("区块 #\(cell.id) · 偏移 \(ByteFormat.string(from: cell.offsetBytes)) · \(cell.state.rawValue)" + (cell.note.map { " · \($0)" } ?? ""))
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
                Picker("循环轮次:", selection: $agingRounds) {
                    Text("3 轮").tag(3)
                    Text("5 轮").tag(5)
                    Text("10 轮").tag(10)
                }
                .frame(width: 130)

                Picker("每轮数据量:", selection: $agingSizeMB) {
                    Text("16 MB").tag(16)
                    Text("32 MB").tag(32)
                    Text("64 MB").tag(64)
                    Text("128 MB").tag(128)
                }
                .frame(width: 150)

                if viewModel.isRunningDiskTest {
                    Button("停止拷机", role: .destructive) {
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
                        Label("开始老化拷机测试", systemImage: "flame.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(targetMountPoint == nil)
                }
                Spacer()
            }

            if viewModel.agingResults.isEmpty {
                ContentUnavailableView(
                    "多轮持续读写老化 / 拷机测试",
                    systemImage: "flame",
                    description: Text("连续执行多轮 Direct I/O 写入与完整字节校验，用于观察发热掉速与长期稳定性。")
                )
            } else {
                Table(viewModel.agingResults) {
                    TableColumn("轮次") { r in Text("第 \(r.id) 轮").bold() }
                    TableColumn("写入速度") { r in Text(String(format: "%.2f MB/s", r.writeMBps)).monospacedDigit() }
                    TableColumn("读取速度") { r in Text(String(format: "%.2f MB/s", r.readMBps)).monospacedDigit() }
                    TableColumn("校验错误") { r in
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
                Text(String(format: "写 %.1f", write)).foregroundStyle(.blue)
                Text("/")
                Text(String(format: "读 %.1f", read)).foregroundStyle(.green)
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
        panel.title = "导出磁盘测试报告 (Markdown)"
        if panel.runModal() == .OK, let url = panel.url {
            try? md.write(to: url, atomically: true, encoding: .utf8)
            viewModel.statusMessage = "已导出测试报告：\(url.lastPathComponent)"
        }
    }
}
