import Foundation
import Compression

/// 极简 zip 解压：只支持 store（method 0）与 deflate（method 8）条目，不带加密。
/// 模型包由 `zip -0` 打包（store 模式，权重本身压不动），所以主路径其实只有 method 0；
/// 保留 deflate 分支是为了万一换打包工具也不至于全挂。
enum ZipExtractor {
    struct Entry {
        let name: String
        let method: UInt16
        let compressedSize: Int
        let uncompressedSize: Int
        let localHeaderOffset: Int
    }

    static func extract(_ data: Data, to dir: URL) throws {
        let entries = try centralDirectory(in: data)
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        // 外部输入边界（下载的 zip）：拒绝绝对路径、.. 穿越、反斜杠分隔符与超大解压量，
        // 否则一个被替换的包就能把文件写到沙盒里的任意位置，或解出几十 GB 撑爆磁盘。
        guard entries.count <= maxEntryCount else { throw ZipError.tooManyEntries }
        var totalUncompressed = 0
        for entry in entries {
            // 210 MB 解压要逐条写盘：条目之间响应取消（取消后已解出的暂存目录由调用方清理）
            try Task.checkCancellation()
            try validate(entry)
            totalUncompressed += entry.uncompressedSize
            guard totalUncompressed <= maxUncompressedBytes else {
                throw ZipError.tooLarge
            }

            // 目录条目
            if entry.name.hasSuffix("/") {
                try? fm.createDirectory(at: dir.appendingPathComponent(entry.name), withIntermediateDirectories: true)
                continue
            }
            guard let payload = payload(for: entry, in: data) else {
                throw ZipError.badEntry(entry.name)
            }
            let dest = dir.appendingPathComponent(entry.name)
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try payload.write(to: dest, options: .atomic)
        }
    }

    /// 单文件 / 总量上限：模型包约 210 MB，1.5 GB 足够宽松，又能挡住炸弹包
    private static let maxEntryCount = 20_000
    private static let maxUncompressedBytes = 1_500_000_000
    /// 单个条目上限（400 MB）：模型包里最大的 MobileClip 权重也远小于它。
    /// 只卡总量不够——一条 deflate 条目声明「解压后 1.4 GB」时总量校验恰好放行，
    /// 而 inflate 会在真正解压前按声明一次性分配 1.4 GB，单条就能当解压炸弹。
    private static let maxEntryBytes = 400 * 1024 * 1024

    private static func validate(_ entry: Entry) throws {
        guard entry.uncompressedSize >= 0,
              entry.compressedSize >= 0,
              entry.uncompressedSize <= maxUncompressedBytes else {
            throw ZipError.badEntry(entry.name)
        }
        // 单条目超限单独报错，不混进「zip 已损坏」：
        // 同时卡未压缩与压缩字节——store 条目按 compressedSize 直接拷贝，
        // 只卡未压缩大小的话，声明「未压缩 10 字节、压缩 1.4 GB」的条目仍会一次性分配 1.4 GB。
        guard entry.uncompressedSize <= maxEntryBytes,
              entry.compressedSize <= maxEntryBytes else {
            throw ZipError.entryTooLarge(entry.name)
        }
        guard !entry.name.hasPrefix("/"), !entry.name.contains("\\") else {
            throw ZipError.unsafeEntry(entry.name)
        }
        let components = entry.name.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.contains(".."), !components.contains(".") else {
            throw ZipError.unsafeEntry(entry.name)
        }
    }

    enum ZipError: Error {
        case notZip
        case badEntry(String)
        case unsafeEntry(String)
        /// 单个条目超过 maxEntryBytes（解压前按声明大小分配内存前就拦下）
        case entryTooLarge(String)
        case tooManyEntries
        case tooLarge
    }

    // MARK: - 解析

