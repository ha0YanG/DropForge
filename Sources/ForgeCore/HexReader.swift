import Foundation

public final class HexReader {
    public static let chunk = 65536
    public static let warningSize: UInt64 = 10 * 1024 * 1024
    public let size: UInt64
    public let file: URL
    private let handle: FileHandle
    private var cachedBase: UInt64?
    private var cached = Data()
    public init(_ url:URL) throws {
        try Files.validate([url])
        file = url
        handle = try FileHandle(forReadingFrom:url)
        size = try handle.seekToEnd()
    }
    deinit { try? handle.close() }

    public func bytes(row:Int) throws -> [UInt8] {
        guard row >= 0, UInt64(row) < (size+15)/16 else { return [] }
        let offset = UInt64(row)*16
        let base = offset - offset % UInt64(Self.chunk)
        if cachedBase != base {
            try handle.seek(toOffset:base)
            cached = try handle.read(upToCount:Self.chunk) ?? Data()
            cachedBase = base
        }
        let index = Int(offset-base)
        guard index < cached.count else { return [] }
        return Array(cached[index..<min(index+16,cached.count)])
    }
    public static func offset(_ text:String, size:UInt64) throws -> UInt64 {
        let s = text.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
        let n = s.hasPrefix("0x") ? UInt64(s.dropFirst(2),radix:16) : UInt64(s)
        guard let n, n < size else { throw OperationError.message("偏移超出文件范围。可输入十进制或 0x 开头的十六进制数。") }
        return n
    }
    public static func pattern(_ text:String, hex:Bool) throws -> Data {
        guard !text.isEmpty, text.utf8.count <= 4096 else { throw OperationError.message("请输入 1 至 4096 字节的查询内容。") }
        if !hex { return Data(text.utf8) }
        let s = text.filter { !$0.isWhitespace }
        guard !s.isEmpty, s.count % 2 == 0, s.allSatisfy(\.isHexDigit) else { throw OperationError.message("请按字节输入，例如 50 4B 03 04。") }
        var bytes = Data()
        var rest = s[...]
        while !rest.isEmpty {
            guard let b = UInt8(rest.prefix(2),radix:16) else { throw OperationError.message("无效的十六进制数。") }
            bytes.append(b)
            rest = rest.dropFirst(2)
        }
        return bytes
    }
    // Search using a separate read handle so the table can scroll while a search runs.
    public static func search(_ file:URL, for needle:Data, start:UInt64) throws -> UInt64? {
        guard !needle.isEmpty, needle.count <= 4096 else { return nil }
        let reader = try FileHandle(forReadingFrom:file)
        defer { try? reader.close() }
        let end = try reader.seekToEnd()
        guard UInt64(needle.count) <= end else { return nil }
        let first = min(end,start)
        for (begin,limit) in [(first,end),(UInt64(0),min(end,first+UInt64(needle.count)-1))] where begin < limit {
            try reader.seek(toOffset:begin)
            var pos = begin
            var data = Data()
            while pos < limit {
                try Task.checkCancellation()
                guard let page = try reader.read(upToCount:Int(min(limit-pos,UInt64(chunk)))), !page.isEmpty else { break }
                let base = pos - UInt64(data.count)
                data.append(page)
                if let match = data.range(of:needle) { return base+UInt64(match.lowerBound-data.startIndex) }
                pos += UInt64(page.count)
                data = Data(data.suffix(needle.count-1))
            }
        }
        return nil
    }
}
