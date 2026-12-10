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
    private var sectorTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var recoveryRunID = UUID()
    private var surfaceRunID = UUID()
    private var diskTestRunID = UUID()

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
        sectorTask?.cancel()
        searchTask?.cancel()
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

        let lba = currentLBA
        let sectorSize = Int(disk.blockSize > 0 ? disk.blockSize : 512)
        let reader = rawReader

        sectorTask?.cancel()
        sectorTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let data = try reader.readSector(path: targetPath, lba: lba, sectorSize: sectorSize)
                let dump = SectorParser.formatHexDump(data, baseOffset: lba * UInt64(sectorSize))

                let mbr: MBRHeaderInfo?
                if let s0 = try? reader.readSector(path: targetPath, lba: 0, sectorSize: sectorSize) {
                    mbr = SectorParser.parseMBR(s0)
                } else {
                    mbr = nil
                }

                let gpt: GPTHeaderInfo?
                if let s1 = try? reader.readSector(path: targetPath, lba: 1, sectorSize: sectorSize) {
                    gpt = SectorParser.parseGPTHeader(s1)
                } else {
                    gpt = nil
                }

                let entries: [GPTPartitionEntry]
                let entryStartLBA = gpt?.partitionEntryStartLBA ?? 2
                let entrySize = Int(gpt?.sizeOfPartitionEntry ?? 128)
                let entryCount = Int(min(gpt?.numberOfPartitionEntries ?? 128, 256))
                let rawEntriesLen = max(sectorSize, ((entryCount * max(entrySize, 128) + sectorSize - 1) / sectorSize) * sectorSize)
                if let entriesData = try? reader.readBytes(
                    path: targetPath,
                    offset: entryStartLBA * UInt64(sectorSize),
                    length: rawEntriesLen
                ) {
                    entries = SectorParser.parseGPTEntries(entriesData, entrySize: entrySize)
                } else {
                    entries = []
                }

                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.hexDumpText = dump
                    self.hexError = nil
                    self.parsedMBR = mbr
                    self.parsedGPT = gpt
                    self.parsedGPTEntries = entries
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.hexDumpText = ""
                    self.parsedMBR = nil
                    self.parsedGPT = nil
                    self.parsedGPTEntries = []
                    self.hexError = error.localizedDescription
                }
            }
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

        let sectorSize = Int(disk.blockSize > 0 ? disk.blockSize : 512)
        let reader = rawReader
        searchTask?.cancel()
        statusMessage = "正在搜索前 8192 个扇区…"
        searchTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let hits = try reader.searchPattern(
                    path: targetPath,
                    pattern: validPattern,
                    startLBA: 0,
                    maxSectors: 8192,
                    sectorSize: sectorSize
                )
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.searchHits = hits
                    self.statusMessage = hits.isEmpty ? "在前 8192 个扇区中未找到匹配内容" : "找到 \(hits.count) 处匹配扇区"
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    self?.errorMessage = error.localizedDescription
                }
            }
        }
    }

    public func backupPartitionTable() {
        guard let disk = selectedDisk, let targetPath = activeRawScanPath else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(disk.deviceIdentifier)_partition_table.ptbak.json"
        panel.title = "备份分区表 (MBR + GPT)"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let sectorSize = Int(disk.blockSize > 0 ? disk.blockSize : 512)
        let deviceId = disk.deviceIdentifier
        let reader = rawReader
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let backup = try reader.backupPartitionTable(
                    path: targetPath,
                    deviceName: deviceId,
                    sectorSize: sectorSize
                )
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                encoder.dateEncodingStrategy = .iso8601
                let json = try encoder.encode(backup)
                try json.write(to: url, options: .atomic)
                await MainActor.run { [weak self] in
                    self?.statusMessage = "已成功备份 \(deviceId) 分区表（含 \(backup.gptEntries.count) 个 GPT 表项）到 \(url.lastPathComponent)"
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.errorMessage = error.localizedDescription
                }
            }
        }
    }

    // MARK: - Data Recovery (File Carving & Lost Partition Search)

    public func startFileCarving() {
        guard let targetPath = activeRawScanPath, let disk = selectedDisk else { return }
        recoveryTask?.cancel()
        let runID = UUID()
        recoveryRunID = runID
        isScanningFiles = true
        fileScanProgress = 0
        carvedHits = []
        errorMessage = nil

        let types = selectedCarveTypes
        let sectorSize = Int(disk.blockSize > 0 ? disk.blockSize : 512)
        let engine = carvingEngine

        recoveryTask = Task.detached(priority: .userInitiated) { [weak self] in
            let vm = self
            do {
                let hits = try engine.scan(
                    path: targetPath,
                    types: types,
                    sectorSize: sectorSize
                ) { progress, _ in
                    Task { @MainActor in
                        guard let vm, vm.recoveryRunID == runID else { return }
                        vm.fileScanProgress = progress
                    }
                }
                await MainActor.run {
                    guard let vm, vm.recoveryRunID == runID else { return }
                    vm.carvedHits = hits
                    vm.isScanningFiles = false
                    vm.fileScanProgress = 1.0
                    vm.statusMessage = "文件恢复扫描完成，共发现 \(hits.count) 个可恢复文件特征"
                }
            } catch {
                await MainActor.run {
                    guard let vm, vm.recoveryRunID == runID else { return }
                    vm.isScanningFiles = false
                    vm.errorMessage = error.localizedDescription
                }
            }
        }
    }

    public func exportCarvedHit(_ hit: CarvedFileHit) {
        guard let targetPath = activeRawScanPath, let disk = selectedDisk else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "导出到此文件夹"
        panel.title = "选择恢复文件保存目录（请勿保存回原损坏分区）"

        guard panel.runModal() == .OK, let dir = panel.url else { return }
        let sectorSize = Int(disk.blockSize > 0 ? disk.blockSize : 512)
        let engine = carvingEngine
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let dest = try engine.exportHit(hit, from: targetPath, toDirectory: dir, sectorSize: sectorSize)
                await MainActor.run { [weak self] in
                    self?.statusMessage = "已恢复并导出文件：\(dest.lastPathComponent)"
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.errorMessage = error.localizedDescription
                }
            }
        }
    }

    public func startPartitionRecoveryScan() {
        guard let targetPath = activeRawScanPath, let disk = selectedDisk else { return }
        recoveryTask?.cancel()
        let runID = UUID()
        recoveryRunID = runID
        isScanningPartitions = true
        partitionScanProgress = 0
        recoveredPartitions = []
        errorMessage = nil

        let sectorSize = Int(disk.blockSize > 0 ? disk.blockSize : 512)
        let scanner = partitionScanner

        recoveryTask = Task.detached(priority: .userInitiated) { [weak self] in
            let vm = self
            do {
                let hits = try scanner.scan(path: targetPath, sectorSize: sectorSize) { progress, _ in
                    Task { @MainActor in
                        guard let vm, vm.recoveryRunID == runID else { return }
                        vm.partitionScanProgress = progress
                    }
                }
                await MainActor.run {
                    guard let vm, vm.recoveryRunID == runID else { return }
                    vm.recoveredPartitions = hits
                    vm.isScanningPartitions = false
                    vm.partitionScanProgress = 1.0
                    vm.statusMessage = "丢失分区扫描完成，发现 \(hits.count) 个分区/超级块特征"
                }
            } catch {
                await MainActor.run {
                    guard let vm, vm.recoveryRunID == runID else { return }
                    vm.isScanningPartitions = false
                    vm.errorMessage = error.localizedDescription
                }
            }
        }
    }

    public func cancelRecoveryScan() {
        recoveryRunID = UUID()
        recoveryTask?.cancel()
        isScanningFiles = false
        isScanningPartitions = false
    }

    // MARK: - Surface Scan & S.M.A.R.T.

    public func startSurfaceScan(gridCount: Int = 300) {
        guard let targetPath = activeRawScanPath, let disk = selectedDisk else { return }
        surfaceTask?.cancel()
        let runID = UUID()
        surfaceRunID = runID
        isSurfaceScanning = true
        surfaceScanProgress = 0
        surfaceSummary = nil
        errorMessage = nil
        surfaceBlocks = (0..<gridCount).map {
            SurfaceBlockResult(id: $0, startLBA: 0, latencyMs: 0, grade: .pending)
        }

        let sectorSize = Int(disk.blockSize > 0 ? disk.blockSize : 512)
        let engine = surfaceEngine

        surfaceTask = Task.detached(priority: .userInitiated) { [weak self] in
            let vm = self
            do {
                let summary = try engine.scan(
                    path: targetPath,
                    gridBlockCount: gridCount,
                    sectorSize: sectorSize
                ) { block, progress in
                    Task { @MainActor in
                        guard let vm, vm.surfaceRunID == runID else { return }
                        if block.id < vm.surfaceBlocks.count {
                            vm.surfaceBlocks[block.id] = block
                        }
                        vm.surfaceScanProgress = progress
                    }
                }
                await MainActor.run {
                    guard let vm, vm.surfaceRunID == runID else { return }
                    vm.surfaceSummary = summary
                    vm.isSurfaceScanning = false
                    vm.surfaceScanProgress = 1.0
                    vm.statusMessage = String(
                        format: "坏道检测完成：扫描 %d 块，坏道/严重慢 %d 块，平均读取 %.1f MB/s",
                        summary.scannedBlocks, summary.badCount, summary.averageSpeedMBps
                    )
                }
            } catch {
                await MainActor.run {
                    guard let vm, vm.surfaceRunID == runID else { return }
                    vm.isSurfaceScanning = false
                    vm.errorMessage = error.localizedDescription
                }
            }
        }
    }

    public func stopSurfaceScan() {
        surfaceRunID = UUID()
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
        let runID = UUID()
        diskTestRunID = runID
        isRunningDiskTest = true
        diskTestProgress = 0
        diskTestPhase = "初始化基准测速…"
        errorMessage = nil
        let engine = benchmarkEngine

        diskTestTask = Task.detached(priority: .userInitiated) { [weak self] in
            let vm = self
            do {
                let finalReport = try engine.run(mountPoint: mountPoint, testSizeMB: sizeMB) { update in
                    Task { @MainActor in
                        guard let vm, vm.diskTestRunID == runID else { return }
                        vm.diskTestPhase = update.phase
                        vm.diskTestProgress = update.progress
                        vm.benchmarkReport = update.report
                    }
                }
                await MainActor.run {
                    guard let vm, vm.diskTestRunID == runID else { return }
                    vm.benchmarkReport = finalReport
                    vm.isRunningDiskTest = false
                    vm.diskTestProgress = 1.0
                    vm.statusMessage = String(format: "基准测速完成：顺序写 %.1f / 读 %.1f MB/s", finalReport.seqWriteMBps, finalReport.seqReadMBps)
                }
            } catch {
                await MainActor.run {
                    guard let vm, vm.diskTestRunID == runID else { return }
                    vm.isRunningDiskTest = false
                    vm.errorMessage = error.localizedDescription
                }
            }
        }
    }

    public func startQuickExpandTest(mountPoint: String, sizeMB: Int) {
        diskTestTask?.cancel()
        let runID = UUID()
        diskTestRunID = runID
        isRunningDiskTest = true
        diskTestProgress = 0
        diskTestPhase = "准备扩容与完整性校验…"
        expandSummary = nil
        errorMessage = nil
        let tester = expandTester

        diskTestTask = Task.detached(priority: .userInitiated) { [weak self] in
            let vm = self
            do {
                let summary = try tester.run(mountPoint: mountPoint, testSizeMB: sizeMB) { cells, progress, phase in
                    Task { @MainActor in
                        guard let vm, vm.diskTestRunID == runID else { return }
                        vm.expandCells = cells
                        vm.diskTestProgress = progress
                        vm.diskTestPhase = phase
                    }
                }
                await MainActor.run {
                    guard let vm, vm.diskTestRunID == runID else { return }
                    vm.expandSummary = summary
                    vm.isRunningDiskTest = false
                    vm.diskTestProgress = 1.0
                    vm.statusMessage = summary.verdictTitle
                }
            } catch {
                await MainActor.run {
                    guard let vm, vm.diskTestRunID == runID else { return }
                    vm.isRunningDiskTest = false
                    vm.errorMessage = error.localizedDescription
                }
            }
        }
    }

    public func startAgingTest(mountPoint: String, rounds: Int, sizeMB: Int) {
        diskTestTask?.cancel()
        let runID = UUID()
        diskTestRunID = runID
        isRunningDiskTest = true
        diskTestProgress = 0
        diskTestPhase = "正在执行老化拷机测试…"
        agingResults = []
        errorMessage = nil
        let tester = agingTester

        diskTestTask = Task.detached(priority: .userInitiated) { [weak self] in
            let vm = self
            do {
                let results = try tester.run(mountPoint: mountPoint, rounds: rounds, sizePerRoundMB: sizeMB) { res, progress in
                    Task { @MainActor in
                        guard let vm, vm.diskTestRunID == runID else { return }
                        vm.agingResults.append(res)
                        vm.diskTestProgress = progress
                    }
                }
                await MainActor.run {
                    guard let vm, vm.diskTestRunID == runID else { return }
                    vm.agingResults = results
                    vm.isRunningDiskTest = false
                    vm.diskTestProgress = 1.0
                    let totalErrs = results.reduce(0) { $0 + $1.errorCount }
                    vm.statusMessage = "老化测试完成（\(results.count) 轮），总校验错误：\(totalErrs)"
                }
            } catch {
                await MainActor.run {
                    guard let vm, vm.diskTestRunID == runID else { return }
                    vm.isRunningDiskTest = false
                    vm.errorMessage = error.localizedDescription
                }
            }
        }
    }

    public func cancelDiskTest() {
        diskTestRunID = UUID()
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
