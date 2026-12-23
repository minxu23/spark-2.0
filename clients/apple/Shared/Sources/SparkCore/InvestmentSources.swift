import Foundation

/// What each market's data may be used for. `contracts/schemas/investment/sources.json` is the source,
/// and a test keeps this copy identical to it.
public struct InvestmentSource: Decodable, Equatable, Identifiable, Sendable {
    public let id: String
    public let market: String
    public let name: String
    public let data: String
    /// enabled or manual.
    public let state: String
    public let history: String
    public let delay: String
    public let cost: String
    public let cache: Bool
    public let export: Bool
    public let model: Bool
    public let terms: String
    public let link: String
    public let hosts: [String]
}

public enum InvestmentSources {
    struct File: Decodable, Equatable {
        let checked: String
        let sources: [InvestmentSource]
    }

    static let file: File = {
        do { return try JSONDecoder().decode(File.self, from: Data(text.utf8)) }
        catch { preconditionFailure("The bundled source list is not valid JSON: \(error)") }
    }()

    public static var all: [InvestmentSource] { file.sources }
    /// The day the terms were last read.
    public static var checked: String { file.checked }

    /// True for a source whose terms don't allow giving its text to a model.
    public static func isClosed(_ origin: String) -> Bool {
        // Browsers accept many spellings of one address. A link typed without its scheme counts too.
        var text = origin.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\\", with: "/")
        if text.contains("/") { text = text.replacing(/^(?:[A-Za-z][A-Za-z0-9+.\-]*:\/*|\/+)/, with: "") }
        var host = String(text.prefix { !"/?#".contains($0) })
        if let at = host.lastIndex(of: "@") { host = String(host[host.index(after: at)...]) }
        host = String(host.prefix { $0 != ":" }).lowercased()
        while host.hasSuffix(".") { host.removeLast() }
        return all.contains { !$0.model && $0.hosts.contains { host == $0 || host.hasSuffix("." + $0) } }
    }

    private static let text = #"""
    {
      "version": 1,
      "checked": "2026-12-22",
      "sources": [
        {
          "id": "sec", "market": "美国公司", "name": "美国证监会 EDGAR", "data": "申报记录、财报数值、定期报告原文", "state": "enabled",
          "history": "2009 年前后开始有结构化财报数值", "delay": "申报公开后数分钟", "cost": "免费，不需要密钥",
          "cache": true, "export": true, "model": true,
          "terms": "每秒最多 10 次请求，请求头要写明身份和联系邮箱。公司自定义的科目不在其中。",
          "link": "https://www.sec.gov/search-filings/edgar-application-programming-interfaces", "hosts": ["sec.gov"]
        },
        {
          "id": "cn", "market": "内地公司", "name": "没有接入", "data": "公告、财报、市场价格", "state": "manual",
          "history": "", "delay": "", "cost": "可用的接口需要购买，目前没有购买", "cache": false, "export": false, "model": false,
          "terms": "请手工录入，或把自己取得的公告放入项目。", "link": "", "hosts": []
        },
        {
          "id": "hk", "market": "香港公司", "name": "没有接入", "data": "公告、财报、市场价格", "state": "manual",
          "history": "", "delay": "", "cost": "官方的发行人信息服务要另行申请", "cache": false, "export": false, "model": false,
          "terms": "香港交易所的网站条款禁止程序抓取和用于 AI。请手工录入。链接指向香港交易所的材料不会交给模型。",
          "link": "https://www.hkex.com.hk/Global/Exchange/Terms-of-Use?sc_lang=en", "hosts": ["hkexnews.hk", "hkex.com.hk"]
        },
        {
          "id": "quotes", "market": "市场数据", "name": "没有接入", "data": "价格、规模、第三方预测", "state": "manual",
          "history": "", "delay": "", "cost": "个人版通常只许本人使用，团队展示要另签授权", "cache": false, "export": false, "model": false,
          "terms": "没有授权，因此不显示。测算需要的价格和倍数请手工填写，并注明出处。", "link": "", "hosts": []
        }
      ]
    }
    """#
}
