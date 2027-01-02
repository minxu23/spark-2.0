import Foundation
import SparkCore
@testable import SparkMobile

/// Pages and a model that answer as they are told.
final class World: @unchecked Sendable {
    private let lock = NSLock()
    private var pages = [String: String](), refused = [String: any Error](), prompts = [String](), reply: @Sendable (String) throws -> String = { _ in "" }, visits = [String]()

    func page(_ address: String, _ text: String) { lock.withLock { pages[address] = text } }
    func fail(_ address: String, _ error: (any Error)?) { lock.withLock { refused[address] = error } }
    func answers(_ reply: @escaping @Sendable (String) throws -> String) { lock.withLock { self.reply = reply } }
    var asked: [String] { lock.withLock { prompts } }
    var visited: [String] { lock.withLock { visits } }

    var load: Subscriptions.Load {
        { [self] request in
            lock.withLock { visits.append(request.url!.absoluteString) }
            if let error = lock.withLock({ refused[request.url!.absoluteString] }) { throw error }
            guard let page = lock.withLock({ pages[request.url!.absoluteString] }) else { throw FeedSource.Refused(status: 404) }
            return .init(Data(page.utf8), request.url!)
        }
    }
    var model: Assistant.Load {
        { [self] request in
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            let prompt = (body["messages"] as! [[String: Any]])[0]["content"] as! String
            let reply = lock.withLock { prompts.append(prompt); return self.reply }
            let text = try reply(prompt)
            return (try JSONSerialization.data(withJSONObject: ["choices": [["finish_reason": "stop", "message": ["content": text]]]]), 200)
        }
    }
}

final class Keys: KeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var all = [String: String]()
    func key(_ name: String) -> String? { lock.withLock { all[name] } }
    func set(_ key: String, for name: String) -> Bool { lock.withLock { all[name] = key.isEmpty ? nil : key }; return true }
}
