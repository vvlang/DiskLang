import SwiftUI
import DiskCore

/// Bottom tabbed inspector: Details, GPT 128-entry Table, Raw Sector Hex & Search, and Command Logs.
struct InspectorTabsView: View {
    @Environment(AppSettings.self) private var settings
    @Bindable var viewModel: DiskViewModel

    @State private var lbaInput = "0"
    @State private var searchQuery = ""
    @State private var searchIsHex = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $viewModel.selectedInspectorTab) {
                    ForEach(InspectorTab.allCases) { tab in
                        Text(tabTitle(tab)).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 430)

                Spacer()

                if viewModel.selectedInspectorTab == .gptTable {
                    Button {
                        viewModel.backupPartitionTable()
                    } label: {
                        Label(settings.t("备份分区表 (.ptbak)", "Backup Table (.ptbak)"), systemImage: "square.and.arrow.down")
                    }
                    .controlSize(.small)
                    .disabled(viewModel.selectedDisk == nil)
                }

                if viewModel.selectedInspectorTab == .logs && !viewModel.commandLogs.isEmpty {
                    Button(settings.t("清空日志", "Clear Logs")) {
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

    private func tabTitle(_ tab: InspectorTab) -> String {
        switch tab {
        case .details: return settings.t("属性详情", "Details")
        case .gptTable: return settings.t("GPT 分区表", "GPT Table")
        case .hexViewer: return settings.t("扇区十六进制", "Hex Viewer")
        case .logs: return settings.t("操作日志", "Logs")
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
                            Text(settings.t(
                                "EFI 系统分区说明：这是 macOS 在创建 GPT (GUID) 分区表时按 UEFI 规范自动生成的 200 MiB（约 209.7 MB）保留分区。它在访达和 Windows 中默认隐藏且不挂载，属于正常现象，无需删除；如外置盘 ≤ 2 TB 且仅需单个纯数据分区，可改用 MBR 分区表。",
                                "EFI System Partition Note: macOS automatically creates a 200 MiB (~209.7 MB) EFI partition on GPT disks per the UEFI standard. It stays hidden and unmounted in Finder/Windows and is completely normal. For external drives ≤ 2 TB requiring a single partition without EFI, use MBR instead."
                            ))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.1))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }

                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 10) {
                        infoCell(settings.t("设备标识符", "Device ID"), part.deviceIdentifier)
                        infoCell(settings.t("块设备路径", "Block Device"), part.deviceNode)
                        infoCell(settings.t("原始设备路径", "Raw Device"), part.rawDeviceNode)
                        infoCell(settings.t("卷标名称", "Volume Name"), part.volumeName.isEmpty ? "—" : part.volumeName)
                        infoCell(settings.t("文件系统", "File System"), part.filesystemType ?? part.content)
                        infoCell(settings.t("总容量", "Capacity"), ByteFormat.string(from: part.sizeBytes))
                        infoCell(settings.t("可用空间", "Available"), part.freeBytes.map(ByteFormat.string) ?? "—")
                        infoCell(settings.t("挂载点", "Mount Point"), part.mountPoint ?? settings.t("未挂载", "Not Mounted"))
                        infoCell(
                            settings.t("系统保护", "Protection"),
                            part.isSystemProtected
                                ? settings.t("受保护 (禁止破坏性操作)", "Protected (System)")
                                : settings.t("可操作", "Writable")
                        )
                        infoCell(settings.t("分区 UUID", "Partition UUID"), part.diskUUID ?? "—")
                        infoCell(settings.t("卷 UUID", "Volume UUID"), part.volumeUUID ?? "—")
                        infoCell(settings.t("APFS 角色", "APFS Roles"), part.apfsRoles.isEmpty ? "—" : part.apfsRoles.joined(separator: ", "))
                    }
                }
                .padding(12)
            } else if let disk = viewModel.selectedDisk {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 10) {
                    infoCell(settings.t("磁盘标识符", "Disk ID"), disk.deviceIdentifier)
                    infoCell(settings.t("媒体名称", "Media Name"), disk.mediaName)
                    infoCell(settings.t("设备节点", "Device Node"), disk.deviceNode)
                    infoCell(settings.t("总容量", "Capacity"), ByteFormat.string(from: disk.sizeBytes))
                    infoCell(settings.t("分区表类型", "Partition Scheme"), disk.scheme.displayName)
                    infoCell(settings.t("总线协议", "Bus Protocol"), disk.busProtocol)
                    infoCell(settings.t("逻辑扇区大小", "Block Size"), "\(disk.blockSize) Bytes")
                    infoCell(settings.t("未分配空间", "Unallocated"), ByteFormat.string(from: disk.unallocatedBytes))
                    if let trim = disk.trimSupported {
                        infoCell(
                            settings.t("TRIM / UNMAP 支持", "TRIM / UNMAP"),
                            trim
                                ? settings.t("支持 (已启用)", "Supported (Enabled)")
                                : settings.t("不支持 / 未启用", "Not Supported")
                        )
                    }
                    infoCell(
                        settings.t("磁盘属性", "Disk Type"),
                        disk.isVirtual
                            ? settings.t("虚拟测试盘 (.dmg)", "Virtual Disk (.dmg)")
                            : (disk.isInternal ? settings.t("内置磁盘", "Internal Disk") : settings.t("外置磁盘", "External Disk"))
                    )
                    if let imgPath = disk.backingImagePath {
                        infoCell(settings.t("底层镜像路径", "Image Path"), imgPath)
                    }
                }
                .padding(12)
            } else {
                ContentUnavailableView(settings.t("未选择设备", "No Device Selected"), systemImage: "internaldrive")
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
                    settings.t("未检测到 GPT 分区表项", "No GPT Entries Found"),
                    systemImage: "tablecells",
                    description: Text(settings.t(
                        "该磁盘可能是 MBR 分区表或 APFS 逻辑容器。切换到物理盘或虚拟 GPT 测试盘可查看完整 128 项 GPT 表结构。",
                        "This disk may use MBR or be a synthesized APFS container. Select a physical or virtual GPT disk to inspect the 128-entry GPT table."
                    ))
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
                    TableColumn(settings.t("分区名称 (UTF-16LE)", "Name (UTF-16LE)")) { e in Text(e.name.isEmpty ? "—" : e.name) }
                        .width(min: 110, ideal: 150)
                    TableColumn(settings.t("分区类型", "Type")) { e in Text(e.typeName).font(.caption) }
                        .width(min: 140, ideal: 190)
                    TableColumn(settings.t("起始 LBA", "First LBA")) { e in Text("\(e.firstLBA)").font(.system(.caption, design: .monospaced)) }
                        .width(min: 75, ideal: 95)
                    TableColumn(settings.t("结束 LBA", "Last LBA")) { e in Text("\(e.lastLBA)").font(.system(.caption, design: .monospaced)) }
                        .width(min: 75, ideal: 95)
                    TableColumn(settings.t("大小", "Size")) { e in Text(ByteFormat.string(from: e.sizeBytes())).monospacedDigit() }
                        .width(min: 75, ideal: 90)
                    TableColumn(settings.t("跳转", "Inspect")) { e in
                        Button(settings.t("查看起始扇区", "View Sector")) {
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
                Button(settings.t("读取", "Read")) { jumpToLBA() }.controlSize(.small)

                Divider().frame(height: 16)

                Button("MBR (0)") { setLBA(0) }.controlSize(.small)
                Button("GPT (1)") { setLBA(1) }.controlSize(.small)
                Button("GPT Entries (2)") { setLBA(2) }.controlSize(.small)

                Divider().frame(height: 16)

                TextField(
                    searchIsHex
                        ? settings.t("搜索 Hex (如 45 46 49)", "Search Hex (e.g. 45 46 49)")
                        : settings.t("搜索 ASCII 文本", "Search ASCII text"),
                    text: $searchQuery
                )
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 155)
                    .onSubmit { viewModel.searchSectors(query: searchQuery, isHex: searchIsHex) }
                Toggle("Hex", isOn: $searchIsHex)
                    .toggleStyle(.checkbox)
                    .font(.caption2)
                Button(settings.t("搜扇区", "Search")) {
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
                        Text(settings.t("搜索命中(\(viewModel.searchHits.count)):", "Hits (\(viewModel.searchHits.count)):"))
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
                    Text(settings.t(
                        "提示：对虚拟 .dmg/.img 磁盘可直接免提权查看任意 LBA 扇区与搜索关键词。",
                        "Tip: Virtual .dmg/.img disks can be inspected and searched at any LBA without root privileges."
                    ))
                        .font(.caption2)
                        .foregroundStyle(.blue)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding()
            } else {
                ScrollView {
                    Text(viewModel.hexDumpText.isEmpty ? settings.t("暂无扇区数据", "No sector data") : viewModel.hexDumpText)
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
                    settings.t("暂无操作日志", "No Command Logs"),
                    systemImage: "terminal",
                    description: Text(settings.t(
                        "执行分区、校验、备份或虚拟磁盘操作后，所有底层命令与输出将记录于此。",
                        "All executed diskutil / hdiutil / asr commands and outputs will appear here."
                    ))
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
