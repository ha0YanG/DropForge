import Foundation
import Testing
@testable import ForgeCore

private func fixture(_ body: (URL, URL, URL) throws -> Void) throws {
    let fm = FileManager.default
    let base = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent(".test-" + UUID().uuidString)
    let other = base.appendingPathComponent("other")
    try fm.createDirectory(at: other, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: base) }
    let one = base.appendingPathComponent("-中文 样本.txt")
    let two = other.appendingPathComponent("two.md")
    try Data("first".utf8).write(to: one)
    try Data("second".utf8).write(to: two)
    try body(base, one, two)
}

@Test func suppressUntilRelease() {
    var gate = DragGate()
    gate.update(atTop: true, inside: false)
    #expect(gate.state == .showing)
    gate.update(atTop: false, inside: true)
    #expect(gate.state == .showing)
    gate.update(atTop: false, inside: false)
    gate.update(atTop: true, inside: true)
    #expect(gate.state == .suppressed)
    gate.reset()
    gate.update(atTop: true, inside: false)
    #expect(gate.state == .showing)
}

@Test func pathsAndRouting() throws {
    try fixture { base, a, b in
        #expect(Files.paths([b, a]) == b.path + "\n" + a.path)
        #expect(Files.folder([a], desktop: .desktopDirectory).path == base.path)
        #expect(Files.folder([a,b], desktop: .desktopDirectory) == .desktopDirectory)
    }
}

@Test func copyNeverOverwrites() throws {
    try fixture { base, a, _ in
        let one = try Files.copy(a, to: base)
        try Data("other".utf8).write(to: one)
        let two = try Files.copy(a, to: base)
        #expect(two.lastPathComponent == "-中文 样本 (2).txt")
        #expect(try Data(contentsOf: two) == Data(contentsOf: a))
        #expect(try String(contentsOf: one, encoding: .utf8) == "other")
    }
}

@Test func tarRoundTrip() throws {
    try fixture { base, a, b in
        let out = b.deletingLastPathComponent()
        let tar = try Files.archive([a,b], desktop: out)
        #expect(tar.path == out.appendingPathComponent("归档.tar").path)
        let second = try Files.archive([a,b], desktop: out)
        #expect(second.lastPathComponent == "归档 (1).tar")
        let dest = base.appendingPathComponent("unpacked")
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tool.arguments = ["-xf", tar.path, "-C", dest.path]
        try tool.run()
        tool.waitUntilExit()
        #expect(tool.terminationStatus == 0)
        for file in [a,b] {
            #expect(try Data(contentsOf: file) == Data(contentsOf: dest.appendingPathComponent(file.lastPathComponent)))
        }
    }
}

@Test func invalidInputs() throws {
    try fixture { base, a, _ in
        #expect(throws: OperationError.self) { try Files.archive([a,a], desktop: base) }
        #expect(throws: OperationError.self) { try Files.validate([base]) }
        #expect(throws: OperationError.self) { try Files.validate([]) }
        #expect(throws: OperationError.self) { try Files.validate([base.appendingPathComponent("missing")]) }
    }
}

