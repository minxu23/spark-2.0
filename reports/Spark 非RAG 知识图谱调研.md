# Spark 应按原始出处组织证据

建议先做一张**能从研究判断走回原始出处的图**，保留现有 Obsidian Markdown，在 Mac 本机预先编好目录。一个研究结果即使被转述十次，针对同一个判断也只计一份证据。图中保留十个入口，分别说明哪个是原稿、哪个是译文、谁提出异议。跨语言查找靠有出处的别名，跨主题发现靠有方向的关系，两者都能直接打开整理稿核对。首版用 SQLite 保存关系，优先做同源归组、原段定位和变更追踪。调研的 **32 个 GitHub 仓库**中，最值得组合的是 Wikibase 的多语陈述、DataCite 的版本关系、Argdown 的推论质疑、Hypothesis 的引文定位和 Org-roam 的本机同步。

## 一次访谈有七种版本，证据数仍为一

假设一次访谈留下视频、逐字稿、译文、节目小结和三篇报道。就「受访者当时说过什么」而言，七份材料都指向同一次访谈。就「他说的效果是否真实」而言，七份材料仍然只有一位当事人的说法，**独立验证为零**。若一家媒体另外取得实验日志并完成独立复测，就把复测单独连到效果判断上，原访谈的转述部分仍留在旧组中。这样，一篇文章可以同时包含旧证据和新证据。

建议让研究界面分列「原始出处」「相关文稿」「独立复核」「待核来源」。每个判断分别计数，同一事件在事件表只出现一次。多名独立见证人、不同团队的新测量作为该事件下的观察分列，不把它们展开成多起事件，也不因共属一件事就抹掉互相冲突的证词。论文亦然，同一实验的新闻稿、译稿、预印本和正式版归组。若正式版新增独立实验，仅为新增观察建立新记录。数据复用、交叉引用和同一团队重复发表，需要先核实独立性。

| 资料关系 | Spark 应保存什么 | 对同一判断如何计数 |
|---|---|---|
| 三个不同网址转述同一篇论文 | 三篇文稿各有入口，均指向同一研究的同一实验 | 一份，独立复核零份 |
| 两篇文章题名相同，作者、样本或时间不同 | 两条记录和同名提示 | 保持分开，核清来源再计 |
| 同一论文支持两个不同判断 | 两条判断各自连到真实段落和适用条件 | 各自引用一次，汇总独立出处时去重 |
| 一篇综述提到两项研究，库里缺少其中一项原稿 | 两条被引研究记录，标明可查原文和仅见转述 | 仅见转述的一项单列待核 |
| 更正稿改了分母，未增加新观测 | 同一研究的新版本、更正处和受影响的判断 | 仍是一份，旧数值退出当前结论 |

