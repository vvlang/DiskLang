import SwiftUI
import AppKit
import DiskCore

struct ContentView: View {
    @State var viewModel = DiskViewModel()
    @State private var pendingDeletePartition: PartitionItem?
    @State private var pendingZeroDisk: DiskDevice?

    var body: some View {
        NavigationSplitView {
            sidebarView
                .navigationSplitViewColumnWidth(min: 250, ideal: 280, max: 360)
        } detail: {
            detailView
        }
        .toolbar {
            toolbarItems
        }
        .sheet(item: $viewModel.activeSheet) { sheet in
            switch sheet {
            case .createVirtualDisk:
                CreateVirtualDiskSheet(viewModel: viewModel)
            case .eraseVolume(let part):
                EraseVolumeSheet(viewModel: viewModel, partition: part)
            case .splitPartition(let part):
                SplitPartitionSheet(viewModel: viewModel, partition: part)
            case .resizePartition(let part):
                ResizePartitionSheet(viewModel: viewModel, partition: part)
            case .addAPFSVolume(let disk):
                AddAPFSVolumeSheet(viewModel: viewModel, containerDisk: disk)
            case .eraseDisk(let disk):
                EraseDiskSheet(viewModel: viewModel, disk: disk)
            case .quickPartition(let disk):
                QuickPartitionSheet(viewModel: viewModel, disk: disk)
            case .renameVolume(let part):
                RenameVolumeSheet(viewModel: viewModel, partition: part)
            case .createImage(let src, let name):
                CreateImageSheet(viewModel: viewModel, sourceDevice: src, defaultName: name)
            case .cloneVolume(let target):
                CloneVolumeSheet(viewModel: viewModel, target: target)
            }
        }
        .confirmationDialog(
            "确认删除分区？",
            isPresented: Binding(
                get: { pendingDeletePartition != nil },
                set: { if !$0 { pendingDeletePartition = nil } }
            ),
            presenting: pendingDeletePartition
        ) { part in
            Button("确认删除 \(part.deviceIdentifier) (\(part.volumeName))", role: .destructive) {
                viewModel.deletePartition(part)
                pendingDeletePartition = nil
            }
            Button("取消", role: .cancel) { pendingDeletePartition = nil }
        } message: { part in
            Text("删除后分区 \(part.deviceIdentifier) 内的数据将丢失并释放为未分配空间。")
        }
        .confirmationDialog(
            "确认对整块磁盘执行扇区清零？",
            isPresented: Binding(
                get: { pendingZeroDisk != nil },
                set: { if !$0 { pendingZeroDisk = nil } }
            ),
            presenting: pendingZeroDisk
        ) { disk in
            Button("确认清零擦除 \(disk.deviceIdentifier)", role: .destructive) {
                viewModel.zeroFillDisk(disk)
                pendingZeroDisk = nil
            }
            Button("取消", role: .cancel) { pendingZeroDisk = nil }
        } message: { disk in
            Text("⚠️ 将向 \(disk.deviceNode) (\(disk.mediaName)) 写入全零数据，不可恢复！")
        }
        .onAppear {
            viewModel.startMonitoring()
        }
        .onDisappear {
            viewModel.stopMonitoring()
        }
    }

    // MARK: - Sidebar (Disk & Partition Tree)

