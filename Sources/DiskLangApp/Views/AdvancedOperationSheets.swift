import SwiftUI
import AppKit
import DiskCore

/// DiskGenius-style "Quick Partition" (快速分区): configure 1..8 partitions in one shot.
struct QuickPartitionSheet: View {
    @Environment(\.dismiss) private var dismiss
    let viewModel: DiskViewModel
    let disk: DiskDevice

    @State private var scheme: PartitionScheme = .gpt
    @State private var specs: [QuickPartitionSpec] = [
        QuickPartitionSpec(name: "Data1", format: .exFAT, sizeSpec: "50%"),
        QuickPartitionSpec(name: "Data2", format: .apfs, sizeSpec: "R")
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("快速多分区方案 (\(disk.deviceIdentifier))", systemImage: "rectangle.split.3x1")
                .font(.title3.bold())

            Text("⚠️ 将重新划分整块磁盘「\(disk.mediaName)」(\(ByteFormat.string(from: disk.sizeBytes)))，原有数据会被清空。最后一个分区容量填 `R` 表示自动占用剩余空间。")
                .font(.caption)
                .foregroundStyle(.orange)

            HStack {
                Picker("分区表类型:", selection: $scheme) {
                    Text("GPT (GUID)").tag(PartitionScheme.gpt)
                    Text("MBR (FDisk)").tag(PartitionScheme.mbr)
                }
                .pickerStyle(.segmented)
                .frame(width: 240)

                Spacer()

                Button {
                    if specs.count < 8 {
                        specs.insert(
                            QuickPartitionSpec(name: "Part\(specs.count + 1)", format: .exFAT, sizeSpec: "100M"),
                            at: max(0, specs.count - 1)
                        )
                    }
                } label: {
                    Label("添加分区", systemImage: "plus")
                }
                .disabled(specs.count >= 8)
            }

            if scheme == .gpt {
                Label("说明：macOS 下使用 GPT 分区表时，系统会按规范在磁盘开头自动创建一个约 209.7 MB 的隐藏 EFI 分区（正常现象，不影响使用）；若 ≤ 2 TB 且仅需单个纯数据分区，可选 MBR。", systemImage: "info.circle")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            List {
                ForEach($specs) { $spec in
                    HStack(spacing: 8) {
                        TextField("卷标名", text: $spec.name)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 110)

                        Picker("", selection: $spec.format) {
                            ForEach(FileSystemFormat.allCases) { fs in
                                Text(fs.rawValue).tag(fs)
                            }
                        }
                        .frame(width: 150)

                        TextField("容量(如 200M/50%/R)", text: $spec.sizeSpec)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 110)

                        Spacer()

                        Button(role: .destructive) {
                            if specs.count > 1 {
                                specs.removeAll { $0.id == spec.id }
                            }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .disabled(specs.count <= 1)
                    }
                }
            }
            .frame(height: 170)
            .clipShape(RoundedRectangle(cornerRadius: 8))

            CommandPreviewBox(
                command: viewModel.service.previewQuickPartition(
                    disk: disk,
                    scheme: scheme,
                    specs: specs
                ).joined(separator: " ")
            )

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("执行快速分区", role: .destructive) {
                    viewModel.runOperation(successMessage: "已完成 \(disk.deviceIdentifier) 快速分区（\(specs.count) 个分区）") {
                        try await viewModel.service.quickPartition(disk: disk, scheme: scheme, specs: specs)
                    }
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
            }
        }
        .padding(20)
        .frame(width: 560)
    }
}

/// Modal for renaming a volume label (`diskutil rename`).
struct RenameVolumeSheet: View {
    @Environment(\.dismiss) private var dismiss
    let viewModel: DiskViewModel
    let partition: PartitionItem

    @State private var newName: String

