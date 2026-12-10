import Foundation
import SwiftUI
import AppKit
import DiskCore

public enum WorkspaceMode: String, CaseIterable, Identifiable {
    case partitions = "分区管理"
    case recovery = "数据恢复"
    case diagnostics = "坏道与 S.M.A.R.T."
    case diskTest = "磁盘测试"

    public var id: String { rawValue }

    public var icon: String {
        switch self {
        case .partitions: return "internaldrive"
        case .recovery: return "doc.text.magnifyingglass"
        case .diagnostics: return "waveform.path.ecg"
        case .diskTest: return "speedometer"
        }
    }
}

public enum ActiveSheet: Identifiable {
    case createVirtualDisk
    case eraseVolume(PartitionItem)
    case splitPartition(PartitionItem)
    case resizePartition(PartitionItem)
    case addAPFSVolume(DiskDevice)
    case eraseDisk(DiskDevice, defaultScheme: PartitionScheme = .gpt)
    case quickPartition(DiskDevice)
    case renameVolume(PartitionItem)
    case createImage(sourceDevice: String, defaultName: String)
    case cloneVolume(target: PartitionItem)

    public var id: String {
        switch self {
        case .createVirtualDisk: return "createVirtualDisk"
        case .eraseVolume(let p): return "eraseVolume-\(p.id)"
        case .splitPartition(let p): return "splitPartition-\(p.id)"
        case .resizePartition(let p): return "resizePartition-\(p.id)"
        case .addAPFSVolume(let d): return "addAPFSVolume-\(d.id)"
        case .eraseDisk(let d, let s): return "eraseDisk-\(d.id)-\(s.rawValue)"
        case .quickPartition(let d): return "quickPartition-\(d.id)"
        case .renameVolume(let p): return "renameVolume-\(p.id)"
        case .createImage(let src, _): return "createImage-\(src)"
        case .cloneVolume(let p): return "cloneVolume-\(p.id)"
        }
    }
}

public enum InspectorTab: String, CaseIterable, Identifiable {
    case details = "属性详情"
    case gptTable = "GPT 分区表"
    case hexViewer = "扇区十六进制"
    case logs = "操作日志"

    public var id: String { rawValue }
}

@MainActor
@Observable
public final class DiskViewModel {
    public let service: DiskManagerService
    public let sandbox: VirtualDiskSandbox
    public let imagingService: DiskImagingService
    public let smartService: SmartHealthService
    private let monitor = DiskArbitrationMonitor()
    private let rawReader = FileRawBlockReader()
    private let carvingEngine = FileCarvingEngine()
    private let partitionScanner = PartitionRecoveryScanner()
    private let surfaceEngine = SurfaceScanEngine()
    private let benchmarkEngine = DiskBenchmarkEngine()
    private let expandTester = QuickExpandTester()
    private let agingTester = DiskAgingTester()

    public var workspaceMode: WorkspaceMode = .partitions
    public var isDemoMode = false
    public var disks: [DiskDevice] = []
    public var selectedDiskID: String?
    public var selectedPartitionID: String?
    public var isLoading = false
    public var isOperating = false
    public var statusMessage: String?
    public var errorMessage: String?
    public var activeSheet: ActiveSheet?
    public var selectedInspectorTab: InspectorTab = .details
    public var commandLogs: [CommandLogEntry] = []

    // Raw sector hex viewer & GPT template state
    public var currentLBA: UInt64 = 0
    public var hexDumpText: String = ""
    public var hexError: String?
    public var parsedMBR: MBRHeaderInfo?
    public var parsedGPT: GPTHeaderInfo?
    public var parsedGPTEntries: [GPTPartitionEntry] = []
    public var searchHits: [SectorSearchHit] = []

    // Data Recovery state
    public var selectedCarveTypes: Set<CarvableFileType> = [.jpeg, .png, .pdf, .zip]
    public var isScanningFiles = false
    public var fileScanProgress: Double = 0
    public var carvedHits: [CarvedFileHit] = []
    public var isScanningPartitions = false
    public var partitionScanProgress: Double = 0
    public var recoveredPartitions: [RecoveredPartitionCandidate] = []
    private var recoveryTask: Task<Void, Never>?

    // Bad Sector Surface Scan & SMART state
    public var isSurfaceScanning = false
    public var surfaceScanProgress: Double = 0
    public var surfaceBlocks: [SurfaceBlockResult] = []
    public var surfaceSummary: SurfaceScanSummary?
    private var surfaceTask: Task<Void, Never>?
    public var smartReport: SmartHealthReport?
    public var isLoadingSmart = false

