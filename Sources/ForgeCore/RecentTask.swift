import Foundation
import Darwin

/// A path and the identity captured at completion. Never follow a moved item
/// or treat an unrelated replacement at the same path as the original result.
public struct RecentFile: Codable, Hashable, Sendable {
    public let url: URL
    private let inode: UInt64?
    private let created: Int?
    private let nanoseconds: Int?

    public init(_ url: URL) {
        self.url = url
        var info = stat()
        let found = lstat(url.path, &info) == 0
        inode = found ? UInt64(info.st_ino) : nil
        created = found ? info.st_birthtimespec.tv_sec : nil
        nanoseconds = found ? info.st_birthtimespec.tv_nsec : nil
    }

    public var available: Bool { inode != nil && self == RecentFile(url) }
}

public struct RecentTask: Codable, Sendable {
    // Keep the 0.4.3 keys. Absent outputs identifies a legacy record.
    public let name: String
    public let date: Date
    public let success: Bool
    public let cancelled: Bool?
    public var outputs: [RecentFile]?
    public let temporary: Bool?

    public init(title: String, inputs: [URL], outputs: [URL], success: Bool = true,
                cancelled: Bool = false, temporary: Bool = false, date: Date = Date()) {
        let suffix = inputs.count == 1 ? inputs[0].lastPathComponent : "\(inputs.count) 个文件"
        name = title + " · " + suffix
        self.date = date
        self.success = success
        self.cancelled = cancelled
        self.temporary = temporary
        self.outputs = outputs.map(RecentFile.init)
    }

    public func elapsed(at now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        switch seconds {
        case ..<300: return "刚刚"
        case ..<3600: return "\(Int(seconds / 60))分钟前"
        case ..<86400: return "\(Int(seconds / 3600))小时"
        case ..<604800: return "\(Int(seconds / 86400))天前"
        default: return "很久以前"
        }
    }

    public var emptyMessage: String {
        if outputs == nil { return "旧版记录未保存结果路径，无法定位文件。" }
        if cancelled == true { return "任务已取消，没有可查看的结果。" }
        if !success { return "任务未完成，没有可查看的结果。" }
        return "此操作没有生成结果文件。"
    }
}
