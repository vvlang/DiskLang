import SwiftUI
import DiskCore

/// Bottom tabbed inspector: Details, GPT 128-entry Table, Raw Sector Hex & Search, and Command Logs.
struct InspectorTabsView: View {
    @Bindable var viewModel: DiskViewModel

    @State private var lbaInput = "0"
    @State private var searchQuery = ""
    @State private var searchIsHex = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $viewModel.selectedInspectorTab) {
                    ForEach(InspectorTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 410)

                Spacer()

                if viewModel.selectedInspectorTab == .gptTable {
                    Button {
                        viewModel.backupPartitionTable()
                    } label: {
                        Label("备份分区表 (.ptbak)", systemImage: "square.and.arrow.down")
                    }
                    .controlSize(.small)
                    .disabled(viewModel.selectedDisk == nil)
                }

                if viewModel.selectedInspectorTab == .logs && !viewModel.commandLogs.isEmpty {
                    Button("清空日志") {
                        viewModel.clearLogs()
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(nsColor: .windowBackgroundColor))

            Divider()

            Group {
                switch viewModel.selectedInspectorTab {
                case .details:
                    detailsView
                case .gptTable:
                    gptTableView
                case .hexViewer:
                    hexViewerView
                case .logs:
                    logsView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor))
        }
        .onChange(of: viewModel.selectedInspectorTab) { _, newValue in
            if newValue == .hexViewer || newValue == .gptTable {
                lbaInput = "\(viewModel.currentLBA)"
                viewModel.loadCurrentSector()
            }
        }
    }

    // MARK: - Details Tab

    @ViewBuilder
    private var detailsView: some View {
        ScrollView {
            if let part = viewModel.selectedPartition {
                VStack(alignment: .leading, spacing: 10) {
                    if part.category == .efi {
                        HStack(spacing: 8) {
                            Image(systemName: "info.circle.fill")
                                .foregroundStyle(.orange)
                            Text("EFI 系统分区说明：这是 macOS 在创建 GPT (GUID) 分区表时按 UEFI 规范自动生成的 200 MiB（约 209.7 MB）保留分区。它在访达和 Windows 中默认隐藏且不挂载，属于正常现象，无需删除；如外置盘 ≤ 2 TB 且仅需单个纯数据分区，可改用 MBR 分区表。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.1))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }

                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 10) {
                        infoCell("设备标识符", part.deviceIdentifier)
                        infoCell("块设备路径", part.deviceNode)
                        infoCell("原始设备路径", part.rawDeviceNode)
                        infoCell("卷标名称", part.volumeName.isEmpty ? "—" : part.volumeName)
                        infoCell("文件系统", part.filesystemType ?? part.content)
                        infoCell("总容量", ByteFormat.string(from: part.sizeBytes))
                        infoCell("可用空间", part.freeBytes.map(ByteFormat.string) ?? "—")
                        infoCell("挂载点", part.mountPoint ?? "未挂载")
                        infoCell("系统保护", part.isSystemProtected ? "受保护 (禁止破坏性操作)" : "可操作")
                        infoCell("分区 UUID", part.diskUUID ?? "—")
                        infoCell("卷 UUID", part.volumeUUID ?? "—")
                        infoCell("APFS 角色", part.apfsRoles.isEmpty ? "—" : part.apfsRoles.joined(separator: ", "))
                    }
                }
                .padding(12)
            } else if let disk = viewModel.selectedDisk {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 10) {
                    infoCell("磁盘标识符", disk.deviceIdentifier)
                    infoCell("媒体名称", disk.mediaName)
                    infoCell("设备节点", disk.deviceNode)
                    infoCell("总容量", ByteFormat.string(from: disk.sizeBytes))
                    infoCell("分区表类型", disk.scheme.displayName)
                    infoCell("总线协议", disk.busProtocol)
                    infoCell("逻辑扇区大小", "\(disk.blockSize) Bytes")
                    infoCell("未分配空间", ByteFormat.string(from: disk.unallocatedBytes))
                    infoCell("磁盘属性", disk.isVirtual ? "虚拟测试盘 (.dmg)" : (disk.isInternal ? "内置磁盘" : "外置磁盘"))
                    if let imgPath = disk.backingImagePath {
                        infoCell("底层镜像路径", imgPath)
                    }
                }
                .padding(12)
            } else {
                ContentUnavailableView("未选择设备", systemImage: "internaldrive")
            }
        }
    }

    // MARK: - GPT Partition Table Tab

    private var gptTableView: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let hexError = viewModel.hexError {
                VStack(spacing: 8) {
                    Image(systemName: "lock.shield")
                        .font(.title2)
                        .foregroundStyle(.orange)
                    Text(hexError)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding()
            } else if viewModel.parsedGPTEntries.isEmpty {
                ContentUnavailableView(
                    "未检测到 GPT 分区表项",
                    systemImage: "tablecells",
                    description: Text("该磁盘可能是 MBR 分区表或 APFS 逻辑容器。切换到物理盘或虚拟 GPT 测试盘可查看完整 128 项 GPT 表结构。")
                )
            } else {
                if let gpt = viewModel.parsedGPT {
                    HStack(spacing: 16) {
                        Text("Disk GUID: \(gpt.diskGUID)")
                        Text("Usable LBA: \(gpt.firstUsableLBA) ~ \(gpt.lastUsableLBA)")
                        Text("Backup LBA: \(gpt.backupLBA)")
                    }
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                }

                Table(viewModel.parsedGPTEntries) {
                    TableColumn("#") { e in Text("\(e.index)").monospacedDigit() }
                        .width(min: 28, ideal: 36)
                    TableColumn("分区名称 (UTF-16LE)") { e in Text(e.name.isEmpty ? "—" : e.name) }
                        .width(min: 110, ideal: 150)
                    TableColumn("分区类型") { e in Text(e.typeName).font(.caption) }
                        .width(min: 140, ideal: 190)
                    TableColumn("起始 LBA") { e in Text("\(e.firstLBA)").font(.system(.caption, design: .monospaced)) }
                        .width(min: 75, ideal: 95)
                    TableColumn("结束 LBA") { e in Text("\(e.lastLBA)").font(.system(.caption, design: .monospaced)) }
                        .width(min: 75, ideal: 95)
                    TableColumn("大小") { e in Text(ByteFormat.string(from: e.sizeBytes())).monospacedDigit() }
                        .width(min: 75, ideal: 90)
                    TableColumn("跳转") { e in
                        Button("查看起始扇区") {
                            lbaInput = "\(e.firstLBA)"
                            viewModel.currentLBA = e.firstLBA
                            viewModel.selectedInspectorTab = .hexViewer
                            viewModel.loadCurrentSector()
                        }
                        .controlSize(.small)
                    }
                    .width(min: 90, ideal: 100)
                }
            }
        }
    }

    // MARK: - Hex Viewer & Sector Search Tab

    private var hexViewerView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("LBA:")
                    .font(.caption)
                TextField("0", text: $lbaInput)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 78)
                    .onSubmit { jumpToLBA() }

                Button("←") { stepLBA(-1) }.controlSize(.small)
                Button("→") { stepLBA(1) }.controlSize(.small)
                Button("读取") { jumpToLBA() }.controlSize(.small)

                Divider().frame(height: 16)

                Button("MBR (0)") { setLBA(0) }.controlSize(.small)
                Button("GPT (1)") { setLBA(1) }.controlSize(.small)
                Button("GPT Entries (2)") { setLBA(2) }.controlSize(.small)

                Divider().frame(height: 16)

                TextField(searchIsHex ? "搜索 Hex (如 45 46 49)" : "搜索 ASCII 文本", text: $searchQuery)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 150)
                    .onSubmit { viewModel.searchSectors(query: searchQuery, isHex: searchIsHex) }
                Toggle("Hex", isOn: $searchIsHex)
                    .toggleStyle(.checkbox)
                    .font(.caption2)
                Button("搜扇区") {
                    viewModel.searchSectors(query: searchQuery, isHex: searchIsHex)
                }
                .controlSize(.small)

                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)

            if !viewModel.searchHits.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Text("搜索命中(\(viewModel.searchHits.count)):")
                            .font(.caption2.bold())
                            .foregroundStyle(.secondary)
                        ForEach(viewModel.searchHits.prefix(20)) { hit in
                            Button("LBA \(hit.lba) +\(hit.offsetInSector)") {
                                setLBA(hit.lba)
                            }
                            .controlSize(.mini)
                        }
                    }
                    .padding(.horizontal, 12)
                }
            }

            if let hexError = viewModel.hexError {
                VStack(spacing: 8) {
                    Image(systemName: "lock.shield")
                        .font(.title2)
                        .foregroundStyle(.orange)
                    Text(hexError)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Text("提示：对虚拟 .dmg/.img 磁盘可直接免提权查看任意 LBA 扇区与搜索关键词。")
                        .font(.caption2)
                        .foregroundStyle(.blue)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding()
            } else {
                ScrollView {
                    Text(viewModel.hexDumpText.isEmpty ? "暂无扇区数据" : viewModel.hexDumpText)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 12)
                }
            }
        }
    }

    private func setLBA(_ value: UInt64) {
        lbaInput = "\(value)"
        viewModel.currentLBA = value
        viewModel.loadCurrentSector()
    }

    private func stepLBA(_ delta: Int64) {
        let next = Int64(viewModel.currentLBA) + delta
        if next >= 0 {
            setLBA(UInt64(next))
        }
    }

    private func jumpToLBA() {
        if let val = UInt64(lbaInput.trimmingCharacters(in: .whitespaces)) {
            setLBA(val)
        }
    }

    // MARK: - Command Logs Tab

    private var logsView: some View {
        Group {
            if viewModel.commandLogs.isEmpty {
                ContentUnavailableView(
                    "暂无操作日志",
                    systemImage: "terminal",
                    description: Text("执行分区、校验、备份或虚拟磁盘操作后，所有底层命令与输出将记录于此。")
                )
            } else {
                List(viewModel.commandLogs) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Circle()
                                .fill(entry.isSuccess ? Color.green : Color.red)
                                .frame(width: 8, height: 8)
                            Text(entry.command)
                                .font(.system(.caption, design: .monospaced).bold())
                                .textSelection(.enabled)
                            Spacer()
                            Text(entry.timestamp, style: .time)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        if !entry.stdout.isEmpty {
                            Text(entry.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(4)
                        }
                        if !entry.stderr.isEmpty {
                            Text(entry.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.red)
                                .lineLimit(4)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .listStyle(.plain)
            }
        }
    }

    private func infoCell(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .lineLimit(2)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}
