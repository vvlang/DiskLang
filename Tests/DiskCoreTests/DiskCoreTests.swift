import Testing
import Foundation
@testable import DiskCore

@Suite("DiskCore Full Feature Tests")
struct DiskCoreTests {
    @Test("Parse diskutil list plist with physical GPT disk and APFS container")
    func parseDiskListPlist() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>AllDisksAndPartitions</key>
            <array>
                <dict>
                    <key>Content</key>
                    <string>GUID_partition_scheme</string>
                    <key>DeviceIdentifier</key>
                    <string>disk0</string>
                    <key>Size</key>
                    <integer>1000000000000</integer>
                    <key>Partitions</key>
                    <array>
                        <dict>
                            <key>Content</key>
                            <string>EFI</string>
                            <key>DeviceIdentifier</key>
                            <string>disk0s1</string>
                            <key>Size</key>
                            <integer>314572800</integer>
                            <key>VolumeName</key>
                            <string>EFI</string>
                        </dict>
                        <dict>
                            <key>Content</key>
                            <string>Apple_APFS</string>
                            <key>DeviceIdentifier</key>
                            <string>disk0s2</string>
                            <key>Size</key>
                            <integer>994000000000</integer>
                        </dict>
                    </array>
                </dict>
                <dict>
                    <key>Content</key>
                    <string>EF57347C-0000-11AA-AA11-00306543ECAC</string>
                    <key>DeviceIdentifier</key>
                    <string>disk3</string>
                    <key>Size</key>
                    <integer>994000000000</integer>
                    <key>APFSVolumes</key>
                    <array>
                        <dict>
                            <key>DeviceIdentifier</key>
                            <string>disk3s1</string>
                            <key>MountPoint</key>
                            <string>/</string>
                            <key>Size</key>
                            <integer>994000000000</integer>
                            <key>VolumeName</key>
                            <string>Macintosh HD</string>
                            <key>APFSVolumeRoles</key>
                            <array>
                                <string>System</string>
                            </array>
                        </dict>
                    </array>
                </dict>
            </array>
        </dict>
        </plist>
        """

        let data = try #require(xml.data(using: .utf8))
        let disks = try DiskUtilParser.parseDiskList(plistData: data)

        #expect(disks.count == 2)
        #expect(disks[0].deviceIdentifier == "disk0")
        #expect(disks[0].scheme == .gpt)
        #expect(disks[0].partitions.count == 2)
        #expect(disks[0].partitions[0].category == .efi)
        #expect(disks[0].partitions[1].category == .apfsContainer)
        #expect(disks[0].unallocatedBytes == 1_000_000_000_000 - 314_572_800 - 994_000_000_000)

        #expect(disks[1].isSynthesizedAPFS == true)
        #expect(disks[1].isSystemDisk == true)
        #expect(disks[1].apfsVolumes.first?.isSystemProtected == true)
    }

    @Test("Parse MBR, GPT Header, and 128-byte GPT Partition Entries")
    func parseMBRAndGPTEntries() throws {
        var mbr = Data(count: 512)
        mbr[446 + 4] = 0xEE
        mbr[510] = 0x55
        mbr[511] = 0xAA

        let parsedMBR = try #require(SectorParser.parseMBR(mbr))
        #expect(parsedMBR.isValidSignature == true)
        #expect(parsedMBR.isProtectiveGPT == true)

        var gpt = Data(count: 512)
        for (i, b) in Array("EFI PART".utf8).enumerated() { gpt[i] = b }
        gpt[12] = 92
        gpt[24] = 1
        gpt[80] = 128
        gpt[84] = 128

        let parsedGPT = try #require(SectorParser.parseGPTHeader(gpt))
        #expect(parsedGPT.signature == "EFI PART")
        #expect(parsedGPT.numberOfPartitionEntries == 128)

        // Build one 128-byte EFI System Partition entry (C12A7328-F81F-11D2-BA4B-00A0C93EC93B)
        var entry = Data(count: 256)
        let efiGUIDBytes: [UInt8] = [
            0x28, 0x73, 0x2A, 0xC1, 0x1F, 0xF8, 0xD2, 0x11,
            0xBA, 0x4B, 0x00, 0xA0, 0xC9, 0x3E, 0xC9, 0x3B
        ]
        for (i, b) in efiGUIDBytes.enumerated() { entry[i] = b }
        // First LBA = 40, Last LBA = 409639
        entry[32] = 40
        entry[40] = 0x27; entry[41] = 0x40; entry[42] = 0x06
        // UTF-16LE name "EFI"
        let utf16: [UInt8] = [0x45, 0x00, 0x46, 0x00, 0x49, 0x00]
        for (i, b) in utf16.enumerated() { entry[56 + i] = b }

        let entries = SectorParser.parseGPTEntries(entry)
        #expect(entries.count == 1)
        #expect(entries[0].typeName == "EFI System Partition")
        #expect(entries[0].name == "EFI")
        #expect(entries[0].firstLBA == 40)
    }

    @Test("File carving engine recovers embedded PNG and PDF from synthetic raw image")
    func fileCarvingEndToEnd() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("DiskLangTest_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let imgURL = tmpDir.appendingPathComponent("test.img")
        var image = Data(count: 64 * 1024) // 64 KB raw image

        // Embed a synthetic PNG at LBA 4 (offset 2048)
        let pngBytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01, 0x02, 0x03, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82]
        for (i, b) in pngBytes.enumerated() { image[2048 + i] = b }

        // Embed a synthetic PDF at LBA 10 (offset 5120)
        let pdfBytes = Array("%PDF-1.7\nhello DiskLang\n%%EOF".utf8)
        for (i, b) in pdfBytes.enumerated() { image[5120 + i] = b }

        try image.write(to: imgURL)

        let engine = FileCarvingEngine()
        let hits = try engine.scan(path: imgURL.path, types: [.png, .pdf], sectorSize: 512)
        #expect(hits.count == 2)
        #expect(hits[0].type == .png)
        #expect(hits[0].startLBA == 4)
        #expect(hits[0].estimatedSize == pngBytes.count)
        #expect(hits[1].type == .pdf)
        #expect(hits[1].startLBA == 10)
        #expect(hits[1].estimatedSize == pdfBytes.count)

        let exportDir = tmpDir.appendingPathComponent("recovered")
        let exported = try engine.exportHit(hits[1], from: imgURL.path, toDirectory: exportDir)
        let exportedData = try Data(contentsOf: exported)
        #expect(String(data: exportedData, encoding: .utf8) == "%PDF-1.7\nhello DiskLang\n%%EOF")
    }

    @Test("Lost partition scanner detects GPT, ExFAT, NTFS, and APFS superblocks")
    func partitionRecoveryScannerEndToEnd() throws {
        let imgURL = FileManager.default.temporaryDirectory.appendingPathComponent("partscan_\(UUID().uuidString).img")
        defer { try? FileManager.default.removeItem(at: imgURL) }

        var image = Data(count: 32 * 1024)
        // LBA 1: GPT Header
        for (i, b) in Array("EFI PART".utf8).enumerated() { image[512 + i] = b }
        // LBA 4: ExFAT VBR
        for (i, b) in Array("EXFAT   ".utf8).enumerated() { image[4 * 512 + 3 + i] = b }
        image[4 * 512 + 510] = 0x55; image[4 * 512 + 511] = 0xAA
        // LBA 8: APFS NXSB at +32
        for (i, b) in Array("NXSB".utf8).enumerated() { image[8 * 512 + 32 + i] = b }

        try image.write(to: imgURL)

        let scanner = PartitionRecoveryScanner()
        let hits = try scanner.scan(path: imgURL.path, sectorSize: 512)
        #expect(hits.count == 3)
        #expect(hits.contains(where: { $0.lba == 1 && $0.detectedType.contains("GPT") }))
        #expect(hits.contains(where: { $0.lba == 4 && $0.detectedType.contains("ExFAT") }))
        #expect(hits.contains(where: { $0.lba == 8 && $0.detectedType.contains("APFS") }))
    }

    @Test("Surface scan engine, partition table backup, and sector search")
    func surfaceScanAndBackup() throws {
        let imgURL = FileManager.default.temporaryDirectory.appendingPathComponent("surface_\(UUID().uuidString).img")
        defer { try? FileManager.default.removeItem(at: imgURL) }

        var image = Data(count: 128 * 1024)
        image[510] = 0x55; image[511] = 0xAA
        for (i, b) in Array("EFI PART".utf8).enumerated() { image[512 + i] = b }
        for (i, b) in Array("AIYeon-DiskLang".utf8).enumerated() { image[4096 + i] = b }
        try image.write(to: imgURL)

        let surface = SurfaceScanEngine()
        let summary = try surface.scan(path: imgURL.path, gridBlockCount: 16, sectorSize: 512) { _, _ in }
        #expect(summary.scannedBlocks == 16)
        #expect(summary.badCount == 0)

        let reader = FileRawBlockReader()
        let backup = try reader.backupPartitionTable(path: imgURL.path, deviceName: "disk99")
        #expect(backup.mbr?.isValidSignature == true)
        #expect(backup.gptHeader?.signature == "EFI PART")

        let hits = try reader.searchPattern(path: imgURL.path, pattern: Data("AIYeon-DiskLang".utf8))
        #expect(hits.count == 1)
        #expect(hits[0].lba == 8)
    }

    @Test("Parse smartctl NVMe JSON health report")
    func parseSmartctlJSON() throws {
        let json = """
        {
            "temperature": { "current": 42 },
            "power_on_time": { "hours": 1234 },
            "nvme_smart_health_information_log": {
                "percentage_used": 7,
                "available_spare": 100,
                "media_errors": 0,
                "power_cycles": 88
            }
        }
        """
        let parsed = try #require(SmartHealthService.parseSmartctlJSON(Data(json.utf8)))
        #expect(parsed.temperatureC == 42)
        #expect(parsed.powerOnHours == 1234)
        #expect(parsed.percentageUsed == 7)
        #expect(parsed.mediaErrors == 0)
        #expect(parsed.extraAttributes.count >= 5)
    }

    @Test("System disk safety guard blocks destructive operations")
    func systemDiskProtection() async {
        let service = DiskManagerService()
        let systemPart = PartitionItem(
            deviceIdentifier: "disk3s1",
            volumeName: "Macintosh HD",
            content: "Apple_APFS_Volume",
            filesystemType: "APFS",
            sizeBytes: 500_000_000_000,
            mountPoint: "/",
            isInternal: true,
            isSystemProtected: true,
            isAPFSVolume: true
        )
        let systemDisk = DiskDevice(
            deviceIdentifier: "disk0",
            mediaName: "APPLE SSD",
            sizeBytes: 1_000_000_000_000,
            content: "GUID_partition_scheme",
            isInternal: true,
            isSystemDisk: true
        )

        await #expect(throws: DiskCoreError.self) {
            try await service.eraseVolume(partition: systemPart, format: .exFAT, newName: "Wiped")
        }
        await #expect(throws: DiskCoreError.self) {
            try await service.deletePartition(partition: systemPart)
        }
        await #expect(throws: DiskCoreError.self) {
            try await service.zeroDisk(disk: systemDisk)
        }
        await #expect(throws: DiskCoreError.self) {
            try await service.quickPartition(
                disk: systemDisk,
                scheme: .gpt,
                specs: [QuickPartitionSpec(name: "A", format: .exFAT, sizeSpec: "R")]
            )
        }
    }

    @Test("Hex dump, hex parser, and shell escaping")
    func hexDumpAndShellEscape() throws {
        let sample = Data("EFI PART".utf8)
        let dump = SectorParser.formatHexDump(sample, baseOffset: 512)
        #expect(dump.contains("00000200"))
        #expect(dump.contains("45 46 49 20 50 41 52 54"))
        #expect(dump.contains("|EFI PART"))

        let parsedHex = try #require(SectorParser.parseHexString("45 46 49 20"))
        #expect(parsedHex == Data("EFI ".utf8))

        #expect(CommandRunner.shellEscape("My Disk") == "'My Disk'")
        #expect(CommandRunner.shellEscape("/dev/disk4s1") == "/dev/disk4s1")
    }

    @Test("MyDiskTest pattern engine detects wrap-around, bit-flip, zero-fill, and FF-fill")
    func testPatternEngineRoundtrip() {
        let runID = TestPatternEngine.generateRunID()
        var buf = [UInt8](repeating: 0, count: TestPatternEngine.sectorSize)
        TestPatternEngine.fillBuffer(&buf, runID: runID, baseOffset: 4096 * 42)
        #expect(TestPatternEngine.verifyBuffer(buf, runID: runID, baseOffset: 4096 * 42) == .ok)

        // Wrap-around fake capacity detection
        #expect(
            TestPatternEngine.verifyBuffer(buf, runID: runID, baseOffset: 0)
            == .wrapped(expectedOffset: 0, foundOffset: 4096 * 42)
        )

        // Single-bit flip detection
        buf[512] ^= 0x01
        if case .corrupted = TestPatternEngine.verifyBuffer(buf, runID: runID, baseOffset: 4096 * 42) {
            // expected
        } else {
            Issue.record("Expected corrupted status on bit flip")
        }

        // Zero-fill & FF-fill detection
        let zeros = [UInt8](repeating: 0x00, count: TestPatternEngine.sectorSize)
        #expect(TestPatternEngine.verifyBuffer(zeros, runID: runID, baseOffset: 0) == .zeroFilled)
        let ffs = [UInt8](repeating: 0xFF, count: TestPatternEngine.sectorSize)
        #expect(TestPatternEngine.verifyBuffer(ffs, runID: runID, baseOffset: 0) == .ffFilled)
    }

    @Test("QuickExpandTester and DiskAgingTester pass on temporary directory")
    func quickExpandAndAgingEndToEnd() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("DiskLangBenchTest_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let expand = QuickExpandTester()
        let summary = try expand.run(mountPoint: tmpDir.path, testSizeMB: 8) { _, _, _ in }
        #expect(summary.passed == true)
        #expect(summary.isFakeCapacity == false)
        #expect(summary.badCount == 0)
        #expect(summary.wrappedCount == 0)

        let aging = DiskAgingTester()
        let rounds = try aging.run(mountPoint: tmpDir.path, rounds: 1, sizePerRoundMB: 4) { _, _ in }
        #expect(rounds.count == 1)
        #expect(rounds[0].errorCount == 0)

        let md = DiskTestReportExporter.formatMarkdown(targetPath: tmpDir.path, benchmark: nil, expand: summary, aging: rounds)
        #expect(md.contains("DiskLang"))
        #expect(md.contains("AIYeon"))
    }

    @Test("Decode full 512-byte NVMe SMART Log Page 0x02")
    func decodeNVMeSMARTLog() throws {
        var log = Data(count: 512)
        log[0] = 0x00 // no critical warning
        // Temperature = 312 K (39 C)
        log[1] = UInt8(312 & 0xFF); log[2] = UInt8(312 >> 8)
        log[3] = 100 // available spare 100%
        log[4] = 10  // spare threshold 10%
        log[5] = 4   // percentage used 4%
        // Data units read = 20_000_000 (~10.24 TB) at offset 32
        let readUnits: UInt64 = 20_000_000
        for i in 0..<8 { log[32 + i] = UInt8((readUnits >> (i * 8)) & 0xFF) }
        // Data units written = 10_000_000 (~5.12 TB) at offset 48
        let writeUnits: UInt64 = 10_000_000
        for i in 0..<8 { log[48 + i] = UInt8((writeUnits >> (i * 8)) & 0xFF) }
        // Power cycles = 120 at offset 112
        log[112] = 120
        // Power-on hours = 1500 at offset 128
        log[128] = UInt8(1500 & 0xFF); log[129] = UInt8(1500 >> 8)
        // Unsafe shutdowns = 5 at offset 144
        log[144] = 5
        // Temperature sensor 1 = 315 K (42 C) at offset 200
        log[200] = UInt8(315 & 0xFF); log[201] = UInt8(315 >> 8)

        let decoded = try #require(SmartHealthService.parseNVMeSMARTLog(log))
        #expect(decoded.compositeTempC == 39)
        #expect(decoded.availableSparePct == 100)
        #expect(decoded.percentageUsed == 4)
        #expect(decoded.remainingLifePct == 96)
        #expect(decoded.totalBytesWritten == 10_000_000 * 512_000)
        #expect(decoded.powerCycles == 120)
        #expect(decoded.powerOnHours == 1500)
        #expect(decoded.unsafeShutdowns == 5)
        #expect(decoded.temperatureSensorsC == [42])

        let rows = SmartHealthService.buildNVMeAttributeRows(decoded)
        #expect(rows.count == 18)
    }

    @Test("Parse Superfloppy (partitionless whole-disk) USB flash drive without showing unallocated")
    func parseSuperfloppyUSBDrive() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>AllDisksAndPartitions</key>
            <array>
                <dict>
                    <key>Content</key>
                    <string>Windows_FAT_32</string>
                    <key>DeviceIdentifier</key>
                    <string>disk5</string>
                    <key>MountPoint</key>
                    <string>/Volumes/MYUSB</string>
                    <key>Size</key>
                    <integer>31457280000</integer>
                    <key>VolumeName</key>
                    <string>MYUSB</string>
                </dict>
            </array>
        </dict>
        </plist>
        """
        let data = try #require(xml.data(using: .utf8))
        let disks = try DiskUtilParser.parseDiskList(plistData: data)
        #expect(disks.count == 1)
        #expect(disks[0].scheme == .superfloppy)
        #expect(disks[0].partitions.count == 1)
        #expect(disks[0].unallocatedBytes == 0)
        #expect(disks[0].partitions[0].volumeName == "MYUSB")
        #expect(disks[0].partitions[0].mountPoint == "/Volumes/MYUSB")
        #expect(disks[0].partitions[0].category == .exfatOrFat)