    init(viewModel: DiskViewModel, partition: PartitionItem) {
        self.viewModel = viewModel
        self.partition = partition
        self._newName = State(initialValue: partition.volumeName)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("更改卷标 (\(partition.deviceIdentifier))", systemImage: "pencil")
                .font(.title3.bold())

            Form {
                TextField("新卷标名称:", text: $newName)
            }
            .formStyle(.grouped)

            CommandPreviewBox(
                command: viewModel.service.previewRenameVolume(
                    partition: partition,
                    newName: newName
                ).joined(separator: " ")
            )

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("确认改名") {
                    viewModel.runOperation(successMessage: "已将 \(partition.deviceIdentifier) 重命名为「\(newName)」") {
                        try await viewModel.service.renameVolume(partition: partition, newName: newName)
                    }
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

/// Modal for creating a `.dmg`/`.cdr` backup image from a disk or partition.
struct CreateImageSheet: View {
    @Environment(\.dismiss) private var dismiss
    let viewModel: DiskViewModel
    let sourceDevice: String
    let defaultName: String

    @State private var outputPath: String
    @State private var format: DiskImageFormat = .udzo

    init(viewModel: DiskViewModel, sourceDevice: String, defaultName: String) {
        self.viewModel = viewModel
        self.sourceDevice = sourceDevice
        self.defaultName = defaultName
        let desktop = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
        self._outputPath = State(initialValue: desktop.appendingPathComponent("\(defaultName)_backup.dmg").path)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("备份为镜像文件 (\(sourceDevice))", systemImage: "externaldrive.badge.plus")
                .font(.title3.bold())

            Form {
                HStack {
                    TextField("保存路径:", text: $outputPath)
                    Button("浏览…") {
                        let panel = NSSavePanel()
                        panel.nameFieldStringValue = "\(defaultName)_backup.dmg"
                        if panel.runModal() == .OK, let url = panel.url {
                            outputPath = url.path
                        }
                    }
                }
                Picker("镜像格式:", selection: $format) {
                    ForEach(DiskImageFormat.allCases) { f in
                        Text(f.displayName).tag(f)
                    }
                }
            }
            .formStyle(.grouped)

            CommandPreviewBox(
                command: viewModel.imagingService.previewCreateImage(
                    sourceDevice: sourceDevice,
                    outputPath: outputPath,
                    format: format
                ).joined(separator: " ")
            )

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("开始制作镜像") {
                    viewModel.runOperation(successMessage: "已生成备份镜像：\(URL(fileURLWithPath: outputPath).lastPathComponent)") {
                        try await viewModel.imagingService.createImage(
                            sourceDevice: sourceDevice,
                            outputPath: outputPath,
                            format: format
                        )
                    }
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}

/// Modal for cloning a source volume or `.dmg` image onto a target partition (`asr restore`).
struct CloneVolumeSheet: View {
    @Environment(\.dismiss) private var dismiss
    let viewModel: DiskViewModel
    let target: PartitionItem

    @State private var sourcePath = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("克隆/还原到分区 \(target.deviceIdentifier)", systemImage: "doc.on.doc")
                .font(.title3.bold())

            Text("⚠️ 目标分区 \(target.deviceIdentifier) (\(target.volumeName)) 将被抹掉并完整覆写为源卷或镜像内容。")
                .font(.caption)
                .foregroundStyle(.red)

            Form {
                HStack {
                    TextField("源卷挂载点或 .dmg 路径:", text: $sourcePath)
                    Button("选择镜像…") {
                        let panel = NSOpenPanel()
                        panel.canChooseFiles = true
                        panel.canChooseDirectories = true
                        if panel.runModal() == .OK, let url = panel.url {
                            sourcePath = url.path
                        }
                    }
                }
            }
            .formStyle(.grouped)

            CommandPreviewBox(
                command: viewModel.imagingService.previewCloneVolume(
                    sourcePath: sourcePath.isEmpty ? "<源路径>" : sourcePath,
                    targetDevice: target.deviceNode
                ).joined(separator: " ")
            )

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("开始克隆", role: .destructive) {
                    viewModel.runOperation(successMessage: "已完成克隆到 \(target.deviceIdentifier)") {
                        try await viewModel.imagingService.cloneVolume(
                            sourcePath: sourcePath,
                            targetPartition: target
                        )
                    }
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(sourcePath.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}