    private static func centralDirectory(in data: Data) throws -> [Entry] {
        // 从尾部找 EOCD（签名 0x06054b50），最多回退 64KB + 22 字节
        guard let eocdOffset = lastOccurrence(of: [0x50, 0x4B, 0x05, 0x06], in: data) else {
            throw ZipError.notZip
        }
        guard let entryCount = data.u16(eocdOffset + 10),
              let cdOffset = data.u32(eocdOffset + 16) else {
            throw ZipError.notZip
        }

        var entries: [Entry] = []
        var cursor = Int(cdOffset)
        for _ in 0..<entryCount {
            guard data.u32(cursor) == 0x02014b50 else { throw ZipError.notZip }
            guard let method = data.u16(cursor + 10),
                  let compressedSize = data.u32(cursor + 20).map(Int.init),
                  let uncompressedSize = data.u32(cursor + 24).map(Int.init),
                  let nameLen = data.u16(cursor + 28).map(Int.init),
                  let extraLen = data.u16(cursor + 30).map(Int.init),
                  let commentLen = data.u16(cursor + 32).map(Int.init),
                  let localOffset = data.u32(cursor + 42).map(Int.init) else {
                throw ZipError.notZip
            }
            let nameStart = cursor + 46
            let nameEnd = nameStart + nameLen
            guard nameEnd <= data.count else { throw ZipError.badEntry("<name>") }
            let name = String(data: data.subdata(in: nameStart..<nameEnd), encoding: .utf8) ?? ""
            entries.append(Entry(
                name: name,
                method: method,
                compressedSize: compressedSize,
                uncompressedSize: uncompressedSize,
                localHeaderOffset: localOffset
            ))
            cursor = nameEnd + extraLen + commentLen
        }
        return entries
    }

    private static func payload(for entry: Entry, in data: Data) -> Data? {
        let offset = entry.localHeaderOffset
        guard data.u32(offset) == 0x04034b50,
              let nameLen = data.u16(offset + 26).map(Int.init),
              let extraLen = data.u16(offset + 28).map(Int.init) else { return nil }
        let start = offset + 30 + nameLen + extraLen
        let end = start + entry.compressedSize
        guard start >= 0, end <= data.count else { return nil }

        switch entry.method {
        case 0: // store
            return data.subdata(in: start..<end)
        case 8: // deflate（raw deflate stream，用 COMPRESSION_ZLIB 解）
            return inflate(data.subdata(in: start..<end), expectedSize: entry.uncompressedSize)
        default:
            return nil
        }
    }

    private static func inflate(_ compressed: Data, expectedSize: Int) -> Data? {
        guard expectedSize > 0 else { return Data() }
        var out = Data(count: expectedSize)
        let written = out.withUnsafeMutableBytes { dst -> Int in
            compressed.withUnsafeBytes { src -> Int in
                guard let srcBase = src.baseAddress, let dstBase = dst.baseAddress else { return 0 }
                let dstCap = dst.count
                return compression_decode_buffer(
                    dstBase.assumingMemoryBound(to: UInt8.self), dstCap,
                    srcBase.assumingMemoryBound(to: UInt8.self), src.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard written == expectedSize else { return nil }
        return out
    }

    private static func lastOccurrence(of pattern: [UInt8], in data: Data) -> Int? {
        guard data.count >= pattern.count else { return nil }
        let searchStart = max(0, data.count - (65536 + pattern.count + 22))
        var index = data.count - pattern.count
        while index >= searchStart {
            if data[index] == pattern[0] {
                var match = true
                for i in 1..<pattern.count where data[index + i] != pattern[i] {
                    match = false
                    break
                }
                if match { return index }
            }
            index -= 1
        }
        return nil
    }
}

private extension Data {
    func u16(_ offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= count else { return nil }
        return UInt16(self[offset]) | (UInt16(self[offset + 1]) << 8)
    }

    func u32(_ offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= count else { return nil }
        return UInt32(self[offset])
            | (UInt32(self[offset + 1]) << 8)
            | (UInt32(self[offset + 2]) << 16)
            | (UInt32(self[offset + 3]) << 24)
    }
}
