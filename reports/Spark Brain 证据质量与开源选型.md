# 让 Spark Brain 说清证据怎样改变结论

> 四批实验已纳入 [Spark Brain 统一开发计划](../docs/产品规格/Spark%20Brain/后续规划.md) 的 V50A、V50B、V51 和 V52。本文保留实验设计、案例复核与选型依据，后续开发顺序和验收条件以统一计划为准。

建议保留本机 Swift 和 SQLite，**先让每条足以改变结论的材料都有处理结果，再按实测漏项扩充检索**。V49.2 的 RSI 报告有 24/25 条正文判断获充分引文支持，但事后盲评认定的两段反证都未被引用，也缺少逐条取舍理由。这两项结果可以同时成立，因为核查已引用的原文，无法发现被遗漏的挑战。解决办法是从问题向前追踪必答点和异议，再从成稿向后核对每个命题的出处、独立观测和适用条件。开源选型优先试用 ir_measures 做离线评测，借鉴 SciFact 和 ALCE 设计核查，首个检索对照选 SQLite FTS5。以下以冻结记录和现有代码为依据，方案与验收门槛均为建议，未改动业务代码、原始资料或排期。（[逐项复核](../research_notes/Spark%20Brain%20证据质量与开源选型/结论与引文核查.md)）

## 一、冻结案例中，三章合起来看到了 71 段，关键一章仍少了一段