归组分两步。先用 DOI、arXiv 标识、节目单集 ID、原始视频 ID 和规范化来源链接识别同一作品的多个版本。再核对这些作品背后的事件、实验、底层数据或访谈。不同网址不能证明相互独立，标题相似也不足以自动合并。一个判断只对**已核实的原始出处标识**去重，身份不清时不增加计数。保留每次合并的理由与撤销入口。可对照 [Zotero 的文献查重](https://www.zotero.org/support/duplicate_detection)、[DataCite 的翻译、版本与替代关系](https://datacite-metadata-schema.readthedocs.io/en/4.7/appendices/appendix-1/relationType/) 和 [ORKG 对论文与研究贡献的区分](https://academy.orkg.org/courses/paper-course.html)。

## 两篇 RSI 漏项需要两条不同的查找路径

本机 V36 的四路查询分别使用完整主题、缩写、中文全称和英文全称。合并每路前 80 项后，按标题找到了 13 篇历史样本中的 11 篇。这组数字只衡量旧样本能否被找回，不衡量全库召回率，更不能解释为有 11 份独立证据。以下排名来自同一批资料的本机诊断，不是第三方项目的跑分。

**Anthropic 的《How AI is changing AI research》在原词命中后掉队。** 中文全称排位从第 64 降到第 111，英文全称从第 66 降到第 133，相关词扩展把原本能看到的材料挤出了结果。应给同一个概念设稳定标识，把正文明确给出的 RSI、recursive self-improvement、递归自我改进列入别名表。选中任何一个名称，都能打开同一份完整的原文目录。不同语种和不同版本可按需展开。金融领域的 RSI 另建概念，无法判定时并列待选。文章讨论的工作流变化还需与「是否已形成递归改进」分开判读。可参考 [Wikibase 的多语标签、别名与陈述模型](https://doc.wikimedia.org/Wikibase/master/php/docs_topics_json.html)。

**英国议会要求披露 METR 评估的报道没有直接写出主题词。** 适合浏览的路径是「AI 研发速度 → Anthropic 接受评估 → METR 评估报告 → 证据披露争议」。若只发现两个机构共同出现，先列为待核线索。确认原文确实描述了评估对象、报告和披露要求后，再分别建立这些关系。若库内没有评估报告原件，应将它标成「仅见引用」。报道可以限制我们对公开证据可复核性的判断，**不能据此断言研发没有加速**。[Argdown 的 UNDERCUT 关系](https://argdown.org/argdown-core/enums/RelationType.html)专门表达对推论的质疑，适合处理这种材料。

### 本机试验中，12 篇直接可达，1 篇需沿机构关系查找

本轮另用 Spark 原生 Swift 做了**独立编目试验**，仅处理本机获准的 9,764 份 Markdown，无模型、无向量、不接报告生成。按正文对 RSI 的显式定义找出中英文全称后，453 份正文直接出现缩写或全称。434 份有可归一的来源地址，合为 255 个地址组，19 份来源待核。例如《Why Inference Matters 12x More Than Training | YC Paper Club》的三份稿件指向同一个视频标识。这个例子可以判定同源，**255 个地址组仍不能折算成 255 份独立证据**。

另有 182 份文件通过同段共同出现的名称对进入关联目录。13 个历史标题中，12 个从直接目录可达，余下的英国议会报道能沿 METR 和 Anthropic 共同出现的路径找到。新目录不受每路前 80 项的限制，和旧检索口径不同，不能据此宣称召回率提高。实测覆盖的是目录可达性和同地址归组，尚未验证 182 份关联线索的整体准确度，也没有接入正式应用。

## 借用 GBrain 的时间线，保留 LLM Wiki 的维护规则

YC 的 **Garry Tan** 提供了另一条思路。他的 [GBrain 推荐结构](https://github.com/garrytan/gbrain/blob/master/docs/GBRAIN_RECOMMENDED_SCHEMA.md)把事件、带出处和日期的断言、当前归纳分层。这个结构适合持续跟踪一个主题。某机构修订了估算，可以同时回答「它当时说了什么」「我们何时知道修订」「哪一条判断受影响」。[GBrain 的实际接入代码](https://github.com/garrytan/gstack/blob/main/scripts/resolvers/gbrain.ts)还包含智能体搜索和读取页面的路径。关闭向量功能也不能消除后续的检索合成，因此不接入这套问答流程。

[Karpathy 的 LLM Wiki 原稿](https://gist.github.com/karpathy/442a6bf555914893e9891c11519de94f)提出保留原始资料、维护相互链接的知识页，并以规则规定更新和校验。Spark 可以保留实体页、问题页、变更日志、断链与过时判断检查。目录更新时按明确字段和规则编制页面，查阅时只展示既有记录、关系表和原始文字。**任何关键词、向量、图遍历或智能体查得的结果，都不进入生成模型。** 这也排除了 [Microsoft GraphRAG 的局部查询](https://microsoft.github.io/graphrag/query/local_search/)和用本机模型对搜索结果进行问答的做法。

## 先让每条关系都能重新打开，再决定是否换数据库

建议保留两套互补的目录。Obsidian 首页仍负责精选和阅读路线，正文完整性优先检查已生成的 Markdown 整理稿，常规维护无需重读 PDF。Spark 对完整获准范围独立编目。界面以研究判断为中心，显示事实、观点、假设或待分类，列出观察对象、时间、单位、基线与限定条件。每条关系都标注依据，区分原文明说、人工确认、规则推导和单纯共现。展开时先展示一两步关系及其出处，把支持、反驳、限制和背景分栏。用户能看到两篇文章为何相连，也能知道凭什么不能得出更强的结论。

底层先在 SQLite 建立文档版本、原始出处、概念别名、判断、关系和原段定位记录。同一条关系可以有多份出处。给关系两端和来源建索引，递归查询限制深度并防止绕圈。[SQLite 的图查询示例](https://www.sqlite.org/lang_with.html#queries_against_a_graph)已覆盖双向遍历，[Org-roam 的表结构](https://github.com/org-roam/org-roam/blob/main/org-roam-db.el#L160-L217)及[变更同步](https://github.com/org-roam/org-roam/blob/main/org-roam-db.el#L599-L630)展示了如何以文件指纹维护可重建数据库。原稿、人工确认的关系和修订理由应独立保留，生成的页面和索引可以重建。仅在需要向别的系统交换 RDF 数据或本机性能实测不达标时，再评估专门图存储。

定位时优先复用现有标题和块标识，同时保留文件版本、段内位置、原句及前后文。文稿改动后先核对原位置，再查完整引文。多处匹配或原句丢失要明确提示，禁止静默跳到另一段。可参考 [Hypothesis 的锚点校验实现](https://github.com/hypothesis/client/blob/main/src/annotator/anchoring/html.ts#L27-L103)和 [W3C 引文选择器](https://www.w3.org/TR/annotation-model/#text-quote-selector)。撤权时立即隐藏依赖不可见起点、终点或出处的关系，其他独立来源仍能成立的关系仅保留可见依据。出处撤回与判断被推翻也要分开记录。

## 32 个 GitHub 仓库的适用范围与取舍

以下按使用场景列出全部对照项目。统计口径为 32 个不同仓库，包含 Wikibase、ORKG 前端、SQLite 三个上游镜像和 COCI、Kuzu 两个归档样本。Karpathy 的方法原稿及额外佐证链接不单独计数。2026 年 12 月 29 日复核仓库地址和归档标记，其余 30 个仓库未标记归档，不能据此推断维护频率。许可栏按所列仓库或项目资料标示，未作源码移植或分发许可评估。外部项目均为公开文档和代码调研，未安装跑分。

### 研究论证与溯源 · 11 个

| GitHub 仓库 | 可借鉴的具体机制 | 接入边界与风险 | 许可 |
|---|---|---|---|
| [Wikibase](https://github.com/wikimedia/mediawiki-extensions-Wikibase) | 一实体多语标签，陈述自带限定条件与参考资料 | Gerrit 镜像。[首选排序](https://www.wikidata.org/wiki/Help:Ranking)不代表证据强度 | GPL-2.0+ |
| [Argdown](https://github.com/argdown/argdown) | 明确区分反驳结论与[质疑推理](https://argdown.org/syntax/) | 论证结构需有可查出处 | MIT |
| [Hypothesis Client](https://github.com/hypothesis/client) | 用位置、原句和前后文复核引文 | HTML 定位逻辑需适配 Markdown | BSD-2-Clause |
| [ORKG Frontend](https://github.com/TIBHannover/orkg-frontend) | 将不同论文的贡献放进[同一对照表](https://academy.orkg.org/tutorials/comparison-tutorial-ii.html) | [GitLab](https://gitlab.com/TIBHannover/orkg/orkg-frontend) 只读镜像，许可指前端 | MIT |
| [SEPIO](https://github.com/monarch-initiative/SEPIO-ontology) | 区分主张、证据链、信息项和生成方法 | [领域本体](https://obofoundry.org/ontology/sepio.html)，只借必要关系 | CC BY 3.0 |
| [Carneades 4](https://github.com/carneades/carneades-4) | 显示论证前提、反对理由和累积论证 | 不能依靠形式求解判定事实 | MPL-2.0 |
| [Nanopub Java](https://github.com/Nanopublication/nanopub-java) | [陈述、出处、发布记录分离](https://nanopub.net/guidelines/working_draft/) | 参考的是规范草案，无需引入 Java 服务 | MIT |
| [Zotero](https://github.com/zotero/zotero) | 多字段查重，保留分类与标签 | 文献重复和实验重复需要分别检查 | AGPL-3.0 |
| [DataCite Schema](https://github.com/datacite/schema) | 翻译、同一内容、版本和替代各用一种关系 | 标准提供关系名称，归属仍需核验 | 统一许可待核 |
| [PROV Python](https://github.com/trungdong/prov) | [W3C PROV](https://www.w3.org/TR/prov-o/) 的派生、修订、参与者与失效 | 来源链本身无法判断内容真伪 | MIT |
| [OpenCitations COCI](https://github.com/opencitations/coci) | DOI 引用方向与跨文献连接 | 已归档。被引用不等于被支持 | ISC |

### 个人知识库与 Markdown 导航 · 10 个

| GitHub 仓库 | 可借鉴的具体机制 | 接入边界与风险 | 许可 |
|---|---|---|---|
| [Breadcrumbs](https://github.com/michaelpporter/breadcrumbs) | [关系类型、方向、显式和推导来源](https://breadcrumbs-docs.michaelpporter.com/concepts/) | 视图有展示上限，不用于完整性统计 | MIT |
| [Dataview](https://github.com/blacksmithgu/obsidian-dataview) | [监听解析、改名和删除](https://github.com/blacksmithgu/obsidian-dataview/blob/master/src/data-index/index.ts#L95-L117)，更新元数据 | 依赖 Obsidian 事件，原生端需自行对账 | MIT |
| [Foam](https://github.com/foambubble/foam) | [标题、块锚点和反链解析](https://docs.foam.md/features/wikilinks/) | 关闭自动改写链接，核验重名解析差异 | MIT |
| [ExcaliBrain](https://github.com/zsviczian/excalibrain) | 围绕当前条目区分父、子、同伴 | 依赖 Dataview 与 Excalidraw，引用方向不表示因果 | MIT |
| [Juggl](https://github.com/HEmile/juggl) | [局部图展开与保存工作区](https://github.com/HEmile/juggl/blob/main/README.md#L19-L38) | 只借浏览方式，不据连线得出结论 | GPL-3.0 |
| [Org-roam](https://github.com/org-roam/org-roam) | 文件指纹、稳定节点、别名、引文位置和增量同步 | 源文件为 Org，Spark 继续解析 Markdown | GPL-3.0+ |
| [Logseq](https://github.com/logseq/logseq) | [页面与块共享属性](https://github.com/logseq/docs/blob/master/db-version.md#properties) | 数据库版与旧文件图不同，不直接迁库 | AGPL-3.0 |
| [思源 SiYuan](https://github.com/siyuan-note/siyuan) | 块级双链、嵌入和细粒度引用 | [普通笔记本使用 .sy](https://github.com/siyuan-note/siyuan/blob/master/README.md#L490-L501)，不替换 Markdown | AGPL-3.0 |
| [Trilium](https://github.com/TriliumNext/Trilium) | 同一笔记挂在多个主题下，统一追踪版本 | 不接可选 AI 助手 | AGPL-3.0 |
| [Semantic MediaWiki](https://github.com/SemanticMediaWiki/SemanticMediaWiki) | 同一处结构化记录支撑多个视图 | 依赖 MediaWiki 环境 | GPL-2.0+ |

### 目录编制、维护与运行边界 · 11 个

| GitHub 仓库 | 可借鉴的具体机制 | 接入边界与风险 | 许可 |
|---|---|---|---|
| [GBrain](https://github.com/garrytan/gbrain) | 时间线、带出处的断言、[关系权限](https://github.com/garrytan/gbrain/blob/master/docs/architecture/KEY_FILES.md) | 只借数据设计，排除智能体查找合成 | MIT |
| [llm_wiki](https://github.com/nashsu/llm_wiki) | 增量导入，撤回来源后保留仍有依据的实体 | [关闭向量仍有上下文组装](https://raw.githubusercontent.com/nashsu/llm_wiki/main/README.md)，排除问答 | GPL-3.0 |
| [Graphiti](https://github.com/getzep/graphiti) | [区分事实有效期与系统记录时间](https://github.com/getzep/graphiti/blob/main/graphiti_core/edges.py) | 运行链依赖模型与嵌入，只借时间字段 | Apache-2.0 |
| [Microsoft GraphRAG](https://github.com/microsoft/graphrag) | 作为排除边界的对照 | 关系及原文进入模型上下文，整条链排除 | MIT |
| [Quartz](https://github.com/jackyzha0/quartz) | [编译内容映射和静态页面](https://github.com/jackyzha0/quartz/blob/v5/docs/advanced/architecture.md) | 不发布私人库，需另验局部重建范围 | MIT |
| [lychee](https://github.com/lycheeverse/lychee) | [离线检查链接与片段](https://github.com/lycheeverse/lychee/blob/master/lychee.example.toml) | 不覆盖所有 Obsidian 插件语法 | MIT 或 Apache-2.0 |
| [OpenRefine](https://github.com/OpenRefine/OpenRefine) | [相似项聚类后再决定是否合并](https://openrefine.org/docs/manual/cellediting) | 不外发私有资料做实体对齐，拼写相似仅是线索 | BSD-3-Clause |
| [SQLite](https://github.com/sqlite/sqlite) | 双向索引、递归查询和[事务回滚](https://sqlite.org/lang_transaction.html) | Fossil 镜像。需限制遍历范围并验证更新性能 | 公有领域 |
| [Oxigraph](https://github.com/oxigraph/oxigraph) | RDF 存储及 SPARQL 交换 | 有互操作需求再评估，先实测性能 | MIT 或 Apache-2.0 |
| [Cytoscape.js](https://github.com/cytoscape/cytoscape.js) | [按类型过滤、交互与图遍历](https://js.cytoscape.org/) | 只负责图的呈现与分析 | 核心 MIT |
| [Kuzu](https://github.com/kuzudb/kuzu) | 嵌入式属性图的历史设计 | 主仓已归档，不作首版依赖 | MIT |

## 结论　先验收证据独立性，再扩大关联范围

首轮验收围绕同一个判断，逐次增加、修订和撤回资料。就「受访者在何时说了什么」给同一访谈加十份转载，原始出处应仍为一份。再加入一份带原始记录的独立复测，只给它实际检验的判断增加一次复核。让两篇同名论文使用不同数据，再把同一研究的新版本改掉分母。系统应保留两篇同名论文的独立身份，只将依赖旧分母的判断标为待核。最后撤回一个来源，检查页面、关系、缓存和导出中是否仍能看到已失权的内容，并比对增量更新与全量重建。

下一轮把历史样本留作回归检查，另取未参与规则设计的中英文主题，盲审原段定位、同名误合并、同源重复计数、无关关联和错误推论。**能解释一份材料为何只算一次、另一份材料为何足以改变判断，才是这张图最有价值的能力。**