    // Merged MyDiskTest (Disk Test) state
    public var isRunningDiskTest = false
    public var diskTestProgress: Double = 0
    public var diskTestPhase: String = ""
    public var benchmarkReport: BenchmarkReport?
    public var expandCells: [ExpandBlockCell] = []
    public var expandSummary: ExpandTestSummary?
    public var agingResults: [AgingRoundResult] = []
    private var diskTestTask: Task<Void, Never>?

    public init() {
        let runner = CommandRunner()
        self.service = DiskManagerService(runner: runner)
        self.sandbox = VirtualDiskSandbox(runner: runner)
        self.imagingService = DiskImagingService(runner: runner)
        self.smartService = SmartHealthService(runner: runner)
    }

    public var selectedDisk: DiskDevice? {
        disks.first(where: { $0.id == selectedDiskID }) ?? disks.first
    }

    public var selectedPartition: PartitionItem? {
        guard let id = selectedPartitionID else { return nil }
        for disk in disks {
            if let found = disk.displayEntries.first(where: { $0.id == id }) {
                return found
            }
        }
        return nil
    }

    /// Best readable raw path for low-level scanning (backing `.dmg` if virtual, else `/dev/rdiskX`).
    public var activeRawScanPath: String? {
        guard let disk = selectedDisk else { return nil }
        return disk.backingImagePath ?? disk.rawDeviceNode
    }

    public func startMonitoring() {
        guard !isDemoMode else { return }
        monitor.start { [weak self] in
            Task { @MainActor in
                await self?.refreshDisks()
            }
        }
        Task {
            await refreshDisks()
        }
    }

    public func stopMonitoring() {
        monitor.stop()
        recoveryTask?.cancel()
        surfaceTask?.cancel()
        diskTestTask?.cancel()
    }

    public func refreshDisks() async {
        isLoading = true
        defer { isLoading = false }

        do {
            let virtualMap = await sandbox.attachedImages
            let fetched = try await service.listDisks(virtualImagePaths: virtualMap)
            self.disks = fetched
            self.errorMessage = nil

            if selectedDiskID == nil || !fetched.contains(where: { $0.id == selectedDiskID }) {
                selectedDiskID = fetched.first?.id
            }
            if let pID = selectedPartitionID,
               !fetched.flatMap(\.displayEntries).contains(where: { $0.id == pID }) {
                selectedPartitionID = nil
            }
            await syncLogs()
            if selectedInspectorTab == .hexViewer || selectedInspectorTab == .gptTable {
                loadCurrentSector()
            }
        } catch {
            self.errorMessage = error.localizedDescription
            await syncLogs()
        }
    }

    public func selectDisk(_ disk: DiskDevice) {
        selectedDiskID = disk.id
        selectedPartitionID = nil
        smartReport = nil
        if selectedInspectorTab == .hexViewer || selectedInspectorTab == .gptTable {
            loadCurrentSector()
        }
        if workspaceMode == .diagnostics {
            loadSmartHealth()
        }
    }

    public func selectPartition(_ partition: PartitionItem, in disk: DiskDevice) {
        selectedDiskID = disk.id
        selectedPartitionID = partition.id
        if selectedInspectorTab == .hexViewer || selectedInspectorTab == .gptTable {
            loadCurrentSector()
        }
    }

    // MARK: - Sector Hex & GPT Table Inspection

    public func loadCurrentSector() {
        guard let disk = selectedDisk, let targetPath = activeRawScanPath else {
            hexDumpText = ""
            hexError = "请先选择一个磁盘"
            return
        }

        let sectorSize = Int(disk.blockSize > 0 ? disk.blockSize : 512)

        do {
            let data = try rawReader.readSector(path: targetPath, lba: currentLBA, sectorSize: sectorSize)
            hexDumpText = SectorParser.formatHexDump(data, baseOffset: currentLBA * UInt64(sectorSize))
            hexError = nil

            if let s0 = try? rawReader.readSector(path: targetPath, lba: 0, sectorSize: 512) {
                parsedMBR = SectorParser.parseMBR(s0)
            }
            if let s1 = try? rawReader.readSector(path: targetPath, lba: 1, sectorSize: 512) {
                parsedGPT = SectorParser.parseGPTHeader(s1)
            }
            if let entriesData = try? rawReader.readBytes(path: targetPath, offset: 1024, length: 32 * 512) {
                parsedGPTEntries = SectorParser.parseGPTEntries(
                    entriesData,
                    entrySize: Int(parsedGPT?.sizeOfPartitionEntry ?? 128)
                )
            }
        } catch {
            hexDumpText = ""
            parsedMBR = nil
            parsedGPT = nil
            parsedGPTEntries = []
            hexError = error.localizedDescription
        }
    }

