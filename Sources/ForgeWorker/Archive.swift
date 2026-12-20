import Foundation
import ForgeCore

private func seven(_ args: [String], password: String? = nil, job:Request? = nil) throws -> String {
    let secret = password ?? ""
    guard secret.utf8.count <= 1024, !secret.contains("\n"), !secret.contains("\r") else {
        throw Failure.message("密码过长或含换行。")
    }
    var flags = args
    if streaming && job != nil { flags.insert("-bsp1",at:1) }
    let (code, output) = try run(base.appendingPathComponent("7zz"), flags,input: secret+"\n",archiveProgress:job)
    if code != 0 {
        if output.localizedCaseInsensitiveContains("wrong password") ||
            output.localizedCaseInsensitiveContains("enter password") { throw PasswordNeeded() }
        throw Failure.message("压缩包损坏、格式不受支持，或目标位置不可写。")
    }
    return output
}

func pack(_ files: [URL], _ folder: URL, _ job:Request) throws -> URL {
    guard Set(files.map { $0.lastPathComponent.precomposedStringWithCanonicalMapping.lowercased() }).count == files.count else {
        throw Failure.message("所选文件有重名，请先改名。")
    }
    let stem = files.count == 1 ? files[0].deletingPathExtension().lastPathComponent : "归档"
    return try Files.stage(in: folder,name:stem+".7z") { partial in
        _ = try seven(["a","-t7z","-sae","-mx=5","-mmt=2","-spd","-bso0","--",partial.path] + files.map(\.path),job:job)
    }
}

private func unpack(_ file:URL, into destination:URL, password:String?,_ job:Request?) throws {
    let list = try seven(["l","-ba","-slt","-sccUTF-8","--",file.path],password: password)
    var total: UInt64 = 0
    var count = 0
    for line in list.components(separatedBy:"\n") {
        let pair = line.components(separatedBy:" = ")
        guard pair.count > 1 else { continue }
        let value = pair.dropFirst().joined(separator:" = ")
        switch pair[0] {
        case "Path":
            let path = value.replacingOccurrences(of:"\\",with:"/")
            guard !path.hasPrefix("/"), !path.split(separator:"/").contains(".."),
                  !path.contains(":") else { throw Failure.message("包内包含不安全的路径，已停止解压。") }
            count += 1
        case "Size":
            let n = UInt64(value) ?? 0
            guard n <= 8_589_934_592, total + n <= 8_589_934_592 else {
                throw Failure.message("预计解压内容超过 8 GiB，已停止。")
            }
            total += n
        case "Symbolic Link","Hard Link","Link","Reparse Point":
            if !value.isEmpty && value != "-" { throw Failure.message("暂不解压包含链接的归档。") }
        case "Attributes","Mode":
            if let mode = value.split(separator:" ").last, mode.count >= 10, "lbcps".contains(mode.first ?? "-") {
                throw Failure.message("暂不解压包含链接或特殊文件的归档。")
            }
        case "Encrypted": if value == "+" && password == nil { throw PasswordNeeded() }
        default: break
        }
    }
    guard count > 0, count <= 20_000 else { throw Failure.message("归档为空或条目超过 20,000 个。") }
    try fm.createDirectory(at:destination,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
    _ = try seven(["x","-y","-aou","-snl-","-snh-","-bso0","-o"+destination.path,"--",file.path],password:password,job:job)
    var failed = false
    guard let contents = fm.enumerator(at:destination,includingPropertiesForKeys:[.isSymbolicLinkKey,.isDirectoryKey,.isRegularFileKey],
        options:[],errorHandler:{ _,_ in failed = true; return false }) else { throw Failure.message("无法检查解压结果。") }
    for case let item as URL in contents {
        let info = try item.resourceValues(forKeys:[.isSymbolicLinkKey,.isRegularFileKey,.isDirectoryKey])
        guard info.isSymbolicLink != true, info.isDirectory == true || info.isRegularFile == true else {
            throw Failure.message("检测到链接或特殊文件，已停止。")
        }
    }
    if failed { throw Failure.message("无法检查部分解压内容。") }
}

func extract(_ file:URL,_ folder:URL,_ password:String?,_ job:Request?) throws -> URL {
    let stem = file.deletingPathExtension().lastPathComponent
    let name = stem.lowercased().hasSuffix(".tar") ? String(stem.dropLast(4)) : stem
    guard !name.isEmpty, name != ".", name != ".." else { throw Failure.message("请先重命名压缩包。") }
    let result = try Files.stage(in: folder,name:name) { dest in
        if stem.lowercased().hasSuffix(".tar") || ["tgz","tbz","tbz2","txz"].contains(file.pathExtension.lowercased()) {
            let outer = dest.deletingLastPathComponent().appendingPathComponent("outer")
            try unpack(file,into:outer,password:password,nil)
            let items = try fm.contentsOfDirectory(at:outer,includingPropertiesForKeys:nil)
            guard items.count == 1 else { throw Failure.message("复合归档内容异常。") }
            try unpack(items[0],into:dest,password:password,job)
        } else { try unpack(file,into:dest,password:password,job) }
    }
    return URL(fileURLWithPath:result.path,isDirectory:true)
}
