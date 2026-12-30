import Foundation
import CryptoKit

/// A carrier is the document being read. An observation can have multiple carriers.
enum ResearchCarrier {
  static func identity(_ article: Article) -> String? {
    guard let url = ResearchOrigin.address(article), let host = url.host()?.lowercased(),
          let origin = ResearchOrigin.source(article) else { return nil }
    if ResearchCatalog.medium(article) == "会议" {
      return stamp([ResearchCatalog.family(article)])
    }
    if EpisodeIndex.video(url.absoluteString) != nil { return origin }
    if ["doi.org","dx.doi.org"].contains(host),
       url.path.range(of: #"^/10\.\d{4,9}/.+"#, options:.regularExpression) != nil { return origin }
    if ["arxiv.org","www.arxiv.org"].contains(host),
       url.path.wholeMatch(of: /\/(?:abs|pdf|html)\/([0-9]{4}\.[0-9]{4,5})(?:v[0-9]+)?(?:\.pdf)?/) != nil {
      return origin
    }
    if host == "podcasts.apple.com",
       let episode = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems?
         .first(where:{ $0.name == "i" })?.value, !episode.isEmpty && episode.allSatisfy(\.isNumber) {
      return origin
    }
    // Show pages and live streams can carry many separate episodes.
    if ["剪藏","信息","论文"].contains(article.kind), url.pathComponents.count >= 3 {
      return origin
    }
    return nil
  }

  static func titleKey(_ article: Article) -> String {
    identity(article) ?? ResearchIndex.normalTitle(article.title)
  }

  static func stamp(_ strings: [String]) -> String {
    var hash = SHA256()
    for string in strings {
      hash.update(data: Data("\(string.utf8.count):".utf8))
      hash.update(data: Data(string.utf8))
    }
    return hash.finalize().map { String(format:"%02x",$0) }.joined()
  }
}

/// Narrow bilingual equivalents are discovery hints. They never change a quote or a grade.
enum ResearchConcept {
  private static let forms = [
    ["自我改进","自我提升","self improvement","self improving"],
    ["递归自我改进","递归式自我改进","recursive self improvement","recursive self improvement systems"],
    ["持续学习","连续学习","continual learning","continuous learning"],
    ["灾难性遗忘","catastrophic forgetting"], ["反馈循环","反馈闭环","feedback loop"],
    ["自动化研究","自主科研","研究自动化","automated research","research automation"],
    ["实验编排","experiment orchestration"], ["实验追踪","experiment tracking"],
    ["运行环境","执行环境","execution environment","runtime environment"],
    ["任务调度","作业调度","job scheduling","task scheduling"],
    ["持久化执行","持久执行","durable execution"], ["检查点","checkpointing","checkpoints"],
    ["智能体评测","智能体评估","agent evaluations","agent evaluation","agent evals"],
    ["技能评估","技能评测","skill evaluation","skill evaluations","skill evals"],
    ["长时程","长周期任务","long horizon"], ["企业经营","经营模拟","企业管理","公司经营","business simulation","business management","company management"],
    ["自动验证","automated verification"], ["形式化验证","formal verification"],
    ["定理证明","theorem proving"], ["科学发现","scientific discovery"],
    ["强化学习","reinforcement learning"], ["奖励模型","reward model"],
    ["长期记忆","长时记忆","long term memory"], ["推理成本","inference cost"],
    ["数据中心","数据中心园区","data center","data centres","datacenter"],
    ["世界模型","world models","world model"], ["基础设施","基础架构","infrastructure"],
    ["安全监督","safety oversight","safety monitoring"], ["安全评估","安全评测","safety evaluations"],
    ["推理芯片","inference chips","inference chip"], ["晶圆级","wafer scale"],
    ["隐性知识","默会知识","tacit knowledge"], ["可穿戴设备","wearables","wearable devices"],
    ["组织协调","组织协作","organizational coordination"], ["能源效率","energy efficiency"],
    ["端侧推理","边缘推理","edge inference","on device inference"],
    ["可穿戴传感器","wearable sensors"], ["个人健康","personal health"],
    ["全栈设计","full stack design","full stack designer"], ["智能体技能","agent skills"],
    ["多智能体","multi agent"], ["多模态","multimodal"], ["代码审查","code review"],
    ["训练效率","training efficiency"], ["分布式训练","distributed training"],
    ["内存带宽","memory bandwidth"], ["数据质量","data quality"], ["模型蒸馏","model distillation"],
    ["数据污染","data contamination"], ["模型坍塌","model collapse"], ["测试时计算","test time compute"],
  ]

  static func matches(_ text: String) -> [String: [String]] {
    let raw = text.lowercased().replacingOccurrences(of: "-", with: " ")
    let english = " " + raw.split { !$0.isASCII || (!$0.isLetter && !$0.isNumber) }.joined(separator:" ") + " "
    var found = [String:[String]]()
    for group in forms {
      let hit = group.contains { word in
        word.first?.isASCII == true ? english.contains(" " + word + " ") : raw.contains(word)
      }
      if hit { found[group[0]] = group }
    }
    return found
  }

  static func keys(_ item: Article) -> Set<String> {
    Set(matches(String(item.title.prefix(256)) + "\n" + String(item.summary.prefix(400))).keys)
  }
}

/// Snapshot scoped to the same authorised items as the index. No file paths or article text on disk.
struct ResearchRelations: Sendable, Codable {
  struct Node: Sendable, Codable, Equatable {
    let carrier: String
    let revision: String
    let topics: [String]
    let concepts: [String]
    let limited: Bool
  }
  let documents: [String:Node]
  let carriers: [String:[String]]
  let concepts: [String:[String]]

  init(_ items: [Article], catalog: ResearchCatalog) {
    var docs = [String:Node](), works = [String:[String]](), links = [String:[String]]()
    for a in items {
      let key = Self.key(a)
      let record = catalog.records[a.id]
      let work = ResearchCarrier.identity(a) ?? key
      let names = ResearchConcept.keys(a).sorted()
      let node = Node(carrier:work, revision:ResearchCarrier.stamp([a.title] + a.sections),
                      topics:record?.candidates.prefix(3).map(\.subject) ?? [], concepts:names,
                      limited:record?.state != .ready || record?.role == .notes)
      docs[key] = node
      works[work,default:[]].append(key)
      for name in names { links[name,default:[]].append(key) }
    }
    documents = docs
    carriers = works.mapValues { $0.sorted() }
    concepts = links.mapValues { $0.sorted() }
  }

  static func key(_ article: Article) -> String {
    ResearchCarrier.stamp([article.sparkID ?? article.id])
  }

  func changes(since old: Self) -> (added:Set<String>, revised:Set<String>, removed:Set<String>) {
    let now = Set(documents.keys), prior = Set(old.documents.keys)
    return (now.subtracting(prior), now.intersection(prior).filter { documents[$0] != old.documents[$0] },
            prior.subtracting(now))
  }
}
