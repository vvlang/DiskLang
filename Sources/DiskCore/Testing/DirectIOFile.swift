import Foundation

/// Unbuffered macOS Direct I/O file wrapper (`F_NOCACHE=1`, `F_RDAHEAD=0`, `F_FULLFSYNC`)
/// ported from MyDiskTest to bypass Unified Buffer Cache and prevent fake benchmark/capacity results.
public final class DirectIOFile {
    public let fd: Int32
    public let unbufferedActive: Bool

    public init(path: String, create: Bool, readWrite: Bool) throws {
        let flags: Int32
        if create {
            flags = O_RDWR | O_CREAT | O_TRUNC
        } else if readWrite {
            flags = O_RDWR
        } else {
            flags = O_RDONLY
        }

        let descriptor = open(path, flags, S_IRUSR | S_IWUSR | S_IRGRP | S_IROTH)
        if descriptor < 0 {
            let err = String(cString: strerror(errno))
            throw DiskCoreError.rawAccessDenied("无法打开测试文件 \(path): \(err)")
        }

        let nocacheRes = fcntl(descriptor, F_NOCACHE, 1)
        _ = fcntl(descriptor, F_RDAHEAD, 0)
        self.fd = descriptor
        self.unbufferedActive = (nocacheRes == 0)
    }

    deinit {
        close(fd)
    }

    public func writeAll(_ bytes: [UInt8], count: Int? = nil) throws {
        let total = count ?? bytes.count
        guard total >= 0, total <= bytes.count else {
            throw DiskCoreError.invalidInput("无效的写入长度: \(total)")
        }
        var written = 0
        try bytes.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            while written < total {
                let n = write(fd, base.advanced(by: written), total - written)
                if n < 0 {
                    if errno == EINTR { continue }
                    let err = String(cString: strerror(errno))
                    throw DiskCoreError.rawAccessDenied("写入失败: \(err)")
                }
                if n == 0 {
                    throw DiskCoreError.rawAccessDenied("写入失败: 写入字节数为 0")
                }
                written += n
            }
        }
    }

    public func writeAt(offset: UInt64, bytes: [UInt8], count: Int? = nil) throws {
        let total = count ?? bytes.count
        guard total >= 0, total <= bytes.count else {
            throw DiskCoreError.invalidInput("无效的写入长度: \(total)")
        }
        guard offset <= UInt64(Int64.max) else {
            throw DiskCoreError.invalidInput("写入偏移超出系统范围: \(offset)")
        }
        var written = 0
        try bytes.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            while written < total {
                let n = pwrite(fd, base.advanced(by: written), total - written, off_t(offset) + off_t(written))
                if n < 0 {
                    if errno == EINTR { continue }
                    let err = String(cString: strerror(errno))
                    throw DiskCoreError.rawAccessDenied("定位写入失败: \(err)")
                }
                if n == 0 {
                    throw DiskCoreError.rawAccessDenied("定位写入失败: 写入字节数为 0")
                }
                written += n
            }
        }
    }

    public func readExact(into bytes: inout [UInt8], count: Int? = nil) throws {
        let total = count ?? bytes.count
        guard total >= 0, total <= bytes.count else {
            throw DiskCoreError.invalidInput("无效的读取长度: \(total)")
        }
        var readTotal = 0
        try bytes.withUnsafeMutableBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            while readTotal < total {
                let n = read(fd, base.advanced(by: readTotal), total - readTotal)
                if n < 0 {
                    if errno == EINTR { continue }
                    let err = String(cString: strerror(errno))
                    throw DiskCoreError.rawAccessDenied("读取失败: \(err)")
                }
                if n == 0 {
                    throw DiskCoreError.rawAccessDenied("读取失败: 意外到达文件末尾")
                }
                readTotal += n
            }
        }
    }

    public func readAt(offset: UInt64, into bytes: inout [UInt8], count: Int? = nil) throws {
        let total = count ?? bytes.count
        guard total >= 0, total <= bytes.count else {
            throw DiskCoreError.invalidInput("无效的读取长度: \(total)")
        }
        guard offset <= UInt64(Int64.max) else {
            throw DiskCoreError.invalidInput("读取偏移超出系统范围: \(offset)")
        }
        var readTotal = 0
        try bytes.withUnsafeMutableBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            while readTotal < total {
                let n = pread(fd, base.advanced(by: readTotal), total - readTotal, off_t(offset) + off_t(readTotal))
                if n < 0 {
                    if errno == EINTR { continue }
                    let err = String(cString: strerror(errno))
                    throw DiskCoreError.rawAccessDenied("定位读取失败: \(err)")
                }
                if n == 0 {
                    throw DiskCoreError.rawAccessDenied("定位读取失败: 意外到达文件末尾")
                }
                readTotal += n
            }
        }
    }

    public func seekTo(_ offset: UInt64) throws {
        if lseek(fd, off_t(offset), SEEK_SET) < 0 {
            let err = String(cString: strerror(errno))
            throw DiskCoreError.rawAccessDenied("Seek 失败: \(err)")
        }
    }

    public func flushToMedia() {
        if fcntl(fd, F_FULLFSYNC) != 0 {
            _ = fsync(fd)
        }
    }
}

