import SwiftUI
import DiskCore

/// Modal for creating a safe `.dmg` virtual disk to test all partition actions.
struct CreateVirtualDiskSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppSettings.self) private var settings
    let viewModel: DiskViewModel

    @State private var name = "TestDisk"
    @State private var sizeMB = 512
    @State private var scheme: PartitionScheme = .gpt
    @State private var format: FileSystemFormat = .jhfsPlus

    private let sizeOptions = [128, 256, 512, 1024, 2048]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(settings.t("创建虚拟测试磁盘 (.dmg)", "Create Virtual Test Disk (.dmg)"))
                .font(.title3.bold())
            Text(settings.t(
                "在沙盒缓存目录创建一个真实挂载的 UDRW 虚拟磁盘镜像。你可以安全地测试分区、格式化、拆分、调整大小和 GPT/MBR 扇区十六进制查看，完全不会影响本机硬盘。",
                "Creates a mounted UDRW virtual disk image in cache so you can safely test partitioning, formatting, resizing, and raw GPT/MBR hex inspection without touching physical drives."
            ))
                .font(.caption)
                .foregroundStyle(.secondary)

            Form {
                TextField(settings.t("磁盘名称:", "Disk Name:"), text: $name)
                Picker(settings.t("容量:", "Size:"), selection: $sizeMB) {
                    ForEach(sizeOptions, id: \.self) { mb in
                        Text(mb >= 1024 ? "\(mb / 1024) GB" : "\(mb) MB").tag(mb)
                    }
                }
                Picker(settings.t("分区表类型:", "Scheme:"), selection: $scheme) {
                    Text("GPT (GUID)").tag(PartitionScheme.gpt)
                    Text("MBR (FDisk)").tag(PartitionScheme.mbr)
                }
                Picker(settings.t("初始文件系统:", "File System:"), selection: $format) {
                    ForEach(FileSystemFormat.allCases) { fs in
                        Text(fs.rawValue).tag(fs)
                    }
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button(settings.t("取消", "Cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(settings.t("创建并挂载", "Create & Mount")) {
                    viewModel.createVirtualDisk(name: name, sizeMB: sizeMB, scheme: scheme, format: format)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

/// Modal for formatting/erasing an existing partition.
struct EraseVolumeSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppSettings.self) private var settings
    let viewModel: DiskViewModel
    let partition: PartitionItem

    @State private var newName: String
    @State private var format: FileSystemFormat = .exFAT

    init(viewModel: DiskViewModel, partition: PartitionItem) {
        self.viewModel = viewModel
        self.partition = partition
        self._newName = State(initialValue: partition.volumeName.isEmpty ? "Untitled" : partition.volumeName)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(settings.t("格式化分区 \(partition.deviceIdentifier)", "Format Partition \(partition.deviceIdentifier)"), systemImage: "eraser.fill")
                .font(.title3.bold())

            Text(settings.t("⚠️ 格式化将清空该分区内的所有数据，请确认目标设备无误。", "⚠️ Formatting will erase all data on this partition."))
                .font(.caption)
                .foregroundStyle(.orange)

            Form {
                TextField(settings.t("新卷标名称:", "Volume Name:"), text: $newName)
                Picker(settings.t("目标文件系统:", "File System:"), selection: $format) {
                    ForEach(FileSystemFormat.allCases) { fs in
                        Text(fs.rawValue).tag(fs)
                    }
                }
            }
            .formStyle(.grouped)

            CommandPreviewBox(
                command: viewModel.service.previewEraseVolume(
                    partition: partition,
                    format: format,
                    newName: newName
                ).joined(separator: " ")
            )

            HStack {
                Spacer()
                Button(settings.t("取消", "Cancel")) { dismiss() }
                Button(settings.t("确认格式化", "Format"), role: .destructive) {
                    viewModel.runOperation(successMessage: settings.t("已将 \(partition.deviceIdentifier) 格式化为 \(format.rawValue)", "Formatted \(partition.deviceIdentifier) as \(format.rawValue)")) {
                        try await viewModel.service.eraseVolume(
                            partition: partition,
                            format: format,
                            newName: newName
                        )
                    }
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}

/// Modal for splitting a partition into two partitions (creating a new partition).
struct SplitPartitionSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppSettings.self) private var settings
    let viewModel: DiskViewModel
    let partition: PartitionItem

    @State private var firstSizeSpec = "50%"
    @State private var newName = "NewPart"
    @State private var newFormat: FileSystemFormat = .exFAT

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(settings.t("拆分 / 新建分区 (\(partition.deviceIdentifier))", "Split / New Partition (\(partition.deviceIdentifier))"), systemImage: "square.split.2x1")
                .font(.title3.bold())

            Text(settings.t(
                "将当前分区拆分为两个分区：原分区保留指定大小，剩余空间创建为新分区（支持如 50%、200M、10G）。",
                "Splits this partition into two: keeps the specified size for the first partition and allocates the rest to a new partition (e.g. 50%, 200M, 10G)."
            ))
                .font(.caption)
                .foregroundStyle(.secondary)

            Form {
                TextField(settings.t("原分区保留大小:", "First Partition Size:"), text: $firstSizeSpec)
                TextField(settings.t("新分区名称:", "New Partition Name:"), text: $newName)
                Picker(settings.t("新分区文件系统:", "New File System:"), selection: $newFormat) {
                    ForEach(FileSystemFormat.allCases) { fs in
                        Text(fs.rawValue).tag(fs)
                    }
                }
            }
            .formStyle(.grouped)

            CommandPreviewBox(
                command: viewModel.service.previewSplitPartition(
                    partition: partition,
                    firstSizeSpec: firstSizeSpec,
                    newFormat: newFormat,
                    newName: newName
                ).joined(separator: " ")
            )

            HStack {
                Spacer()
                Button(settings.t("取消", "Cancel")) { dismiss() }
                Button(settings.t("执行拆分", "Split")) {
                    viewModel.runOperation(successMessage: settings.t("已拆分分区 \(partition.deviceIdentifier)", "Split partition \(partition.deviceIdentifier)")) {
                        try await viewModel.service.splitPartition(
                            partition: partition,
                            firstSizeSpec: firstSizeSpec,
                            newFormat: newFormat,
                            newName: newName
                        )
                    }
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}

/// Modal for resizing an existing partition (non-destructive where supported by filesystem).
struct ResizePartitionSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppSettings.self) private var settings
    let viewModel: DiskViewModel
    let partition: PartitionItem

    @State private var targetSizeSpec = "R"

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(settings.t("无损调整分区大小 (\(partition.deviceIdentifier))", "Resize Partition (\(partition.deviceIdentifier))"), systemImage: "arrow.left.and.right.square")
                .font(.title3.bold())

            Text(settings.t(
                "当前容量：\(ByteFormat.string(from: partition.sizeBytes))。输入目标大小（例如 300M、50G，或输入 R 自动扩展占满后方空闲空间）。",
                "Current size: \(ByteFormat.string(from: partition.sizeBytes)). Enter target size (e.g. 300M, 50G, or R to expand into trailing free space)."
            ))
                .font(.caption)
                .foregroundStyle(.secondary)

            Form {
                TextField(settings.t("目标容量:", "Target Size:"), text: $targetSizeSpec)
            }
            .formStyle(.grouped)

            CommandPreviewBox(
                command: viewModel.service.previewResizeVolume(
                    partition: partition,
                    newSizeSpec: targetSizeSpec
                ).joined(separator: " ")
            )

            HStack {
                Spacer()
                Button(settings.t("取消", "Cancel")) { dismiss() }
                Button(settings.t("调整大小", "Resize")) {
                    viewModel.runOperation(successMessage: settings.t("已调整 \(partition.deviceIdentifier) 大小为 \(targetSizeSpec)", "Resized \(partition.deviceIdentifier) to \(targetSizeSpec)")) {
                        try await viewModel.service.resizeVolume(
                            partition: partition,
                            newSizeSpec: targetSizeSpec
                        )
                    }
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}

/// Modal for adding a new APFS volume inside an APFS container.
struct AddAPFSVolumeSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppSettings.self) private var settings
    let viewModel: DiskViewModel
    let containerDisk: DiskDevice

    @State private var volumeName = "DataVol"
    @State private var format: FileSystemFormat = .apfs

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(settings.t("添加 APFS 宗卷 (\(containerDisk.deviceIdentifier))", "Add APFS Volume (\(containerDisk.deviceIdentifier))"), systemImage: "plus.rectangle.on.folder")
                .font(.title3.bold())

            Text(settings.t(
                "APFS 宗卷共享容器内的全部可用空间，创建和删除瞬间完成且不影响其他宗卷。",
                "APFS volumes share container free space dynamically without affecting sibling volumes."
            ))
                .font(.caption)
                .foregroundStyle(.secondary)

            Form {
                TextField(settings.t("宗卷名称:", "Volume Name:"), text: $volumeName)
                Picker(settings.t("格式:", "Format:"), selection: $format) {
                    Text("APFS").tag(FileSystemFormat.apfs)
                    Text("Case-sensitive APFS").tag(FileSystemFormat.apfsCaseSensitive)
                }
            }
            .formStyle(.grouped)

            CommandPreviewBox(
                command: viewModel.service.previewAddAPFSVolume(
                    containerDisk: containerDisk,
                    format: format,
                    name: volumeName
                ).joined(separator: " ")
            )

            HStack {
                Spacer()
                Button(settings.t("取消", "Cancel")) { dismiss() }
                Button(settings.t("添加宗卷", "Add Volume")) {
                    viewModel.runOperation(successMessage: settings.t("已添加 APFS 宗卷「\(volumeName)」", "Added APFS volume \"\(volumeName)\"")) {
                        try await viewModel.service.addAPFSVolume(
                            containerDisk: containerDisk,
                            format: format,
                            name: volumeName
                        )
                    }
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}

/// Modal for initializing/erasing a whole disk and rebuilding GPT/MBR partition table.
struct EraseDiskSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppSettings.self) private var settings
    let viewModel: DiskViewModel
    let disk: DiskDevice

    @State private var volumeName = "NewDisk"
    @State private var scheme: PartitionScheme = .gpt
    @State private var format: FileSystemFormat = .apfs

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(settings.t("初始化 / 重建整盘分区表 (\(disk.deviceIdentifier))", "Rebuild Partition Table (\(disk.deviceIdentifier))"), systemImage: "internaldrive.trianglebadge.exclamationmark")
                .font(.title3.bold())

            Text(settings.t(
                "⚠️ 警告：将抹掉整个磁盘「\(disk.mediaName)」(\(ByteFormat.string(from: disk.sizeBytes))) 上的全部分区并重建分区表！",
                "⚠️ Warning: Erases all partitions on \"\(disk.mediaName)\" (\(ByteFormat.string(from: disk.sizeBytes))) and rebuilds its partition table!"
            ))
                .font(.caption)
                .foregroundStyle(.red)

            Form {
                TextField(settings.t("初始卷标:", "Volume Name:"), text: $volumeName)
                Picker(settings.t("分区表方案:", "Scheme:"), selection: $scheme) {
                    Text("GPT (GUID)").tag(PartitionScheme.gpt)
                    Text("MBR (FDisk)").tag(PartitionScheme.mbr)
                }
                Picker(settings.t("文件系统:", "File System:"), selection: $format) {
                    ForEach(FileSystemFormat.allCases) { fs in
                        Text(fs.rawValue).tag(fs)
                    }
                }
            }
            .formStyle(.grouped)

            if scheme == .gpt {
                Label(
                    settings.t(
                        "说明：macOS 下使用 GPT 分区表时，系统会按规范在磁盘开头自动创建一个约 209.7 MB 的隐藏 EFI 分区（正常现象）；若 ≤ 2 TB 且仅需单个纯数据分区，可选 MBR。",
                        "Note: On GPT disks, macOS automatically creates a hidden ~209.7 MB EFI System Partition per UEFI spec. Choose MBR (for drives ≤ 2 TB) if you want a single partition without EFI."
                    ),
                    systemImage: "info.circle"
                )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            CommandPreviewBox(
                command: viewModel.service.previewEraseDisk(
                    disk: disk,
                    scheme: scheme,
                    format: format,
                    name: volumeName
                ).joined(separator: " ")
            )

            HStack {
                Spacer()
                Button(settings.t("取消", "Cancel")) { dismiss() }
                Button(settings.t("确认重建整盘", "Rebuild Disk"), role: .destructive) {
                    viewModel.runOperation(successMessage: settings.t("已重建 \(disk.deviceIdentifier) 分区表为 \(scheme.displayName)", "Rebuilt \(disk.deviceIdentifier) as \(scheme.displayName)")) {
                        try await viewModel.service.eraseDisk(
                            disk: disk,
                            scheme: scheme,
                            format: format,
                            name: volumeName
                        )
                    }
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}

struct CommandPreviewBox: View {
    @Environment(AppSettings.self) private var settings
    let command: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(settings.t("将执行的底层命令预览", "Command Preview"))
                .font(.caption2.bold())
                .foregroundStyle(.secondary)
            Text(command)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.07))
                .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }
}
