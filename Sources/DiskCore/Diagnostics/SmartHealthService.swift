import Foundation
import CSMARTBridge

public struct SmartAttributeItem: Identifiable, Sendable {
    public let id = UUID()
    public let code: String
    public let name: String
    public let value: String
    public let rawValue: String
    public let status: String

    public init(code: String = "—", name: String, value: String, rawValue: String = "—", status: String = "正常") {
        self.code = code
        self.name = name
        self.value = value
        self.rawValue = rawValue
        self.status = status
    }
}

/// Complete decoded 512-byte NVMe SMART / Health Information Log (Log Page 0x02).
public struct NVMeSMARTDecoded: Sendable {
    public let criticalWarning: UInt8
    public let criticalWarningText: String
    public let compositeTempC: Int
    public let availableSparePct: Int
    public let availableSpareThresholdPct: Int
    public let percentageUsed: Int
    public let dataUnitsRead: UInt64
    public let dataUnitsWritten: UInt64
    public let hostReadCommands: UInt64
    public let hostWriteCommands: UInt64
    public let controllerBusyMinutes: UInt64
    public let powerCycles: UInt64
    public let powerOnHours: UInt64
    public let unsafeShutdowns: UInt64
    public let mediaErrors: UInt64
    public let errorLogEntries: UInt64
    public let warningTempMinutes: UInt32
    public let criticalTempMinutes: UInt32
    public let temperatureSensorsC: [Int]

    /// NVMe spec: 1 data unit = 1000 × 512 bytes = 512,000 bytes.
    public var totalBytesRead: UInt64 { dataUnitsRead.multipliedReportingOverflow(by: 512_000).partialValue }
    public var totalBytesWritten: UInt64 { dataUnitsWritten.multipliedReportingOverflow(by: 512_000).partialValue }
    public var remainingLifePct: Int { max(0, 100 - percentageUsed) }
}

public struct SmartHealthReport: Sendable {
    public let deviceIdentifier: String
    public let physicalDiskIdentifier: String
    public let modelName: String
    public let serialNumber: String?
    public let firmwareRevision: String?
    public let overallStatus: String
    public let isHealthy: Bool
    public let isSolidState: Bool?
    public let healthScorePct: Int?
    public let temperatureC: Int?
    public let powerOnHours: Int?
    public let powerCycles: Int?
    public let unsafeShutdowns: Int?
    public let percentageUsed: Int?
    public let availableSparePct: Int?
    public let totalBytesWritten: UInt64?
    public let totalBytesRead: UInt64?
    public let mediaErrors: Int?
    public let trimSupported: Bool?
    public let dataSource: String
    public let attributes: [SmartAttributeItem]
}

/// Fetches full macOS S.M.A.R.T. health telemetry using:
/// 1. Native Apple IOKit `IONVMeSMARTInterface` (`CSMARTBridge`) — full 512-byte NVMe Log Page 0x02 (zero external tools!)
/// 2. Automatic APFS synthesized container -> backing physical disk resolution (`disk3` -> `disk0`)
/// 3. macOS `diskutil info -plist` metadata
/// 4. Optional `smartctl -j -a` enrichment for external SATA / USB-NVMe bridge enclosures
public final class SmartHealthService: Sendable {
    private let runner: CommandRunner

    public init(runner: CommandRunner = CommandRunner()) {
        self.runner = runner
    }

