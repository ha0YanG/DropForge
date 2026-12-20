import Foundation
import ForgeCore
import Synchronization

struct WorkerEvent: Decodable, Sendable {
    let type, taskId: String
    let percent: Double?
    let message, requestId, inputType, title: String?
    let retry: Bool?
}

/// One channel per job. Only the reader thread owns the process and its pipes.
final class PluginRunner: Sendable {
    private struct State {
        var cancelled = false
        var response: String?
        var publishing = false
    }
    private let state = Mutex(State())
    let transfers = PluginTransfers()
    @discardableResult func cancel() -> Bool {
        transfers.block()
        return state.withLock {
            guard !$0.publishing else { return false }
            $0.cancelled = true
            return true
        }
    }
    func answer(_ value:String) { state.withLock { $0.response = value } }
    private var cancelled: Bool { state.withLock { $0.cancelled } }

    func run(_ job:Request, external:InstalledPlugin?, timeout:Int, behavior:String,
             approve:PluginTransfers.Approval = { _,_ in false },
             notify:@escaping @Sendable (WorkerEvent)->Void) -> Reply {
        let fm = FileManager.default
        let destination = URL(fileURLWithPath:job.outputDir,isDirectory:true)
        let stage = destination.appendingPathComponent(".DropForge-"+job.taskId,isDirectory:true)
        let output = stage.appendingPathComponent("out",isDirectory:true)
        var published = [URL]()
        do {
            try fm.createDirectory(at:stage,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            defer { try? fm.removeItem(at:stage) }
            try fm.createDirectory(at:output,withIntermediateDirectories:false)
            let executable:URL
            let snapshot = stage.appendingPathComponent("Plugin.dropplugin")
            if let external {
                guard try destination.resourceValues(forKeys:[.volumeIsLocalKey]).volumeIsLocal == true else {
                    throw OperationError.message("外部插件需要本地输出目录。")
                }
                guard try InstalledPlugin(folder:external.folder).fingerprint == external.fingerprint else {
                    throw OperationError.message("插件内容已变更，请刷新后重新确认信任。")
                }
                try fm.copyItem(at:external.folder,to:snapshot)
                guard try InstalledPlugin(folder:snapshot).fingerprint == external.fingerprint else {
                    throw OperationError.message("插件内容已变更。")
                }
                executable = snapshot.appendingPathComponent(external.plugin.entry)
            } else {
                executable = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/ForgeWorker")
            }
            var request = job
            request.outputDir = output.path
            if let external {
                guard !cancelled else { throw CancellationError() }
                request.networkFiles = try transfers.prepare(plugin:external,job:request,stage:stage,timeout:timeout,approve:approve)
            }
            let reply = try exchange(request, executable:executable, bundle:external == nil ? nil : snapshot, timeout:timeout, notify:notify)
            if reply.status == "error" && external != nil {
                return Reply(job.taskId,urls:[],code:"PLUGIN",message:reply.errorMessage ?? "插件处理失败。")
            }
            let urls = try OutputCheck.validate(reply.outputs,in:output,external:external != nil)
            guard !urls.isEmpty || behavior == "silent_toast" || reply.status == "error" else {
                throw OperationError.message("插件未生成文件。")
            }
            guard state.withLock({ value in value.publishing = true; return !value.cancelled }) else { throw CancellationError() }
            guard job.actionId != "extract" || urls.count <= job.inputs.count else {
                throw OperationError.message("解压结果数量异常。")
            }
            for (index,url) in urls.enumerated() {
                let folder = job.actionId == "extract" ? URL(fileURLWithPath:job.inputs[index]).deletingLastPathComponent() : destination
                let target: URL
                do { target = try Files.publish(url,to:folder,name:url.lastPathComponent) }
                catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == EXDEV {
                    target = try Files.stage(in:folder,name:url.lastPathComponent) { try fm.copyItem(at:url,to:$0) }
                }
                published.append(URL(fileURLWithPath:target.path,isDirectory:url.hasDirectoryPath))
            }
            return Reply(job.taskId,urls:published,code:reply.status == "ok" ? nil : (reply.errorCode ?? "PROCESS"),
                         message:reply.errorMessage,note:reply.note)
        } catch {
            return Reply(job.taskId,urls:published,code:cancelled ? "CANCEL" : "HOST",
                         message:cancelled ? "已取消" : error.localizedDescription)
        }
    }

    private func exchange(_ job:Request, executable:URL, bundle:URL?, timeout:Int,
                          approve:PluginTransfers.Approval = { _,_ in false },
             notify:@escaping @Sendable (WorkerEvent)->Void) throws -> Reply {
        let invalid = OperationError.message("插件通信中断或消息格式错误。")
        let process = Process(), input = Pipe(), output = Pipe()
        process.currentDirectoryURL = executable.deletingLastPathComponent()
        if let bundle {
            process.executableURL = OfflinePlugin.launcher
            process.arguments = try OfflinePlugin.arguments(for:job,bundle:bundle,entry:executable)
            process.environment = ["PATH":"/usr/bin:/bin:/usr/sbin:/sbin","LANG":"en_US.UTF-8"]
        } else {
            process.executableURL = executable
            process.arguments = ["--stream"]
        }
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        var pending = try JSONEncoder().encode(job)
        pending.append(10)
        if cancelled { throw CancellationError() }
        do { try process.run() }
        catch {
            if bundle != nil { throw OperationError.message("离线插件启动失败，请检查系统支持或减少输入文件数量。") }
            throw error
        }
        let writer = input.fileHandleForWriting, reader = output.fileHandleForReading
        let fd = writer.fileDescriptor, readFD = reader.fileDescriptor
        _ = fcntl(fd,F_SETFL,O_NONBLOCK)
        _ = fcntl(fd,F_SETNOSIGPIPE,1)
        func write(_ data:Data) -> Int {
            data.withUnsafeBytes { Darwin.write(fd,$0.baseAddress,$0.count) }
        }
        var ended = false, writerClosed = false
        var requestID:String?
        func answer(_ value:String, cancelled:Bool) throws -> Data {
            let object:[String:Any] = ["type":"provide_input","taskId":job.taskId,"requestId":requestID ?? "",
                                       "value":value,"cancelled":cancelled]
            return try JSONSerialization.data(withJSONObject:object) + Data([10])
        }
        defer {
            if !ended && process.isRunning {
                if !writerClosed {
                    if requestID != nil, let data = try? answer("",cancelled:true) { _ = write(data) }
                    _ = write(Data(("{\"type\":\"cancel\",\"taskId\":\""+job.taskId+"\"}\n").utf8))
                }
                let pid = process.processIdentifier
                let target = getpgid(pid) == pid ? -pid : pid
                kill(target,SIGTERM)
                let limit = ContinuousClock.now + .seconds(2)
                while process.isRunning && ContinuousClock.now < limit { usleep(20000) }
                if process.isRunning { kill(target,SIGKILL) }
            }
            try? writer.close()
            try? reader.close()
            process.waitUntilExit()
        }
        let deadline = ContinuousClock.now + .seconds(timeout)
        var buffer = Data(), chunk = [UInt8](repeating:0,count:65536)
        var result:Reply?
        var eof = false
        let decoder = JSONDecoder()
        var lastProgress:ContinuousClock.Instant?
        while !eof || process.isRunning {
            if cancelled { throw CancellationError() }
            if ContinuousClock.now >= deadline { throw OperationError.message("任务超过 \(timeout) 秒，已停止。") }
            if requestID != nil, let value = state.withLock({ s in defer { s.response = nil }; return s.response }) {
                pending.append(try answer(value,cancelled:false))
                requestID = nil
            }
            if !pending.isEmpty {
                let n = write(pending)
                if n > 0 { pending.removeFirst(n) }
                else if errno != EAGAIN && errno != EINTR { throw invalid }
            }
            if eof { usleep(10000); continue }
            var item = pollfd(fd:readFD,events:Int16(POLLIN),revents:0)
            guard poll(&item,1,pending.isEmpty ? 100 : 5) > 0 else { continue }
            let size = Darwin.read(readFD,&chunk,chunk.count)
            if size == 0 { eof = true; continue }
            if size < 0 { if errno == EINTR { continue }; throw invalid }
            buffer.append(contentsOf:chunk.prefix(size))
            while let end = buffer.firstIndex(of:10) {
                let line = buffer.prefix(upTo:end)
                buffer.removeFirst(line.count+1)
                guard result == nil, let event = try? decoder.decode(WorkerEvent.self,from:line),
                      event.taskId == job.taskId else { throw invalid }
                switch event.type {
                case "progress":
                    guard event.percent.map({ (0...100).contains($0) }) ?? true else { throw invalid }
                    // Never enqueue thousands of main-thread redraws for a large batch.
                    let now = ContinuousClock.now
                    if lastProgress.map({ now - $0 >= .milliseconds(80) }) ?? true || event.percent == 100 {
                        notify(event)
                        lastProgress = now
                    }
                case "request_input":
                    guard requestID == nil, let id = event.requestId, !id.isEmpty, event.inputType == "password" else { throw invalid }
                    requestID = id
                    notify(event)
                case "result":
                    let reply = try decoder.decode(Reply.self,from:line)
                    guard ["ok","error"].contains(reply.status) else { throw invalid }
                    result = reply
                    writerClosed = true
                    try? writer.close()
                default: throw invalid
                }
            }
            if buffer.count > 4*1024*1024 { throw invalid }
        }
        ended = true
        if bundle != nil && process.terminationStatus != 0 && result == nil {
            throw OperationError.message("外部插件运行失败，请检查离线沙盒、输入数量和本地依赖。")
        }
        guard process.terminationStatus == 0, let result, buffer.isEmpty else { throw invalid }
        return result
    }
}
