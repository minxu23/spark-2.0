import Foundation

/// Local, explainable topic candidates. No guide labels, folder names or past search hits
/// are training targets. A topic is a finding aid, never evidence for a passage.
enum ResearchSubjects {
  struct Candidate: Codable, Equatable, Sendable {
    let subject: String
    let matches: [String]
    let score: Int
  }

  // Terms in one line describe one subject. Keep cross-language equivalents together.
  private static let vocabulary: [String: String] = [
    "模型能力与学习":
      "模型能力|训练方法|大语言模型|超级智能|语言模型|模型性能|上下文学习|语言模型评估|迁移学习|自我提升|视觉语言|推理模型|foundation model|frontier model|ai models|vision language models|evals|model performance|self improving|model evaluation|training data|multimodal|language modeling|model scaling|大模型|基座模型|基础模型|前沿模型|预训练|后训练|微调|强化学习|自监督|表征学习|持续学习|机器学习|深度学习|知识蒸馏|训练数据|模型训练|扩展定律|缩放定律|推理能力|评测|基准测试|涌现|幻觉|多模态|神经网络|递归自我改进|自我改进|自我进化|自进化|模型架构|machine learning|language model|language models|llm|llms|rlhf|reinforcement learning|fine tuning|pretraining|post training|continual learning|self improvement|scaling laws|transformer|neural networks|benchmark|benchmarks|evaluation|evaluations|reasoning|foundation models|model training|frontier models|superintelligence|agi|deep learning|generative models",
    "智能体与软件工程":
      "编程助手|多智能体|工程实践|程序员|前端开发|智能体评估|代码质量|智能体技能|智能体评测|软件开发流程|自动化测试|agent skills|skills|code review|context window|context windows|ai engineering|software development|software developer|software architecture|code generation|debugging|智能体|代理式|编程|开发者工具|代码生成|代码审查|代码库|软件工程|工程团队|工具调用|长时程|上下文工程|持久化执行|工作流|任务编排|上下文窗口|记忆系统|计算机使用|检索增强|向量数据库|软件开发|agent|agents|agentic|coding|programming|developers|software engineering|software engineer|codebase|developer tools|tool use|tool calling|context engineering|long horizon|harness|durable execution|workflow|workflows|claude code|codex|mcp|vibe coding|open source software",
    "科学发现与研发":
      "气象|天气预报|天文|研究自动化|科学探索|科研自动化|合成生物|人工智能科学家|生物医药|蛋白|生物技术|scientific discovery|scientific research|climate science|weather models|weather forecasting|laboratory|ai scientist|artificial life|synthetic biology|research automation|researchers|科学家|科研|数学|定理|形式化证明|药物发现|药物研发|蛋白质|基因组|量子计算|物理学|生物学|材料科学|科学发现|科学研究|实验室自动化|化学|聚变|scientific|scientists|mathematics|mathematical|math|theorem|biology|biotech|chemistry|physics|quantum|genomics|protein|proteins|drug discovery|alphafold|fusion energy|materials science|ai for science",
    "安全与治理":
      "治理框架|系统性风险|风险评估|模型行为|反欺诈|合规|风险控制|欺诈|诈骗|网络防御|攻击者|安全审查|制裁|安全政策|限制措施|国家安全|ai risk|ai risks|risk management|compliance|fraud|scam|scammers|safeguard|sanctions|restrictions|secure|protection|accountability|安全评估|安全风险|网络安全|安全性|模型安全|人工智能安全|安全研究|越狱|可解释性|红队|对齐|网络攻击|漏洞|网络威胁|安全防护|滥用|隐私|监管|治理|政策制定|负责任|风险管理|safety|security|cybersecurity|cyber|alignment|interpretability|jailbreak|governance|regulation|privacy|red teaming|safeguards|vulnerabilities|oversight|responsible ai|regulatory",
    "芯片与基础设施":
      "封装|半导体制造|光学|电气|电源|闪络|闪存|存算|制程|制冷|电路|电池|光纤|超节点|晶体管|设备制造|asic|xpu|dpu|accelerator|accelerators|clusters|semiconductor manufacturing|semiconductors|circuit|circuits|transistor|fpga|dram|sram|pcie|cxl|photonics|packaging|coolant|fabric|arc flash|foundry|power systems|power supply|人工智能基础设施|算力|智算|芯片|半导体|晶圆|加速器|推理成本|推理芯片|数据中心|电网|变压器|供电|电力|液冷|散热|光模块|光互连|光通信|光子|硅光|机柜|机架|存储系统|内存带宽|互连|以太网|服务器|发电|能源|核电|gpu|gpus|tpu|hbm|cuda|chip|chips|semiconductor|silicon|wafer|data center|data centers|datacenter|datacenters|ai infra|ai infrastructure|compute|inference cost|inference hardware|server|servers|hardware|rack|racks|cooling|interconnect|networking|ethernet|optical|storage|power delivery|electricity|energy|grid|photonic|optics|memory bandwidth|nvidia|ocp",
    "创业与组织":
      "营收|利润|工作效率|员工|职场|同事|企业管理|付费用户|获利|付费|出海|用户增长|销售团队|团队协作|团队沟通|生产率|决策流程|决策权|个人开发者|商业价值|知识工作|知识生产|生产力|人力资源|雇主|产品经理|人才竞争|企业文化|venture|entrepreneurship|raising capital|monetization|productivity|employee|employees|employers|workplace|business strategy|leadership|teamwork|organizational design|knowledge work|collaboration|revenue|profitability|创业|初创|创始人|联创|融资|风险投资|风投|企业软件|企业级|商业模式|定价|产品市场|获客|销售|营销|商业化|规模化|管理者|领导力|组织|团队管理|招聘|公司管理|增长策略|隐性知识|知识管理|协作|初创企业|startup|startups|founder|founders|cofounder|ceo|fundraising|venture capital|funding|investing|entrepreneur|entrepreneurs|enterprise|enterprises|business model|pricing|go to market|saas|hiring|product market fit|organization|organizational|management|coordination|sales|marketing|company building|partnership|partnering|customer|customers|arr",
    "个人智能与健康":
      "智能手表|可穿戴设备|精神健康|罕见病|疫苗|药物|中风|心血管|减肥|体重|蛋白摄入|智能穿戴|慢性病|血压|保健|长寿|personal assistant|smartwatch|smartwatches|healthcare|physicians|cardiology|care delivery|doctors|aging|nutrition|weight loss|metabolism|vaccine|vaccines|mrna|habits|psychology|可穿戴|个人智能|个人助手|个人ai|健康|健身|减脂|医疗|医学|临床|疾病|癌症|患者|睡眠|运动员|营养|饮食|心理|焦虑|抗衰老|血糖|减重|大脑|神经科学|医生|医院|药物治疗|心率|传感器数据|wearable|wearables|personal ai|health|medical|medicine|fitness|sleep|diet|metabolic|longevity|exercise|muscle|patient|patients|clinical|wellness|cancer|brain|mental health|wellbeing|neuroscience|psychiatry|anxiety|depression|glucose|hormones|fat loss|gut|stress",
    "世界模型与交互设计":
      "人机界面|视觉设计|触控|设计流程|移动应用|虚拟世界|增强现实|汽车|智能驾驶|智能座舱|无人车|新能源汽车|三维重建|robotic|interface design|ui design|user interfaces|virtual worlds|3d vision|xr|automotive|autonomy stack|smart vehicles|机器人|人形|世界模型|空间智能|物理智能|具身|自动驾驶|无人驾驶|人机交互|交互设计|设计师|界面设计|用户体验|原型设计|设计工具|设计系统|产品设计|虚拟现实|智能眼镜|机械臂|仿真环境|robot|robots|robotics|humanoid|world model|world models|physical ai|embodied|autonomous driving|self driving|spatial intelligence|human computer interaction|designer|designers|product design|user interface|user experience|figma|prototyping|interaction design|smart glasses|virtual reality",
    "市场与宏观经济":
      "美股|利率|财报|科技股|宏观|估值|经济学|大宗商品|资本开支|资产配置|市值|债券|美元|投资策略|通胀|资本支出|央行|经济政策|经济体|经济衰退|数字货币|信贷|对冲基金|equity|earnings|finance|economy|economic growth|economics|stocks|markets|ipo|valuation|valuations|capital markets|fiscal policy|monetary|bonds|etf|btc|cryptocurrency|tokenization|defi|宏观经济|通货膨胀|股票|股市|证券|金融市场|美联储|货币政策|比特币|加密货币|加密资产|稳定币|区块链|以太坊|关税|资本市场|经济增长|金融科技|投资组合|bitcoin|ethereum|crypto|blockchain|stablecoins|fintech|macroeconomics|inflation|monetary policy|interest rates|federal reserve|stock market|financial markets|tariffs|public markets|portfolio",
    "社会与国际事务":
      "主权|主权国家|选民|白宫|外交政策|国会|公共政策|国际政治|公共事务|国家战略|数字主权|digital autonomy|sovereignty|international relations|public policy|foreign affairs|government|elections|geopolitical risk|military|地缘政治|战争|总统|选举|外交|国际关系|国防|政治|民主|军事|中美关系|历史学|社会学|移民|哲学|教育|学校|大学生|geopolitics|war|politics|geopolitical|election|political|foreign policy|defense|diplomacy|immigration|democracy|president|philosophy|education|schools|history",
    "媒体与创作":
      "艺术家|纪录片|游戏设计|视频创作|数字媒体|影视制作|新闻业|短剧|写作|出版业|advertisements|advertisers|media industry|artists|film|video games|writers|storytelling|creative tools|writing|视频生成|图像生成|音乐|电影|创作者|影视|短视频|动画|社交媒体|内容创作|广告|游戏开发|音乐人|作家|作者经济|social media|creator|creators|filmmaking|movies|music|advertising|journalism|video generation|image generation|gaming|game development",
  ]