    public func inspect(disk: DiskDevice) async throws -> SmartHealthReport {
        // 1. Native `diskutil info -plist`
        let out = try await runner.run(
            executable: "/usr/sbin/diskutil",
            arguments: ["info", "-plist", disk.deviceIdentifier],
            recordLog: false
        )

        let dict = (try? PropertyListSerialization.propertyList(
            from: out.stdoutData,
            options: [],
            format: nil
        ) as? [String: Any]) ?? [:]

        // Resolve physical backing disk when user selects an APFS synthesized container (e.g. disk3 -> disk0)
        let physicalID = resolvePhysicalDiskID(disk: disk, infoDict: dict)

        let smartStatus = (dict["SMARTStatus"] as? String) ?? "Not Supported"
        let isSSD = dict["SolidState"] as? Bool
        var model = (dict["MediaName"] as? String) ?? disk.mediaName
        let bus = (dict["BusProtocol"] as? String) ?? disk.busProtocol
        let location = (dict["DeviceLocation"] as? String) ?? (disk.isInternal ? "Internal" : "External")

        var attributes: [SmartAttributeItem] = []
        var serial: String?
        var firmware: String?
        var tempC: Int?
        var powerHours: Int?
        var powerCycles: Int?
        var unsafeShutdowns: Int?
        var pctUsed: Int?
        var availSpare: Int?
        var totalWritten: UInt64?
        var totalRead: UInt64?
        var mediaErrors: Int?
        var criticalWarning: UInt8 = 0
        var healthScore: Int?
        var trimSupported: Bool? = disk.trimSupported
        var source = "macOS diskutil"

        // 2. Native IOKit IONVMeSMARTInterface + USB/SCSI descriptors + IOBlockStorageDriver statistics
        if !disk.isVirtual {
            let bridgeRes = physicalID.withCString { cStr in
                diskcraft_read_nvme_smart(cStr)
            }
            if bridgeRes.hasStorageFeatures {
                trimSupported = bridgeRes.trimUnmapSupported
            } else if trimSupported == nil {
                trimSupported = false
            }
            if bridgeRes.success {
                source = "macOS IOKit (IONVMeSMARTInterface 原生直读)"
                let rawData = withUnsafeBytes(of: bridgeRes.rawLog) { Data($0) }
                if let nvme = Self.parseNVMeSMARTLog(rawData) {
                    let bModel = Self.cString(from: bridgeRes.model)
                    let bSerial = Self.cString(from: bridgeRes.serial)
                    let bFw = Self.cString(from: bridgeRes.firmware)
                    if !bModel.isEmpty { model = bModel }
                    if !bSerial.isEmpty { serial = bSerial }
                    if !bFw.isEmpty { firmware = bFw }

                    tempC = nvme.compositeTempC
                    powerHours = Int(min(nvme.powerOnHours, UInt64(Int.max)))
                    powerCycles = Int(min(nvme.powerCycles, UInt64(Int.max)))
                    unsafeShutdowns = Int(min(nvme.unsafeShutdowns, UInt64(Int.max)))
                    pctUsed = nvme.percentageUsed
                    availSpare = nvme.availableSparePct
                    totalWritten = nvme.totalBytesWritten
                    totalRead = nvme.totalBytesRead
                    mediaErrors = Int(min(nvme.mediaErrors, UInt64(Int.max)))
                    criticalWarning = nvme.criticalWarning
                    healthScore = nvme.remainingLifePct

                    attributes.append(contentsOf: Self.buildNVMeAttributeRows(nvme))
                }
            }

            // Append USB Bridge / Chipset Identification & SCSI Inquiry when available (crucial for USB SSD enclosures!)
            if bridgeRes.hasUSBInfo {
                if !bridgeRes.success {
                    source = "macOS IOKit (USB 描述符 + 实时 I/O 统计)"
                }
                let vidHex = String(format: "0x%04X", bridgeRes.usbVendorID)
                let pidHex = String(format: "0x%04X", bridgeRes.usbProductID)
                let bridgeChip = Self.identifyUSBBridgeChip(vid: bridgeRes.usbVendorID, pid: bridgeRes.usbProductID)
                let usbVendor = Self.cString(from: bridgeRes.usbVendorName)
                let usbProduct = Self.cString(from: bridgeRes.usbProductName)
                let usbSerial = Self.cString(from: bridgeRes.usbSerialNumber)
                let scsiVendor = Self.cString(from: bridgeRes.scsiVendor)
                let scsiProduct = Self.cString(from: bridgeRes.scsiProduct)
                let scsiRev = Self.cString(from: bridgeRes.scsiRevision)

                if !usbProduct.isEmpty && (model == "SSD" || model.isEmpty) {
                    model = usbProduct
                }
                if serial == nil && !usbSerial.isEmpty {
                    serial = usbSerial
                }
                if firmware == nil && !scsiRev.isEmpty {
                    firmware = scsiRev
                }

                attributes.append(SmartAttributeItem(code: "USB", name: "USB VID / PID", value: "\(vidHex) / \(pidHex)", rawValue: "\(vidHex):\(pidHex)"))
                attributes.append(SmartAttributeItem(code: "USB", name: "USB 桥接主控识别", value: bridgeChip, rawValue: String(format: "bcd 0x%04X", bridgeRes.usbBcdDevice)))
                attributes.append(SmartAttributeItem(code: "USB", name: "USB 协商连接速率", value: Self.usbSpeedLabel(bridgeRes.usbSpeed), rawValue: "Speed #\(bridgeRes.usbSpeed)"))
                if !usbVendor.isEmpty || !usbProduct.isEmpty {
                    attributes.append(SmartAttributeItem(code: "USB", name: "USB 厂商 / 产品名", value: "\(usbVendor.isEmpty ? "-" : usbVendor) / \(usbProduct.isEmpty ? "-" : usbProduct)", rawValue: usbSerial.isEmpty ? "—" : usbSerial))
                }
                if !scsiVendor.isEmpty || !scsiProduct.isEmpty {
                    attributes.append(SmartAttributeItem(code: "SCSI", name: "SCSI Inquiry 信息", value: "\(scsiVendor) \(scsiProduct)".trimmingCharacters(in: .whitespaces), rawValue: scsiRev.isEmpty ? "—" : "Rev \(scsiRev)"))
                }
            }

            // Append live IOBlockStorageDriver I/O telemetry (read/write bytes, ops, errors, retries)
            if bridgeRes.hasIOStats {
                if totalRead == nil { totalRead = bridgeRes.bytesRead }
                if totalWritten == nil { totalWritten = bridgeRes.bytesWritten }
                let totalErrors = Int(min(bridgeRes.errorsRead + bridgeRes.errorsWritten, UInt64(Int.max)))
                if mediaErrors == nil { mediaErrors = totalErrors }

                attributes.append(SmartAttributeItem(
                    code: "I/O",
                    name: "本次连接累计读取 / 写入",
                    value: "读 \(ByteFormat.string(from: bridgeRes.bytesRead)) · 写 \(ByteFormat.string(from: bridgeRes.bytesWritten))",
                    rawValue: "\(bridgeRes.opsRead)R / \(bridgeRes.opsWritten)W"
                ))
                attributes.append(SmartAttributeItem(
                    code: "I/O",
                    name: "实时 I/O 读写错误 / 重试计数",
                    value: "错误 \(bridgeRes.errorsRead + bridgeRes.errorsWritten) · 重试 \(bridgeRes.retriesRead + bridgeRes.retriesWritten)",
                    rawValue: "E:\(bridgeRes.errorsRead)/\(bridgeRes.errorsWritten) R:\(bridgeRes.retriesRead)/\(bridgeRes.retriesWritten)",
                    status: (bridgeRes.errorsRead + bridgeRes.errorsWritten) > 0 ? "异常" : "正常"
                ))
            }
        }

        // 3. Optional enrichment via Homebrew `smartctl -j -a` (useful for external USB-SATA/NVMe boxes)
        if tempC == nil, let smartctlPath = findSmartctlPath(), !disk.isVirtual {
            if let smartOut = try? await runner.run(
                executable: smartctlPath,
                arguments: ["-j", "-a", "/dev/\(physicalID)"],
                recordLog: false
            ), let parsed = Self.parseSmartctlJSON(smartOut.stdoutData) {
                source = "macOS diskutil + smartctl"
                tempC = parsed.temperatureC
                powerHours = parsed.powerOnHours
                pctUsed = parsed.percentageUsed
                mediaErrors = parsed.mediaErrors
                if let used = pctUsed { healthScore = max(0, 100 - used) }
                attributes.append(contentsOf: parsed.extraAttributes)
            }
        }

        // Append general device & hardware metadata rows
        if let trim = trimSupported {
            attributes.append(SmartAttributeItem(
                code: "TRIM",
                name: "TRIM / UNMAP 支持",
                value: trim ? "支持 (macOS 内核已启用 UNMAP)" : "不支持 / 未启用 (当前 USB 或控制器未开放)",
                rawValue: trim ? "Unmap=Yes" : "Unmap=No",
                status: trim ? "正常" : "注意"
            ))
        }
        attributes.append(contentsOf: [
            SmartAttributeItem(code: "SYS", name: "S.M.A.R.T. 系统状态", value: smartStatus, rawValue: physicalID, status: smartStatus == "Verified" ? "健康" : "注意"),
            SmartAttributeItem(code: "SYS", name: "介质类型", value: isSSD == true ? "固态硬盘 (SSD)" : (isSSD == false ? "机械硬盘 (HDD)" : "NVMe / 存储介质"), rawValue: bus),
            SmartAttributeItem(code: "SYS", name: "物理设备节点", value: "/dev/\(physicalID)", rawValue: location),
            SmartAttributeItem(code: "SYS", name: "逻辑扇区大小", value: "\(disk.blockSize) Bytes", rawValue: "\(disk.blockSize)")
        ])
        if let serial {
            attributes.append(SmartAttributeItem(code: "HW", name: "硬盘序列号 (S/N)", value: serial, rawValue: serial))
        }
        if let firmware {
            attributes.append(SmartAttributeItem(code: "HW", name: "固件版本 (Firmware)", value: firmware, rawValue: firmware))
        }

        let healthy = (smartStatus.localizedCaseInsensitiveContains("Verified")
            || smartStatus.localizedCaseInsensitiveContains("Not Supported"))
            && criticalWarning == 0
            && (mediaErrors ?? 0) == 0
            && (pctUsed ?? 0) < 95

        return SmartHealthReport(
            deviceIdentifier: disk.deviceIdentifier,
            physicalDiskIdentifier: physicalID,
            modelName: model,
            serialNumber: serial,
            firmwareRevision: firmware,
            overallStatus: smartStatus == "Verified" ? "Verified (健康)" : smartStatus,
            isHealthy: healthy,
            isSolidState: isSSD ?? (source.contains("NVMe") ? true : nil),
            healthScorePct: healthScore,
            temperatureC: tempC,
            powerOnHours: powerHours,
            powerCycles: powerCycles,
            unsafeShutdowns: unsafeShutdowns,
            percentageUsed: pctUsed,
            availableSparePct: availSpare,
            totalBytesWritten: totalWritten,
            totalBytesRead: totalRead,
            mediaErrors: mediaErrors,
            trimSupported: trimSupported,
            dataSource: source,
            attributes: attributes
        )
    }

