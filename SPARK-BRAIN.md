# Spark Brain 1.0

[功能清单](docs/产品规格/Spark%20Brain/能力清单.md)　·　[架构图](docs/产品规格/Spark%20Brain/Spark%20Brain.html)　·　[开发计划](docs/产品规格/Spark%20Brain/后续规划.md)　·　[已否决方案清单](docs/产品规格/Spark%20Brain/已否决方案清单.md)　·　[移动端交互原型](design/prototypes/移动端交互重构/Brain/Spark%20Brain.html)　·　[设计规格](design/system/mobile-brain/开发设计说明.md)

**当前进展 · V76**　[原生研究验收与耗时分析](docs/审查记录/Spark%20Brain%20V76%20原生验收.md)　·　[验收协议](docs/审查记录/Spark%20Brain%20V76%20验收协议.md)

本轮 9 分 07 秒交付完整初稿，2 小时 21 分 42 秒完成主要审阅，30 条判断仍有未决反证，保留阶段报告。三个时间目标均未通过。收尾修复了原子研究的来源归档和退修拒收记录，离线回放验证阶段报告不变。下一步优先减少同版原句的重复核查及无关反证分配。

**历史对照 · V74**　[三组数据接口与两端合成样例](contracts/schemas/brain/README.md)　·　[跨主题验收与审查](docs/审查记录/Spark%20Brain%20V74%20跨主题验收.md)

原子管线先保存完整正文，随后核对证据和反证，只修订有问题的判断，并复查修订项及其依赖项。标题和导读需通过终审。轻量立项保留未审状态。新资料只触发复核建议，确认后才切换基线。V74 完成了隔离测试和 V66 账本回放。

