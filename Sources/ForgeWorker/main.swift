import Foundation
import ForgeCore

let streaming = CommandLine.arguments.contains("--stream")
func send(_ object:[String:Any]) throws {
    let data = try JSONSerialization.data(withJSONObject:object)
    try FileHandle.standardOutput.write(contentsOf:data + Data([10]))
}

func progress(_ job:Request, _ count:Int, _ total:Int, _ message:String) throws {
    if streaming {
        try send(["type":"progress","taskId":job.taskId,"percent":100*count/total,"message":message])
    }
}

func unlock(_ job:Request,_ file:URL,_ folder:URL) throws -> URL {
    var password = job.params["password"]
    while true {
        do { return try extract(file,folder,password,job.inputs.count == 1 ? job : nil) }
        catch is PasswordNeeded where streaming {
            let id = UUID().uuidString
            try send(["type":"request_input","inputType":"password","taskId":job.taskId,
                      "requestId":id,"title":"压缩包密码","message":file.lastPathComponent,"retry":password != nil])
            guard let line = readLine(), let response = try JSONSerialization.jsonObject(with:Data(line.utf8)) as? [String:Any],
                  response["taskId"] as? String == job.taskId, response["type"] as? String == "provide_input",
                  response["requestId"] as? String == id, response["cancelled"] as? Bool == false,
                  let value = response["value"] as? String else { throw CancellationError() }
            password = value
        }
    }
}

typealias Failure = OperationError
struct PasswordNeeded: Error {}

func run(_ tool: URL, _ args: [String], cwd: URL? = nil, input: String = "", archiveProgress: Request? = nil) throws -> (Int32,String) {
    let p = Process()
    p.executableURL = tool
    p.arguments = args
    p.currentDirectoryURL = cwd
    p.environment = ["LANG":"en_US.UTF-8","PATH":"/usr/bin:/bin","COPYFILE_DISABLE":"1"]
    let pipe = Pipe(), stdin = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    p.standardInput = stdin
    let forwarding = try startChild(p,forwardTermination:streaming)
    defer {
        if let forwarding { forwarding.cancel(); signal(SIGTERM,SIG_DFL) }
    }
    if !input.isEmpty { try stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8)) }
    try? stdin.fileHandleForWriting.close()
    var data = Data()
    var digits = 0, previous = -1
    while true {
        let chunk = pipe.fileHandleForReading.availableData
        if chunk.isEmpty { break }
        if data.count + chunk.count > 24*1024*1024 {
            p.terminate()
            pipe.fileHandleForReading.closeFile()
            p.waitUntilExit()
            throw Failure.message("工具输出过大，请减少文件数量。")
        }
        if let job = archiveProgress, streaming {
            for byte in chunk {
                if (48...57).contains(byte) { digits = min(101,digits*10+Int(byte-48)); continue }
                if byte == 37, digits > previous && digits <= 100 {
                    previous = digits
                    try progress(job,digits,100,job.actionId == "pack7" ? "正在压缩" : "正在解压")
                }
                digits = 0
            }
        }
        data.append(chunk)
    }
    p.waitUntilExit()
    return (p.terminationStatus,String(decoding: data, as: UTF8.self))
}

@MainActor func runTask(_ job: Request) -> Reply {
    let files = job.inputs.map { URL(fileURLWithPath: $0) }
    let folder = URL(fileURLWithPath: job.outputDir, isDirectory: true)
    var completed = [URL]()
    var notes = Set<String>()
    do {
        try Files.validate(files)
        let actions = try Plugin.load(from: resources.appendingPathComponent("Plugins")).flatMap(\.actions)
        guard job.type == "execute", job.conflictPolicy == "auto_number",
              ["tar","desktop"].contains(job.actionId) || actions.contains(where: { $0.id == job.actionId && $0.match.accepts(files) }) else {
            throw Failure.message("所选文件与操作不匹配。")
        }
        switch job.actionId {
        case "tar": completed = [try Files.archive(files,desktop:folder,destination:folder,worker:streaming)]
        case "merge_pdf": completed = [try mergePDF(files, folder, job)]
        case "split_pdf": try splitPDF(files[0], folder, job.params["page_split"] ?? "", &completed, job)
        case "pack7": completed = [try pack(files, folder, job)]
        default:
            for (index,file) in files.enumerated() {
                if files.count > 1 { try progress(job,index,files.count,"第 \(index+1) / \(files.count) 个 · "+file.lastPathComponent) }
                let output = try autoreleasepool { () throws -> URL in
                    switch job.actionId {
                    case "desktop": return try Files.copy(file,to:folder)
                    case "long_pdf": return try longImage(file, folder, files.count == 1 ? job : nil)
                    case "slides_pdf": return try slides(file, folder, files.count == 1 ? job : nil)
                    case "word_pdf","word_long","word_md","md_pdf","md_txt","md_docx":
                        return try convertDocument(file, folder, job.actionId, &notes, useOffice: job.params["useOffice"] == "true")
                    case "extract", "extract_to", "extract_to_temp":
                        let destination = !streaming && job.actionId == "extract" ? file.deletingLastPathComponent() : folder
                        return try unlock(job,file,destination)
                    default: return try convertImage(file, folder, job.actionId)
                    }
                }
                completed.append(output)
            }
        }
        try progress(job,1,1,"正在保存")
        return Reply(job.taskId, urls: completed, note: notes.isEmpty ? nil : notes.sorted().joined(separator:" "))
    } catch is PasswordNeeded {
        return Reply(job.taskId, urls: completed, code: "PASSWORD", message: "压缩包需要密码或密码有误。")
    } catch {
        return Reply(job.taskId, urls: completed, code: "PROCESS", message: error.localizedDescription)
    }
}

signal(SIGPIPE, SIG_IGN)
if let line = readLine(), let job = try? JSONDecoder().decode(Request.self, from: Data(line.utf8)),
   let encoded = try? JSONEncoder().encode(runTask(job)) {
    print(String(decoding: encoded, as: UTF8.self))
} else { exit(1) }