    // MARK: - Pure NVMe 512-byte SMART Log Parser (NVMe Base Spec 1.4/2.0 Log Page 0x02)

    public static func parseNVMeSMARTLog(_ rawLog: Data) -> NVMeSMARTDecoded? {
        guard rawLog.count >= 224 else { return nil }
        let start = rawLog.startIndex

        let critWarn = rawLog[start]
        var warnFlags: [String] = []
        if (critWarn & 0x01) != 0 { warnFlags.append("备用空间低于阈值") }
        if (critWarn & 0x02) != 0 { warnFlags.append("温度超出安全阈值") }
        if (critWarn & 0x04) != 0 { warnFlags.append("介质可靠性降级") }
        if (critWarn & 0x08) != 0 { warnFlags.append("进入只读保护模式") }
        if (critWarn & 0x10) != 0 { warnFlags.append("易失性缓存备份失效") }
        let critText = warnFlags.isEmpty ? "无警告 (0x00)" : warnFlags.joined(separator: "、")

        let tempK = Int(readUInt16LE(rawLog, offset: 1))
        let tempC = tempK > 100 ? (tempK - 273) : tempK

        let availSpare = Int(rawLog[start + 3])
        let availSpareThresh = Int(rawLog[start + 4])
        let pctUsed = Int(rawLog[start + 5])

        let dataRead = readUInt64LE(rawLog, offset: 32)
        let dataWritten = readUInt64LE(rawLog, offset: 48)
        let hostReads = readUInt64LE(rawLog, offset: 64)
        let hostWrites = readUInt64LE(rawLog, offset: 80)
        let busyTime = readUInt64LE(rawLog, offset: 96)
        let powerCycles = readUInt64LE(rawLog, offset: 112)
        let powerOnHours = readUInt64LE(rawLog, offset: 128)
        let unsafeShutdowns = readUInt64LE(rawLog, offset: 144)
        let mediaErrors = readUInt64LE(rawLog, offset: 160)
        let errLogEntries = readUInt64LE(rawLog, offset: 176)
        let warnTempMin = readUInt32LE(rawLog, offset: 192)
        let critTempMin = readUInt32LE(rawLog, offset: 196)

        // Optional Temperature Sensors 1..8 at offsets 200..215 (2 bytes each in Kelvin)
        var sensors: [Int] = []
        for idx in 0..<8 {
            let k = Int(readUInt16LE(rawLog, offset: 200 + idx * 2))
            if k >= 200 && k <= 450 {
                sensors.append(k - 273)
            }
        }

        return NVMeSMARTDecoded(
            criticalWarning: critWarn,
            criticalWarningText: critText,
            compositeTempC: tempC,
            availableSparePct: availSpare,
            availableSpareThresholdPct: availSpareThresh,
            percentageUsed: pctUsed,
            dataUnitsRead: dataRead,
            dataUnitsWritten: dataWritten,
            hostReadCommands: hostReads,
            hostWriteCommands: hostWrites,
            controllerBusyMinutes: busyTime,
            powerCycles: powerCycles,
            powerOnHours: powerOnHours,
            unsafeShutdowns: unsafeShutdowns,
            mediaErrors: mediaErrors,
            errorLogEntries: errLogEntries,
            warningTempMinutes: warnTempMin,
            criticalTempMinutes: critTempMin,
            temperatureSensorsC: sensors
        )
    }

