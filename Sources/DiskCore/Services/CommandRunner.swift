import Foundation

public enum DiskCoreError: LocalizedError, Sendable {
    case commandFailed(command: String, exitCode: Int32, stderr: String)
    case parseFailed(String)
    case systemDiskProtected(String)
    case invalidInput(String)
    case rawAccessDenied(String)

    public var errorDescription: String? {
        switch self {
        case .commandFailed(let cmd, let code, let stderr):
            let msg = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return "命令执行失败 (退出码 \(code)): \(msg.isEmpty ? cmd : msg)"
        case .parseFailed(let detail):
            return "解析磁盘信息失败: \(detail)"
        case .systemDiskProtected(let target):
            return "安全拦截：\(target) 属于当前 macOS 启动系统盘，已禁止高危破坏性操作。"
        case .invalidInput(let detail):
            return "参数无效: \(detail)"
        case .rawAccessDenied(let detail):
            return "无法读取原始设备扇区: \(detail)"
        }
    }
}

public struct CommandOutput: Sendable {
    public let exitCode: Int32
    public let stdoutData: Data
    public let stderrData: Data

    public var stdout: String { String(data: stdoutData, encoding: .utf8) ?? "" }
    public var stderr: String { String(data: stderrData, encoding: .utf8) ?? "" }
}

/// Executes system binaries (`diskutil`, `hdiutil`) with optional administrator authorization.
public actor CommandRunner {
    public private(set) var logs: [CommandLogEntry] = []

    public init() {}

    public func clearLogs() {
        logs.removeAll()
    }

    /// Run an executable directly without elevation.
    /// Executes off the cooperative thread pool and drains stdout/stderr concurrently to prevent pipe deadlocks.
    public func run(
        executable: String,
        arguments: [String],
        recordLog: Bool = true
    ) async throws -> CommandOutput {
        let output = try await Self.executeProcess(executable: executable, arguments: arguments)

        let displayCommand = ([executable] + arguments).joined(separator: " ")
        if recordLog {
            appendLog(CommandLogEntry(
                command: displayCommand,
                exitCode: output.exitCode,
                stdout: output.stdout,
                stderr: output.stderr,
                requiresPrivilege: false
            ))
        }

        if output.exitCode != 0 {
            throw DiskCoreError.commandFailed(
                command: displayCommand,
                exitCode: output.exitCode,
                stderr: output.stderr
            )
        }
        return output
    }

    /// Run a shell-escaped command with macOS administrator authorization dialog (AppleScript).
    /// In production builds, this can be replaced with an SMAppService XPC Privileged Helper.
    public func runPrivileged(executable: String, arguments: [String]) async throws -> CommandOutput {
        let escapedArgs = ([executable] + arguments).map { Self.shellEscape($0) }.joined(separator: " ")
        return try await runPrivilegedShell(command: escapedArgs)
    }

    /// Run a pre-escaped shell command chain atomically with macOS administrator privileges.
    public func runPrivilegedShell(command: String) async throws -> CommandOutput {
        let appleScript = "do shell script \"\(Self.appleScriptEscape(command))\" with administrator privileges"
        let output = try await Self.executeProcess(
            executable: "/usr/bin/osascript",
            arguments: ["-e", appleScript]
        )

        let displayCommand = "sudo sh -c \"\(command)\""
        appendLog(CommandLogEntry(
            command: displayCommand,
            exitCode: output.exitCode,
            stdout: output.stdout,
            stderr: output.stderr,
            requiresPrivilege: true
        ))

        if output.exitCode != 0 {
            throw DiskCoreError.commandFailed(
                command: displayCommand,
                exitCode: output.exitCode,
                stderr: output.stderr
            )
        }
        return output
    }

    private static func executeProcess(executable: String, arguments: [String]) async throws -> CommandOutput {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                process.standardInput = FileHandle.nullDevice

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe

                final class PipeBox: @unchecked Sendable {
                    var stdout = Data()
                    var stderr = Data()
                }
                let box = PipeBox()

                do {
                    try process.run()

                    let readGroup = DispatchGroup()
                    readGroup.enter()
                    DispatchQueue.global(qos: .utility).async {
                        box.stdout = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                        readGroup.leave()
                    }
                    readGroup.enter()
                    DispatchQueue.global(qos: .utility).async {
                        box.stderr = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                        readGroup.leave()
                    }

                    process.waitUntilExit()
                    readGroup.wait()

                    continuation.resume(returning: CommandOutput(
                        exitCode: process.terminationStatus,
                        stdoutData: box.stdout,
                        stderrData: box.stderr
                    ))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func appendLog(_ entry: CommandLogEntry) {
        logs.insert(entry, at: 0)
        if logs.count > 200 {
            logs.removeLast(logs.count - 200)
        }
    }

    public static func shellEscape(_ arg: String) -> String {
        if arg.isEmpty { return "''" }
        let safeChars = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "/._-:+@"))
        if arg.unicodeScalars.allSatisfy({ safeChars.contains($0) }) {
            return arg
        }
        return "'" + arg.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func appleScriptEscape(_ script: String) -> String {
        script
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\t", with: "\\t")
    }
}
