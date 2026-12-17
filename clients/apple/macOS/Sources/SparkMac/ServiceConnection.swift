import Foundation

/// v1 credentials never enter defaults, URL parameters, diagnostics or redirect requests.
struct ServiceConnection: Sendable {
    struct Info: Decodable, Sendable {
        let version: Int
        let workspace, service, member, role: String
        let paired, episode: Bool
        let remaining: Int
    }
    struct Document: Decodable, Identifiable, Sendable {
        let id, owner, title: String
        let rev: Int
        let body: String?
        let archived: Bool
    }
    struct Job: Decodable, Identifiable, Sendable {
        let id, state, stage: String
        let video, summary, transcript, error, source: String?
    }
    struct ListPage<T: Decodable & Sendable>: Decodable, Sendable {
        let items: [T]
        let next: String?
    }
    struct Revision: Decodable, Sendable { let id: String; let rev: Int }
    struct Preview: Decodable, Sendable {
        let service, video, result, policy: String
        let paidModel, allowAudio: Bool
        let remaining: Int
    }
    struct Credential: Decodable, Sendable { let token: String }
    struct Failure: LocalizedError {
        let code: Int
        var errorDescription: String? {
            switch code {
            case 401,403: "凭据已失效或权限不足，请重新连接。"
            case 404: "内容已移除或不再共享。"
            case 409: "版本已变化，请保留草稿并重新读取。"
            case 413: "资料超过服务允许的大小。"
            case 429: "已达到本账号的任务限额。"
            case 503: "此服务尚未启用处理器。"
            default: "无法完成请求，请检查地址、协议版本和服务状态。"
            }
        }
    }

    let endpoint: URL
    private let token: String
    init(address: String, token: String) throws {
        guard let parts = URLComponents(string:address), let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              ["","/"].contains(parts.path),
              parts.scheme == "https" || (parts.scheme == "http" && host == "127.0.0.1"),
              let url = parts.url, token.wholeMatch(of: /[a-zA-Z0-9_-]{32,128}/) != nil
        else { throw Failure(code:400) }
        self.endpoint = url
        self.token = token
    }

    func call<T: Decodable & Sendable>(_ op: String, _ payload: [String:Any] = [:]) async throws -> T {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 30
        let session = URLSession(configuration:config,delegate:NoRedirect(),delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url:endpoint.appending(path:"v1").appending(path:op))
        request.httpMethod = "POST"
        request.setValue("application/json",forHTTPHeaderField:"Content-Type")
        request.setValue("Bearer " + token,forHTTPHeaderField:"Authorization")
        request.setValue("Spark/1.0",forHTTPHeaderField:"User-Agent")
        request.httpBody = try JSONSerialization.data(withJSONObject:payload)
        let (bytes,response) = try await session.data(for:request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw Failure(code:(response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        guard bytes.count < 64 * 1024 * 1024 else { throw Failure(code:413) }
        return try JSONDecoder().decode(T.self,from:bytes)
    }

    func capabilities() async throws -> Info {
        let info:Info = try await call("capabilities")
        guard info.version == 1, ["team","cloud"].contains(info.service) else {throw Failure(code:400)}
        return info
    }

    func search(_ query:String) async throws -> [Document] {
        var after = ""
        var items = [Document]()
        repeat {
            let page: ListPage<Document> = try await call("search",["query":query,"after":after])
            items += page.items.filter{!$0.archived}
            guard let next = page.next else {return items}
            guard next != after, items.count < 100000, !page.items.isEmpty else {throw Failure(code:400)}
            after = next
        } while true
    }

    func visibleVersions(_ ids:[String]) async throws -> [String:Int] {
        var versions = [String:Int]()
        for offset in stride(from:0,to:ids.count,by:500) {
            let batch = Array(ids.dropFirst(offset).prefix(500))
            let result:[String:Int] = try await call("versions",["ids":batch])
            versions.merge(result,uniquingKeysWith:{ _,new in new })
        }
        return versions
    }

    func read(_ id:String) async throws -> Document {
        let item:Document = try await call("read",["id":id])
        guard item.id == id, !item.archived else { throw Failure(code:404) }
        return item
    }

    func save(id:String, base:Int, title:String, body:String, request:String) async throws -> Revision {
        try await call("put",["id":id,"base":base,"title":title,"body":body,"request":request])
    }
}

struct ServiceLink: Identifiable, Sendable {
    let api: ServiceConnection
    let info: ServiceConnection.Info
    var id: String { info.workspace }
    var name: String { info.service == "team" ? "Spark Team" : "Spark Cloud" }
    var label: String { name + " · " + (api.endpoint.host ?? "") + " · " + String(info.member.prefix(8)) }
}