    public static func buildNVMeAttributeRows(_ nvme: NVMeSMARTDecoded) -> [SmartAttributeItem] {
        let numberFmt = NumberFormatter()
        numberFmt.numberStyle = .decimal
        func fmtNum(_ v: UInt64) -> String {
            numberFmt.string(from: NSNumber(value: v)) ?? "\(v)"
        }

        var rows: [SmartAttributeItem] = [
            SmartAttributeItem(
                code: "0x01",
                name: "严重警告标志 (Critical Warning)",
                value: nvme.criticalWarningText,
                rawValue: String(format: "0x%02X", nvme.criticalWarning),
                status: nvme.criticalWarning == 0 ? "正常" : "警告"
            ),
            SmartAttributeItem(
                code: "0x02",
                name: "综合温度 (Composite Temperature)",
                value: "\(nvme.compositeTempC) °C",
                rawValue: "\(nvme.compositeTempC + 273) K",
                status: nvme.compositeTempC > 70 ? "偏高" : "正常"
            ),
            SmartAttributeItem(
                code: "0x03",
                name: "剩余备用块 (Available Spare)",
                value: "\(nvme.availableSparePct)%",
                rawValue: "\(nvme.availableSparePct)",
                status: nvme.availableSparePct <= nvme.availableSpareThresholdPct ? "警告" : "正常"
            ),
            SmartAttributeItem(
                code: "0x04",
                name: "备用块告警阈值 (Spare Threshold)",
                value: "\(nvme.availableSpareThresholdPct)%",
                rawValue: "\(nvme.availableSpareThresholdPct)"
            ),
            SmartAttributeItem(
                code: "0x05",
                name: "SSD 寿命已用 / 剩余健康度",
                value: "已用 \(nvme.percentageUsed)% · 剩余 \(nvme.remainingLifePct)%",
                rawValue: "\(nvme.percentageUsed)%",
                status: nvme.percentageUsed >= 90 ? "警告" : "正常"
            ),
            SmartAttributeItem(
                code: "0x06",
                name: "累计读取数据量 (Data Units Read)",
                value: ByteFormat.string(from: nvme.totalBytesRead),
                rawValue: "\(fmtNum(nvme.dataUnitsRead)) units"
            ),
            SmartAttributeItem(
                code: "0x07",
                name: "累计写入数据量 (TBW / Data Written)",
                value: ByteFormat.string(from: nvme.totalBytesWritten),
                rawValue: "\(fmtNum(nvme.dataUnitsWritten)) units"
            ),
            SmartAttributeItem(
                code: "0x08",
                name: "主机读取命令总数 (Host Read Cmds)",
                value: fmtNum(nvme.hostReadCommands),
                rawValue: "\(nvme.hostReadCommands)"
            ),
            SmartAttributeItem(
                code: "0x09",
                name: "主机写入命令总数 (Host Write Cmds)",
                value: fmtNum(nvme.hostWriteCommands),
                rawValue: "\(nvme.hostWriteCommands)"
            ),
            SmartAttributeItem(
                code: "0x0A",
                name: "控制器繁忙时长 (Controller Busy Time)",
                value: "\(fmtNum(nvme.controllerBusyMinutes)) 分钟",
                rawValue: "\(nvme.controllerBusyMinutes) min"
            ),
            SmartAttributeItem(
                code: "0x0B",
                name: "累计通电次数 (Power Cycles)",
                value: "\(fmtNum(nvme.powerCycles)) 次",
                rawValue: "\(nvme.powerCycles)"
            ),
            SmartAttributeItem(
                code: "0x0C",
                name: "累计通电时长 (Power-On Hours)",
                value: "\(fmtNum(nvme.powerOnHours)) 小时 (约 \(nvme.powerOnHours / 24) 天)",
                rawValue: "\(nvme.powerOnHours) h"
            ),
            SmartAttributeItem(
                code: "0x0D",
                name: "异常/非正常断电次数 (Unsafe Shutdowns)",
                value: "\(fmtNum(nvme.unsafeShutdowns)) 次",
                rawValue: "\(nvme.unsafeShutdowns)",
                status: nvme.unsafeShutdowns > 50 ? "注意" : "正常"
            ),
            SmartAttributeItem(
                code: "0x0E",
                name: "介质与数据完整性错误 (Media Errors)",
                value: "\(nvme.mediaErrors)",
                rawValue: "\(nvme.mediaErrors)",
                status: nvme.mediaErrors > 0 ? "异常" : "正常"
            ),
            SmartAttributeItem(
                code: "0x0F",
                name: "错误日志条目总数 (Error Log Entries)",
                value: "\(fmtNum(nvme.errorLogEntries))",
                rawValue: "\(nvme.errorLogEntries)"
            ),
            SmartAttributeItem(
                code: "0x10",
                name: "警告过温累计时长 (Warning Temp Time)",
                value: "\(nvme.warningTempMinutes) 分钟",
                rawValue: "\(nvme.warningTempMinutes) min",
                status: nvme.warningTempMinutes > 0 ? "注意" : "正常"
            ),
            SmartAttributeItem(
                code: "0x11",
                name: "严重过温累计时长 (Critical Temp Time)",
                value: "\(nvme.criticalTempMinutes) 分钟",
                rawValue: "\(nvme.criticalTempMinutes) min",
                status: nvme.criticalTempMinutes > 0 ? "警告" : "正常"
            )
        ]

        for (idx, t) in nvme.temperatureSensorsC.enumerated() {
            rows.append(SmartAttributeItem(
                code: String(format: "0x%02X", 0x12 + idx),
                name: "温度传感器 #\(idx + 1) (Temp Sensor \(idx + 1))",
                value: "\(t) °C",
                rawValue: "\(t + 273) K",
                status: t > 70 ? "偏高" : "正常"
            ))
        }
        return rows
    }

