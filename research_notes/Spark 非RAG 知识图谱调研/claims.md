# 研究论证、多语实体和证据溯源

## 哪些项目能把概念、判断、出处和异议分开

### Takeaway
建议先研究 Wikibase 的多语言实体与限定条件、Argdown 的论证关系、Hypothesis 的锚点复核，以及 ORKG 的研究对照表。四者分别解决名称不一、质疑目标不清、证据无法重开、论文缺乏可比性。下列 11 个独立项目的 GitHub 元数据均已核查。除 COCI 外，其余十个均未标记为 archived，未归档不等于近期活跃。两项是镜像。这里只考察指定的非 RAG 机制，未在 Spark 安装这些系统，也不建议将搜索结果送给生成模型。

### Cited Findings
- **1. Wikibase**。Wikidata 使用的知识库软件。GitHub 是 Gerrit 镜像，GPL-2.0-or-later。一个实体每种语言可有标签、说明和多个别名。相同属性允许多条陈述，每条有独立 ID、主要取值、限定条件和多个参考资料。测量时间可作限定条件。preferred、normal、deprecated 影响默认取值，不能当成证据质量分。已过时与被判错应分开。不同说法可保留并指出争议方。见 [GitHub 镜像](https://github.com/wikimedia/mediawiki-extensions-Wikibase)、[许可证元数据](https://github.com/wikimedia/mediawiki-extensions-Wikibase/blob/master/composer.json)、[官方 JSON 模型的 Labels、Statements 和 References](https://doc.wikimedia.org/Wikibase/master/php/docs_topics_json.html)、[Wikidata 排名说明](https://www.wikidata.org/wiki/Help:Ranking)。
- **2. Argdown**。MIT。纯文本论证语言及工具链。RelationType 区分支持、攻击、对推论的质疑、蕴含、相反和矛盾。UNDERCUT 的目标可以是推理步骤本身。语法根据关系两端是陈述、论证还是推论来决定语义，避免把所有负面材料都装进一条“反对”边。见 [仓库](https://github.com/argdown/argdown)、[类型枚举与语义说明](https://argdown.org/argdown-core/enums/RelationType.html)、[原生语法与显式标识](https://argdown.org/syntax/)。
- **3. Hypothesis Client**。网页批注客户端，许可证文本为 BSD 两条款。HTML 锚定代码先尝试 Range，再尝试文本位置，这两步在有原引文时检查实际文字是否一致。失败后才尝试引文匹配，位置可作为提示。W3C TextQuoteSelector 还允许保留原句前后文。见 [仓库](https://github.com/hypothesis/client)、[实现约第 27 至 103 行](https://github.com/hypothesis/client/blob/main/src/annotator/anchoring/html.ts#L27-L103)、[许可原文](https://raw.githubusercontent.com/hypothesis/client/main/LICENSE)、[W3C 选择器](https://www.w3.org/TR/annotation-model/#text-quote-selector)。
- **4. ORKG Frontend**。Open Research Knowledge Graph 的 MIT 前端，GitHub 页面自述为只读镜像，主开发在 GitLab。官方课程将论文和研究贡献分开，同一论文可有多项贡献。贡献编辑器能按题名或 DOI 选择论文，与其他论文的贡献放在同一张比较表中。见 [GitHub 镜像](https://github.com/TIBHannover/orkg-frontend)、[主仓库](https://gitlab.com/TIBHannover/orkg/orkg-frontend)、[论文与贡献课程](https://academy.orkg.org/courses/paper-course.html)、[对照表教程](https://academy.orkg.org/tutorials/comparison-tutorial-ii.html)。
- **5. SEPIO Ontology**。证据与溯源本体，OBO Foundry 标注 CC BY 3.0。区分科学主张、相对独立的证据链、组成证据链的信息项，以及生成信息的方法、工具和人员。维护者对 evidence line 的定义有过讨论，讨论本身不能当作最终规范。见 [仓库](https://github.com/monarch-initiative/SEPIO-ontology)、[OBO 项目页及许可](https://obofoundry.org/ontology/sepio.html)、[证据链定义讨论](https://github.com/monarch-initiative/SEPIO-ontology/issues/16)。
- **6. Carneades 4**。MPL-2.0。结构化论证分析系统，包含 CAES 评估器、抽象论证框架求解器，支持循环论证图和累积论证，支持 YAML、AIF 等输入和 GraphML 等导出。适合参考如何显示一项推论的前提和争点。形式化判定不自动对应真实世界事实。见 [仓库及功能说明](https://github.com/carneades/carneades-4)。
- **7. Nanopub Java**。MIT，基于 RDF4J 的 Java 实现。Nanopublication 规范把“陈述”“支持或产生该陈述的出处”“这条知识记录自身的创建与发布信息”分开，允许记录假设、观点、负结果。引用的是工作草案。见 [仓库](https://github.com/Nanopublication/nanopub-java)、[规范草案](https://nanopub.net/guidelines/working_draft/)。

### Inferences
- 对 Spark，给“递归自我改进”独立概念 ID，保留 RSI、英文全称和中文变体，并记录别名来源、语言和适用领域。金融同名缩写归入不同实体。“AI 研发自动化”和“研发加速评估”属相关议题，不能宣布其为递归自我改进的同义词。
- 给每一判断保留陈述 ID、提出者、提出时点、适用对象、测量口径、前提和状态。精确数字还需单位、基线、分母、时期。资料引文应标记支持、反驳、限定、质疑推论、背景五类之一，允许同一篇文献中的不同原段承担不同角色。
- 以上是针对本会话已说明的两篇漏项提出的示例。Anthropic 文章可挂在“研究工作流发生了什么变化”问题下。工作流变化不能单独证明递归改进成立。英国议会与 METR 报道可沿“研发加速判断 → 评估主体 → 评估公开程度与复核限制”查到。删除证据的报道动摇的是外界独立复核的能力，不能直接反驳研发加速。这两篇的判读须以现有本机整理稿为准，本调研未重读用户文档。

### Gaps
- 未见上述单一项目能在不建立领域规则、人工作出判断的情况下，可靠识别任意报道的独立实验来源、建立中英文歧义消解或给事实自动分级。SEPIO 与 Carneades 只能作为语义与推理建模参考。Hypothesis 针对 HTML 的实现不能当成已支持 Spark 原生 Markdown。ORKG 的前端许可不能概括后端或托管服务。

## 版本、转载和更正如何避免重复计票

### Takeaway
建议把“相同资料的不同版本”和“相同研究的不同报道”分开。只要有段落重排、正文更正或访问权限改变，就沿依赖关系标记受影响的判断，保留历史版本与待核状态。

### Cited Findings
- **8. Zotero**。AGPLv3。官方文档说明重复识别会参考题名、DOI、ISBN，还会在相应条件下比较出版年份、作者。合并记录时保留分类和标签。适合作为作品级候选识别与保全来源的范例。见 [仓库](https://github.com/zotero/zotero)、[许可证](https://github.com/zotero/zotero/blob/main/COPYING)、[重复识别与合并说明](https://www.zotero.org/support/duplicate_detection)。
- **9. DataCite Metadata Schema**。官方元数据模式仓库，含示例和文档。4.7 版的 relationType 将 IsTranslationOf、IsIdenticalTo、IsVersionOf、IsNewVersionOf、IsObsoletedBy 与一般引用分开。见 [仓库](https://github.com/datacite/schema)、[关系名与定义](https://datacite-metadata-schema.readthedocs.io/en/4.7/appendices/appendix-1/relationType/)。本轮未核实适用于仓库全部代码与文档的统一许可证。
- **10. PROV Python**。MIT 的 W3C PROV 数据模型实现。W3C PROV-O 表达实体、活动、参与者，以及派生、修订、失效和替代表示等关系。可用于回答“哪个版本、经过哪步、由谁产生”。见 [仓库](https://github.com/trungdong/prov)、[W3C PROV-O 规范](https://www.w3.org/TR/prov-o/)。
- **11. OpenCitations COCI**。ISC。记录 Crossref 开放 DOI 之间的引用。仓库页显示 2026 年 4 月 27 日归档，GitHub 元数据也显示已归档，只作为历史数据结构样本。文献层引用边无法独立说明是支持、反驳还是背景。见 [仓库及归档状态](https://github.com/opencitations/coci)。

### Inferences
- 文件路径 → 文件版本 → 作品 → 研究或观测 → 陈述，五层可以分别计数。译稿、摘要、录音稿、原 PDF 保留各自入口。同一个调查的报道和转载放在同一来源组，同一份论文中的两次独立研究可以有两个观测 ID。未知独立性标待核，既不物理合并笔记，也不累加为独立证据。
- 证据锚点保存版本、稳定章节、段号、段内偏移、原句和前后文指纹。重开时先核验原位，再查原句，重复匹配、缺失或语义发生修订则标记待核，禁止无提示漂移。版本替换可沿“原段 → 判断 → 洞见 → 报告章节”找出需复核范围。
- 纯非 RAG 路径可以在入库或定期整理时维护可读的实体页、问题页、判断页、资料页及类型化反链。查阅时只做实体选择、显式关系遍历、条件筛选、静态对照、原文跳转，无需把检索结果发给生成模型。分开记录从主题能走到哪些资料、哪些有可核证原段、哪些对论证有独立贡献。

### Gaps
- 许可证只记录项目公开标示，未就直接复制代码、分发或商用做法律判断。尚未实测全库运行速度、各平台部署或真实身份消歧。本调研没有实施数据迁移。归档只针对 COCI 这一仓库，不推断 OpenCitations 整体状态。
