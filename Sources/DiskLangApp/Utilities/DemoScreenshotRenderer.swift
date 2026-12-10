import SwiftUI
import AppKit
import DiskCore

@MainActor
enum DemoScreenshotRenderer {
    static func renderAll(to outputDir: String) {
        let dirURL = URL(fileURLWithPath: outputDir, isDirectory: true)
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        let vm = makeDemoViewModel()

        // 1. Partitions + Color Bar + Table + Details/GPT
        vm.workspaceMode = .partitions
        vm.selectedInspectorTab = .details
        capture(view: ContentView(viewModel: vm), size: CGSize(width: 1200, height: 760), to: dirURL.appendingPathComponent("01-partitions.png"))

        // 2. Data Recovery (Carved Files)
        vm.workspaceMode = .recovery
        capture(view: ContentView(viewModel: vm), size: CGSize(width: 1200, height: 760), to: dirURL.appendingPathComponent("02-recovery.png"))

        // 3. Diagnostics (Bad Sector Grid)
        vm.workspaceMode = .diagnostics
        capture(view: ContentView(viewModel: vm), size: CGSize(width: 1200, height: 760), to: dirURL.appendingPathComponent("03-diagnostics.png"))

        // 4. Disk Test (11-Tier Speed Benchmark)
        vm.workspaceMode = .diskTest
        capture(view: ContentView(viewModel: vm), size: CGSize(width: 1200, height: 760), to: dirURL.appendingPathComponent("04-disk-test.png"))
    }