    private func resolvePhysicalDiskID(disk: DiskDevice, infoDict: [String: Any]) -> String {
        // Check APFSPhysicalStores -> e.g. [{ APFSPhysicalStore: "disk0s2" }] -> "disk0"
        if let stores = infoDict["APFSPhysicalStores"] as? [[String: Any]],
           let storeDev = stores.first?["APFSPhysicalStore"] as? String {
            return stripPartitionSuffix(storeDev)
        }
        if let parentWhole = infoDict["ParentWholeDisk"] as? String, !parentWhole.isEmpty {
            return parentWhole
        }
        return stripPartitionSuffix(disk.deviceIdentifier)
    }

    private func stripPartitionSuffix(_ dev: String) -> String {
        // e.g. "disk0s2" -> "disk0"
        guard dev.hasPrefix("disk") else { return dev }
        let suffix = dev.dropFirst(4)
        let digits = suffix.prefix(while: { $0.isNumber })
        return digits.isEmpty ? dev : "disk\(digits)"
    }

    public struct SmartctlParsed: Sendable {
        public let temperatureC: Int?
        public let powerOnHours: Int?
        public let percentageUsed: Int?
        public let mediaErrors: Int?
        public let extraAttributes: [SmartAttributeItem]
    }

    /// Pure JSON parser for `smartctl -j -a` output (supports Apple NVMe & SATA).
    public static func parseSmartctlJSON(_ data: Data) -> SmartctlParsed? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        var attrs: [SmartAttributeItem] = []
        var temp: Int?
        var hours: Int?
        var pctUsed: Int?
        var mediaErr: Int?