    public func searchSectors(query: String, isHex: Bool) {
        guard let targetPath = activeRawScanPath, let disk = selectedDisk else { return }
        let pattern: Data?
        if isHex {
            pattern = SectorParser.parseHexString(query)
        } else {
            pattern = query.data(using: .utf8)
        }
        guard let validPattern = pattern, !validPattern.isEmpty else {
            errorMessage = isHex ? "请输入有效的十六进制字节序列（例如 45 46 49 20）" : "搜索关键词不能为空"
            return
        }

        do {
            let hits = try rawReader.searchPattern(
                path: targetPath,
                pattern: validPattern,
                startLBA: 0,
                maxSectors: 8192,
                sectorSize: Int(disk.blockSize > 0 ? disk.blockSize : 512)
            )
            searchHits = hits
            statusMessage = hits.isEmpty ? "在前 8192 个扇区中未找到匹配内容" : "找到 \(hits.count) 处匹配扇区"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func backupPartitionTable() {
        guard let disk = selectedDisk, let targetPath = activeRawScanPath else { return }
        do {
            let backup = try rawReader.backupPartitionTable(
                path: targetPath,
                deviceName: disk.deviceIdentifier,
                sectorSize: Int(disk.blockSize > 0 ? disk.blockSize : 512)
            )
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "\(disk.deviceIdentifier)_partition_table.ptbak.json"
            panel.title = "备份分区表 (MBR + GPT)"
            if panel.runModal() == .OK, let url = panel.url {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                encoder.dateEncodingStrategy = .iso8601
                let json = try encoder.encode(backup)
                try json.write(to: url, options: .atomic)
                statusMessage = "已成功备份 \(disk.deviceIdentifier) 分区表（含 \(backup.gptEntries.count) 个 GPT 表项）到 \(url.lastPathComponent)"
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Data Recovery (File Carving & Lost Partition Search)

    public func startFileCarving() {
        guard let targetPath = activeRawScanPath, let disk = selectedDisk else { return }
        recoveryTask?.cancel()
        isScanningFiles = true
        fileScanProgress = 0
        carvedHits = []
        errorMessage = nil

        let types = selectedCarveTypes
        let sectorSize = Int(disk.blockSize > 0 ? disk.blockSize : 512)
        let engine = carvingEngine

        recoveryTask = Task.detached(priority: .userInitiated) {
            do {
                let hits = try engine.scan(
                    path: targetPath,
                    types: types,
                    sectorSize: sectorSize
                ) { progress, _ in
                    Task { @MainActor in
                        self.fileScanProgress = progress
                    }
                }
                await MainActor.run {
                    self.carvedHits = hits
                    self.isScanningFiles = false
                    self.fileScanProgress = 1.0
                    self.statusMessage = "文件恢复扫描完成，共发现 \(hits.count) 个可恢复文件特征"
                }
            } catch {
                await MainActor.run {
                    self.isScanningFiles = false
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    public func exportCarvedHit(_ hit: CarvedFileHit) {
        guard let targetPath = activeRawScanPath else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "导出到此文件夹"
        panel.title = "选择恢复文件保存目录（请勿保存回原损坏分区）"

        if panel.runModal() == .OK, let dir = panel.url {
            do {
                let dest = try carvingEngine.exportHit(hit, from: targetPath, toDirectory: dir)
                statusMessage = "已恢复并导出文件：\(dest.lastPathComponent)"
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    public func startPartitionRecoveryScan() {
        guard let targetPath = activeRawScanPath, let disk = selectedDisk else { return }
        recoveryTask?.cancel()
        isScanningPartitions = true
        partitionScanProgress = 0
        recoveredPartitions = []
        errorMessage = nil

        let sectorSize = Int(disk.blockSize > 0 ? disk.blockSize : 512)
        let scanner = partitionScanner

        recoveryTask = Task.detached(priority: .userInitiated) {
            do {
                let hits = try scanner.scan(path: targetPath, sectorSize: sectorSize) { progress, _ in
                    Task { @MainActor in
                        self.partitionScanProgress = progress
                    }
                }
                await MainActor.run {
                    self.recoveredPartitions = hits
                    self.isScanningPartitions = false
                    self.partitionScanProgress = 1.0
                    self.statusMessage = "丢失分区扫描完成，发现 \(hits.count) 个分区/超级块特征"
                }
            } catch {
                await MainActor.run {
                    self.isScanningPartitions = false
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    public func cancelRecoveryScan() {
        recoveryTask?.cancel()
        isScanningFiles = false
        isScanningPartitions = false
    }

    // MARK: - Surface Scan & S.M.A.R.T.

    public func startSurfaceScan(gridCount: Int = 300) {
        guard let targetPath = activeRawScanPath, let disk = selectedDisk else { return }
        surfaceTask?.cancel()
        isSurfaceScanning = true
        surfaceScanProgress = 0
        surfaceSummary = nil
        errorMessage = nil
        surfaceBlocks = (0..<gridCount).map {
            SurfaceBlockResult(id: $0, startLBA: 0, latencyMs: 0, grade: .pending)
        }

        let sectorSize = Int(disk.blockSize > 0 ? disk.blockSize : 512)
        let engine = surfaceEngine

        surfaceTask = Task.detached(priority: .userInitiated) {
            do {
                let summary = try engine.scan(
                    path: targetPath,
                    gridBlockCount: gridCount,
                    sectorSize: sectorSize
                ) { block, progress in
                    Task { @MainActor in
                        if block.id < self.surfaceBlocks.count {
                            self.surfaceBlocks[block.id] = block
                        }
                        self.surfaceScanProgress = progress
                    }
                }
                await MainActor.run {
                    self.surfaceSummary = summary
                    self.isSurfaceScanning = false
                    self.surfaceScanProgress = 1.0
                    self.statusMessage = String(
                        format: "坏道检测完成：扫描 %d 块，坏道/严重慢 %d 块，平均读取 %.1f MB/s",
                        summary.scannedBlocks, summary.badCount, summary.averageSpeedMBps
                    )
                }
            } catch {
                await MainActor.run {
                    self.isSurfaceScanning = false
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    public func stopSurfaceScan() {
        surfaceTask?.cancel()
        isSurfaceScanning = false
    }

    public func loadSmartHealth() {
        guard let disk = selectedDisk else { return }
        isLoadingSmart = true
        Task {
            defer { isLoadingSmart = false }
            do {
                smartReport = try await smartService.inspect(disk: disk)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Merged MyDiskTest (Benchmark, Quick Expand, Aging)

    public func startBenchmark(mountPoint: String, sizeMB: Int) {
        diskTestTask?.cancel()
        isRunningDiskTest = true
        diskTestProgress = 0
        diskTestPhase = "初始化基准测速…"
        errorMessage = nil
        let engine = benchmarkEngine

        diskTestTask = Task.detached(priority: .userInitiated) {
            do {
                let finalReport = try engine.run(mountPoint: mountPoint, testSizeMB: sizeMB) { update in
                    Task { @MainActor in
                        self.diskTestPhase = update.phase
                        self.diskTestProgress = update.progress
                        self.benchmarkReport = update.report
                    }
                }
                await MainActor.run {
                    self.benchmarkReport = finalReport
                    self.isRunningDiskTest = false
                    self.diskTestProgress = 1.0
                    self.statusMessage = String(format: "基准测速完成：顺序写 %.1f / 读 %.1f MB/s", finalReport.seqWriteMBps, finalReport.seqReadMBps)
                }
            } catch {
                await MainActor.run {
                    self.isRunningDiskTest = false
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    public func startQuickExpandTest(mountPoint: String, sizeMB: Int) {
        diskTestTask?.cancel()
        isRunningDiskTest = true
        diskTestProgress = 0
        diskTestPhase = "准备扩容与完整性校验…"
        expandSummary = nil
        errorMessage = nil
        let tester = expandTester

        diskTestTask = Task.detached(priority: .userInitiated) {
            do {
                let summary = try tester.run(mountPoint: mountPoint, testSizeMB: sizeMB) { cells, progress, phase in
                    Task { @MainActor in
                        self.expandCells = cells
                        self.diskTestProgress = progress
                        self.diskTestPhase = phase
                    }
                }
                await MainActor.run {
                    self.expandSummary = summary
                    self.isRunningDiskTest = false
                    self.diskTestProgress = 1.0
                    self.statusMessage = summary.verdictTitle
                }
            } catch {
                await MainActor.run {
                    self.isRunningDiskTest = false
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    public func startAgingTest(mountPoint: String, rounds: Int, sizeMB: Int) {
        diskTestTask?.cancel()
        isRunningDiskTest = true
        diskTestProgress = 0
        diskTestPhase = "正在执行老化拷机测试…"
        agingResults = []
        errorMessage = nil
        let tester = agingTester

        diskTestTask = Task.detached(priority: .userInitiated) {
            do {
                let results = try tester.run(mountPoint: mountPoint, rounds: rounds, sizePerRoundMB: sizeMB) { res, progress in
                    Task { @MainActor in
                        self.agingResults.append(res)
                        self.diskTestProgress = progress
                    }
                }
                await MainActor.run {
                    self.agingResults = results
                    self.isRunningDiskTest = false
                    self.diskTestProgress = 1.0
                    let totalErrs = results.reduce(0) { $0 + $1.errorCount }
                    self.statusMessage = "老化测试完成（\(results.count) 轮），总校验错误：\(totalErrs)"
                }
            } catch {
                await MainActor.run {
                    self.isRunningDiskTest = false
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    public func cancelDiskTest() {
        diskTestTask?.cancel()
        isRunningDiskTest = false
    }

    // MARK: - Partition, Virtual Disk & Imaging Operations

    public func runOperation(
        successMessage: String,
        operation: @escaping () async throws -> Void
    ) {
        isOperating = true
        errorMessage = nil
        statusMessage = nil

        Task {
            defer { isOperating = false }
            do {
                try await operation()
                statusMessage = successMessage
                await syncLogs()
                await refreshDisks()
            } catch {
                errorMessage = error.localizedDescription
                await syncLogs()
            }
        }
    }

    public func createVirtualDisk(
        name: String,
        sizeMB: Int,
        scheme: PartitionScheme,
        format: FileSystemFormat
    ) {
        runOperation(successMessage: "已创建并挂载虚拟测试磁盘「\(name)」(\(sizeMB) MB)") { [sandbox] in
            let created = try await sandbox.createAndAttach(
                name: name,
                sizeMB: sizeMB,
                scheme: scheme,
                initialFormat: format
            )
            await MainActor.run {
                self.selectedDiskID = created.deviceIdentifier
            }
        }
    }

    public func attachExternalImagePanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.diskImage, .data]
        panel.title = "加载外部虚拟磁盘镜像 (.dmg / .img / .cdr / .iso)"
        if panel.runModal() == .OK, let url = panel.url {
            runOperation(successMessage: "已挂载外部镜像：\(url.lastPathComponent)") { [sandbox] in
                let attached = try await sandbox.attachExistingImage(at: url.path)
                await MainActor.run {
                    self.selectedDiskID = attached.deviceIdentifier
                }
            }
        }
    }

    public func detachVirtualDisk(_ disk: DiskDevice, deleteFile: Bool) {
        runOperation(successMessage: "已弹出虚拟磁盘 \(disk.deviceIdentifier)") { [sandbox] in
            try await sandbox.detach(deviceIdentifier: disk.deviceIdentifier, deleteImageFile: deleteFile)
        }
    }

    public func toggleMount(_ partition: PartitionItem) {
        if partition.isMounted {
            runOperation(successMessage: "已卸载 \(partition.deviceIdentifier)") { [service] in
                try await service.unmount(partition: partition)
            }
        } else {
            runOperation(successMessage: "已挂载 \(partition.deviceIdentifier)") { [service] in
                try await service.mount(partition: partition)
            }
        }
    }

    public func verifyPartition(_ partition: PartitionItem) {
        runOperation(successMessage: "已完成文件系统校验 \(partition.deviceIdentifier)（详情见操作日志）") { [service] in
            _ = try await service.verifyVolume(partition: partition)
        }
    }

    public func repairPartition(_ partition: PartitionItem) {
        runOperation(successMessage: "已完成文件系统急救修复 \(partition.deviceIdentifier)") { [service] in
            _ = try await service.repairVolume(partition: partition)
        }
    }

    public func zeroFillDisk(_ disk: DiskDevice) {
        runOperation(successMessage: "已完成扇区清零擦除 \(disk.deviceIdentifier)") { [service] in
            try await service.zeroDisk(disk: disk)
        }
    }

    public func deletePartition(_ partition: PartitionItem) {
        runOperation(successMessage: "已删除分区 \(partition.deviceIdentifier)") { [service] in
            try await service.deletePartition(partition: partition)
        }
    }

    public func jumpToHex(lba: UInt64) {
        currentLBA = lba
        workspaceMode = .partitions
        selectedInspectorTab = .hexViewer
        loadCurrentSector()
    }

    public func clearLogs() {
        Task {
            await service.runner.clearLogs()
            await syncLogs()
        }
    }

    private func syncLogs() async {
        commandLogs = await service.runner.logs
    }
}
