import SwiftUI
import DiskCore

/// DiskGenius-style Data Recovery Workspace: Signature File Carving + Lost Partition Search.
struct DataRecoveryView: View {
    @Bindable var viewModel: DiskViewModel
    @State private var subTab = 0 // 0 = File Carving, 1 = Lost Partition Search

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Picker("恢复模式", selection: $subTab) {
                    Text("按文件类型雕刻恢复").tag(0)
                    Text("搜索已丢失分区").tag(1)
                }
                .pickerStyle(.segmented)
                .frame(width: 340)

                Spacer()

                if let disk = viewModel.selectedDisk {
                    Label("当前扫描目标：\(disk.deviceIdentifier) (\(disk.isVirtual ? "虚拟镜像直接读取" : disk.rawDeviceNode))", systemImage: "scope")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if subTab == 0 {
                fileCarvingPane
            } else {
                lostPartitionPane
            }
        }
        .padding(14)
    }

    private var fileCarvingPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            // File type selection checkboxes
            VStack(alignment: .leading, spacing: 6) {
                Text("选择需要扫描恢复的文件签名类型：")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150))], alignment: .leading, spacing: 6) {
                    ForEach(CarvableFileType.allCases) { type in
                        Toggle(isOn: Binding(
                            get: { viewModel.selectedCarveTypes.contains(type) },
                            set: { on in
                                if on { viewModel.selectedCarveTypes.insert(type) }
                                else { viewModel.selectedCarveTypes.remove(type) }
                            }
                        )) {
                            Text("\(type.rawValue) (.\(type.fileExtension))")
                                .font(.caption)
                        }
                        .toggleStyle(.checkbox)
                    }
                }
            }
            .padding(10)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8))

            HStack(spacing: 12) {
                if viewModel.isScanningFiles {
                    Button("停止扫描", role: .destructive) {
                        viewModel.cancelRecoveryScan()
                    }
                    ProgressView(value: viewModel.fileScanProgress)
                        .frame(maxWidth: 260)
                    Text("\(Int(viewModel.fileScanProgress * 100))%")
                        .font(.caption.monospacedDigit())
                } else {
                    Button {
                        viewModel.startFileCarving()
                    } label: {
                        Label("开始深度文件扫描", systemImage: "magnifyingglass")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(viewModel.selectedDisk == nil || viewModel.selectedCarveTypes.isEmpty)
                }

                Spacer()
                Text("已发现：\(viewModel.carvedHits.count) 个文件")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
            }

            if viewModel.carvedHits.isEmpty {
                ContentUnavailableView(
                    "暂无扫描结果",
                    systemImage: "doc.text.magnifyingglass",
                    description: Text("支持按原始扇区签名（JPEG / PNG / PDF / ZIP / MP4 / SQLite 等）从磁盘或 .dmg 镜像中提取恢复已删除文件。")
                )
            } else {
                Table(viewModel.carvedHits) {
                    TableColumn("文件类型") { hit in
                        Text(hit.type.rawValue)
                            .font(.caption.bold())
                    }
                    .width(min: 110, ideal: 130)

                    TableColumn("建议文件名") { hit in
                        Text(hit.suggestedFileName)
                            .font(.system(.caption, design: .monospaced))
                    }
                    .width(min: 170, ideal: 220)

                    TableColumn("起始 LBA") { hit in
                        Text("\(hit.startLBA)")
                            .font(.system(.caption, design: .monospaced))
                    }
                    .width(min: 70, ideal: 90)

                    TableColumn("估算大小") { hit in
                        Text(ByteFormat.string(from: UInt64(hit.estimatedSize)))
                            .font(.caption.monospacedDigit())
                    }
                    .width(min: 75, ideal: 90)

                    TableColumn("文件头 Hex") { hit in
                        Text(hit.headerPreviewHex)
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    .width(min: 140, ideal: 180)

                    TableColumn("操作") { hit in
                        HStack(spacing: 6) {
                            Button("导出恢复") {
                                viewModel.exportCarvedHit(hit)
                            }
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)

                            Button("看扇区") {
                                viewModel.jumpToHex(lba: hit.startLBA)
                            }
                            .controlSize(.small)
                        }
                    }
                    .width(min: 140, ideal: 150)
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private var lostPartitionPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                if viewModel.isScanningPartitions {
                    Button("停止扫描", role: .destructive) {
                        viewModel.cancelRecoveryScan()
                    }
                    ProgressView(value: viewModel.partitionScanProgress)
                        .frame(maxWidth: 260)
                    Text("\(Int(viewModel.partitionScanProgress * 100))%")
                        .font(.caption.monospacedDigit())
                } else {
                    Button {
                        viewModel.startPartitionRecoveryScan()
                    } label: {
                        Label("扫描丢失分区特征 (APFS/ExFAT/NTFS/FAT32/HFS+/GPT)", systemImage: "externaldrive.badge.timemachine")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(viewModel.selectedDisk == nil)
                }
                Spacer()
                Text("发现特征：\(viewModel.recoveredPartitions.count) 处")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
            }

            if viewModel.recoveredPartitions.isEmpty {
                ContentUnavailableView(
                    "尚未发现分区特征",
                    systemImage: "externaldrive.badge.questionmark",
                    description: Text("点击上方按钮扫描磁盘扇区，定位丢失的 APFS 容器超级块、ExFAT/FAT32/NTFS 引导扇区、HFS+ 卷头或备份 GPT 表头。")
                )
            } else {
                Table(viewModel.recoveredPartitions) {
                    TableColumn("识别类型") { item in
                        Text(item.detectedType)
                            .font(.caption.bold())
                    }
                    .width(min: 130, ideal: 160)

                    TableColumn("起始 LBA") { item in
                        Text("\(item.lba)")
                            .font(.system(.caption, design: .monospaced))
                    }
                    .width(min: 80, ideal: 100)

                    TableColumn("字节偏移") { item in
                        Text(String(format: "0x%08llX", item.byteOffset))
                            .font(.system(.caption, design: .monospaced))
                    }
                    .width(min: 100, ideal: 120)

                    TableColumn("特征详情") { item in
                        Text(item.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    TableColumn("操作") { item in
                        Button("跳转扇区十六进制") {
                            viewModel.jumpToHex(lba: item.lba)
                        }
                        .controlSize(.small)
                    }
                    .width(min: 130, ideal: 140)
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
    }
}
