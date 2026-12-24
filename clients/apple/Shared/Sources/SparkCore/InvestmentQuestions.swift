import Foundation

/// Questions to start a project with, by research topic. They become to-dos that the person can change or delete.
/// The text is the same as contracts/schemas/investment/questions.json. A test compares the two.
public enum InvestmentQuestions {
    public struct Question: Decodable, Equatable, Sendable {
        public let question: String
        /// What would answer it.
        public let evidence: String
        /// Ticked when the list opens.
        public let core: Bool
    }

    public struct Topic: Decodable, Equatable, Sendable {
        public let name: String
        /// An example of the one question the project answers.
        public let aim: String
        public let questions: [Question]
    }

    private struct Table: Decodable { let topics: [Topic] }

    public static let topics: [Topic] = (try? decode(Data(source.utf8))) ?? []

    public static func topic(_ name: String) -> Topic? { topics.first { $0.name == current(name) } }

    /// The name shown now for one that a project may have been saved with.
    public static func current(_ name: String) -> String { name == "投资策略" ? "策略研究" : name }

    public static func decode(_ data: Data) throws -> [Topic] { try JSONDecoder().decode(Table.self, from: data).topics }

    private static let source = """
    {
      "version": 1,
      "topics": [
        {"name": "公司研究", "aim": "这家公司靠什么取胜？什么证据会改变结论？", "questions": [
          {"question": "公司靠什么赚钱？各项业务占收入和利润多少？", "evidence": "年报的分部数据和业务说明", "core": true},
          {"question": "收入增长来自销量、价格还是份额？能持续多久？", "evidence": "近三到五年的量价数据，与同行对比", "core": true},
          {"question": "比对手强在哪里？从哪些数字能看出来？", "evidence": "份额、毛利率和客户留存，与两三家同行对比", "core": true},
          {"question": "利润和现金流是否一致？差异来自哪里？", "evidence": "现金流量表，应收、存货和一次性损益的附注", "core": true},
          {"question": "毛利率和费用率为什么变化？成本里有多少是固定的？", "evidence": "成本构成、费用明细和产能利用率", "core": false},
          {"question": "投入的资本回报如何？债务压力大不大？", "evidence": "资本开支、投入资本回报率和债务到期表", "core": false},
          {"question": "管理层过去说的做到了多少？激励和公司的长期目标一致吗？", "evidence": "历年公开目标与实际结果，薪酬和激励披露", "core": false},
          {"question": "不看别人的估计，自己从头算一次：市场有多大，能拿到多少？", "evidence": "客户数量、每家愿意付的价格和可能的占有率，逐项写明来源，再和公开数字对照", "core": true},
          {"question": "外界对这家公司有什么预期？哪些可能不对？", "evidence": "主流报道、行业报告和公司公开目标，与自己的判断对照", "core": true},
          {"question": "未来一年有哪些事会改变现在的判断？", "evidence": "财报、产品和监管日程，记入日历", "core": false},
          {"question": "出现什么情况，就说明判断错了？", "evidence": "可以观察的指标和阈值，写成项目里的条件", "core": true}
        ]},
        {"name": "竞争分析", "aim": "对手靠什么取胜？我们该怎么应对？", "questions": [
          {"question": "和谁竞争？客户还会拿什么来替代？", "evidence": "客户采购时的比较名单，按产品和地区分别列出", "core": true},
          {"question": "对手的目标客户是谁？靠什么打动他们？", "evidence": "对手的产品页、报价和招标文件，客户访谈", "core": true},
          {"question": "产品差在哪里？客户在意哪些差别？", "evidence": "同一场景下的功能、性能和价格对照，注明测试日期", "core": true},
          {"question": "对手怎样定价？成本比我们低在哪里？", "evidence": "公开报价、毛利率、产能和供应来源，推算的部分单独标出", "core": true},
          {"question": "份额在怎样变化？从谁那里来，到谁那里去？", "evidence": "至少两个来源的份额数据，客户增减的例子", "core": true},
          {"question": "对手的资金和人员投向哪里？", "evidence": "资本开支、研发费用、招聘岗位、专利和收购公告", "core": true},
          {"question": "对手的渠道和合作方有哪些？哪些是独家的？", "evidence": "经销名单、合作公告和合同期限", "core": false},
          {"question": "客户换供应商要付出什么代价？", "evidence": "迁移时间、认证要求和违约条款，实际更换过的客户", "core": false},
          {"question": "对手的弱点在哪里？能不能补上？", "evidence": "客户投诉、退货、延期交付和人员流失的记录", "core": false},
          {"question": "我们做出动作后，对手可能怎样回应？", "evidence": "对手以往面对降价和新品时的做法", "core": false},
          {"question": "哪些信号说明对手改变了方向？", "evidence": "可以持续观察的指标和事件，写成项目里的条件", "core": true},
          {"question": "什么情况下应该应对？有哪些选择？", "evidence": "每种选择的投入、时间和风险，对照不应对的结果", "core": true}
        ]},
        {"name": "产业研究", "aim": "这个产业的利润会流向哪里？哪些公司受益？", "questions": [
          {"question": "产业的边界在哪里？哪些产品和公司算在内？", "evidence": "行业分类和产品定义，写明没有算进去的部分", "core": true},
          {"question": "市场有多大？增长来自哪里？", "evidence": "至少两个来源的规模数据，注明口径和年份，再自行估算一次", "core": true},
          {"question": "产业链上哪一环最赚钱？为什么？", "evidence": "各环节代表公司的毛利率和集中度", "core": true},
          {"question": "供给和需求现在哪边紧？新产能什么时候投产？", "evidence": "产能、利用率、库存、价格和在建项目", "core": true},
          {"question": "竞争在集中还是分散？", "evidence": "前五名份额的变化，进入和退出的公司", "core": true},
          {"question": "新进入者和替代品的威胁有多大？", "evidence": "进入所需的资金、许可和技术，替代品的价格与性能", "core": false},
          {"question": "上游和下游谁更能提价？", "evidence": "原料与产品的价格走势，合同的调价条款", "core": false},
          {"question": "政策怎样影响需求、供给和准入？", "evidence": "政策原文和生效日期，区分已生效与征求意见", "core": false},
          {"question": "现在处在周期的什么位置？以往哪些指标最先转向？", "evidence": "覆盖几轮周期的价格、库存和资本开支", "core": false},
          {"question": "哪些公司会受益，哪些会受损？", "evidence": "公司在各环节的收入占比和成本敏感度", "core": true}
        ]},
        {"name": "趋势研究", "aim": "这个变化是真的吗？会走多远？", "questions": [
          {"question": "具体是什么在变？用哪个指标衡量？", "evidence": "能持续获取的数据，注明起点和口径", "core": true},
          {"question": "是长期趋势、周期波动，还是一时热度？", "evidence": "至少覆盖一轮周期的数据，对比讨论热度和实际使用", "core": true},
          {"question": "什么力量在推动？什么力量在阻碍？", "evidence": "技术、成本、人口、政策和社会因素各自的证据", "core": true},
          {"question": "现在谁在用？普及到什么程度？", "evidence": "渗透率、付费用户和重复使用情况", "core": false},
          {"question": "哪些影响大又不确定？", "evidence": "把推动因素按重要程度和确定程度排列", "core": true},
          {"question": "最可能有哪几种走法？", "evidence": "两到四种情景各自的前提和结果", "core": false},
          {"question": "谁受益，谁受损？影响先到哪个环节？", "evidence": "各方的收入、成本或行为变化", "core": false},
          {"question": "历史上有没有相似的变化？这次哪里不同？", "evidence": "以往案例的时间、条件和结局", "core": false},
          {"question": "大家已经相信了多少？", "evidence": "融资额、报道数量和主流预测", "core": false},
          {"question": "什么信号说明它在加速、放缓或逆转？", "evidence": "可以定期检查的指标、阈值和检查周期", "core": true}
        ]},
        {"name": "技术研究", "aim": "这项技术能否走到大规模使用？还差什么？", "questions": [
          {"question": "要做成什么？不用术语，一句话说清楚。", "evidence": "外行能听懂的目标，写明做成后能看到的结果", "core": true},
          {"question": "现在是怎么做的？局限在哪里？", "evidence": "现有方案的性能、成本和用户的抱怨", "core": true},
          {"question": "新在哪里？凭什么认为能成功？", "evidence": "与现有做法的关键差别，支持它的原理和实验结果", "core": true},
          {"question": "谁会在乎？做成了会带来什么改变？", "evidence": "目标用户、愿意付的价格和可能的市场规模", "core": true},
          {"question": "有哪些风险？最没有把握的是哪一部分？", "evidence": "拆开整个系统，标出新的技术和新的用法", "core": true},
          {"question": "要花多少钱？", "evidence": "到量产前的研发和设备投入，已有资金能撑多久", "core": true},
          {"question": "要花多长时间？", "evidence": "各阶段的时间表，与同类技术实际用时对比", "core": true},
          {"question": "中期和最终用什么检验成败？", "evidence": "里程碑日期和事先写好的合格标准", "core": true},
          {"question": "成熟到哪一步：实验室、样机、试点还是量产？", "evidence": "测试报告和实际部署，论文与演示分开算", "core": false},
          {"question": "性能是在什么条件下测出来的？离真实使用有多远？", "evidence": "测试环境、样本量和第三方复现结果", "core": false},
          {"question": "单位成本要降到多少才有人用？靠什么降下来？", "evidence": "当前成本构成和规模假设", "core": false},
          {"question": "和其他技术路线相比，优势能保持多久？", "evidence": "相同条件下的性能、成本和进度对比", "core": false},
          {"question": "到量产还缺什么？要过哪些标准或监管门槛？", "evidence": "良率、设备、供应链、标准原文和审批流程", "core": false},
          {"question": "专利和关键人才在谁手里？有没有侵权风险？", "evidence": "专利检索、许可协议和团队背景", "core": false}
        ]},
        {"name": "策略研究", "aim": "这个策略为什么有效？什么时候该停用？", "questions": [
          {"question": "目标是什么？能承受多大代价？", "evidence": "目标数值、完成期限、投入上限和可以接受的损失", "core": true},
          {"question": "为什么会有效？靠的是什么优势？", "evidence": "看数据之前写下的理由和因果关系", "core": true},
          {"question": "具体怎么做？什么情况下加大、减少或停止投入？", "evidence": "写到别人能照着做，不留临时判断", "core": true},
          {"question": "过去的检验可信吗？一共试过多少个版本？", "evidence": "全部尝试的记录、数据来源和换一批数据后的结果", "core": true},
          {"question": "扣掉全部成本，还剩多少？", "evidence": "人力、资金、时间和税费", "core": false},
          {"question": "在哪些环境里会失效？", "evidence": "分阶段的表现，效果最差的时期和持续时间", "core": false},
          {"question": "和什么比较？效果更好是不是只因为冒了更大的风险？", "evidence": "不采用这个策略时的结果，两者的波动和损失", "core": false},
          {"question": "规模变大或别人也这样做以后会怎样？", "evidence": "不同规模下的效果，同类做法的数量", "core": false},
          {"question": "资源、税务和法规上有什么限制？", "evidence": "可以动用的资金和人员，合同与许可的限制", "core": false},
          {"question": "多久复核一次？出现什么情况就停用？", "evidence": "复核日期、调整范围和停用阈值", "core": true}
        ]},
        {"name": "尽职调查", "aim": "这项合作或交易该不该做？哪些问题要在签约前解决？", "questions": [
          {"question": "这项合作或交易要达到什么目的？不做或晚做会怎样？", "evidence": "合作或交易方案，与「维持现状或暂缓」对照", "core": true},
          {"question": "公司归谁所有？谁是实际控制人？有没有代持或争议？", "evidence": "工商登记、章程、历次出资和转让文件", "core": true},
          {"question": "收入和利润是否真实？能否持续？", "evidence": "审计报告，抽查合同、发票、回款和银行流水", "core": true},
          {"question": "客户和供应商是否过于集中？", "evidence": "前十名名单、合同期限和访谈记录", "core": false},
          {"question": "有哪些债务、担保、诉讼和没有入账的负债？", "evidence": "征信报告、担保合同、诉讼查询和函证", "core": true},
          {"question": "关联交易和同业竞争有多少？价格公允吗？", "evidence": "关联方清单和同类交易价格", "core": false},
          {"question": "核心技术和主要资产归公司所有吗？", "evidence": "专利、商标、房产权属和许可协议", "core": false},
          {"question": "资质、税务、环保、用工和数据合规有没有缺口？", "evidence": "许可证、完税证明、处罚记录和社保缴纳情况", "core": false},
          {"question": "关键人员是谁？离开后业务还能运转吗？", "evidence": "劳动合同、竞业限制和激励安排", "core": false},
          {"question": "不看别人的估计，自己从头算一次：市场有多大，能拿到多少？", "evidence": "客户数量、每家愿意付的价格和可能的占有率，逐项写明来源，再和公开数字对照", "core": false},
          {"question": "报价依据什么假设？最坏会损失多少？", "evidence": "财务模型、可比交易和压力情景", "core": true},
          {"question": "签约后怎么管理？怎么退出？", "evidence": "协议里的管理权、决策权和退出条款", "core": false},
          {"question": "哪些问题必须在签约前解决？", "evidence": "列成交割条件，在待办里勾选阻断决议", "core": true}
        ]}
      ]
    }
    """
}
