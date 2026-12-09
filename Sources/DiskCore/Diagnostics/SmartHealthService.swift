import Foundation

public struct SmartAttributeItem: Identifiable, Sendable {
    public let id = UUID()
    public let name: String
    public let value: String
    public let status: String

    public init(name: String, value: String, status: String = "正常") {
        self.name = name
        self.value = value
        self.status = status
    }
}

public struct SmartHealthReport: Sendable {
    public let deviceIdentifier: String
    public let modelName: String
    public let overallStatus: String     // e.g. "Verified", "Failing", "Not Supported"
    public let isHealthy: Bool
    public let isSolidState: Bool?
    public let temperatureC: Int?
    public let powerOnHours: Int?
    public let percentageUsed: Int?
    public let mediaErrors: Int?
    public let dataSource: String        // "diskutil" or "diskutil + smartctl"
    public let attributes: [SmartAttributeItem]
}

/// Fetches S.M.A.R.T. health info via macOS `diskutil` and optionally enriches with `smartctl` (smartmontools) if installed.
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

        let smartStatus = (dict["SMARTStatus"] as? String) ?? "Not Supported"
        let isSSD = dict["SolidState"] as? Bool
        let model = (dict["MediaName"] as? String) ?? disk.mediaName
        let bus = (dict["BusProtocol"] as? String) ?? disk.busProtocol
        let location = (dict["DeviceLocation"] as? String) ?? (disk.isInternal ? "Internal" : "External")

        var attributes: [SmartAttributeItem] = [
            SmartAttributeItem(name: "S.M.A.R.T. 总体状态", value: smartStatus, status: smartStatus == "Verified" ? "健康" : "注意"),
            SmartAttributeItem(name: "介质类型", value: isSSD == true ? "固态硬盘 (SSD)" : (isSSD == false ? "机械硬盘 (HDD)" : "未知")),
            SmartAttributeItem(name: "总线接口", value: bus),
            SmartAttributeItem(name: "设备位置", value: location),
            SmartAttributeItem(name: "扇区大小", value: "\(disk.blockSize) Bytes")
        ]

        var tempC: Int?
        var powerHours: Int?
        var pctUsed: Int?
        var mediaErrors: Int?
        var source = "macOS diskutil"

        // 2. Optional enrichment via Homebrew `smartctl -j -a`
        if let smartctlPath = findSmartctlPath(), !disk.isVirtual {
            if let smartOut = try? await runner.run(
                executable: smartctlPath,
                arguments: ["-j", "-a", disk.deviceNode],
                recordLog: false
            ), let parsed = Self.parseSmartctlJSON(smartOut.stdoutData) {
                source = "macOS diskutil + smartctl"
                tempC = parsed.temperatureC
                powerHours = parsed.powerOnHours
                pctUsed = parsed.percentageUsed
                mediaErrors = parsed.mediaErrors
                attributes.append(contentsOf: parsed.extraAttributes)
            }
        }

        let healthy = smartStatus.localizedCaseInsensitiveContains("Verified")
            || smartStatus.localizedCaseInsensitiveContains("Not Supported")

        return SmartHealthReport(
            deviceIdentifier: disk.deviceIdentifier,
            modelName: model,
            overallStatus: smartStatus,
            isHealthy: healthy && (mediaErrors ?? 0) == 0,
            isSolidState: isSSD,
            temperatureC: tempC,
            powerOnHours: powerHours,
            percentageUsed: pctUsed,
            mediaErrors: mediaErrors,
            dataSource: source,
            attributes: attributes
        )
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
            attrs.append(SmartAttributeItem(name: "当前温度", value: "\(t) °C", status: t > 65 ? "偏高" : "正常"))
        }
        if let p = (root["power_on_time"] as? [String: Any])?["hours"] as? Int {
            hours = p
            attrs.append(SmartAttributeItem(name: "累计通电时间", value: "\(p) 小时"))
        }
        if let nvme = root["nvme_smart_health_information_log"] as? [String: Any] {
            if let used = nvme["percentage_used"] as? Int {
                pctUsed = used
                attrs.append(SmartAttributeItem(name: "SSD 寿命损耗", value: "\(used)%", status: used > 85 ? "警告" : "正常"))
            }
            if let spare = nvme["available_spare"] as? Int {
                attrs.append(SmartAttributeItem(name: "剩余备用块", value: "\(spare)%", status: spare < 20 ? "警告" : "正常"))
            }
            if let err = nvme["media_errors"] as? Int {
                mediaErr = err
                attrs.append(SmartAttributeItem(name: "介质与数据完整性错误", value: "\(err)", status: err > 0 ? "异常" : "正常"))
            }
            if let cycles = nvme["power_cycles"] as? Int {
                attrs.append(SmartAttributeItem(name: "通电次数", value: "\(cycles) 次"))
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
}
