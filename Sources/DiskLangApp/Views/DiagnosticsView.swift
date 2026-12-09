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
                ProgressView("正在读取 S.M.A.R.T. 健康信息…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let report = viewModel.smartReport {
                HStack(spacing: 14) {
                    Image(systemName: report.isHealthy ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                        .font(.largeTitle)
                        .foregroundStyle(report.isHealthy ? .green : .red)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(report.modelName) (\(report.deviceIdentifier))")
                            .font(.headline)
                        Text("健康评估：\(report.overallStatus)")
                            .font(.subheadline)
                            .foregroundStyle(report.isHealthy ? .green : .red)
                    }
                    Spacer()
                    if let temp = report.temperatureC {
                        statPill("温度", "\(temp) °C", temp > 65 ? .orange : .blue)
                    }
                    if let hours = report.powerOnHours {
                        statPill("通电时长", "\(hours) h", .primary)
                    }
                    if let used = report.percentageUsed {
                        statPill("寿命损耗", "\(used)%", used > 85 ? .red : .green)
                    }
                }
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 10))

                Table(report.attributes) {
                    TableColumn("健康指标") { attr in
                        Text(attr.name).font(.caption.bold())
                    }
                    TableColumn("当前数值") { attr in
                        Text(attr.value).font(.system(.caption, design: .monospaced))
                    }
                    TableColumn("状态") { attr in
                        Text(attr.status)
                            .font(.caption)
                            .foregroundStyle(attr.status == "正常" || attr.status == "健康" ? .green : .orange)
                    }
                    .width(min: 70, ideal: 90)
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))

                if report.dataSource == "macOS diskutil" {
                    Text("提示：安装 Homebrew 工具 `brew install smartmontools` 后，DiskLang 将自动读取更完整的 NVMe/SATA 温度、通电时长、SSD 寿命损耗与坏块计数。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            } else {
                ContentUnavailableView(
                    "点击「刷新 S.M.A.R.T. 状态」读取硬盘健康报告",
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
}
