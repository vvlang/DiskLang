import SwiftUI
import DiskCore

/// DiskGenius-style Diagnostics Workspace: Bad Sector Color Grid + S.M.A.R.T. Health Monitor.
struct DiagnosticsView: View {
    @Bindable var viewModel: DiskViewModel
    @State private var subTab = 0 // 0 = Surface Bad Sector Grid, 1 = S.M.A.R.T.

    private let gridColumns = Array(repeating: GridItem(.flexible(), spacing: 3), count: 25)

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Picker("诊断模块", selection: $subTab) {
                    Text("坏道检测与表面测速网格").tag(0)
                    Text("S.M.A.R.T. 硬盘健康信息").tag(1)
                }
                .pickerStyle(.segmented)
                .frame(width: 360)

                Spacer()

                if let disk = viewModel.selectedDisk {
                    Label("目标磁盘：\(disk.deviceIdentifier) · \(disk.mediaName)", systemImage: "stethoscope")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if subTab == 0 {
                surfaceScanPane
            } else {
                smartHealthPane
            }
        }
        .padding(14)
        .onChange(of: subTab) { _, newValue in
            if newValue == 1 && viewModel.smartReport == nil {
                viewModel.loadSmartHealth()
            }
        }
    }

    // MARK: - Bad Sector Surface Grid

    private var surfaceScanPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                if viewModel.isSurfaceScanning {
                    Button("停止检测", role: .destructive) {
                        viewModel.stopSurfaceScan()
                    }
                    ProgressView(value: viewModel.surfaceScanProgress)
                        .frame(maxWidth: 240)
                    Text("\(Int(viewModel.surfaceScanProgress * 100))%")
                        .font(.caption.monospacedDigit())
                } else {
                    Button {
                        viewModel.startSurfaceScan(gridCount: 300)
                    } label: {
                        Label("开始坏道表面检测", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(viewModel.selectedDisk == nil)
                }

                Spacer()

                HStack(spacing: 10) {
                    legend("优秀 <10ms", .green)
                    legend("良好 <50ms", .teal)
                    legend("一般 <150ms", .yellow)
                    legend("较慢 <500ms", .orange)
                    legend("坏道/异常", .red)
                }
                .font(.caption2)
            }

            if viewModel.surfaceBlocks.isEmpty {
                ContentUnavailableView(
                    "准备就绪",
                    systemImage: "square.grid.3x3.topleft.filled",
                    description: Text("点击「开始坏道表面检测」顺序读取磁盘块并测量每个扇区响应延迟，以仿 DiskGenius 彩色块状网格直观呈现健康状态。")
                )
            } else {
                ScrollView {
                    LazyVGrid(columns: gridColumns, spacing: 3) {
                        ForEach(viewModel.surfaceBlocks) { block in
                            RoundedRectangle(cornerRadius: 2)
                                .fill(blockColor(block.grade))
                                .frame(height: 16)
                                .help(
                                    block.grade == .pending
                                    ? "区块 #\(block.id): 未检测"
                                    : String(format: "区块 #%d · LBA %llu · 延迟 %.2f ms · %@", block.id, block.startLBA, block.latencyMs, block.grade.rawValue)
                                )
                        }
                    }
                    .padding(10)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }

            if let s = viewModel.surfaceSummary {
                HStack(spacing: 18) {
                    statPill("已扫区块", "\(s.scannedBlocks)/\(s.totalBlocks)", .primary)
                    statPill("优秀", "\(s.excellentCount)", .green)
                    statPill("良好", "\(s.goodCount)", .teal)
                    statPill("一般/较慢", "\(s.normalCount + s.slowCount)", .orange)
                    statPill("坏道/错误", "\(s.badCount)", s.badCount > 0 ? .red : .secondary)
                    Spacer()
                    statPill("平均吞吐", String(format: "%.1f MB/s", s.averageSpeedMBps), .blue)
                }
                .padding(10)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    // MARK: - S.M.A.R.T. Health

    private var smartHealthPane: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button {
                    viewModel.loadSmartHealth()
                } label: {
                    Label("刷新 S.M.A.R.T. 状态", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.borderedProminent)
                .disabled(viewModel.selectedDisk == nil || viewModel.isLoadingSmart)

                Spacer()

                if let report = viewModel.smartReport {
                    Text("数据源：\(report.dataSource)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            if viewModel.isLoadingSmart {
                ProgressView("正在通过 IOKit 读取完整 S.M.A.R.T. 健康信息…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let report = viewModel.smartReport {
                // Header card + KPI summary
                VStack(spacing: 10) {
                    HStack(spacing: 14) {
                        Image(systemName: report.isHealthy ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                            .font(.largeTitle)
                            .foregroundStyle(report.isHealthy ? .green : .red)

                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(report.modelName) (\(report.physicalDiskIdentifier))")
                                .font(.headline)
                            HStack(spacing: 10) {
                                Text("健康状态：\(report.overallStatus)")
                                    .foregroundStyle(report.isHealthy ? .green : .red)
                                if let fw = report.firmwareRevision {
                                    Text("固件：\(fw)").foregroundStyle(.secondary)
                                }
                                if let sn = report.serialNumber {
                                    Text("S/N：\(sn)").foregroundStyle(.secondary)
                                }
                            }
                            .font(.caption)
                        }
                        Spacer()
                        if let score = report.healthScorePct {
                            statPill("剩余健康度", "\(score)%", score >= 80 ? .green : (score >= 50 ? .orange : .red))
                        }
                    }

                    // Rich NVMe KPI Strip
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                        smartMetricTile("当前温度", report.temperatureC.map { "\($0) °C" } ?? "—", (report.temperatureC ?? 0) > 65 ? .orange : .blue)
                        smartMetricTile("累计写入 (TBW)", report.totalBytesWritten.map(ByteFormat.string) ?? "—", .indigo)
                        smartMetricTile("累计读取 (TBR)", report.totalBytesRead.map(ByteFormat.string) ?? "—", .teal)
                        smartMetricTile("通电时长", report.powerOnHours.map { "\($0) h" } ?? "—", .primary)
                        smartMetricTile("通电 / 异常断电", report.powerCycles != nil ? "\(report.powerCycles!) / \(report.unsafeShutdowns ?? 0)" : "—", .primary)
                        smartMetricTile("介质错误", report.mediaErrors.map { "\($0)" } ?? "—", (report.mediaErrors ?? 0) > 0 ? .red : .green)
                    }
                }
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 10))

                Table(report.attributes) {
                    TableColumn("ID") { attr in
                        Text(attr.code).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                    }
                    .width(min: 48, ideal: 56)

                    TableColumn("S.M.A.R.T. 健康指标") { attr in
                        Text(attr.name).font(.caption.bold())
                    }
                    .width(min: 200, ideal: 260)

                    TableColumn("解析数值") { attr in
                        Text(attr.value).font(.system(.caption, design: .monospaced))
                    }
                    .width(min: 140, ideal: 200)

                    TableColumn("原始值 (Raw)") { attr in
                        Text(attr.rawValue).font(.system(.caption2, design: .monospaced)).foregroundStyle(.secondary)
                    }
                    .width(min: 95, ideal: 120)

                    TableColumn("状态") { attr in
                        Text(attr.status)
                            .font(.caption.bold())
                            .foregroundStyle(attr.status == "正常" || attr.status == "健康" ? .green : (attr.status == "异常" ? .red : .orange))
                    }
                    .width(min: 55, ideal: 70)
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))

                if !report.dataSource.contains("IONVMeSMARTInterface") {
                    Text("说明：macOS 内核 IOUSBMassStorageDriver 屏蔽了普通 USB 硬盘盒的 S.M.A.R.T. (SNT/SAT) 透传，因此无法读取内部 SSD 的温度与寿命；已为你展示 USB 桥接主控、协商速率、SCSI 信息与实时 I/O 错误统计。如需读取外置盘完整 S.M.A.R.T.，请使用雷电 3/4 / USB4 (PCIe 隧道) 硬盘盒，或在 Windows/Linux 下通过 smartctl 读取。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            } else {
                ContentUnavailableView(
                    "点击「刷新 S.M.A.R.T. 状态」读取完整硬盘健康报告",
                    systemImage: "heart.text.square"
                )
            }
        }
    }

    private func blockColor(_ grade: SurfaceBlockGrade) -> Color {
        switch grade {
        case .pending: return Color.secondary.opacity(0.18)
        case .excellent: return .green
        case .good: return .teal
        case .normal: return .yellow
        case .slow: return .orange
        case .bad: return .red
        }
    }

    private func legend(_ text: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 10, height: 10)
            Text(text).foregroundStyle(.secondary)
        }
    }

    private func statPill(_ label: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.subheadline.bold().monospacedDigit()).foregroundStyle(color)
        }
    }

    private func smartMetricTile(_ label: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            Text(value).font(.caption.bold().monospacedDigit()).foregroundStyle(color).lineLimit(1)
        }
        .padding(7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .textBackgroundColor).opacity(0.6))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}
