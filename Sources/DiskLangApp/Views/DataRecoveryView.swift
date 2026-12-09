import SwiftUI
import DiskCore

/// DiskGenius-style Data Recovery Workspace: Signature File Carving + Lost Partition Search.
struct DataRecoveryView: View {
    @Environment(AppSettings.self) private var settings
    @Bindable var viewModel: DiskViewModel
    @State private var subTab = 0

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Picker("", selection: $subTab) {
                    Text(settings.t("按文件类型雕刻恢复", "File Carving Recovery")).tag(0)
                    Text(settings.t("搜索已丢失分区", "Lost Partition Search")).tag(1)
                }
                .pickerStyle(.segmented)
                .frame(width: 340)

                Spacer()

                if let disk = viewModel.selectedDisk {
                    Label(
                        settings.t(
                            "当前扫描目标：\(disk.deviceIdentifier) (\(disk.isVirtual ? "虚拟镜像直接读取" : disk.rawDeviceNode))",
                            "Scan Target: \(disk.deviceIdentifier) (\(disk.isVirtual ? "Virtual Image" : disk.rawDeviceNode))"
                        ),
                        systemImage: "scope"
                    )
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
            VStack(alignment: .leading, spacing: 6) {
                Text(settings.t("选择需要扫描恢复的文件签名类型：", "Select file signatures to scan:"))
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 155))], alignment: .leading, spacing: 6) {
                    ForEach(CarvableFileType.allCases) { type in
                        Toggle(isOn: Binding(
                            get: { viewModel.selectedCarveTypes.contains(type) },
                            set: { on in
                                if on { viewModel.selectedCarveTypes.insert(type) }
                                else { viewModel.selectedCarveTypes.remove(type) }
                            }
                        )) {
                            Text("\(fileTypeLabel(type)) (.\(type.fileExtension))")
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
                    Button(settings.t("停止扫描", "Stop Scan"), role: .destructive) {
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
                        Label(settings.t("开始深度文件扫描", "Start Deep File Scan"), systemImage: "magnifyingglass")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(viewModel.selectedDisk == nil || viewModel.selectedCarveTypes.isEmpty)
                }

                Spacer()
                Text(settings.t("已发现：\(viewModel.carvedHits.count) 个文件", "Found: \(viewModel.carvedHits.count) files"))
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
            }

            if viewModel.carvedHits.isEmpty {
                ContentUnavailableView(
                    settings.t("暂无扫描结果", "No Scan Results"),
                    systemImage: "doc.text.magnifyingglass",
                    description: Text(settings.t(
                        "支持按原始扇区签名（JPEG / PNG / PDF / ZIP / MP4 / SQLite 等）从磁盘或 .dmg 镜像中提取恢复已删除文件。",
                        "Carves deleted files by raw sector magic signatures (JPEG, PNG, PDF, ZIP, MP4, SQLite) from disks or .dmg images."
                    ))
                )
            } else {
                Table(viewModel.carvedHits) {
                    TableColumn(settings.t("文件类型", "Type")) { hit in
                        Text(fileTypeLabel(hit.type)).font(.caption.bold())
                    }
                    .width(min: 110, ideal: 130)

                    TableColumn(settings.t("建议文件名", "Suggested Name")) { hit in
                        Text(hit.suggestedFileName)
                            .font(.system(.caption, design: .monospaced))
                    }
                    .width(min: 170, ideal: 220)

                    TableColumn(settings.t("起始 LBA", "Start LBA")) { hit in
                        Text("\(hit.startLBA)")
                            .font(.system(.caption, design: .monospaced))
                    }
                    .width(min: 70, ideal: 90)

                    TableColumn(settings.t("估算大小", "Est. Size")) { hit in
                        Text(ByteFormat.string(from: UInt64(hit.estimatedSize)))
                            .font(.caption.monospacedDigit())
                    }
                    .width(min: 75, ideal: 90)

                    TableColumn(settings.t("文件头 Hex", "Header Hex")) { hit in
                        Text(hit.headerPreviewHex)
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    .width(min: 140, ideal: 180)

                    TableColumn(settings.t("操作", "Actions")) { hit in
                        HStack(spacing: 6) {
                            Button(settings.t("导出恢复", "Recover")) {
                                viewModel.exportCarvedHit(hit)
                            }
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)

                            Button(settings.t("看扇区", "Hex")) {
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
                    Button(settings.t("停止扫描", "Stop Scan"), role: .destructive) {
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
                        Label(
                            settings.t("扫描丢失分区特征 (APFS/ExFAT/NTFS/FAT32/HFS+/GPT)", "Scan Lost Partitions (APFS/ExFAT/NTFS/FAT32/HFS+/GPT)"),
                            systemImage: "externaldrive.badge.timemachine"
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(viewModel.selectedDisk == nil)
                }
                Spacer()
                Text(settings.t("发现特征：\(viewModel.recoveredPartitions.count) 处", "Found: \(viewModel.recoveredPartitions.count)"))
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
            }

            if viewModel.recoveredPartitions.isEmpty {
                ContentUnavailableView(
                    settings.t("尚未发现分区特征", "No Partitions Discovered"),
                    systemImage: "externaldrive.badge.questionmark",
                    description: Text(settings.t(
                        "点击上方按钮扫描磁盘扇区，定位丢失的 APFS 容器超级块、ExFAT/FAT32/NTFS 引导扇区、HFS+ 卷头或备份 GPT 表头。",
                        "Scan raw sectors to locate lost APFS superblocks, ExFAT/FAT32/NTFS VBRs, HFS+ headers, or backup GPT headers."
                    ))
                )
            } else {
                Table(viewModel.recoveredPartitions) {
                    TableColumn(settings.t("识别类型", "Detected Type")) { item in
                        Text(item.detectedType).font(.caption.bold())
                    }
                    .width(min: 130, ideal: 160)

                    TableColumn(settings.t("起始 LBA", "Start LBA")) { item in
                        Text("\(item.lba)").font(.system(.caption, design: .monospaced))
                    }
                    .width(min: 80, ideal: 100)

                    TableColumn(settings.t("字节偏移", "Byte Offset")) { item in
                        Text(String(format: "0x%08llX", item.byteOffset))
                            .font(.system(.caption, design: .monospaced))
                    }
                    .width(min: 100, ideal: 120)

                    TableColumn(settings.t("特征详情", "Details")) { item in
                        Text(item.detail).font(.caption).foregroundStyle(.secondary)
                    }

                    TableColumn(settings.t("操作", "Action")) { item in
                        Button(settings.t("跳转扇区十六进制", "Open in Hex")) {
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

    private func fileTypeLabel(_ type: CarvableFileType) -> String {
        guard settings.isEnglish else { return type.rawValue }
        switch type {
        case .jpeg: return "JPEG Image"
        case .png: return "PNG Image"
        case .gif: return "GIF Image"
        case .pdf: return "PDF Document"
        case .zip: return "ZIP / Office"
        case .mp4: return "MP4 / MOV Video"
        case .mp3: return "MP3 Audio"
        case .sqlite: return "SQLite DB"
        }
    }
}