        if let t = (root["temperature"] as? [String: Any])?["current"] as? Int {
            temp = t
            attrs.append(SmartAttributeItem(code: "0x02", name: "当前温度", value: "\(t) °C", rawValue: "\(t)", status: t > 65 ? "偏高" : "正常"))
        }
        if let p = (root["power_on_time"] as? [String: Any])?["hours"] as? Int {
            hours = p
            attrs.append(SmartAttributeItem(code: "0x0C", name: "累计通电时间", value: "\(p) 小时", rawValue: "\(p)"))
        }
        if let nvme = root["nvme_smart_health_information_log"] as? [String: Any] {
            if let used = nvme["percentage_used"] as? Int {
                pctUsed = used
                attrs.append(SmartAttributeItem(code: "0x05", name: "SSD 寿命损耗", value: "\(used)%", rawValue: "\(used)%", status: used > 85 ? "警告" : "正常"))
            }
            if let spare = nvme["available_spare"] as? Int {
                attrs.append(SmartAttributeItem(code: "0x03", name: "剩余备用块", value: "\(spare)%", rawValue: "\(spare)%", status: spare < 20 ? "警告" : "正常"))
            }
            if let err = nvme["media_errors"] as? Int {
                mediaErr = err
                attrs.append(SmartAttributeItem(code: "0x0E", name: "介质与数据完整性错误", value: "\(err)", rawValue: "\(err)", status: err > 0 ? "异常" : "正常"))
            }
            if let cycles = nvme["power_cycles"] as? Int {
                attrs.append(SmartAttributeItem(code: "0x0B", name: "通电次数", value: "\(cycles) 次", rawValue: "\(cycles)"))
            }
        }