@Test func concurrentCopyPreservesEveryFile() async throws {
    let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent(".race-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("测试.pdf")
    let payload = Data("unchanged".utf8)
    try payload.write(to: file)
    let copies = try await withThrowingTaskGroup(of: URL.self) { group in
        for _ in 1...12 { group.addTask { try Files.copy(file, to: folder) } }
        var items = Set<URL>()
        for try await item in group { items.insert(item) }
        return items
    }
    #expect(copies.count == 12)
    #expect(!copies.contains(file))
    for item in copies.union([file]) { #expect(try Data(contentsOf: item) == payload) }
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 13)
}

@Test func shippedPluginRouting() throws {
    let root = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let plugins = try Plugin.load(from:root.appendingPathComponent("Plugins"))
    let actions = plugins.flatMap(\.actions)
    func actionsFor(_ names:[String]) -> Set<String> {
        Set(actions.filter { $0.match.accepts(names.map { URL(fileURLWithPath:$0) }) }.map(\.id))
    }
    #expect(plugins.count == 6)
    #expect(actionsFor(["a.doc","b.DOCX"]) == ["pack7","word_pdf","word_long","word_md"])
    #expect(actionsFor(["a.md","b.markdown"]) == ["pack7","md_pdf","md_docx","md_txt"])
    #expect(actionsFor(["a.md","b.docx"]) == ["pack7"])
    #expect(actionsFor(["a.pdf","b.JPG"]) == ["pack7"])
    #expect(actionsFor(["A.PDF"]) == ["pack7","long_pdf","slides_pdf","split_pdf"])
    #expect(actionsFor(["A.pdf","B.pdf"]) == ["pack7","long_pdf","slides_pdf","merge_pdf"])
    #expect(actionsFor(["A.tif","B.png"]) == ["pack7","half","jpeg","tiff","webp","cutout"])
    #expect(actionsFor(["a.7z","b.ZIP"]) == ["pack7","extract","extract_to","extract_to_temp"])
}

@Test func splitValidation() throws {
    #expect(try splitPoints("3， 1, 5",pageCount:6) == [1,3,5])
    for invalid in ["1,1","", "0", "2,", "6", "-1", "3.5"] {
        #expect(throws:OperationError.self) { try splitPoints(invalid,pageCount:6) }
    }
}

@Test func hexBytesAndSearchAcrossChunks() throws {
    try fixture { _, a, _ in
        var data = Data(repeating:0,count:HexReader.chunk-2)
        let tail = Data("中文ABC".utf8)
        data.append(tail)
        try data.write(to:a)
        let reader = try HexReader(a)
        #expect(reader.size == UInt64(data.count))
        #expect(try reader.bytes(row:0) == [UInt8](repeating:0,count:16))
        #expect(try reader.bytes(row:4096) == Array(tail.dropFirst(2)))
        #expect(try reader.bytes(row:4097).isEmpty)
        #expect(try HexReader.search(a,for:tail,start:0) == UInt64(HexReader.chunk-2))
        #expect(try HexReader.search(a,for:tail,start:UInt64(HexReader.chunk)) == UInt64(HexReader.chunk-2))
        #expect(try HexReader.search(a,for:Data("none".utf8),start:2) == nil)
        #expect(try HexReader.offset("0x1F",size:100) == 31)
        #expect(try HexReader.offset("31",size:100) == 31)
        #expect(throws:OperationError.self) { try HexReader.offset("0x64",size:100) }
        #expect(throws:OperationError.self) { try HexReader.pattern("B D F",hex:true) }
        #expect(try HexReader.pattern("50 4B 03 04",hex:true) == Data([80,75,3,4]))
        #expect(try HexReader.pattern("中文ABC",hex:false) == tail)
        #expect(try Data(contentsOf:a) == data)
    }
}

@Test func largeAndEmptyHexFile() throws {
    try fixture { _,a,_ in
        try Data().write(to:a)
        #expect(try HexReader(a).bytes(row:0).isEmpty)
        let f = try FileHandle(forWritingTo:a)
        try f.seek(toOffset:HexReader.warningSize)
        try f.write(contentsOf:Data([0xFA]))
        try f.close()
        let reader = try HexReader(a)
        #expect(reader.size == HexReader.warningSize+1)
        #expect(try reader.bytes(row:Int(HexReader.warningSize/16)) == [0xFA])
    }
}

@Test func temporaryDirectoryLifecycle() throws {
    try fixture { base,a,_ in
        let folder = base.appendingPathComponent("temporary")
        let current = try PreviewSession(in:folder)
        let copy = try Files.copy(a,to:current.directory)
        let stale = folder.appendingPathComponent("2147483647-"+UUID().uuidString)
        let other = folder.appendingPathComponent("unrelated")
        for item in [stale,other] { try FileManager.default.createDirectory(at:item,withIntermediateDirectories:true) }
        PreviewSession.reap(in:folder)
        #expect(!FileManager.default.fileExists(atPath:stale.path))
        #expect(FileManager.default.fileExists(atPath:copy.path))
        #expect(FileManager.default.fileExists(atPath:other.path))
        current.clear()
        #expect(!FileManager.default.fileExists(atPath:current.directory.path))
        #expect(FileManager.default.fileExists(atPath:a.path))
    }
}

@Test func exportTemporaryFolderWithoutOverwrite() throws {
    try fixture { base,a,_ in
        let session = try PreviewSession(in:base.appendingPathComponent("scratch"))
        let nested = session.directory.appendingPathComponent("资料")
        try FileManager.default.createDirectory(at:nested,withIntermediateDirectories:true)
        let file = try Files.copy(a,to:nested)
        let saved = try Files.copyExtracted(nested,to:base)
        let next = try Files.copyExtracted(nested,to:base)
        #expect(next.lastPathComponent == "资料 (1)")
        #expect(throws:OperationError.self) { try Files.copyExtracted(nested,to:nested) }
        session.clear()
        #expect(try Data(contentsOf:saved.appendingPathComponent(file.lastPathComponent)) == Data(contentsOf:a))
    }
}

@Test func trustCoversWholePluginAndRejectsLinks() throws {
    try fixture { base, file, _ in
        let root = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let folder = base.appendingPathComponent("Pack.dropplugin")
        let fm = FileManager.default
        try fm.copyItem(at:root.appendingPathComponent("Examples/ZipPack.dropplugin"),to:folder)
        let initial = try InstalledPlugin(folder:folder)
        #expect(initial.plugin.actions[0].match.accepts([file]))
        let resource = folder.appendingPathComponent("asset")
        try Data("changed".utf8).write(to:resource)
        #expect(try InstalledPlugin(folder:folder).fingerprint != initial.fingerprint)
        try fm.createSymbolicLink(at:folder.appendingPathComponent("alias"),withDestinationURL:file)
        #expect(throws:OperationError.self) { try InstalledPlugin(folder:folder) }
    }
}

@Test func registryDefaultsAndInvalidEntries() throws {
    try fixture { base, file, _ in
        let folder = base.appendingPathComponent("test.dropplugin")
        let fm = FileManager.default
        try fm.createDirectory(at:folder,withIntermediateDirectories:false)
        let exe = folder.appendingPathComponent("run")
        try Data().write(to:exe)
        try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:exe.path)
        func manifest(_ entry:String, version:String = "1.1", network:Bool = false, operation:String = "convert") throws {
            let json = """
            {"id":"test","version":"1","name":"test","entry":"\(entry)","runtime":"cli","schemaVersion":"\(version)","network":\(network),
            "actions":[{"operation":"\(operation)","title":"Test","id":"route","match":{"utis":["public.plain-text"]},"category":"specialized","outputBehavior":"shelf_bubble"}]}
            """
            try Data(json.utf8).write(to:folder.appendingPathComponent("manifest.json"))
        }
        try manifest("run")
        let plugin = try InstalledPlugin(folder:folder)
        #expect(plugin.plugin.actions[0].match.accepts([file]))
        #expect(!plugin.plugin.actions[0].match.accepts([URL(fileURLWithPath:"image.png")]))
        try fm.copyItem(at:folder,to:base.appendingPathComponent("second.dropplugin"))
        let (found, errors) = InstalledPlugin.discover(in:base,builtins:[])
        #expect(found.count == 1 && errors.count == 1)
        try manifest("run",version:"1.0")
        #expect(throws:OperationError.self) { try InstalledPlugin(folder:folder) }
        try manifest("run",network:true)
        #expect(throws:OperationError.self) { try InstalledPlugin(folder:folder) }
        try manifest("run",operation:"edit")
        #expect(throws:OperationError.self) { try InstalledPlugin(folder:folder) }
        for entry in ["../run","/bin/echo","run/../run","./run"] {
            try manifest(entry)
            #expect(throws:OperationError.self) { try InstalledPlugin(folder:folder) }
        }
    }
}

@Test func rejectForeignOutputsAndNestedLinks() throws {
    try fixture { base, input, other in
        let dir = other.deletingLastPathComponent()
        let reply = Reply("id",urls:[input])
        #expect(throws:OperationError.self) { try OutputCheck.validate(reply.outputs,in:dir,external:true) }
        let valid = Reply("id",urls:[other])
        #expect(try OutputCheck.validate(valid.outputs,in:dir,external:true) == [other])
        let folder = dir.appendingPathComponent("nested",isDirectory:true)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
        try FileManager.default.createSymbolicLink(at:folder.appendingPathComponent("alias"),withDestinationURL:input)
        #expect(throws:OperationError.self) { try OutputCheck.validate(Reply("id",urls:[folder]).outputs,in:dir,external:true) }
    }
}

@Test func pluginErrorWithoutFiles() throws {
    let json = #"{"type":"result","taskId":"t","status":"error","errorCode":"BAD","errorMessage":"失败"}"#
    let reply = try JSONDecoder().decode(Reply.self,from:Data(json.utf8))
    #expect(reply.outputs.isEmpty && reply.errorMessage == "失败")
}