/// Self-verifying 4096-byte sector pattern engine ported from MyDiskTest (`pattern.rs`).
/// Embeds magic + `runID` + `logicalOffset` + splitmix64 payload + 64-bit integrity checksum
/// to catch fake-capacity wrap-around, 0x00/0xFF black-hole controllers, and single-bit NAND flips.
public enum TestPatternEngine {
    public static let sectorSize = 4096
    private static let magic: UInt64 = 0x2136_3230_3254_444D // "MDT2026!"

    public enum VerifyStatus: Equatable, Sendable {
        case ok
        case zeroFilled
        case ffFilled
        case wrapped(expectedOffset: UInt64, foundOffset: UInt64)
        case corrupted(reason: String)
    }

    @inline(__always)
    private static func splitmix64(_ state: inout UInt64) -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    public static func generateRunID() -> UInt64 {
        var seed = UInt64(Date().timeIntervalSince1970 * 1_000_000_000) ^ UInt64.random(in: 1...UInt64.max)
        return splitmix64(&seed)
    }

    public static func fillBuffer(_ buf: inout [UInt8], runID: UInt64, baseOffset: UInt64) {
        let sectorCount = buf.count / sectorSize
        buf.withUnsafeMutableBytes { raw in
            for idx in 0..<sectorCount {
                let sectorBase = idx * sectorSize
                let logicalOffset = baseOffset + UInt64(idx) * UInt64(sectorSize)
                fillSectorRaw(raw, base: sectorBase, runID: runID, logicalOffset: logicalOffset)
            }
        }
    }

    public static func verifyBuffer(_ buf: [UInt8], runID: UInt64, baseOffset: UInt64) -> VerifyStatus {
        let sectorCount = buf.count / sectorSize
        return buf.withUnsafeBytes { raw in
            for idx in 0..<sectorCount {
                let sectorBase = idx * sectorSize
                let expectedOffset = baseOffset + UInt64(idx) * UInt64(sectorSize)
                let st = verifySectorRaw(raw, base: sectorBase, runID: runID, expectedOffset: expectedOffset)
                if st != .ok {
                    return st
                }
            }
            return .ok
        }
    }

    private static func fillSectorRaw(
        _ raw: UnsafeMutableRawBufferPointer,
        base: Int,
        runID: UInt64,
        logicalOffset: UInt64
    ) {
        raw.storeBytes(of: magic.littleEndian, toByteOffset: base, as: UInt64.self)
        raw.storeBytes(of: runID.littleEndian, toByteOffset: base + 8, as: UInt64.self)
        raw.storeBytes(of: logicalOffset.littleEndian, toByteOffset: base + 16, as: UInt64.self)

        var state = runID ^ (logicalOffset &* 0x9E37_79B9_7F4A_7C15) ^ 0xA076_1D64_78BD_642F
        var hash = magic ^ ((runID << 13) | (runID >> 51)) ^ ((logicalOffset >> 7) | (logicalOffset << 57))

        var i = 32
        while i < sectorSize {
            let word = splitmix64(&state)
            raw.storeBytes(of: word.littleEndian, toByteOffset: base + i, as: UInt64.self)
            hash = (hash &* 0x1000_0000_01B3) &+ (word ^ UInt64(i))
            i += 8
        }
        raw.storeBytes(of: hash.littleEndian, toByteOffset: base + 24, as: UInt64.self)
    }

    private static func verifySectorRaw(
        _ raw: UnsafeRawBufferPointer,
        base: Int,
        runID: UInt64,
        expectedOffset: UInt64
    ) -> VerifyStatus {
        let foundMagic = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: base, as: UInt64.self))
        let foundRunID = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: base + 8, as: UInt64.self))
        let foundOffset = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: base + 16, as: UInt64.self))
        let storedHash = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: base + 24, as: UInt64.self))

        if foundMagic != magic {
            var allZero = true
            var allFF = true
            for i in 0..<sectorSize {
                let b = raw[base + i]
                if b != 0x00 { allZero = false }
                if b != 0xFF { allFF = false }
                if !allZero && !allFF { break }
            }
            if allZero { return .zeroFilled }
            if allFF { return .ffFilled }
            return .corrupted(reason: String(format: "扇区魔数异常 (0x%016llX)", foundMagic))
        }

        if foundRunID != runID {
            return .corrupted(reason: "批次 ID 不匹配，疑似残留旧数据或未实际写入")
        }

        if foundOffset != expectedOffset {
            return .wrapped(expectedOffset: expectedOffset, foundOffset: foundOffset)
        }

        var state = runID ^ (expectedOffset &* 0x9E37_79B9_7F4A_7C15) ^ 0xA076_1D64_78BD_642F
        var hash = magic ^ ((runID << 13) | (runID >> 51)) ^ ((expectedOffset >> 7) | (expectedOffset << 57))

        var i = 32
        while i < sectorSize {
            let expectedWord = splitmix64(&state)
            let actualWord = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: base + i, as: UInt64.self))
            if actualWord != expectedWord {
                return .corrupted(reason: String(format: "偏移 0x%llX 字节 +%d 发生位翻转/校验失败", expectedOffset, i))
            }
            hash = (hash &* 0x1000_0000_01B3) &+ (actualWord ^ UInt64(i))
            i += 8
        }

        if storedHash != hash {
            return .corrupted(reason: String(format: "偏移 0x%llX 校验和不匹配", expectedOffset))
        }
        return .ok
    }
}
