import Foundation
import UniformTypeIdentifiers

public struct Plugin: Decodable, Sendable {
    public let id, name, version, schemaVersion, runtime, entry: String
    public let actions: [Action]
    public let timeoutSeconds: Int?
    public let network: Bool?
    public struct Action: Decodable, Identifiable, Sendable {
        public let id, title, category, outputBehavior: String
        public let icon, operation: String?
        public let networkRequests: [NetworkRequest]?
        public let match: Match
        public let paramsUI: [Field]?
    }
    public struct Field: Decodable, Sendable {
        public let key, type, label: String
        public let required: Bool?
        public let placeholder: String?
        public let options: [String]?
    }
    public struct Match: Decodable, Sendable {
        public let minCount, maxCount: Int?
        public let extensions, utis: [String]?
        public let allowDirectories: Bool?
        public func accepts(_ inputs: [URL]) -> Bool {
            guard inputs.count >= (minCount ?? 1), inputs.count <= (maxCount ?? Int.max) else { return false }
            return inputs.allSatisfy { url in
                if url.hasDirectoryPath { return allowDirectories == true }
                if (extensions ?? []).isEmpty && (utis ?? []).isEmpty { return true }
                if extensions?.contains(where: { $0.lowercased() == url.pathExtension.lowercased() }) == true { return true }
                guard let utis, let type = UTType(filenameExtension:url.pathExtension) else { return false }
                return utis.compactMap { UTType($0) }.contains { type.conforms(to:$0) }
            }
        }
    }
    public static func load(from folder: URL) throws -> [Plugin] {
        var identifiers = Set<String>()
        var actions = Set<String>()
        let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        return try urls.filter { $0.pathExtension == "dropplugin" }.sorted { $0.path < $1.path }.map { url in
            let data = try Data(contentsOf: url.appendingPathComponent("manifest.json"))
            let p = try JSONDecoder().decode(Plugin.self, from: data)
            guard p.schemaVersion == "1.0", p.runtime == "cli", p.entry == "ForgeWorker",
                  (p.timeoutSeconds ?? 300) > 0, !p.actions.isEmpty, identifiers.insert(p.id).inserted else {
                throw OperationError.message("无效的内置插件：\(url.lastPathComponent)")
            }
            for a in p.actions {
                guard actions.insert(a.id).inserted, (a.match.minCount ?? 1) > 0,
                      (a.match.maxCount ?? Int.max) >= (a.match.minCount ?? 1), a.match.allowDirectories != true,
                      ["fallback","specialized"].contains(a.category), a.outputBehavior == (a.id == "extract_to_temp" ? "temp_browser" : "shelf_bubble"),
                      (a.paramsUI ?? []).allSatisfy({ ["directory_picker","reorder_list","page_split"].contains($0.type) }) else {
                    throw OperationError.message("不支持的操作配置：\(a.title)")
                }
            }
            return p
        }
    }
}

public struct Request: Codable, Sendable {
    public let type: String
    public let taskId, actionId: String
    public var outputDir: String
    public var networkFiles: [String:[String]]?
    public let inputs: [String]
    public let params: [String:String]
    public let conflictPolicy: String
    public init(action: String, inputs: [URL], directory: URL, params: [String:String]) {
        type = "execute"
        conflictPolicy = "auto_number"
        actionId = action
        taskId = UUID().uuidString
        self.inputs = inputs.map(\.path)
        outputDir = directory.path
        self.params = params
    }
}

public struct Reply: Codable, Sendable {
    public struct Output: Codable, Sendable {
        public let path: String
        public let isDirectory: Bool
    }
    public let taskId, status, type: String
    public let outputs: [Output]
    public let errorCode, errorMessage: String?
    public let note: String?
    enum CodingKeys: String, CodingKey { case taskId, status, type, outputs, errorCode, errorMessage, note }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy:CodingKeys.self)
        type = try values.decode(String.self, forKey:.type)
        taskId = try values.decode(String.self, forKey:.taskId)
        status = try values.decode(String.self, forKey:.status)
        outputs = try values.decodeIfPresent([Output].self, forKey:.outputs) ?? []
        errorCode = try values.decodeIfPresent(String.self, forKey:.errorCode)
        errorMessage = try values.decodeIfPresent(String.self, forKey:.errorMessage)
        note = try values.decodeIfPresent(String.self, forKey:.note)
    }
    public init(_ id: String, urls: [URL], code: String? = nil, message: String? = nil, note: String? = nil) {
        self.note = note
        type = "result"
        taskId = id
        outputs = urls.map { Output(path: $0.path, isDirectory: $0.hasDirectoryPath) }
        status = code == nil ? "ok" : "error"
        errorCode = code
        errorMessage = message
    }
}

public func splitPoints(_ input: String, pageCount: Int = Int.max) throws -> [Int] {
    let parts = input.replacingOccurrences(of: "，", with: ",").components(separatedBy: ",")
    let values = parts.compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
    guard !values.isEmpty, values.count == parts.count, Set(values).count == values.count,
          values.allSatisfy({ $0 > 0 && $0 < pageCount }) else {
        throw OperationError.message(pageCount == Int.max ? "请输入不重复的正整数，用逗号分隔。" :
          "这份 PDF 共 \(pageCount) 页，请在末页之前选择拆分位置。")
    }
    return values.sorted()
}