    private var sidebarView: some View {
        List {
            if viewModel.disks.isEmpty && !viewModel.isLoading {
                ContentUnavailableView(
                    "未检测到磁盘",
                    systemImage: "externaldrive.badge.questionmark",
                    description: Text("请点击刷新或创建一个虚拟测试盘。")
                )
            } else {
                ForEach(viewModel.disks) { disk in
                    Section {
                        diskRow(disk)
                        ForEach(disk.displayEntries) { part in
                            partitionSidebarRow(part, in: disk)
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("DiskLang")
    }

    private func diskRow(_ disk: DiskDevice) -> some View {
        let isSelected = viewModel.selectedDiskID == disk.id && viewModel.selectedPartitionID == nil
        return Button {
            viewModel.selectDisk(disk)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: diskIcon(disk))
                    .foregroundStyle(disk.isVirtual ? .purple : (disk.isSynthesizedAPFS ? .blue : .primary))
                    .frame(width: 18)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(disk.deviceIdentifier)
                            .font(.subheadline.bold())
                        if disk.isSystemDisk {
                            badge("系统", color: .orange)
                        } else if disk.isVirtual {
                            badge("虚拟", color: .purple)
                        } else if disk.isSynthesizedAPFS {
                            badge("APFS", color: .blue)
                        }
                    }
                    Text("\(disk.mediaName) · \(ByteFormat.string(from: disk.sizeBytes))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }
            .padding(.vertical, 3)
            .padding(.horizontal, 6)
            .background(isSelected ? Color.accentColor.opacity(0.18) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .contextMenu {
            diskContextMenu(disk)
        }
    }

    private func partitionSidebarRow(_ part: PartitionItem, in disk: DiskDevice) -> some View {
        let isSelected = viewModel.selectedPartitionID == part.id
        return Button {
            viewModel.selectPartition(part, in: disk)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: part.isMounted ? "externaldrive.fill" : "externaldrive")
                    .font(.caption)
                    .foregroundStyle(part.isMounted ? .green : .secondary)
                    .padding(.leading, 16)

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(part.volumeName.isEmpty ? part.deviceIdentifier : part.volumeName)
                            .font(.caption.bold())
                            .lineLimit(1)
                        if part.isSystemProtected {
                            Image(systemName: "lock.fill")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                    }
                    Text("\(part.deviceIdentifier) · \(ByteFormat.string(from: part.sizeBytes))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.vertical, 2)
            .padding(.horizontal, 6)
            .background(isSelected ? Color.accentColor.opacity(0.18) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .contextMenu {
            partitionContextMenu(part, in: disk)
        }
    }

    // MARK: - Detail Workspace

    private var detailView: some View {
        VStack(spacing: 0) {
            // Top Workspace Switcher Bar
            HStack {
                Picker("功能区", selection: $viewModel.workspaceMode) {
                    ForEach(WorkspaceMode.allCases) { mode in
                        Label(mode.rawValue, systemImage: mode.icon).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 520)

                Spacer()

                Text("DiskLang by AIYeon")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color(nsColor: .windowBackgroundColor))

            Divider()

            // Status / Error Banners
            if let error = viewModel.errorMessage {
                banner(text: error, color: .red, icon: "exclamationmark.triangle.fill") {
                    viewModel.errorMessage = nil
                }
            } else if let status = viewModel.statusMessage {
                banner(text: status, color: .green, icon: "checkmark.circle.fill") {
                    viewModel.statusMessage = nil
                }
            }

            switch viewModel.workspaceMode {
            case .partitions:
                partitionsWorkspace
            case .recovery:
                DataRecoveryView(viewModel: viewModel)
            case .diagnostics:
                DiagnosticsView(viewModel: viewModel)
            case .diskTest:
                DiskTestView(viewModel: viewModel)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay {
            if viewModel.isOperating {
                ZStack {
                    Color.black.opacity(0.2)
                    ProgressView("正在执行磁盘操作…")
                        .padding(20)
                        .background(.regularMaterial)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
            }
        }
    }

    @ViewBuilder
    private var partitionsWorkspace: some View {
        if let disk = viewModel.selectedDisk {
            VSplitView {
                VStack(spacing: 12) {
                    diskHeaderCard(disk)
                    PartitionBarView(
                        disk: disk,
                        selectedPartitionID: viewModel.selectedPartitionID,
                        onSelect: { part in
                            viewModel.selectPartition(part, in: disk)
                        },
                        partitionMenu: { part in
                            partitionContextMenu(part, in: disk)
                        }
                    )
                    partitionTable(disk)
                }
                .padding(14)
                .frame(minHeight: 300)

                InspectorTabsView(viewModel: viewModel)
                    .frame(minHeight: 180, idealHeight: 230)
            }
        } else {
            ContentUnavailableView(
                "请选择左侧磁盘",
                systemImage: "internaldrive",
                description: Text("支持查看物理硬盘、APFS 容器以及虚拟测试磁盘的分区布局。")
            )
        }
    }

    private func diskHeaderCard(_ disk: DiskDevice) -> some View {
        HStack(spacing: 12) {
            Image(systemName: diskIcon(disk))
                .font(.title)
                .foregroundStyle(disk.isVirtual ? .purple : .accentColor)
                .frame(width: 40, height: 40)
                .background(Color.accentColor.opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(disk.mediaName)
                        .font(.headline)
                    Text("(\(disk.deviceNode))")
                        .font(.subheadline.monospaced())
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 12) {
                    Label(ByteFormat.string(from: disk.sizeBytes), systemImage: "chart.pie")
                    Label(disk.scheme.displayName, systemImage: "tablecells")
                    Label(disk.busProtocol, systemImage: "cable.connector")
                    Label("\(disk.blockSize) B/扇区", systemImage: "square.grid.2x2")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer()

            HStack(spacing: 6) {
                if !disk.isSystemDisk && !disk.isSynthesizedAPFS {
                    Button("快速多分区") {
                        viewModel.activeSheet = .quickPartition(disk)
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                }

                if disk.isVirtual {
                    Button("弹出并删除", role: .destructive) {
                        viewModel.detachVirtualDisk(disk, deleteFile: true)
                    }
                    .controlSize(.small)
                } else if disk.isSynthesizedAPFS {
                    Button("添加 APFS 宗卷") {
                        viewModel.activeSheet = .addAPFSVolume(disk)
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func partitionTable(_ disk: DiskDevice) -> some View {
        Table(disk.displayEntries, selection: $viewModel.selectedPartitionID) {
            TableColumn("设备号") { part in
                HStack(spacing: 4) {
                    Text(part.deviceIdentifier)
                        .font(.system(.body, design: .monospaced))
                    if part.isSystemProtected {
                        Image(systemName: "lock.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }
            }
            .width(min: 80, ideal: 95)

            TableColumn("卷标名称") { part in
                Text(part.volumeName.isEmpty ? "未命名" : part.volumeName)
            }
            .width(min: 100, ideal: 135)

            TableColumn("文件系统 / 类型") { part in
                Text(part.filesystemType ?? part.content)
                    .foregroundStyle(.secondary)
            }
            .width(min: 110, ideal: 145)

            TableColumn("总容量") { part in
                Text(ByteFormat.string(from: part.sizeBytes))
                    .monospacedDigit()
            }
            .width(min: 80, ideal: 95)

            TableColumn("可用空间") { part in
                Text(part.freeBytes.map(ByteFormat.string) ?? "—")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .width(min: 80, ideal: 95)

            TableColumn("挂载点") { part in
                Text(part.mountPoint ?? "未挂载")
                    .foregroundStyle(part.isMounted ? .primary : .secondary)
                    .lineLimit(1)
            }
            .width(min: 120, ideal: 190)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .contextMenu(forSelectionType: PartitionItem.ID.self) { selectedIDs in
            if let id = selectedIDs.first,
               let part = disk.displayEntries.first(where: { $0.id == id }) {
                partitionContextMenu(part, in: disk)
            } else {
                diskContextMenu(disk)
            }
        } primaryAction: { selectedIDs in
            if let id = selectedIDs.first,
               let part = disk.displayEntries.first(where: { $0.id == id }),
               let mount = part.mountPoint {
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: mount)
            }
        }
    }

    // MARK: - Right-Click Context Menus (DiskGenius Style)

    @ViewBuilder
    private func partitionContextMenu(_ part: PartitionItem, in disk: DiskDevice) -> some View {
        if let mountPoint = part.mountPoint {
            Button {
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: mountPoint)
            } label: {
                Label("在访达 (Finder) 中打开", systemImage: "folder")
            }
        }

        Button {
            viewModel.selectPartition(part, in: disk)
            viewModel.toggleMount(part)
        } label: {
            Label(part.isMounted ? "卸载分区" : "挂载分区", systemImage: part.isMounted ? "eject" : "tray.and.arrow.down")
        }
        .disabled(part.isSystemProtected)

        Divider()

        Button {
            viewModel.selectPartition(part, in: disk)
            viewModel.activeSheet = .splitPartition(part)
        } label: {
            Label("拆分 / 新建分区…", systemImage: "square.split.2x1")
        }
        .disabled(part.isSystemProtected || part.isAPFSVolume)

        Button {
            viewModel.selectPartition(part, in: disk)
            viewModel.activeSheet = .eraseVolume(part)
        } label: {
            Label("格式化当前分区…", systemImage: "eraser")
        }
        .disabled(part.isSystemProtected)

        Button {
            viewModel.selectPartition(part, in: disk)
            viewModel.activeSheet = .resizePartition(part)
        } label: {
            Label("无损调整分区大小…", systemImage: "arrow.left.and.right.square")
        }
        .disabled(part.isSystemProtected || part.isAPFSVolume)

        Button {
            viewModel.selectPartition(part, in: disk)
            viewModel.activeSheet = .renameVolume(part)
        } label: {
            Label("更改卷标…", systemImage: "pencil")
        }

        Button(role: .destructive) {
            viewModel.selectPartition(part, in: disk)
            pendingDeletePartition = part
        } label: {
            Label("删除当前分区", systemImage: "trash")
        }
        .disabled(part.isSystemProtected)

        Divider()

        Button {
            viewModel.selectPartition(part, in: disk)
            viewModel.verifyPartition(part)
        } label: {
            Label("校验文件系统 (Verify)", systemImage: "checkmark.shield")
        }

        Button {
            viewModel.selectPartition(part, in: disk)
            viewModel.repairPartition(part)
        } label: {
            Label("修复文件系统 (Repair)", systemImage: "wrench.and.screwdriver")
        }
        .disabled(part.isSystemProtected)

        Divider()

        Button {
            viewModel.selectPartition(part, in: disk)
            viewModel.activeSheet = .createImage(sourceDevice: part.deviceNode, defaultName: part.deviceIdentifier)
        } label: {
            Label("备份分区为镜像 (.dmg)…", systemImage: "externaldrive.badge.plus")
        }

        Button {
            viewModel.selectPartition(part, in: disk)
            viewModel.activeSheet = .cloneVolume(target: part)
        } label: {
            Label("克隆镜像/卷到此分区…", systemImage: "doc.on.doc")
        }
        .disabled(part.isSystemProtected)

        Divider()

        Button {
            viewModel.selectPartition(part, in: disk)
            viewModel.workspaceMode = .diskTest
        } label: {
            Label("磁盘测速与扩容检测…", systemImage: "speedometer")
        }

        Button {
            viewModel.selectPartition(part, in: disk)
            viewModel.workspaceMode = .recovery
        } label: {
            Label("恢复此磁盘数据…", systemImage: "doc.text.magnifyingglass")
        }

        Button {
            viewModel.selectPartition(part, in: disk)
            viewModel.selectedInspectorTab = .details
        } label: {
            Label("查看分区属性", systemImage: "info.circle")
        }
    }

    @ViewBuilder
    private func diskContextMenu(_ disk: DiskDevice) -> some View {
        if !disk.isSystemDisk && !disk.isSynthesizedAPFS {
            Button {
                viewModel.selectDisk(disk)
                viewModel.activeSheet = .quickPartition(disk)
            } label: {
                Label("快速多分区…", systemImage: "rectangle.split.3x1")
            }
        }

        if disk.isSynthesizedAPFS {
            Button {
                viewModel.selectDisk(disk)
                viewModel.activeSheet = .addAPFSVolume(disk)
            } label: {
                Label("添加 APFS 宗卷…", systemImage: "plus.rectangle.on.folder")
            }
        }

        Button {
            viewModel.selectDisk(disk)
            viewModel.activeSheet = .eraseDisk(disk)
        } label: {
            Label("重建整盘分区表 (GPT/MBR)…", systemImage: "internaldrive.trianglebadge.exclamationmark")
        }
        .disabled(disk.isSystemDisk || disk.isSynthesizedAPFS)

        Divider()

        Button {
            viewModel.selectDisk(disk)
            viewModel.backupPartitionTable()
        } label: {
            Label("备份分区表 (.ptbak)…", systemImage: "square.and.arrow.down")
        }

        Button {
            viewModel.selectDisk(disk)
            viewModel.workspaceMode = .partitions
            viewModel.selectedInspectorTab = .gptTable
            viewModel.loadCurrentSector()
        } label: {
            Label("查看 GPT 分区表结构", systemImage: "tablecells")
        }

        Button {
            viewModel.selectDisk(disk)
            viewModel.jumpToHex(lba: 0)
        } label: {
            Label("查看扇区十六进制 (LBA 0)", systemImage: "cpu")
        }

        Divider()

        Button {
            viewModel.selectDisk(disk)
            viewModel.workspaceMode = .recovery
        } label: {
            Label("数据恢复 / 搜索丢失分区", systemImage: "doc.text.magnifyingglass")
        }

        Button {
            viewModel.selectDisk(disk)
            viewModel.workspaceMode = .diagnostics
        } label: {
            Label("坏道检测与 S.M.A.R.T. 诊断", systemImage: "waveform.path.ecg")
        }

        Button {
            viewModel.selectDisk(disk)
            viewModel.workspaceMode = .diskTest
        } label: {
            Label("磁盘测速 / 扩容检测 / 老化测试", systemImage: "speedometer")
        }

        Divider()

        Button {
            viewModel.selectDisk(disk)
            viewModel.activeSheet = .createImage(sourceDevice: disk.deviceNode, defaultName: disk.deviceIdentifier)
        } label: {
            Label("备份整盘为镜像 (.dmg)…", systemImage: "externaldrive.badge.plus")
        }

        Button(role: .destructive) {
            viewModel.selectDisk(disk)
            pendingZeroDisk = disk
        } label: {
            Label("安全擦除 / 扇区清零", systemImage: "flame")
        }
        .disabled(disk.isSystemDisk || disk.isSynthesizedAPFS)

        if disk.isVirtual {
            Divider()
            Button(role: .destructive) {
                viewModel.detachVirtualDisk(disk, deleteFile: true)
            } label: {
                Label("弹出并删除虚拟测试盘", systemImage: "eject.fill")
            }
        }
    }

    // MARK: - Top Toolbar (Full DiskGenius Toolset)

    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                Task { await viewModel.refreshDisks() }
            } label: {
                Label("刷新", systemImage: "arrow.clockwise")
            }

            Menu {
                Button("新建虚拟测试盘 (.dmg)") {
                    viewModel.activeSheet = .createVirtualDisk
                }
                Button("加载外部镜像 (.dmg / .img / .iso)") {
                    viewModel.attachExternalImagePanel()
                }
                Divider()
                Button("备份当前磁盘/分区为镜像") {
                    if let part = viewModel.selectedPartition {
                        viewModel.activeSheet = .createImage(sourceDevice: part.deviceNode, defaultName: part.deviceIdentifier)
                    } else if let disk = viewModel.selectedDisk {
                        viewModel.activeSheet = .createImage(sourceDevice: disk.deviceNode, defaultName: disk.deviceIdentifier)
                    }
                }
                .disabled(viewModel.selectedDisk == nil)
                Button("克隆镜像/卷到选中分区") {
                    if let part = viewModel.selectedPartition {
                        viewModel.activeSheet = .cloneVolume(target: part)
                    }
                }
                .disabled(viewModel.selectedPartition == nil || (viewModel.selectedPartition?.isSystemProtected ?? true))
            } label: {
                Label("镜像与克隆", systemImage: "opticaldiscdrive.fill")
            }

            Divider()

            Button {
                if let part = viewModel.selectedPartition {
                    viewModel.activeSheet = .splitPartition(part)
                }
            } label: {
                Label("拆分/新建", systemImage: "square.split.2x1")
            }
            .disabled(viewModel.selectedPartition == nil || (viewModel.selectedPartition?.isSystemProtected ?? true) || (viewModel.selectedPartition?.isAPFSVolume ?? false))

            Button {
                if let part = viewModel.selectedPartition {
                    viewModel.activeSheet = .eraseVolume(part)
                }
            } label: {
                Label("格式化", systemImage: "eraser")
            }
            .disabled(viewModel.selectedPartition == nil || (viewModel.selectedPartition?.isSystemProtected ?? true))

            Button {
                if let part = viewModel.selectedPartition {
                    viewModel.activeSheet = .resizePartition(part)
                }
            } label: {
                Label("调整大小", systemImage: "arrow.left.and.right.square")
            }
            .disabled(viewModel.selectedPartition == nil || (viewModel.selectedPartition?.isSystemProtected ?? true) || (viewModel.selectedPartition?.isAPFSVolume ?? false))

            Button {
                if let part = viewModel.selectedPartition {
                    pendingDeletePartition = part
                }
            } label: {
                Label("删除", systemImage: "trash")
            }
            .disabled(viewModel.selectedPartition == nil || (viewModel.selectedPartition?.isSystemProtected ?? true))

            Button {
                if let part = viewModel.selectedPartition {
                    viewModel.toggleMount(part)
                }
            } label: {
                let mounted = viewModel.selectedPartition?.isMounted ?? false
                Label(mounted ? "卸载" : "挂载", systemImage: mounted ? "eject" : "tray.and.arrow.down")
            }
            .disabled(viewModel.selectedPartition == nil || (viewModel.selectedPartition?.isSystemProtected ?? true))

            Menu {
                Button("更改卷标") {
                    if let part = viewModel.selectedPartition {
                        viewModel.activeSheet = .renameVolume(part)
                    }
                }
                .disabled(viewModel.selectedPartition == nil)

                Button("校验文件系统 (Verify)") {
                    if let part = viewModel.selectedPartition {
                        viewModel.verifyPartition(part)
                    }
                }
                .disabled(viewModel.selectedPartition == nil)

                Button("修复文件系统 (Repair)") {
                    if let part = viewModel.selectedPartition {
                        viewModel.repairPartition(part)
                    }
                }
                .disabled(viewModel.selectedPartition == nil || (viewModel.selectedPartition?.isSystemProtected ?? true))

                Divider()

                Button("备份分区表 (.ptbak)") {
                    viewModel.backupPartitionTable()
                }
                .disabled(viewModel.selectedDisk == nil)

                Button("重建整盘分区表 (GPT/MBR)") {
                    if let disk = viewModel.selectedDisk {
                        viewModel.activeSheet = .eraseDisk(disk)
                    }
                }
                .disabled(viewModel.selectedDisk == nil || (viewModel.selectedDisk?.isSystemDisk ?? true) || (viewModel.selectedDisk?.isSynthesizedAPFS ?? true))

                Button("安全擦除 / 扇区清零", role: .destructive) {
                    if let disk = viewModel.selectedDisk {
                        pendingZeroDisk = disk
                    }
                }
                .disabled(viewModel.selectedDisk == nil || (viewModel.selectedDisk?.isSystemDisk ?? true) || (viewModel.selectedDisk?.isSynthesizedAPFS ?? true))
            } label: {
                Label("高级工具", systemImage: "wrench.and.screwdriver")
            }
        }
    }

    // MARK: - Helpers

    private func diskIcon(_ disk: DiskDevice) -> String {
        if disk.isVirtual { return "opticaldiscdrive.fill" }
        if disk.isSynthesizedAPFS { return "square.stack.3d.up.fill" }
        if disk.isRemovable { return "externaldrive.fill" }
        return "internaldrive.fill"
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(color.opacity(0.18))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }

    private func banner(text: String, color: Color, icon: String, onDismiss: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(color)
            Text(text)
                .font(.caption)
                .lineLimit(2)
            Spacer()
            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(color.opacity(0.12))
    }
}