        return SmartctlParsed(
            temperatureC: temp,
            powerOnHours: hours,
            percentageUsed: pctUsed,
            mediaErrors: mediaErr,
            extraAttributes: attrs
        )
    }

    private func findSmartctlPath() -> String? {
        let candidates = ["/opt/homebrew/bin/smartctl", "/usr/local/bin/smartctl"]
        return candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) })
    }

    private static func readUInt16LE(_ data: Data, offset: Int) -> UInt16 {
        let i = data.startIndex + offset
        return UInt16(data[i]) | (UInt16(data[i + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, offset: Int) -> UInt32 {
        let i = data.startIndex + offset
        return UInt32(data[i])
            | (UInt32(data[i + 1]) << 8)
            | (UInt32(data[i + 2]) << 16)
            | (UInt32(data[i + 3]) << 24)
    }

    private static func readUInt64LE(_ data: Data, offset: Int) -> UInt64 {
        let lo = UInt64(readUInt32LE(data, offset: offset))
        let hi = UInt64(readUInt32LE(data, offset: offset + 4))
        return lo | (hi << 32)
    }

    private static func identifyUSBBridgeChip(vid: UInt16, pid: UInt16) -> String {
        switch (vid, pid) {
        case (0x0BDA, 0x9210): return "Realtek RTL9210 / RTL9210B (USB 3.2 NVMe/SATA)"
        case (0x0BDA, 0x9220): return "Realtek RTL9220DP (USB 3.2 Gen2x2 NVMe)"
        case (0x174C, 0x2362): return "ASMedia ASM2362 (USB 3.2 Gen2 NVMe)"
        case (0x174C, 0x2364): return "ASMedia ASM2364 (USB 3.2 Gen2x2 NVMe)"
        case (0x174C, 0x2464): return "ASMedia ASM2464PD (USB4 / 雷电 NVMe)"
        case (0x174C, 0x55AA): return "ASMedia ASM1153E / ASM1051E (USB-SATA)"
        case (0x152D, 0x0583): return "JMicron JMS583 (USB 3.2 Gen2 NVMe)"
        case (0x152D, 0x0578), (0x152D, 0x1576): return "JMicron JMS578 (USB 3.0 SATA)"
        case (0x2109, 0x0715), (0x2109, 0x0716): return "VIA Labs VL715 / VL716 (USB-SATA)"
        case (0x04E8, _): return "Samsung 原厂移动固态主控 (VID 0x04E8)"
        case (0x0781, _): return "SanDisk / WD 原厂移动固态主控 (VID 0x0781)"
        case (0x1058, _): return "Western Digital 原厂桥接芯片 (VID 0x1058)"
        case (0x0BDA, _): return "Realtek USB 存储桥接主控 (VID 0x0BDA)"
        case (0x174C, _): return "ASMedia USB 存储桥接主控 (VID 0x174C)"
        case (0x152D, _): return "JMicron USB 存储桥接主控 (VID 0x152D)"
        default: return String(format: "通用 USB 大容量存储桥接 (VID 0x%04X / PID 0x%04X)", vid, pid)
        }
    }

    private static func usbSpeedLabel(_ speed: UInt32) -> String {
        switch speed {
        case 0: return "USB 1.0 Low Speed (1.5 Mbps)"
        case 1: return "USB 1.1 Full Speed (12 Mbps)"
        case 2: return "USB 2.0 High Speed (480 Mbps)"
        case 3: return "USB 3.0 / 3.2 Gen 1 (5 Gbps)"
        case 4: return "USB 3.2 Gen 2 (10 Gbps)"
        case 5: return "USB 3.2 Gen 2x2 (20 Gbps)"
        default: return "USB (Speed Code \(speed))"
        }
    }

    private static func cString<T>(from tuple: T) -> String {
        withUnsafeBytes(of: tuple) { raw in
            let bytes = raw.prefix(while: { $0 != 0 })
            return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}