    private static func capture<V: View>(view: V, size: CGSize, to url: URL) {
        NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "DiskLang — macOS 硬盘分区管理器"
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(calibratedRed: 0.11, green: 0.12, blue: 0.14, alpha: 1.0)
        let root = view
            .environment(AppSettings.shared)
            .environment(UpdateController.shared)
            .frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor))
            .preferredColorScheme(.dark)
        let hosting = NSHostingView(rootView: root)
        hosting.appearance = NSAppearance(named: .darkAqua)
        hosting.frame = NSRect(origin: .zero, size: size)
        window.contentView = hosting
        window.layoutIfNeeded()

        // Run a brief runloop tick so SwiftUI layout & tables settle
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        hosting.layoutSubtreeIfNeeded()

        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: url, options: .atomic)
            print("Rendered screenshot: \(url.path)")
        }
        window.close()
    }

    private static func makeDemoViewModel() -> DiskViewModel {
        let vm = DiskViewModel()
        vm.isDemoMode = true

        let extDisk = DiskDevice(
            deviceIdentifier: "disk4",
            mediaName: "Samsung Portable SSD T7 Media",
            sizeBytes: 1_000_204_886_016,
            content: "GUID_partition_scheme",
            isInternal: false,
            isVirtual: false,
            isSynthesizedAPFS: false,
            isWholeDisk: true,
            isRemovable: true,
            isSystemDisk: false,
            busProtocol: "USB 3.2 Gen 2",
            blockSize: 512,
            partitions: [
                PartitionItem(
                    deviceIdentifier: "disk4s1",
                    volumeName: "EFI",
                    content: "EFI",
                    filesystemType: "MS-DOS FAT32",
                    sizeBytes: 209_715_200,
                    freeBytes: 185_000_000,
                    mountPoint: nil,
                    diskUUID: "C12A7328-F81F-11D2-BA4B-00A0C93EC93B"
                ),
                PartitionItem(
                    deviceIdentifier: "disk4s2",
                    volumeName: "Workspace_APFS",
                    content: "Apple_APFS",
                    filesystemType: "APFS",
                    sizeBytes: 420_000_000_000,
                    freeBytes: 268_400_000_000,
                    mountPoint: "/Volumes/Workspace_APFS",
                    diskUUID: "7C3457EF-0000-11AA-AA11-00306543ECAC",
                    volumeUUID: "A48F2D19-83B4-4F02-9B11-2D7A5E31C809"
                ),
                PartitionItem(
                    deviceIdentifier: "disk4s3",
                    volumeName: "Media_ExFAT",
                    content: "Microsoft Basic Data",
                    filesystemType: "ExFAT",
                    sizeBytes: 360_000_000_000,
                    freeBytes: 142_100_000_000,
                    mountPoint: "/Volumes/Media_ExFAT",
                    diskUUID: "EBD0A0A2-B9E5-4433-87C0-68B6B72699C7"
                ),
                PartitionItem(
                    deviceIdentifier: "disk4s4",
                    volumeName: "Backup_HFS",
                    content: "Apple_HFS",
                    filesystemType: "JHFS+",
                    sizeBytes: 140_000_000_000,
                    freeBytes: 98_500_000_000,
                    mountPoint: "/Volumes/Backup_HFS"
                )
            ]
        )

        let sysDisk = DiskDevice(
            deviceIdentifier: "disk0",
            mediaName: "APPLE SSD AP1024Z Media",
            sizeBytes: 1_000_555_581_440,
            content: "GUID_partition_scheme",
            isInternal: true,
            isSystemDisk: true,
            busProtocol: "Apple Fabric",
            blockSize: 4096,
            partitions: [
                PartitionItem(
                    deviceIdentifier: "disk0s1",
                    volumeName: "Macintosh HD",
                    content: "Apple_APFS_Volume",
                    filesystemType: "APFS",
                    sizeBytes: 994_662_584_320,
                    freeBytes: 512_300_000_000,
                    mountPoint: "/",
                    isInternal: true,
                    isSystemProtected: true,
                    isAPFSVolume: true,
                    apfsRoles: ["System"]
                )
            ]
        )

        let virtualDisk = DiskDevice(
            deviceIdentifier: "disk6",
            mediaName: "TestDisk Sandbox Image",
            sizeBytes: 536_870_912,
            content: "GUID_partition_scheme",
            isVirtual: true,
            busProtocol: "Disk Image",
            blockSize: 512,
            partitions: [
                PartitionItem(
                    deviceIdentifier: "disk6s1",
                    volumeName: "SandboxVol",
                    content: "Microsoft Basic Data",
                    filesystemType: "ExFAT",
                    sizeBytes: 534_000_000,
                    freeBytes: 530_000_000,
                    mountPoint: "/Volumes/SandboxVol"
                )
            ],
            backingImagePath: "/tmp/TestDisk.dmg"
        )

        vm.disks = [sysDisk, extDisk, virtualDisk]
        vm.selectedDiskID = extDisk.id
        vm.selectedPartitionID = extDisk.partitions[1].id

        // Demo Data Recovery carved hits
        vm.carvedHits = [
            CarvedFileHit(type: .jpeg, startOffset: 0x0040_2000, startLBA: 8208, estimatedSize: 2_458_624, headerPreviewHex: "FF D8 FF E1 00 18 45 78 69 66 00 00"),
            CarvedFileHit(type: .png, startOffset: 0x008A_4000, startLBA: 17696, estimatedSize: 1_184_210, headerPreviewHex: "89 50 4E 47 0D 0A 1A 0A 00 00 00 0D"),
            CarvedFileHit(type: .pdf, startOffset: 0x0112_8000, startLBA: 35136, estimatedSize: 4_812_900, headerPreviewHex: "25 50 44 46 2D 31 2E 37 0A 25 E2 E3"),
            CarvedFileHit(type: .zip, startOffset: 0x0195_0000, startLBA: 51840, estimatedSize: 8_340_120, headerPreviewHex: "50 4B 03 04 14 00 06 00 08 00 00 00"),
            CarvedFileHit(type: .mp4, startOffset: 0x0240_A000, startLBA: 73808, estimatedSize: 18_920_448, headerPreviewHex: "00 00 00 18 66 74 79 70 6D 70 34 32"),
            CarvedFileHit(type: .sqlite, startOffset: 0x0310_4000, startLBA: 100384, estimatedSize: 655_360, headerPreviewHex: "53 51 4C 69 74 65 20 66 6F 72 6D 61")
        ]

        // Demo Surface Scan Grid (300 blocks)
        vm.surfaceBlocks = (0..<300).map { i in
            let grade: SurfaceBlockGrade
            let lat: Double
            if i == 173 || i == 241 { grade = .slow; lat = 192.4 }
            else if i % 29 == 0 { grade = .normal; lat = 64.2 }
            else if i % 7 == 0 { grade = .good; lat = 18.6 }
            else { grade = .excellent; lat = 3.2 }
            return SurfaceBlockResult(id: i, startLBA: UInt64(i) * 2048, latencyMs: lat, grade: grade)
        }
        vm.surfaceSummary = SurfaceScanSummary(
            totalBlocks: 300, scannedBlocks: 300,
            excellentCount: 246, goodCount: 42, normalCount: 10, slowCount: 2, badCount: 0,
            averageSpeedMBps: 912.4
        )

        // Demo Disk Benchmark Report (11-tier ladder)
        var bench = BenchmarkReport(targetVolume: "/Volumes/Workspace_APFS", testSizeMB: 256)
        bench.directIOActive = true
        bench.seqWriteMBps = 948.6
        bench.seqReadMBps = 1024.3
        bench.block64KWriteMBps = 682.4
        bench.block64KReadMBps = 745.8
        bench.rand4KQD1WriteMBps = 64.2; bench.rand4KQD1WriteIOPS = 16435
        bench.rand4KQD1ReadMBps = 48.7; bench.rand4KQD1ReadIOPS = 12467
        bench.rand4KQD32WriteMBps = 342.5; bench.rand4KQD32WriteIOPS = 87680
        bench.rand4KQD32ReadMBps = 418.9; bench.rand4KQD32ReadIOPS = 107238
        let speeds: [(Double, Double)] = [
            (62.4, 51.8), (118.2, 104.5), (224.6, 212.3), (415.0, 438.4),
            (682.4, 745.8), (810.2, 872.1), (892.5, 954.0), (924.8, 991.6),
            (948.6, 1024.3), (955.1, 1031.0), (960.4, 1036.8)
        ]
        for i in 0..<min(bench.ladder.count, speeds.count) {
            bench.ladder[i].writeMBps = speeds[i].0
            bench.ladder[i].readMBps = speeds[i].1
            bench.ladder[i].tested = true
        }
        vm.benchmarkReport = bench

        return vm
    }
}