        // Verify standalone Superfloppy & GPT -noEFI command previews
        let service = DiskManagerService()
        let sfCmd = service.previewEraseDisk(disk: disks[0], scheme: .superfloppy, format: .exFAT, name: "MYUSB").joined(separator: " ")
        #expect(sfCmd.contains("/usr/sbin/diskutil unmountDisk force /dev/disk5"))
        #expect(sfCmd.contains("/bin/dd if=/dev/zero of=/dev/rdisk5 bs=1m count=1"))
        #expect(sfCmd.contains("/sbin/newfs_exfat -R -v MYUSB /dev/rdisk5"))
        let noEfiCmd = service.previewEraseDisk(disk: disks[0], scheme: .gpt, format: .exFAT, name: "MYUSB", noEFI: true)
        #expect(noEfiCmd == ["/usr/sbin/diskutil", "eraseDisk", "-noEFI", "ExFAT", "MYUSB", "GPTFormat", "disk5"])
    }

    @Test("SemVer comparison and GitHub Release JSON update parser")
    func onlineUpdateParser() throws {
        #expect(SemVer("v0.2.8") > SemVer("0.2.0"))
        #expect(SemVer("1.0.0") > SemVer("0.9.99"))
        #expect(SemVer("v0.2.0") == SemVer("0.2.0"))

        let json = """
        {
            "tag_name": "v0.2.8",
            "name": "DiskLang v0.2.8 (macOS Universal)",
            "body": "Added online auto-update!",
            "html_url": "https://github.com/vvlang/DiskLang/releases/tag/v0.2.8",
            "assets": [
                {
                    "name": "DiskLang-0.2.8-macOS-universal.dmg",
                    "size": 5242880,
                    "browser_download_url": "https://github.com/vvlang/DiskLang/releases/download/v0.2.8/DiskLang-0.2.8-macOS-universal.dmg"
                }
            ]
        }
        """
        let info = try AppUpdateService.parseGitHubReleaseJSON(Data(json.utf8))
        #expect(info.version == "0.2.8")
        #expect(info.dmgFileName == "DiskLang-0.2.8-macOS-universal.dmg")
        #expect(info.dmgSizeBytes == 5_242_880)
        #expect(info.dmgDownloadURL?.absoluteString.hasSuffix(".dmg") == true)

        // Rate-limit-free redirect & expanded_assets HTML parser
        let redirectURL = try #require(URL(string: "https://github.com/vvlang/DiskLang/releases/tag/v0.2.6"))
        #expect(AppUpdateService.extractTagFromReleaseURL(redirectURL) == "v0.2.6")
        let sampleHTML = #"<a href="/vvlang/DiskLang/releases/download/v0.2.6/DiskLang-0.2.6-macOS-universal.dmg">DMG</a>"#
        #expect(AppUpdateService.extractDMGPathFromExpandedAssetsHTML(sampleHTML) == "/vvlang/DiskLang/releases/download/v0.2.6/DiskLang-0.2.6-macOS-universal.dmg")
    }

    @Test("VirtualDiskSandbox parses whole-disk identifier from hdiutil attach plist")
    func virtualDiskIdentifierParser() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0">
        <dict>
            <key>system-entities</key>
            <array>
                <dict><key>dev-entry</key><string>/dev/disk12s1</string></dict>
                <dict><key>dev-entry</key><string>/dev/disk12</string></dict>
            </array>
        </dict>
        </plist>
        """
        let dev = try VirtualDiskSandbox.parseAttachedWholeDiskIdentifier(plistData: Data(xml.utf8))
        #expect(dev == "disk12")

        let sliceOnlyXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0">
        <dict>
            <key>system-entities</key>
            <array>
                <dict><key>dev-entry</key><string>/dev/disk9s2</string></dict>
            </array>
        </dict>
        </plist>
        """
        let fallbackDev = try VirtualDiskSandbox.parseAttachedWholeDiskIdentifier(plistData: Data(sliceOnlyXML.utf8))
        #expect(fallbackDev == "disk9")
    }

    @Test("SectorParser and NVMe SMART parser handle non-zero Data slices safely")
    func dataSliceParsers() throws {
        var combined = Data(count: 1024)
        combined[512 + 446 + 4] = 0xEE
        combined[512 + 510] = 0x55
        combined[512 + 511] = 0xAA
        let mbrSlice = combined[512..<1024]
        let mbr = try #require(SectorParser.parseMBR(mbrSlice))
        #expect(mbr.isValidSignature == true)
        #expect(mbr.isProtectiveGPT == true)

        var paddedNVMe = Data(count: 600)
        paddedNVMe[64] = 0x02 // critical warning bit 1
        paddedNVMe[64 + 1] = UInt8(310 & 0xFF)
        paddedNVMe[64 + 2] = UInt8(310 >> 8)
        let nvmeSlice = paddedNVMe[64..<(64 + 512)]
        let decoded = try #require(SmartHealthService.parseNVMeSMARTLog(nvmeSlice))
        #expect(decoded.criticalWarning == 0x02)
        #expect(decoded.compositeTempC == 37)
    }

    @Test("Cross-chunk sector search and file carving end-of-buffer safety")
    func crossChunkSearchAndCarvingBounds() throws {
        let imgURL = FileManager.default.temporaryDirectory.appendingPathComponent("crosschunk_\(UUID().uuidString).img")
        defer { try? FileManager.default.removeItem(at: imgURL) }

        // Place pattern straddling the 128-sector (65536-byte) chunk boundary
        var image = Data(count: 128 * 1024)
        let marker = Data("DISKLANG-BOUNDARY".utf8)
        let boundaryOffset = 128 * 512 - 5
        image.replaceSubrange(boundaryOffset..<(boundaryOffset + marker.count), with: marker)
        try image.write(to: imgURL)

        let reader = FileRawBlockReader()
        let hits = try reader.searchPattern(path: imgURL.path, pattern: marker, startLBA: 0, maxSectors: 256, sectorSize: 512)
        #expect(hits.count == 1)
        #expect(hits[0].absoluteOffset == UInt64(boundaryOffset))

        // Regression test: PNG header near buffer end where validCount - startRel < header.count + footer.count
        let engine = FileCarvingEngine()
        let shortBuf: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x01, 0x02, 0x03]
        let est = engine.estimateSize(buffer: shortBuf, validCount: shortBuf.count, startRel: 0, fileType: .png)
        #expect(est == shortBuf.count)
    }

    @Test("AppUpdateService filename sanitization, SHA-256 verification, and AppleScript escaping")
    func updaterSecurityAndEscaping() throws {
        #expect(try AppUpdateService.sanitizeFileName("../../evil/DiskLang.dmg") == "DiskLang.dmg")
        #expect(throws: DiskCoreError.self) {
            _ = try AppUpdateService.sanitizeFileName("..")
        }

        let sums = """
        e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855  DiskLang-0.2.8-macOS-universal.dmg
        """
        let expected = AppUpdateService.parseExpectedSHA256(from: sums, fileName: "DiskLang-0.2.8-macOS-universal.dmg")
        #expect(expected == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")

        let emptyFile = FileManager.default.temporaryDirectory.appendingPathComponent("empty_\(UUID().uuidString).bin")
        try Data().write(to: emptyFile)
        defer { try? FileManager.default.removeItem(at: emptyFile) }
        #expect(try AppUpdateService.sha256Hex(ofFileAt: emptyFile) == expected)

        let escaped = CommandRunner.appleScriptEscape("echo \"hi\"\nwhoami")
        #expect(escaped == "echo \\\"hi\\\"\\nwhoami")
    }
}
