import SwiftUI
import DiskCore

/// DiskGenius-inspired proportional color-coded partition map bar with right-click context menus
/// and adaptive Light/Dark mode contrast.
public struct PartitionBarView<MenuContent: View>: View {
    @Environment(AppSettings.self) private var settings
    let disk: DiskDevice
    let selectedPartitionID: String?
    let onSelect: (PartitionItem) -> Void
    @ViewBuilder let partitionMenu: (PartitionItem) -> MenuContent

    public init(
        disk: DiskDevice,
        selectedPartitionID: String?,
        onSelect: @escaping (PartitionItem) -> Void,
        @ViewBuilder partitionMenu: @escaping (PartitionItem) -> MenuContent
    ) {
        self.disk = disk
        self.selectedPartitionID = selectedPartitionID
        self.onSelect = onSelect
        self.partitionMenu = partitionMenu
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(settings.t("分区布局图", "Partition Map"))
                    .font(.headline)
                Text(settings.t("（支持右键分区操作）", "(Right-click any partition)"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                legendView
            }

            GeometryReader { geo in
                let total = max(Double(disk.sizeBytes), 1)
                let entries = disk.displayEntries
                let unallocated = disk.isSynthesizedAPFS ? 0 : disk.unallocatedBytes
                let showUnallocated = unallocated > 10 * 1024 * 1024

                HStack(spacing: 3) {
                    if entries.isEmpty {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color.secondary.opacity(0.18))
                            .overlay(
                                Text(settings.t(
                                    "未分配空间 (\(ByteFormat.string(from: disk.sizeBytes)))",
                                    "Unallocated (\(ByteFormat.string(from: disk.sizeBytes)))"
                                ))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            )
                    } else {
                        ForEach(entries) { part in
                            let rawFraction = Double(part.sizeBytes) / total
                            let minWidth: CGFloat = 54
                            let width = max(minWidth, geo.size.width * rawFraction - 3)
                            let isSelected = part.id == selectedPartitionID

                            Button {
                                onSelect(part)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 4) {
                                        Text(part.volumeName.isEmpty ? part.deviceIdentifier : part.volumeName)
                                            .font(.caption.bold())
                                            .lineLimit(1)
                                        if part.isSystemProtected {
                                            Image(systemName: "lock.fill")
                                                .font(.caption2)
                                        }
                                    }
                                    Text(part.filesystemType ?? part.content)
                                        .font(.caption2)
                                        .opacity(0.92)
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                    Text(ByteFormat.string(from: part.sizeBytes))
                                        .font(.caption2.monospacedDigit())
                                        .opacity(0.95)
                                        .lineLimit(1)
                                }
                                .padding(6)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                                .foregroundStyle(.white)
                                .background(
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(color(for: part.category).gradient)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .stroke(isSelected ? Color.primary : Color.clear, lineWidth: 2.5)
                                )
                                .shadow(color: isSelected ? color(for: part.category).opacity(0.55) : .clear, radius: 4)
                            }
                            .buttonStyle(.plain)
                            .frame(width: min(width, geo.size.width))
                            .help("\(part.deviceIdentifier) · \(part.volumeName) · \(ByteFormat.string(from: part.sizeBytes))")
                            .contextMenu {
                                partitionMenu(part)
                            }
                        }

                        if showUnallocated {
                            RoundedRectangle(cornerRadius: 6)
                                .fill(Color.secondary.opacity(0.16))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                                        .foregroundStyle(.secondary)
                                )
                                .overlay(
                                    VStack(spacing: 2) {
                                        Text(settings.t("未分配", "Free"))
                                            .font(.caption2.bold())
                                        Text(ByteFormat.string(from: unallocated))
                                            .font(.caption2.monospacedDigit())
                                    }
                                    .foregroundStyle(.secondary)
                                )
                                .frame(minWidth: 64)
                        }
                    }
                }
            }
            .frame(height: 68)
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.primary.opacity(0.1), lineWidth: 1)
        )
    }

    private var legendView: some View {
        HStack(spacing: 10) {
            legendDot("APFS", color: .blue)
            legendDot("ExFAT/FAT", color: .green)
            legendDot("HFS+", color: .teal)
            legendDot("EFI", color: .orange)
            legendDot("NTFS", color: .purple)
            legendDot(settings.t("未分配", "Free"), color: .gray)
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
    }

    private func legendDot(_ label: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label)
        }
    }

    private func color(for category: PartitionCategory) -> Color {
        switch category {
        case .efi: return .orange
        case .apfsContainer: return .indigo
        case .apfsVolume: return .blue
        case .hfs: return .teal
        case .exfatOrFat: return .green
        case .ntfs: return .purple
        case .linux: return .pink
        case .freeSpace: return .gray
        case .other: return .brown
        }
    }
}
