import Foundation

/// A fixed endpoint supplied at review time. Plugins cannot change the request at runtime.
public struct NetworkRequest: Decodable, Sendable {
    public enum Purpose: String, Decodable, Sendable { case resource, service }
    public let id, name, reason, url: String
    public let purpose: Purpose
    public let sha256: String?

    public static func validate(_ items: [Self]) throws {
        let error = OperationError.message("请声明运行资源或文件处理服务、具体用途和固定 HTTPS 地址。下载资源还需 SHA-256。")
        guard items.count <= 8, Set(items.map(\.id)).count == items.count,
              items.filter({$0.purpose == .service}).count <= 1 else { throw error }
        for item in items {
            guard item.id.wholeMatch(of: /[A-Za-z][A-Za-z0-9_-]{0,47}/) != nil,
                  !item.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, item.name.count <= 64,
                  !item.reason.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, item.reason.count <= 240,
                  [item.name,item.reason].allSatisfy({ $0.rangeOfCharacter(from:.controlCharacters) == nil }),
                  item.url.count <= 512, item.url.hasPrefix("https://"),
                  item.url.utf8.allSatisfy({ (33...126).contains($0) }),
                  let parts = URLComponents(string:item.url), let host = parts.host,
                  parts.user == nil, parts.password == nil, parts.port == nil,
                  parts.fragment == nil, parts.query == nil, !host.hasSuffix(".local"),
                  host == host.lowercased(), host.count <= 253,
                  host.wholeMatch(of: /(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}/) != nil,
                  parts.percentEncodedPath.wholeMatch(of: /[A-Za-z0-9._~\/-]*/) != nil,
                  !parts.path.split(separator:"/").contains(where: { $0 == "." || $0 == ".." }),
                  item.url == "https://"+host+parts.percentEncodedPath, parts.url != nil else { throw error }
            switch item.purpose {
            case .resource:
                guard item.sha256?.wholeMatch(of: /[a-f0-9]{64}/) != nil else { throw error }
            case .service:
                guard item.sha256 == nil else { throw error }
            }
        }
    }
}