**历史对照 · V66 与 V67**　[V67 收敛审阅、分级证据与混合索引](#v67-收敛审阅分级证据与混合索引)　·　　[实测与修复记录](docs/审查记录/Spark%20Brain%20V66%20原生研究实测.md)　·　[各模块交付边界](docs/产品规格/Spark%20Brain/能力清单.md)

V66 的一次本机无人运行在 4 分 02 秒生成完整初稿，13 分 31 秒保留阶段稿，未完成整稿终审和正式签发。实测版本为 `aad8c239`，复裁原段、旧引文隔离和待核依赖修复为 `95ce5660`。后者只做了离线验证。两个版本均保留现有书架、快速复盘、服务端研究项目和长报告功能。

## 研究主题

[V62 交接与验收边界](docs/审查记录/Spark%20Brain%20V62.md)　·　[V61 性能实测](docs/审查记录/Spark%20Brain%20V61.md)　·　[主题页](clients/apple/Shared/Sources/SparkCore/BrainTopicPage.swift)　·　[反证盲读](clients/apple/Shared/Sources/SparkCore/ResearchBlindReading.swift)　·　[逐句依据和未决问题](clients/apple/Shared/Sources/SparkMobile/TopicEvidenceView.swift)

在 Mac 研究主题中可选择「分类型审阅与增量复核（实验）」使用 V66 的审阅流程。原有「联合证据与独立反证（实验）」仍保留。整库自动补证需要显式提供已授权的本机快照。进入研究档案，展开「主题判断与证据关系」，可复查未决事项、判断所依赖的原段、反证去向和历次交付。iPad 和 iPhone 的本机档案复用同一套主题页。

| 批次 | 开发结果与复核记录 |
|---|---|
| [V62](docs/审查记录/Spark%20Brain%20V62%20本机实测.md) | 首轮本机端到端诊断，区分累计耗时和恢复间隔 |
| [V63](docs/审查记录/Spark%20Brain%20V63%20本机实测.md) | 自主选材、反证盲读和分阶段交付，记录冷启动与断点差别 |
| [V64](docs/审查记录/Spark%20Brain%20V64%20离线复核.md) | 复裁绑定、局部补查、按需重建导读 |
| [V65](docs/审查记录/Spark%20Brain%20V65%20主编与证据复核.md) | 逐条退修、作者申诉、主编裁决和暂缓 |
| [V66](docs/审查记录/Spark%20Brain%20V66%20原生研究实测.md) | 命题、同源、补证、签发与调度。审阅收敛和跨题召回仍待解决 |

## V67 收敛审阅、分级证据与混合索引

[V67 实测与适用范围](docs/审查记录/Spark%20Brain%20V67%20架构收敛与混合索引实测.md)

在 Mac 研究主题中新建跟踪主题默认采用「原子证据与分级发布（`.atomic`）」，也可切换为「收敛审阅（`.convergent`）」或原有「联合证据与独立反证（实验）」。进入研究档案，展开「主题判断与证据关系」，可复查未决事项、判断所依赖的原段、行内置信分级（`已核实` / `有条件推论` / `存在未决反证`）、反证去向和历次交付。iPad 和 iPhone 的本机档案复用同一套主题页。

- **阶段 1（收敛与泛化）**：新增 `.convergent` 审阅策略，移除单一主题的定向检索与质证提示词硬编码；[ResearchDirectedSearch.swift](clients/apple/macOS/Sources/SparkMac/ResearchDirectedSearch.swift) 在选材阶段通过 `ResearchRetrieval.expandedWindows` 自动补齐相邻量化窗口；同构模型团队限制最大退修轮次；新增 5 领域合成微基准（[BrainMicroBenchTests.swift](clients/apple/Shared/Tests/SparkCoreTests/BrainMicroBenchTests.swift)、[BrainSearchMicroBenchTests.swift](clients/apple/macOS/Tests/SparkMacTests/BrainSearchMicroBenchTests.swift)）。
- **阶段 2（原子证据与分级发布）**：[ResearchAtomicCards.swift](clients/apple/Shared/Sources/SparkCore/ResearchAtomicCards.swift) 与 [ResearchAtomicPipeline.swift](clients/apple/Shared/Sources/SparkCore/ResearchAtomicPipeline.swift) 引入确定性句子库（`E<p>#S<s>` 整数锚点，零引文抄写）、结构化 `observations` / `analysis` 分离与 `ConfidenceGrade` 行内分级；JSON Schema 约束解码透传至 [LocalTasks.swift](clients/apple/macOS/Sources/SparkMac/LocalTasks.swift)、[ReviewModels.swift](clients/apple/macOS/Sources/SparkMac/ReviewModels.swift)、[ModelConnection.swift](clients/apple/macOS/Sources/SparkMac/ModelConnection.swift)（遇 HTTP 400/422 自动回退）；新增 2–3 次调用的轻量主题卡路径 [ResearchLightweightTopic.swift](clients/apple/Shared/Sources/SparkCore/ResearchLightweightTopic.swift)。
- **阶段 3（持久混合索引与自动监控闭环）**：[BrainProvenanceExtractor.swift](clients/apple/macOS/Sources/SparkMac/BrainProvenanceExtractor.swift) 在收录时零模型提取来源（DOI/arXiv/视频/播客 ID 与外链）及归一化数值；[BrainPersistentIndex.swift](clients/apple/macOS/Sources/SparkMac/BrainPersistentIndex.swift) 提供 SQLite FTS5（中文二元分词 + 英文 + 概念别名）与 Accelerate `vDSP_dotpr` 向量三路 RRF 融合检索，支持同源转述折叠及撤回/折叠级联清除；[BrainAutoMonitor.swift](clients/apple/macOS/Sources/SparkMac/BrainAutoMonitor.swift) 实现零模型增量监控并接入 [BrainTodayPanel.swift](clients/apple/macOS/Sources/SparkMac/BrainTodayPanel.swift)、[ResearchHistory.swift](clients/apple/macOS/Sources/SparkMac/ResearchHistory.swift) 与 [DeepReport.swift](clients/apple/macOS/Sources/SparkMac/DeepReport.swift)。

## 从一篇材料到修订一条判断

| 工作 | 实现位置 | 入口或边界 |
|---|---|---|
| 旧库增量、文档体检 | [迁移工具](tools/spark_delta/) · [使用说明](docs/使用与迁移/旧库增量迁移.md) · [文档检查](clients/apple/macOS/Sources/SparkMac/ResearchInspection.swift) | 手动迁移。保留旧库和目标库中的人工修改。工具不会随应用启动 |
| 检索与选材 | [本机索引](clients/apple/macOS/Sources/SparkMac/ResearchIndex.swift) · [检索](clients/apple/macOS/Sources/SparkMac/ResearchRetrieval.swift) · [候选融合](clients/apple/macOS/Sources/SparkMac/ResearchFusion.swift) | 文档与原段按授权范围进入研究。原文、转述和整理稿应区分 |
| 来源与证据 | [原段](clients/apple/Shared/Sources/SparkCore/ResearchCorpus.swift) · [证据库](clients/apple/Shared/Sources/SparkCore/ResearchEvidenceStore.swift) · [独立观测](clients/apple/Shared/Sources/SparkCore/ObservationReview.swift) | 区分文章、独立证据和研究命题。相同事件被多次转述，不能直接增加独立性 |
| 框架、澄清和思辨 | [研究对话](clients/apple/Shared/Sources/SparkCore/ResearchDialogue.swift) · [框架](clients/apple/macOS/Sources/SparkMac/BrainFraming.swift) | 定方向后组织研究，区分研究主题和项目问题 |
| 精读、反证、写作 | [角色与断点](clients/apple/Shared/Sources/SparkCore/ResearchTeam.swift) · [编排](clients/apple/Shared/Sources/SparkCore/ResearchEditor.swift) · [研究主题](clients/apple/Shared/Sources/SparkCore/ResearchTopic.swift) | 可选并行精读。已验证的回答可从断点恢复 |
| 主编与审阅 | [逐条核查](clients/apple/Shared/Sources/SparkCore/ResearchChallenge.swift) · [分批核查](clients/apple/Shared/Sources/SparkCore/ResearchGroupedReview.swift) · [退修](clients/apple/Shared/Sources/SparkCore/ResearchRepair.swift) · [复核](clients/apple/Shared/Sources/SparkCore/ResearchEditorialAudit.swift) | 分批属于实验选项。漏项、错引需补核，未解决的问题保留在案 |
| 分阶段交付 | [实时进度](clients/apple/Shared/Sources/SparkCore/ResearchStream.swift) · [版本与异议](clients/apple/Shared/Sources/SparkCore/ResearchVersions.swift) · [签发](clients/apple/Shared/Sources/SparkCore/ResearchPublication.swift) | 展示章节、初稿、修订和结论变化。保留草稿、阶段报告和正式报告之间的区分 |
| 持续跟踪 | [统一入口](clients/apple/Shared/Sources/SparkCore/SparkBrain.swift) · [变化](clients/apple/Shared/Sources/SparkCore/BrainChanges.swift) · [今天](clients/apple/Shared/Sources/SparkCore/BrainToday.swift) · [校准](clients/apple/macOS/Sources/SparkMac/ResearchCalibration.swift) | 支持回查历史判断。已读、已处理、证据已改变和用户已确认是不同状态 |

## 客户端交接

**Mac**　从「复盘 → 概览 → 研究主题」进入[研究入口](clients/apple/macOS/Sources/SparkMac/BrainResearchEntry.swift)，可以新建、继续、查看进度、查阅最近交付和研究档案。由资料库持有任务。点击[今天的变化](clients/apple/macOS/Sources/SparkMac/BrainTodayPanel.swift)可以回到研究档案。原有快写和长报告仍在主线入口。

**iPhone 与 iPad**　打开本机资料库，从「复盘 → 研究主题」进入[研究工作区](clients/apple/iOS/Spark/BrainStudyView.swift)。可查找原段、保存框架、查看本机档案和结论变化。研究资料从工具栏展开。后台暂停、切换资料库和读回断点沿用[移动端权限检查](clients/apple/Shared/Sources/SparkMobile/BrainResearch.swift)。云端写作受 `SPARK_BRAIN_MODEL_PREVIEW` 控制，常规构建保持关闭。此次没有替换整个移动端外壳。

移动端设计规格中的旧截图目录属于原型作者的本地验收环境。工作树提供原型源文件、合成场景、单文件原型和配套预览。其他平台保留主线功能。

## 验证和边界

[研究需求](docs/产品规格/研究主题与智能体开发需求.md)　·　[证据与开源选型](reports/Spark%20Brain%20证据质量与开源选型.md)　·　[V50–V57](docs/审查记录/Spark%20Brain%20V50–V57.md)　·　[V58](docs/审查记录/Spark%20Brain%20V58.md)　·　[V60](docs/审查记录/Spark%20Brain%20V60.md)　·　[V61 请求耗时](docs/审查记录/Spark%20Brain%20V61.md)　·　[离线对照工具](tools/brain_compare/README.md)

在工作树根目录执行以下验证。没有显式设置实验环境时，涉及外部材料和模型的测试自动跳过。

```sh
swift test --package-path clients/apple/Shared --filter 'Brain|ObservationReview|Research(Coverage|EditorialAudit|Evidence|Repair|Triage|Versions)'
swift test --package-path clients/apple/macOS --filter 'Brain|DeepReport|OrganizedCaption|Research|ReviewReportExcerpt|TopicSearch'
python3 -B -m unittest discover -s tools/brain_compare -p 'test*.py'
python3 -B -m unittest discover -s tools -p test_replay_research.py
python3 -B -m unittest discover -s tests -p test_spark_delta.py
python3 -B -m unittest discover -s tests -p test_vault_index_audit.py
```

V62 定向验证包括隔离 V58 样本回放。Swift 205 项通过，3 项因未启用全库可见性、离线排名或独立研究实跑环境跳过。研究对照工具 28 项 Python 测试通过。iOS 模拟器预览构建通过，未做设备安装或页面逐项验收。测试结果不代表云端交付达标。

本机资料、原文样本、研究稿、模型回执和授权额度都留在独立实验目录。此前从旧工作区编译的原生引擎在 V61 对照中沿用原二进制，避免中途切换版本。工作树不继承云端调用权限，不启动任何常驻任务。
