import Foundation
import Darwin

/// Only uniquely named direct children created for this process are removed.
public final class PreviewSession {
    public let directory: URL
    public static var root: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("DropForge-ArchivePreview",isDirectory:true)
    }
    public init(in parent:URL = PreviewSession.root) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath:parent.path) {
            try fm.createDirectory(at:parent,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        }
        let attrs = try fm.attributesOfItem(atPath:parent.path)
        guard attrs[.type] as? FileAttributeType == .typeDirectory,
              (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() else {
            throw OperationError.message("临时目录不可用。")
        }
        directory = parent.appendingPathComponent("\(getpid())-"+UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:directory,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
    }

    public func clear() {
        try? FileManager.default.removeItem(at:directory)
    }
    deinit { clear() }

    public static func reap(in parent:URL = root) {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath:parent.path),
              attrs[.type] as? FileAttributeType == .typeDirectory,
              (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              let folders = try? fm.contentsOfDirectory(at:parent,includingPropertiesForKeys:nil) else { return }
        for child in folders {
            let name = child.lastPathComponent.split(separator:"-",maxSplits:1)
            guard name.count == 2, UUID(uuidString:String(name[1])) != nil,
                  let pid = pid_t(name[0]), pid > 0, kill(pid,0) != 0, errno == ESRCH else { continue }
            try? fm.removeItem(at:child)
        }
    }
}