《面向 RSI 的 Infra》研究的是局部改进能否缩短整轮研发时间，并在下一代持续生效。该次选材范围为符合当轮授权与可见性条件的 **5,691 篇、239,413 段**。五轮检索命中 315 篇，118 个候选位对应 101 篇，选入 34 篇。最后一轮仍新增 8 篇，四个子问题均未满足预设的正向实验与异源质疑条件，随后用尽预算。另查 13 篇历史样本，2 篇受限，2 篇未命中，2 篇展示后未取，7 篇入选，最终引用其中 2 篇。历史样本只帮助定位损失，不能据此算全库召回率。（[检索与选材复算](../research_notes/Spark%20Brain%20证据质量与开源选型/资料遗漏与检索评估.md) · [停止条件](../clients/apple/macOS/Sources/SparkMac/ResearchInvestigation.swift#L93-L114)）

|阶段|按本报告 E 编号去重|这一步能说明什么|
|---|---:|---|
|R1–5 精读|102 → 71|每篇取 3 个原文窗口。舍弃的 31 段里，事后盲评认为 7 段可用，其中 4 段直接相关|
|R6 底稿、R7 反方、R8 分章|各 29，集合相同|按来源交错，在 15,500 字符内整段装入。其余 42 段中有 28 段可用，其中 9 段直接相关|
|R8 章优先清单|3、5、7，合计 15|只决定优先顺序，未列入的段落仍能进入写作|
|R9–11 三章初稿输入|33、34、32，并集 **71**|每章从 23,200 字符扣除提纲和笔记，再依次取优先段、全书未展示段和池内余段。前述 42 段全部重新出现|
|交付正文与 R50 终审|16 段，来自 13 篇|正文引用的 16 段中 14 段可用，含 8 段直接相关。终审收到这 16 段原文和反方意见|

这里按请求中实际出现的完整原文计数，单独提到 E 号不算送达。**71 → 29 是共同简报的范围，三章重新从精读池取材**。不同章节可以重读同一段，任何一章都没有独自读到全部 71 段。（[简报装载](../clients/apple/Shared/Sources/SparkCore/ResearchEditor.swift#L144-L169) · [分章](../clients/apple/Shared/Sources/SparkCore/ResearchPublication.swift#L75-L96) · [写作选段](../clients/apple/Shared/Sources/SparkCore/ResearchTopic.swift#L113-L125) · [逐请求核对](../research_notes/Spark%20Brain%20证据质量与开源选型/资料遗漏与检索评估.md)）

**E49 与 E67 初筛均为作者陈述、边界，事后才被评为 3 分反证。** 两段均由 R3 选中，进入上述三份共同输入。底稿和反方答复未点名两段，主编也未列为优先。第一章收到两段，第二章初写均未收到，第二章修订 R31 又收到两段。第三章讨论跨代加速，初写只收到 E49。两个编号从未进入各版正文或导读的引文，终审也没有两段原文。日志能证明材料可见，无法证明模型为何舍弃。（[原段、章节和版本复核](../research_notes/Spark%20Brain%20证据质量与开源选型/结论与引文核查.md)）

|材料|建议交给第三章处理的具体问题|可以写到哪一步|
|---|---|---|
|E49，反证检索找到|C3.9 单轮周期是否计入数据制作与返工|受访者自述小模型项目约两周中有约 12 天做数据，还需反复人工检查。可作为成本边界，不能把 12 天全算成人工审核，或据此外推其他团队|
|E67，主题检索找到|C3.10 局部成功能否推广到更大规模|受访者称有些方案扩展失败，也有简单、反馈可闭合的方案能扩展。应保留两面，收窄普遍推广的判断。缺同口径多代周期对照，仍无法裁决持续加速假设|

因此，**0/2 引用提示要追查取舍，不能推断两条结论错误**。同样，24/25 的分母是可能包含多个分句的正文判断，衡量所引材料的支持度。复验沿用前 33 步，20 条沿用锁定评分，仅重评 5 条，写作与盲评使用同一模型的不同会话。这是一组流程诊断，不能估计事实准确率或独立重跑成功率。（[复验边界](../research_notes/Spark%20Brain%20证据质量与开源选型/结论与引文核查.md)）

## 二、解决方案从问题追到原始观测，再从成稿反查遗漏

**资料遗漏要逐步定位。** 为每个子问题预先登记必答点、竞争解释和什么结果会改变判断。保留现有中文双字、英文词、中英别名和同语种重排，中英各查正向、失败和限制条件。每路记录原始排名、合并后位置、未取原因、窗口完整性和停止原因。反方先不看作者答案和初筛方向，分批扫过整个精读池，再抽查精读淘汰段、候选未取篇及候选外样本。受限、转写截断、预算耗尽分别显示，不能写成库中没有证据。（[索引](../clients/apple/macOS/Sources/SparkMac/ResearchIndex.swift#L259-L290) · [排序](../clients/apple/macOS/Sources/SparkMac/ResearchRanking.swift#L286-L371) · [融合](../clients/apple/macOS/Sources/SparkMac/ResearchFusion.swift#L9-L89)）

**来源可信度随主张而变。** 给每个版本记录谁在何时以什么身份披露、原件能否定位、方法和数据是否可见、利益关系、勘误及最后核查时间。发言可定位到说话人和音视频时段，关键数字或否定词有疑义时回听。厂商公告可以证明承诺内容，兑现程度还需同口径实测。摘要和缺方法的转述可供补查。对整体结论再问偏倚、不一致、间接性和不确定性，避免用刊名或转发量折算总分。（[来源复核设计](../research_notes/Spark%20Brain%20证据质量与开源选型/来源与独立性.md) · [Cochrane 第 14 章](https://www.cochrane.org/authors/handbooks-and-manuals/handbook/current/chapter-14)）

**独立性按命题所依赖的原始观测判断。** 现有 E 号只在报告内定位摘录。当前 Mac 归档未传入已核实来源，已有观测键又包含判断编号。冻结选材仅 1/34 篇带模型来源键，不能把不同网址、作者或模型意见直接当作独立验证。（[归档入口](../clients/apple/macOS/Sources/SparkMac/DeepReport.swift#L143-L155) · [观测键](../clients/apple/Shared/Sources/SparkCore/ResearchEvidence.swift#L58-L100) · [案例记录](../research_notes/Spark%20Brain%20证据质量与开源选型/结论与引文核查.md)）

建议在本机档案中为一次测量、实验或原始发言赋予跨报告稳定的 `observationID`，把文档版本、作品、研究与样本、观测、原文锚点、命题多对多关联。记录对象、时点、基线、指标、单位及共享数据、对照和团队。论文、译文、海报和播客复述同一张表，保留四份出处，计一次观测。两个团队在同一测试集重跑，记两次运行、一个测试集，跨场景泛化仍待验证。同篇不同样本可分开，重叠未知时标未核实。逐组移除主要数据来源后若判断翻转，正文应说明依赖。（[多份报告](https://www.cochrane.org/authors/handbooks-and-manuals/handbook/current/chapter-05) · [共享对照](https://www.cochrane.org/authors/handbooks-and-manuals/handbook/current/chapter-23)）

**每条重要异议必须有去向。** 记录目标命题、原段、比较条件、影响方向、责任章节、处置理由和复核人。相同条件下独立实验得出相反结果，应并列冲突或收窄结论。换了负载的失败可注明不可比，同源可合并，均保留依据。找不到目标章交主编，空间不足拆批重送。能动摇主结论的异议尚未解决时，公开分歧并降级判断，无法交代影响则保留草稿。

**签发时做两次不同的检查。** 一路把成稿拆成可分别核验的命题，只取各自引文，查主体、归属、分母、因果方向和限定词，分别核对单段、联合支持及移除某段后的变化。譬如 C3.5 中 E52 支持试点对模型用途的限制，记录授权和首次使用时间属于研究者建议，应分开标注。另一路从必答点与未引原文独立提出最强异议，再看主编处置。修订后沿依赖重查标题、摘要和洞见，防止把未披露改成未测量，把充分条件写成必要条件。（[现有引文核查](../clients/apple/Shared/Sources/SparkCore/ResearchAdjudication.swift#L75) · [复读机制](../clients/apple/Shared/Sources/SparkCore/ResearchEditorialAudit.swift#L165) · [C3.5 复核](../research_notes/Spark%20Brain%20证据质量与开源选型/结论与引文核查.md)）

复核决定可撤销，SQLite 反查表只存标识、位置及指纹，索引失败可从档案重建。转载下架只标本地不可用，外部撤稿须核对原通知，暂停相关版本的实证用途。更正一项数值时只重审相关观测、排除理由和下游判断。撤权后停止取材，旧稿保留版本记录。（[存储边界](../clients/apple/Shared/Sources/SparkCore/ResearchEvidenceStore.swift#L5-L20) · [Spark Brain 变更判断](../clients/apple/Shared/Sources/SparkCore/SparkBrain.swift#L33-L105) · [现有校准](../docs/产品规格/研究证据库与校准实现.md)）

## 三、先验收遗漏和误判，再决定是否增加运行成本

以下为建议的依赖顺序。先锁定可见语料快照、问题、分段、模型、每路前 80 名、合并后 24 个展示位、阅读量与总调用预算。旧 16 对中英探针中，目标进前 24 名的组数按任一语言算为 16/16，要求两种语言都命中则为 13/16。探针和选材的索引范围不同，这些旧题和 RSI 只作回归。（[对照口径](../research_notes/Spark%20Brain%20证据质量与开源选型/资料遗漏与检索评估.md)）

|批次与前置条件|怎么验收|失败处理|
|---|---|---|
|第一批，固定记录与交接|只读回放精确复现 102、71、29、三章并集 71 和 16。给 E49、E67 各补一份模拟处置，验证整段、片段、仅编号、未送达可区分|旧记录缺理由显示未知。模拟决定与历史分开，禁止把回放算新实验|
|第二批，交接可追后核实观测|建议至少 60 组公开或合成样例，含译文、同名异作、共享样本、独立复现、更正和撤稿。复制十次不增证，解除误合并能复原，撤稿影响不漏报|固定用例出现重复计票、误撤原件或越权读取即停。另报候选漏报、错误合并、误认独立及待核率|
|第三批，观测可核后比较写审|对同一精读池比较原流程、只加异议分派、只加逐命题核查、两者都加。注入单位替换、建议写成已实施、相关写成因果，配对保留正确句|漏掉决定性冲突、硬性错引或数字方向颠倒须纠正或降级。分别报漏检与误杀，平均分不能抵消|
|第四批，写审稳定后测检索|Swift 基线先加中英分路，再增 FTS5，再测中文词典。另从分路版单独加多语向量，全范围重新取材，再跑到成稿|预先锁定单语允许回退、耗时和内存上限。跨语言独立来源召回增益的配对 95% 区间下界须大于零且满足限制，否则保留原路线|

**盲评需独立于成稿。** 按主题、事件和原始来源整组留出，译文与转载不可跨组，另留较晚的新资料。覆盖双向跨语言、无共同词、缩写歧义、口述、无答案题。两人先独立标必答点、等价证据组、重要异议和应保留的未知，第三人裁决。作者看不到标签，评分者看不到版本和旧裁决。各路线前列合池盲判，并分层抽查池外样本，未判项保留未知。

逐题并列报告已判比例、已判集合内的独立来源召回、正确回答的必答点占比、充分支持命题占全部需证命题的比例，以及正确处理异议占全部预标重要异议的比例。后者要含系统未发现的异议。另报可答却拒答、未披露冲突和无答案误报。按主题配对重采样，样本不足不启用。分别计建索引与查询时间、进程峰值内存、每百条复核分钟数、模型输入输出与失败重试费用，比较同预算质量和同质量成本。（[盲评与指标](../research_notes/Spark%20Brain%20证据质量与开源选型/结论与引文核查.md) · [来源样例](../research_notes/Spark%20Brain%20证据质量与开源选型/来源与独立性.md)）

## 四、独立调研 14 个候选，先用评测工具，按缺口增加依赖

以下按任务核查了 **13 个软件项目或组件和 1 个开放权重模型**，含公有领域的 SQLite。许可按所链接仓库或模型卡列示，分发前仍需逐版本核对依赖、词典、权重和数据。除下述合成分词实验外，结果来自文档、源码与冻结记录核查，未安装新项目或用真实 Obsidian 库跑新基准。

|候选与一手资料|许可|能解决什么，建议怎么用|
|---|---|---|
|[ir_measures](https://ir-measur.es/en/latest/measures.html)|[Apache-2.0](https://github.com/terrierteam/ir_measures/blob/main/LICENSE.txt)|**优先离线用**。按题算排序、召回和已判比例。仅导出匿名编号、等级和分数，Python 留在测试侧|
|[SciFact](https://github.com/allenai/scifact/blob/master/doc/data.md)|[代码 Apache-2.0](https://github.com/allenai/scifact/blob/master/LICENSE.md)|**借鉴证据句组**。多句合起来核对归属、结果和限制。标注 CC BY 4.0，摘要 ODC-By 1.0|
|[ALCE](https://github.com/princeton-nlp/ALCE/blob/main/eval.py)|[MIT](https://github.com/princeton-nlp/ALCE/blob/main/LICENSE)|**借鉴联合与逐条移除检查**。保留中文跨行限定，不能把可互替的独立复现当冗余|
|[SQLite FTS5](https://sqlite.org/fts5.html#tokenizers)|[公有领域](https://sqlite.org/copyright.html)|**首个检索对照**。双字、英文词和别名预切分后跑 BM25，按名次融合。单建临时索引，保留原文偏移和撤权失效机制|
|[cppjieba](https://github.com/yanyiwu/cppjieba)|[MIT](https://github.com/yanyiwu/cppjieba/blob/master/LICENSE)|专业词漏查时测搜索分词和用户词典，保留双字兜底。需 C++ 桥接，不能解决跨语翻译|
|[multilingual-e5-small](https://huggingface.co/intfloat/multilingual-e5-small)|模型卡 MIT|无共同词时单独召回，避免只重排词法命中。需测长窗截断、模型转换与内存|
|[ASReview](https://github.com/asreview/asreview)|[Apache-2.0](https://github.com/asreview/asreview/blob/main/LICENSE)|有标签后模拟主动学习筛查，测固定阅读量下新增反例。无法找回候选池外材料|
|[GROBID](https://grobid.readthedocs.io/en/latest/Grobid-service/)|[Apache-2.0](https://github.com/grobidOrg/grobid)|PDF 缺方法或题录时试本地解析，禁外连并关闭题头、引文和资助补全。失败退回原件定位|
|[ASySD](https://camaradesuk.github.io/ASySD/reference/dedup_citations.html)|[GPL ≥3 加许可文件](https://raw.githubusercontent.com/camaradesuk/ASySD/master/DESCRIPTION)|只在副本做书目去重对照，保留原记录映射。题录匹配无法判断实验是否同源|
|[OpenRefine](https://openrefine.org/docs/technical-reference/clustering-in-depth)|[BSD-3-Clause](https://github.com/OpenRefine/OpenRefine)|离线整理人名、机构别名。字面聚类供人确认，关闭外部对账|
|[Splink](https://github.com/moj-analytical-services/splink)|MIT|多字段完整且规则漏报多时，按分组候选做概率匹配，单独测分组漏失。仅有标题时暂缓|
|[RAGChecker](https://github.com/amazon-science/RAGChecker/blob/main/ragchecker/metrics.py)|[Apache-2.0](https://github.com/amazon-science/RAGChecker/blob/main/LICENSE)|借鉴分阶段诊断，区分未检出与检出后未利用。完整评测需参考答案和模型预算|
|[VeriScore](https://github.com/Yixiao-Song/VeriScore)|[Apache-2.0](https://github.com/Yixiao-Song/VeriScore/blob/main/LICENSE)|借鉴可核验命题提取，另保留中文归属和假设。私有库不启用外部搜索|
|[PaperQA2](https://github.com/Future-House/paper-qa)|[Apache-2.0](https://github.com/Future-House/paper-qa/blob/main/LICENSE)|限公开论文对照，测换词补查与带引文综合。外部嵌入和书目服务需单独控制|

**实测与估算分开。** 在 SQLite 3.54.1 内存库，原句“算力预算下降”用 unicode61 或 trigram 搜“预算”均未命中，先切成“算力 预算 下降”再用 unicode61 可命中。这个小试只验证分词边界。按 239,413 段、每段 384 维、每维两字节估算，向量约 **175.4 MiB**，另计模型、索引和长段切分。目标 Mac 的编译选项、速度及净收益仍待验证。（[实验方法](../research_notes/Spark%20Brain%20证据质量与开源选型/资料遗漏与检索评估.md) · [模型卡](https://huggingface.co/intfloat/multilingual-e5-small)）

**标准和数据服务另列。** [W3C PROV-O](https://www.w3.org/TR/prov-o/) 提供引用、修订和衍生关系词汇。[Crossref](https://www.crossref.org/documentation/schema-library/markup-guide-metadata-segments/relationships/) 提供作品关系，[Retraction Watch](https://www.crossref.org/documentation/retrieve-metadata/retraction-watch/) 提供撤稿等通知，其数据库[标为 CC0](https://www.crossref.org/documentation/retrieve-metadata/)，摘要权利另计。获准后可整表下载、本地匹配 DOI，未命中只表示当次未查到。逐篇联网查询或发送私人材料需另有授权。

## 结论

下一次 RSI 回归，最有价值的新结果是能从“跨代持续加速尚待验证”点回 E67，看到它挑战了哪一步推断、为什么尚不足以裁决，以及下一份同口径数据会怎样改变判断。即使正文引用数仍为 16，读者也能据此区分研究者审过后保留的分歧，和流程中无人处理的遗漏。
