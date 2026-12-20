import Foundation
import CryptoKit
import Synchronization

/// Each job starts with no grants. Only this host-side code can use a network session.
public final class PluginTransfers: Sendable {
    public typealias Approval = @Sendable (NetworkRequest, [String]) throws -> Bool
    private struct State {
        var blocked = false
        var current: URLSessionTask?
    }
    private let state = Mutex(State())
    private let cache: URL
    private let protocols: [AnyClass]?
    private static let disabled = OperationError.message("插件联网已关闭。可在偏好设置中允许插件申请联网。")
    public init() {
        cache = URL.applicationSupportDirectory.appendingPathComponent("DropForge/PluginResources")
        protocols = nil
    }
    // Tests use an in-memory URLProtocol, with no connection to an external service.
    init(cache:URL, protocols:[AnyClass]) {
        self.cache = cache
        self.protocols = protocols
    }

    public func block() {
        let active = state.withLock { value in
            value.blocked = true
            return value.current
        }
        active?.cancel()
    }

    private func checkEnabled() throws {
        if state.withLock({ $0.blocked }) { throw Self.disabled }
    }

    private func digest(_ file:URL) throws -> String {
        let handle = try FileHandle(forReadingFrom:file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount:262144), !chunk.isEmpty { hash.update(data:chunk) }
        return hash.finalize().map { String(format:"%02x",$0) }.joined()
    }

    public func prepare(plugin:InstalledPlugin, job:Request, stage:URL, timeout:Int,
                        approve:Approval) throws -> [String:[String]]? {
        guard let action = plugin.plugin.actions.first(where: { $0.id == job.actionId }) else {
            throw OperationError.message("插件动作和任务不匹配。")
        }
        let requests = action.networkRequests ?? []
        guard !requests.isEmpty else { return nil }
        let fm = FileManager.default
        let incoming = stage.appendingPathComponent("incoming")
        try fm.createDirectory(at:incoming,withIntermediateDirectories:false)
        var files = [String:[String]]()
        // Complete dependencies before any file leaves this Mac.
        for item in requests.filter({ $0.purpose == .resource }) {
            guard let hash = item.sha256 else { throw OperationError.message("资源缺少校验值。") }
            let key = SHA256.hash(data:Data((plugin.id+"\0"+item.url+"\0"+hash).utf8))
                .map { String(format:"%02x",$0) }.joined()
            let cached = cache.appendingPathComponent(key)
            let copy = incoming.appendingPathComponent(item.id)
            if (try? fm.attributesOfItem(atPath:cached.path)[.type] as? FileAttributeType) == .typeRegular {
                try fm.copyItem(at:cached,to:copy)
                if try digest(copy) != hash { try fm.removeItem(at:copy) }
            }
            if !fm.fileExists(atPath:copy.path) {
                try checkEnabled()
                guard try approve(item,[]) else { throw OperationError.message("未允许下载运行资源，任务已停止。") }
                try transfer(item, source:nil, destination:copy, timeout:timeout)
                guard try digest(copy) == hash else { throw OperationError.message("下载的资源校验失败，已丢弃。") }
                try fm.createDirectory(at:cache,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                let temporary = cache.appendingPathComponent(UUID().uuidString)
                try fm.copyItem(at:copy,to:temporary)
                guard rename(temporary.path,cached.path) == 0 else {
                    try? fm.removeItem(at:temporary)
                    throw OperationError.message("无法保存离线资源。")
                }
            }
            files[item.id] = [copy.path]
        }
        for item in requests.filter({ $0.purpose == .service }) {
            try checkEnabled()
            // Freeze exactly the selected local files before displaying the consent dialog.
            var inputs = [URL]()
            for (i,path) in job.inputs.enumerated() {
                let source = URL(fileURLWithPath:path)
                let copy = stage.appendingPathComponent("upload-\(i)")
                guard try source.resourceValues(forKeys:[.volumeIsLocalKey]).volumeIsLocal == true,
                      try fm.attributesOfItem(atPath:path)[.type] as? FileAttributeType == .typeRegular else {
                    throw OperationError.message("只能发送选中的本地普通文件。")
                }
                try fm.copyItem(at:source,to:copy)
                guard try fm.attributesOfItem(atPath:copy.path)[.type] as? FileAttributeType == .typeRegular else {
                    throw OperationError.message("输入已变更。")
                }
                inputs.append(copy)
            }
            try checkEnabled()
            guard try approve(item,job.inputs) else { throw OperationError.message("未允许发送文件，任务已停止。") }
            for (i,source) in inputs.enumerated() {
                let file = incoming.appendingPathComponent("\(item.id).\(i)")
                try transfer(item,source:source,destination:file,timeout:timeout)
                files[item.id,default:[]].append(file.path)
            }
        }
        return files
    }

    private func transfer(_ item:NetworkRequest, source:URL?, destination:URL, timeout:Int) throws {
        try checkEnabled()
        guard let url = URL(string:item.url), (source != nil) == (item.purpose == .service) else {
            throw OperationError.message("联网声明无效。")
        }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForResource = TimeInterval(timeout)
        if let protocols { config.protocolClasses = protocols }
        let receiver = try Receiver(file:destination)
        let session = URLSession(configuration:config,delegate:receiver,delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url:url)
        let task: URLSessionTask
        if let source {
            request.httpMethod = "POST"
            request.setValue("application/octet-stream",forHTTPHeaderField:"Content-Type")
            task = session.uploadTask(with:request,fromFile:source)
        } else {
            request.httpMethod = "GET"
            task = session.dataTask(with:request)
        }
        try state.withLock { value in
            guard !value.blocked else { throw Self.disabled }
            value.current = task
            task.resume()
        }
        defer { state.withLock { $0.current = nil } }
        receiver.done.wait()
        try checkEnabled()
        if let failure = receiver.failure { throw failure }
    }
}

// URLSession delivers callbacks serially. The reader waits for done before accessing failure.
private final class Receiver: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let done = DispatchSemaphore(value:0)
    private let sink: FileHandle
    private var bytes = 0
    private let limit = 1024*1024*1024
    private(set) var failure: Error?
    init(file:URL) throws {
        try Data().write(to:file,options:.withoutOverwriting)
        sink = try FileHandle(forWritingTo:file)
    }
    func urlSession(_ session:URLSession, task:URLSessionTask, willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest, completionHandler:@escaping @Sendable (URLRequest?) -> Void) {
        failure = OperationError.message("已拒绝重定向，请核对插件声明的地址。")
        completionHandler(nil)
    }
    func urlSession(_ session:URLSession, dataTask:URLSessionDataTask, didReceive data:Data) {
        guard failure == nil else { return }
        bytes += data.count
        do {
            guard bytes <= limit else { throw OperationError.message("联网返回的单个文件超过 1 GiB。") }
            try sink.write(contentsOf:data)
        } catch { failure = error; dataTask.cancel() }
    }
    func urlSession(_ session:URLSession, task:URLSessionTask, didCompleteWithError error:Error?) {
        defer { done.signal() }
        do { try sink.close() } catch { failure = error }
        guard failure == nil else { return }
        guard error == nil, let response = task.response as? HTTPURLResponse,
              (200..<300).contains(response.statusCode), bytes > 0 else {
            failure = OperationError.message("联网请求未成功，请检查服务地址、连接及返回的文件。")
            return
        }
    }
}