  private struct Term: Sendable {
    let label, word: String
    let parts: [String]
  }

  // One lookup per English token or Han bigram. Validate full phrases on a token boundary.
  private static let lookup: [String: [Term]] = {
    var table = [String: [Term]]()
    for (label, terms) in vocabulary {
      for word in terms.components(separatedBy: "|") {
        let parts =
          word.contains(where: { !$0.isASCII }) ? [word] : word.components(separatedBy: " ")
        let key = parts[0].first?.isASCII == false ? String(word.prefix(2)) : parts[0]
        table[key, default: []].append(Term(label: label, word: word, parts: parts))
      }
    }
    return table
  }()

  static func rank(_ article: Article) -> [Candidate] {
    var found = [String: [String: Int]]()
    // A guest's job, a generic publication template or a mention of one product can
    // contribute context, but should not by itself decide what the article is about.
    let weak: Set<String> = [
      "ceo", "cofounder", "founder", "founders", "创始人", "联创", "organization", "组织", "researchers",
      "customer", "customers", "partnership", "partnering", "president", "sales", "server",
      "servers", "management", "开发者工具", "企业级", "agentic", "developer tools", "claude code", "codex",
      "announcing", "agi", "销售", "市场", "企业文化", "创始团队", "定价", "融资", "公司管理",
    ]
    func add(_ raw: String, weight: Int) {
      let text = raw.lowercased()
      let words = text.split { !$0.isASCII || (!$0.isLetter && !$0.isNumber) }.map(String.init)
      func credit(_ term: Term) {
        let old = found[term.label]?[term.word] ?? 0
        found[term.label, default: [:]][term.word] = max(
          old, weak.contains(term.word) ? min(weight, 2) : weight)
      }
      for (i, key) in words.enumerated() {
        guard let terms = lookup[key] else { continue }
        for t in terms where words[i...].starts(with: t.parts) { credit(t) }
      }
      guard !text.utf8.allSatisfy({ $0 < 128 }) else { return }
      let chars = Array(text)
      for i in chars.indices where !chars[i].isASCII && i + 1 < chars.count {
        guard let terms = lookup[String(chars[i...i + 1])] else { continue }
        for t in terms where chars[i...].starts(with: t.word) { credit(t) }
      }
    }
    add(String(article.title.prefix(280)), weight: 8)
    add(article.tags.prefix(12).joined(separator: " "), weight: 4)
    add(String(article.meta.subject.prefix(120)), weight: 5)
    add(ResearchIndex.prose(String(article.summary.prefix(320))), weight: 3)
    var left = 2400
    var isAbstract = false
    var abstractLeft = 440
    for section in article.sections {
      if left <= 12 { break }
      if section.hasPrefix("## ") {
        isAbstract = ["## 摘要", "## 议题小结", "## 内容摘要", "## 本期要点", "## 单集小结"].contains(section)
      }
      if section.hasPrefix("- 参与人物：") || section.hasPrefix("- 说明：") { continue }
      let plain = ResearchIndex.prose(String(section.prefix(left)))
      guard plain.count > 12 else { continue }
      if isAbstract && abstractLeft > 0 {
        add(String(plain.prefix(abstractLeft)), weight: 4)
        abstractLeft -= plain.count
      } else if plain.hasPrefix("- 主题：") {
        add(plain, weight: 4)
      }
      add(plain, weight: 2)
      left -= plain.count
    }
    // A short introduction or a sponsor segment should not monopolise the topic.
    // A term must recur in separate later sections before it can break a tie.
    if left <= 12 && article.sections.count >= 6 {
      let size = article.sections.count
      let sample = [size / 3, size / 2, 2 * size / 3, 5 * size / 6]
      let before = found
      var recurring = [String:[String:Int]]()
      for i in Set(sample).sorted() {
        found = [:]
        add(ResearchIndex.prose(String(article.sections[i].prefix(480))), weight:2)
        for (label, words) in found {
          for word in words.keys { recurring[label,default:[:]][word,default:0] += 1 }
        }
      }
      found = before
      for (label, words) in recurring {
        for (word, count) in words where count >= 2 && !weak.contains(word) {
          let weight = found[label]?[word] ?? 0
          found[label,default:[:]][word] = max(weight, min(4,count+1))
        }
      }
    }
    return found.map { label, weights in
      let best = weights.keys.sorted {
        let a = weights[$0]!
        let b = weights[$1]!
        return a == b ? $0 < $1 : a > b
      }.prefix(5)
      return Candidate(
        subject: label, matches: Array(best),
        score: best.reduce(0) { $0 + weights[$1]! })
    }.filter { $0.score >= 4 }.sorted {
      $0.score == $1.score ? $0.subject < $1.subject : $0.score > $1.score
    }
  }
}
