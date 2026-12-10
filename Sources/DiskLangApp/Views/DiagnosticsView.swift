import SwiftUI
import DiskCore

/// DiskGenius-style Diagnostics Workspace: Bad Sector Color Grid + Native IOKit S.M.A.R.T. Health Monitor.
struct DiagnosticsView: View {
    @Environment(AppSettings.self) private var settings
    @Bindable var viewModel: DiskViewModel
    @State private var subTab = 0

    private let gridColumns = Array(repeating: GridItem(.flexible(), spacing: 3), count: 25)

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Picker("", selection: $subTab) {
                    Text(settings.t("坏道检测与表面测速网格", "Bad Sector Surface Scan")).tag(0)
                    Text(settings.t("S.M.A.R.T. 硬盘健康信息", "S.M.A.R.T. Health")).tag(1)
                }
                .pickerStyle(.segmented)
                .frame(width: 360)

                Spacer()

                if let disk = viewModel.selectedDisk {
                    Label(
                        settings.t("目标磁盘：\(disk.deviceIdentifier) · \(disk.mediaName)", "Target: \(disk.deviceIdentifier) · \(disk.mediaName)"),
                        systemImage: "stethoscope"
                    )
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
                    Button(settings.t("停止检测", "Stop Scan"), role: .destructive) {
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
                        Label(settings.t("开始坏道表面检测", "Start Surface Scan"), systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(viewModel.selectedDisk == nil)
                }

                Spacer()

                HStack(spacing: 10) {
                    legend(settings.t("优秀 <10ms", "Fast <10ms"), .green)
                    legend(settings.t("良好 <50ms", "Good <50ms"), .teal)
                    legend(settings.t("一般 <150ms", "Normal <150ms"), .yellow)
                    legend(settings.t("较慢 <500ms", "Slow <500ms"), .orange)
                    legend(settings.t("坏道/异常", "Bad/Error"), .red)
                }
                .font(.caption2)
            }

            if viewModel.surfaceBlocks.isEmpty {
                ContentUnavailableView(
                    settings.t("准备就绪", "Ready to Scan"),
                    systemImage: "square.grid.3x3.topleft.filled",
                    description: Text(settings.t(
                        "点击「开始坏道表面检测」顺序读取磁盘块并测量每个扇区响应延迟，以仿 DiskGenius 彩色块状网格直观呈现健康状态。",
                        "Sequentially reads disk blocks and measures read latency, visualizing sector health in a color-coded grid."
                    ))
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
                                    ? "#\(block.id): Pending"
                                    : String(format: "#%d · LBA %llu · %.2f ms · %@", block.id, block.startLBA, block.latencyMs, block.grade.rawValue)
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
                    statPill(settings.t("已扫区块", "Scanned"), "\(s.scannedBlocks)/\(s.totalBlocks)", .primary)
                    statPill(settings.t("优秀", "Fast"), "\(s.excellentCount)", .green)
                    statPill(settings.t("良好", "Good"), "\(s.goodCount)", .teal)
                    statPill(settings.t("一般/较慢", "Slow"), "\(s.normalCount + s.slowCount)", .orange)
                    statPill(settings.t("坏道/错误", "Bad"), "\(s.badCount)", s.badCount > 0 ? .red : .secondary)
                    Spacer()
                    statPill(settings.t("平均吞吐", "Avg Speed"), String(format: "%.1f MB/s", s.averageSpeedMBps), .blue)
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
                    Label(settings.t("刷新 S.M.A.R.T. 状态", "Refresh S.M.A.R.T."), systemImage: "arrow.clockwise")
                }
                .buttonStyle(.borderedProminent)
                .disabled(viewModel.selectedDisk == nil || viewModel.isLoadingSmart)

                Spacer()

                if let report = viewModel.smartReport {
                    Text(settings.t("数据源：\(report.dataSource)", "Source: \(report.dataSource)"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            if viewModel.isLoadingSmart {
                ProgressView(settings.t("正在通过 IOKit 读取完整 S.M.A.R.T. 健康信息…", "Reading S.M.A.R.T. telemetry via IOKit…"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let report = viewModel.smartReport {
                VStack(spacing: 10) {
                    HStack(spacing: 14) {
                        Image(systemName: report.isHealthy ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                            .font(.largeTitle)
                            .foregroundStyle(report.isHealthy ? .green : .red)

                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(report.modelName) (\(report.physicalDiskIdentifier))")
                                .font(.headline)
                            HStack(spacing: 10) {
                                Text(settings.t("健康状态：\(report.overallStatus)", "Status: \(report.overallStatus)"))
                                    .foregroundStyle(report.isHealthy ? .green : .red)
                                if let fw = report.firmwareRevision {
                                    Text(settings.t("固件：\(fw)", "FW: \(fw)")).foregroundStyle(.secondary)
                                }
                                if let sn = report.serialNumber {
                                    Text("S/N: \(sn)").foregroundStyle(.secondary)
                                }
                                if let trim = report.trimSupported {
                                    Label(
                                        trim ? settings.t("TRIM 支持", "TRIM: Yes") : settings.t("TRIM 不支持", "TRIM: No"),
                                        systemImage: trim ? "checkmark.circle.fill" : "minus.circle"
                                    )
                                    .foregroundStyle(trim ? .green : .orange)
                                }
                            }
                            .font(.caption)
                        }
                        Spacer()
                        if let score = report.healthScorePct {
                            statPill(settings.t("剩余健康度", "Health"), "\(score)%", score >= 80 ? .green : (score >= 50 ? .orange : .red))
                        }
                    }

                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                        smartMetricTile(settings.t("当前温度", "Temp"), report.temperatureC.map { "\($0) °C" } ?? "—", (report.temperatureC ?? 0) > 65 ? .orange : .blue)
                        smartMetricTile(settings.t("累计写入 (TBW)", "Written (TBW)"), report.totalBytesWritten.map(ByteFormat.string) ?? "—", .indigo)
                        smartMetricTile(settings.t("累计读取 (TBR)", "Read (TBR)"), report.totalBytesRead.map(ByteFormat.string) ?? "—", .teal)
                        smartMetricTile(settings.t("通电时长", "Power-On"), report.powerOnHours.map { "\($0) h" } ?? "—", .primary)
                        smartMetricTile(settings.t("通电 / 异常断电", "Cycles / Unsafe"), report.powerCycles != nil ? "\(report.powerCycles!) / \(report.unsafeShutdowns ?? 0)" : "—", .primary)
                        smartMetricTile(settings.t("介质错误", "Media Errors"), report.mediaErrors.map { "\($0)" } ?? "—", (report.mediaErrors ?? 0) > 0 ? .red : .green)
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

                    TableColumn(settings.t("S.M.A.R.T. 健康指标", "S.M.A.R.T. Attribute")) { attr in
                        Text(attr.name).font(.caption.bold())
                    }
                    .width(min: 200, ideal: 260)

                    TableColumn(settings.t("解析数值", "Value")) { attr in
                        Text(attr.value).font(.system(.caption, design: .monospaced))
                    }
                    .width(min: 140, ideal: 200)

                    TableColumn(settings.t("原始值 (Raw)", "Raw")) { attr in
                        Text(attr.rawValue).font(.system(.caption2, design: .monospaced)).foregroundStyle(.secondary)
                    }
                    .width(min: 95, ideal: 120)

                    TableColumn(settings.t("状态", "Status")) { attr in
                        Text(attr.status)
                            .font(.caption.bold())
                            .foregroundStyle(attr.status == "正常" || attr.status == "健康" ? .green : (attr.status == "异常" ? .red : .orange))
                    }
                    .width(min: 55, ideal: 70)
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))

                if !report.dataSource.contains("IONVMeSMARTInterface") {
                    Text(settings.t(
                        "说明：macOS 内核 IOUSBMassStorageDriver 屏蔽了普通 USB 硬盘盒的 S.M.A.R.T. (SNT/SAT) 透传，因此无法读取内部 SSD 的温度与寿命；已为你展示 USB 桥接主控、协商速率、SCSI 信息与实时 I/O 错误统计。如需读取外置盘完整 S.M.A.R.T.，请使用雷电 3/4 / USB4 (PCIe 隧道) 硬盘盒，或在 Windows/Linux 下通过 smartctl 读取。",
                        "Note: macOS IOUSBMassStorageDriver blocks S.M.A.R.T. (SNT/SAT) passthrough on standard USB enclosures. USB bridge chipset, link speed, SCSI inquiry, and live I/O error telemetry are shown instead. Full external NVMe S.M.A.R.T. requires a Thunderbolt 3/4 or USB4 PCIe enclosure."
                    ))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            } else {
                ContentUnavailableView(
                    settings.t("点击「刷新 S.M.A.R.T. 状态」读取完整硬盘健康报告", "Click Refresh to inspect S.M.A.R.T. health"),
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
        .background(Color(nsColor: .textBackgroundColor).opacity(0.7))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}
