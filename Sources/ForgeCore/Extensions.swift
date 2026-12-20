import Foundation
import CryptoKit

public struct InstalledPlugin: Sendable, Identifiable {
    public let plugin: Plugin
    public let folder: URL
    public let fingerprint: String
    public var id: String { plugin.id }

    public init(folder: URL) throws {
        let fm = FileManager.default
        let invalid = OperationError.message("请检查插件清单、入口权限和路径。仅支持 1.1 CLI 插件，请检查联网用途及地址。")
        guard try fm.attributesOfItem(atPath:folder.path)[.type] as? FileAttributeType == .typeDirectory else { throw invalid }
        var hash = SHA256()
        var remaining = 64 * 1024 * 1024
        var count = 0
        var manifest: Data?
        func visit(_ root: URL, prefix: String, depth: Int) throws {
            guard depth < 16 else { throw invalid }
            for name in try fm.contentsOfDirectory(atPath:root.path).sorted() {
                if name == ".DS_Store" { continue }
                count += 1
                let file = root.appendingPathComponent(name)
                let attrs = try fm.attributesOfItem(atPath:file.path)
                guard count <= 1024, let type = attrs[.type] as? FileAttributeType else { throw invalid }
                hash.update(data: Data((prefix+name+"\0"+type.rawValue+"\0").utf8))
                if type == .typeDirectory {
                    try visit(file,prefix:prefix+name+"/",depth:depth+1)
                } else {
                    guard type == .typeRegular, let size = attrs[.size] as? Int, size <= remaining else { throw invalid }
                    remaining -= size
                    let data = try Data(contentsOf:file)
                    hash.update(data:Data(SHA256.hash(data:data)))
                    if prefix.isEmpty && name == "manifest.json" && size <= 262144 { manifest = data }
                }
            }
        }
        try visit(folder,prefix:"",depth:0)
        guard let manifest, let p = try? JSONDecoder().decode(Plugin.self,from:manifest),
              p.schemaVersion == "1.1", p.network == p.actions.contains(where: { !($0.networkRequests ?? []).isEmpty }), p.runtime == "cli", (1...86400).contains(p.timeoutSeconds ?? 300),
              !p.name.isEmpty, !p.version.isEmpty, !p.id.isEmpty, !p.entry.utf8.contains(0),
              !p.entry.components(separatedBy:"/").contains(where:{ ["",".","..",".DS_Store"].contains($0) }),
              (1...64).contains(p.actions.count), Set(p.actions.map(\.id)).count == p.actions.count else { throw invalid }
        let entry = folder.appendingPathComponent(p.entry)
        guard try fm.attributesOfItem(atPath:entry.path)[.type] as? FileAttributeType == .typeRegular,
              fm.isExecutableFile(atPath:entry.path) else { throw invalid }
        for action in p.actions {
            try NetworkRequest.validate(action.networkRequests ?? [])
            let fields = action.paramsUI ?? []
            guard !action.id.isEmpty, !action.title.isEmpty, action.category == "specialized",
                  ["convert","pack","unpack"].contains(action.operation ?? ""),
                  action.outputBehavior == "shelf_bubble" || (action.operation == "unpack" && action.outputBehavior == "temp_browser"),
                  (action.match.minCount ?? 1) > 0, (action.match.maxCount ?? Int.max) >= (action.match.minCount ?? 1),
                  action.match.allowDirectories != true,
                  fields.count <= 24, Set(fields.map(\.key)).count == fields.count,
                  fields.filter({$0.type == "reorder_list"}).count <= 1,
                  fields.allSatisfy({ field in
                      !field.key.isEmpty && ["text","number","select","toggle","password","reorder_list"].contains(field.type)
                      && (field.type != "select" || !(field.options ?? []).isEmpty)
                  }) else { throw OperationError.message("不支持的操作或参数配置 · "+action.title) }
        }
        self.plugin = p
        self.folder = folder
        self.fingerprint = Data(hash.finalize()).base64EncodedString()
    }

    public static func discover(in root:URL, builtins:[Plugin]) -> ([Self],[String]) {
        var plugins = [Self](), errors = [String]()
        var ids = Set(builtins.map(\.id))
        var actions = Set(builtins.flatMap(\.actions).map(\.id)).union(["tar","desktop"])
        let fm = FileManager.default
        guard fm.fileExists(atPath:root.path) else { return ([],[]) }
        do {
            for url in try fm.contentsOfDirectory(at:root,includingPropertiesForKeys:nil)
                .filter({$0.pathExtension == "dropplugin"}).sorted(by:{$0.path < $1.path}) {
                do {
                    let item = try Self(folder:url)
                    let names = item.plugin.actions.map(\.id)
                    guard !ids.contains(item.id), actions.isDisjoint(with:names) else {
                        throw OperationError.message("插件或操作标识重复。")
                    }
                    plugins.append(item)
                    ids.insert(item.id)
                    actions.formUnion(names)
                } catch { errors.append(url.lastPathComponent+" · "+error.localizedDescription) }
            }
        } catch { errors.append(error.localizedDescription) }
        return (plugins,errors)
    }
}

public enum OutputCheck {
    public static func validate(_ outputs:[Reply.Output], in root:URL, external:Bool) throws -> [URL] {
        let invalid = OperationError.message("插件返回了无效的文件或目录。")
        var paths = Set<String>()
        let fm = FileManager.default
        func check(_ url:URL, directory:Bool?) throws {
            let attrs = try fm.attributesOfItem(atPath:url.path)
            let kind = attrs[.type] as? FileAttributeType
            guard (kind == .typeRegular && directory != true && (attrs[.referenceCount] as? Int ?? 1) == 1)
                || (kind == .typeDirectory && directory != false) else { throw invalid }
        }
        try check(root,directory:true)
        return try outputs.map { item in
            guard item.path.hasPrefix("/"), !item.path.utf8.contains(0) else { throw invalid }
            let url = URL(fileURLWithPath:item.path,isDirectory:item.isDirectory)
            guard url.deletingLastPathComponent().path == root.path, ![".","..",""].contains(url.lastPathComponent),
                  paths.insert(url.path).inserted else { throw invalid }
            try check(url,directory:item.isDirectory)
            if external && item.isDirectory {
                var failed = false
                guard let entries = fm.enumerator(at:url,includingPropertiesForKeys:nil,options:[],errorHandler:{ _,_ in failed = true; return false }) else { throw invalid }
                for case let file as URL in entries { try check(file,directory:nil) }
                if failed { throw invalid }
            }
            return url
        }
    }
}
