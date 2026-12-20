import Foundation
import Darwin

public struct DragGate: Sendable {
    public enum State: Sendable { case idle, showing, suppressed }
    public private(set) var state = State.idle
    public init() {}
    public mutating func update(atTop: Bool, inside: Bool) {
        if state == .showing && !inside && !atTop { state = .suppressed }
        if state == .idle && atTop { state = .showing }
    }
    public mutating func reset() { state = .idle }
}

public enum OperationError: LocalizedError {
    case message(String)
    public var errorDescription: String? {
        switch self { case .message(let message): message }
    }
}

public enum Files {
    public static func paths(_ inputs: [URL]) -> String {
        inputs.map(\.path).joined(separator: "\n")
    }

    public static func folder(_ inputs: [URL], desktop: URL) -> URL {
        let parents = Set(inputs.map { $0.deletingLastPathComponent().standardizedFileURL })
        return parents.count == 1 ? parents.first! : desktop
    }

    public static func validate(_ inputs: [URL]) throws {
        guard !inputs.isEmpty else { throw OperationError.message("请先选择文件。") }
        for file in inputs {
            guard file.isFileURL, (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                throw OperationError.message("无法读取「\(file.lastPathComponent)」。目前仅支持本地普通文件。")
            }
        }
    }

    // Publish only complete files. RENAME_EXCL protects against competing writers.
    public static func publish(_ source: URL, to folder: URL, name: String) throws -> URL {
        guard !name.isEmpty, ![".", ".."].contains(name), !name.contains("/"), !name.utf8.contains(0) else {
            throw OperationError.message("无效的文件名。")
        }
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        let suffix = ext.isEmpty ? "" : "." + ext
        for i in 0...9999 {
            let target = folder.appendingPathComponent(i == 0 ? name : "\(stem) (\(i))\(suffix)")
            if renamex_np(source.path, target.path, UInt32(RENAME_EXCL)) == 0 { return target }
            let code = errno
            if code != EEXIST { throw NSError(domain: NSPOSIXErrorDomain, code: Int(code)) }
        }
        throw OperationError.message("同名文件过多，请更换目录。")
    }

    public static func stage(in folder: URL, name: String, write: (URL) throws -> Void) throws -> URL {
        let temp = folder.appendingPathComponent(".DropForge-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: temp) }
        let partial = temp.appendingPathComponent("partial")
        try write(partial)
        return try publish(partial, to: folder, name: name)
    }

    public static func copy(_ input: URL, to folder: URL) throws -> URL {
        try validate([input])
        return try stage(in: folder, name: input.lastPathComponent) {
            try FileManager.default.copyItem(at: input, to: $0)
        }
    }

    public static func copyExtracted(_ input:URL, to folder:URL) throws -> URL {
        let destination = folder.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        let original = input.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        guard !destination.hasPrefix(PreviewSession.root.resolvingSymlinksInPath().path + "/"),
              !destination.hasPrefix(original) else {
            throw OperationError.message("请选择临时目录以外的位置。")
        }
        return try stage(in:folder,name:input.lastPathComponent) {
            try FileManager.default.copyItem(at:input,to:$0)
        }
    }

    public static func archive(_ inputs: [URL], desktop: URL, destination: URL? = nil, worker:Bool = false) throws -> URL {
        try validate(inputs)
        let names = Set(inputs.map { $0.lastPathComponent.precomposedStringWithCanonicalMapping.lowercased() })
        guard names.count == inputs.count else {
            throw OperationError.message("所选文件中有同名文件，请先改名以免解包时冲突。")
        }
        let folder = destination ?? folder(inputs, desktop: desktop)
        let name = (inputs.count == 1 ? inputs[0].deletingPathExtension().lastPathComponent : "归档") + ".tar"
        return try stage(in: folder, name: name) { partial in
            let tool = Process()
            tool.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            tool.arguments = ["-cf", partial.path] + inputs.flatMap {
                ["-C", $0.deletingLastPathComponent().path, "./" + $0.lastPathComponent]
            }
            tool.environment = ["COPYFILE_DISABLE": "1", "LANG": "en_US.UTF-8"]
            let pipe = Pipe()
            tool.standardError = pipe
            let forwarding = try startChild(tool,forwardTermination:worker)
            defer { forwarding?.cancel() }
            let error = pipe.fileHandleForReading.readDataToEndOfFile()
            tool.waitUntilExit()
            if tool.terminationStatus != 0 {
                let detail = String(decoding: error.prefix(240), as: UTF8.self)
                throw OperationError.message("打包失败。\(detail)")
            }
        }
    }
}


// Worker subprocesses may have their own process group on macOS. Forward
// termination so an in-flight compressor cannot outlive a cancelled task.
public func startChild(_ process:Process, forwardTermination:Bool) throws -> DispatchSourceSignal? {
    guard forwardTermination else { try process.run(); return nil }
    signal(SIGTERM, { _ in })
    let source = DispatchSource.makeSignalSource(signal:SIGTERM,queue:.global(qos:.userInitiated))
    source.setEventHandler {
        if process.isRunning { kill(process.processIdentifier,SIGKILL) }
        _exit(128+SIGTERM)
    }

    source.resume()
    do { try process.run() }
    catch { source.cancel(); throw error }
    return source
}
