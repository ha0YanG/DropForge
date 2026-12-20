import Foundation
import Testing
import Synchronization
@testable import ForgeCore

private final class MockEndpoint: URLProtocol, @unchecked Sendable {
    static let calls = Mutex([String]())
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request:URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        Self.calls.withLock { $0.append((request.httpMethod ?? "")+" "+url.absoluteString) }
        if url.path == "/wait" { return }
        let status = url.path == "/redirect" ? 302 : 200
        let response = HTTPURLResponse(url:url,statusCode:status,httpVersion:"HTTP/1.1",headerFields:nil)!
        client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:Data("abc".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private struct NetworkFixture {
    let root:URL
    let resource = #"{"purpose":"resource","id":"dict","name":"字典","reason":"解压需要","url":"https://resources.example.org/dict","sha256":"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"}"#
    let service = #"{"purpose":"service","id":"wav","name":"转码服务","reason":"MP3 转 WAV","url":"https://convert.example.org/wav"}"#
    let fm = FileManager.default
    init() throws {
        root = URL(fileURLWithPath:#filePath).deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
    }
    func manifest(_ requests:String, network:Bool=true) throws -> InstalledPlugin {
        let folder = root.appendingPathComponent(UUID().uuidString+".dropplugin")
        try fm.createDirectory(at:folder,withIntermediateDirectories:false)
        let json = """
        {"id":"mock","version":"1","name":"mock","entry":"run","runtime":"cli","schemaVersion":"1.1","network":\(network),
        "actions":[{"title":"Test","id":"route","operation":"convert","match":{},"category":"specialized","outputBehavior":"shelf_bubble","networkRequests":[\(requests)]}]}
        """
        try Data(json.utf8).write(to:folder.appendingPathComponent("manifest.json"))
        let run = folder.appendingPathComponent("run")
        try Data().write(to:run)
        try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:run.path)
        return try InstalledPlugin(folder:folder)
    }
    func client() -> PluginTransfers {
        PluginTransfers(cache:root.appendingPathComponent("cache"),protocols:[MockEndpoint.self])
    }
    @discardableResult func run(_ plugin:InstalledPlugin, _ client:PluginTransfers,
                                approval:PluginTransfers.Approval) throws -> [String:[String]] {
        let stage = root.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:stage,withIntermediateDirectories:true)
        let input = stage.appendingPathComponent("中文 A.mp3")
        try Data("fixture".utf8).write(to:input)
        let job = Request(action:"route",inputs:[input],directory:stage,params:[:])
        return try client.prepare(plugin:plugin,job:job,stage:stage,timeout:5,approve:approval) ?? [:]
    }
}

@Suite(.serialized) struct NetworkPolicyTests {
    @Test func rejectInvalidDeclarations() throws {
        let f = try NetworkFixture()
        defer { try? f.fm.removeItem(at:f.root) }
        for bad in ["", f.resource+","+f.resource, f.service+","+f.service.replacingOccurrences(of:"\"wav\"",with:"\"other\""),
                    f.service.replacingOccurrences(of:"service",with:"analytics"),
                    f.service.replacingOccurrences(of:"https:",with:"http:"),
                    f.service.replacingOccurrences(of:".org/wav",with:".org/wav?q=a"),
                    f.service.replacingOccurrences(of:"convert.",with:"user@convert."),
                    f.resource.replacingOccurrences(of:"ba78",with:"oops")] {
            #expect(throws:OperationError.self) { try f.manifest(bad) }
        }
        #expect(throws:OperationError.self) { try f.manifest(f.service, network:false) }
    }

    @Test func separateConsentCacheAndRevoke() throws {
        let f = try NetworkFixture()
        defer { try? f.fm.removeItem(at:f.root) }
        MockEndpoint.calls.withLock { $0.removeAll() }
        let plugin = try f.manifest(f.service+","+f.resource)
        let prompts = Mutex([String]())
        let yes:PluginTransfers.Approval = { item, paths in
            prompts.withLock { $0.append(item.id+"-"+String(paths.count)) }
            return true
        }
        let deny:PluginTransfers.Approval = { _,_ in false }
        #expect(throws:OperationError.self) { try f.run(plugin,f.client(),approval:deny) }
        let blocked = f.client()
        blocked.block()
        #expect(throws:OperationError.self) { try f.run(plugin,blocked,approval:yes) }
        #expect(prompts.withLock { $0.isEmpty })
        #expect(MockEndpoint.calls.withLock { $0.isEmpty })
        #expect(throws:OperationError.self) { try f.run(plugin,f.client()) { item,_ in item.id == "dict" } }
        #expect(MockEndpoint.calls.withLock { $0 } == ["GET https://resources.example.org/dict"])
        let local = try f.manifest(f.resource)
        let cache = try f.run(local,blocked,approval:deny)
        #expect(try Data(contentsOf:URL(fileURLWithPath:cache["dict"]![0])) == Data("abc".utf8))
        for _ in 0..<2 {
            let result = try f.run(plugin,f.client(),approval:yes)
            #expect(try Data(contentsOf:URL(fileURLWithPath:result["wav"]![0])) == Data("abc".utf8))
        }
        #expect(prompts.withLock { $0 } == ["wav-1","wav-1"])
        #expect(MockEndpoint.calls.withLock { $0 } == ["GET https://resources.example.org/dict","POST https://convert.example.org/wav","POST https://convert.example.org/wav"])
        let bad = try f.manifest(f.resource.replacingOccurrences(of:"ba78",with:"aaaa"))
        #expect(throws:OperationError.self) { try f.run(bad,f.client(),approval:yes) }
        let redirect = try f.manifest(f.service.replacingOccurrences(of:"org/wav",with:"org/redirect"))
        #expect(throws:OperationError.self) { try f.run(redirect,f.client(),approval:yes) }
        let waiting = try f.manifest(f.service.replacingOccurrences(of:"org/wav",with:"org/wait"))
        let active = f.client()
        DispatchQueue.global().asyncAfter(deadline:.now()+0.2) { active.block() }
        let start = Date()
        #expect(throws:OperationError.self) { try f.run(waiting,active,approval:yes) }
        #expect(Date().timeIntervalSince(start) < 3)
    }
}
