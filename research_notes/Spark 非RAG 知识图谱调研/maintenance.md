# 知识图谱的离线编译、变更追踪与非 RAG 边界

## Garry Tan 与 Karpathy 的做法哪些能保留

### Takeaway

最值得借用的设计是把原始记录、可维护的概念卡与可再生的浏览页面分开，保留每条关系的来处和变更时间。用户排除一切 RAG，所以即使查找不用向量、完全在本地，只要查出的页面或图关系被自动交给模型用于生成，整条链仍排除。以下 11 个 GitHub 主仓是独立比较对象，Karpathy 的 gist、gstack 集成代码与 Quartz 插件只作为出处，不能另算主仓。2026-12-29 通过 GitHub 仓库元数据逐一核对归档标记，除 Kuzu 外其余十个主仓当时均为未归档。未归档不等于维护活跃、正式可用或安全承诺。

### Cited Findings

- **1. [GBrain](https://github.com/garrytan/gbrain)（MIT）**。YC 用户所说的 Tang 很可能指 Garry Tan。GBrain 的 Markdown 双链及前置字段可以转换为带类型的边，本地 PGLite 默认可用关键词和图关系，无需向量密钥。综合交给连接的智能体或单独的聊天接口，官方清楚分开了两种能力。其 [推荐模式](https://github.com/garrytan/gbrain/blob/master/docs/GBRAIN_RECOMMENDED_SCHEMA.md) 进一步区分事件记录、带来源和观察时间的断言、当前归纳视图，建议保留时间线。推荐模式是设计指南，不能当作每个开箱实例都执行的硬性约束。[实现索引](https://github.com/garrytan/gbrain/blob/master/docs/architecture/KEY_FILES.md) 说明链接有起点、终点、来源三者，在联邦多来源权限分支检查三者，内部单来源分支具有不同语义。可借三方授权检查，不应声称它的每条路径都自动保证三方隔离。
- 关于 YC 方法的关键核对，[gstack 的 GBrain resolver 源码](https://github.com/garrytan/gstack/blob/main/scripts/resolvers/gbrain.ts) 显示智能体会先调用搜索、读取前几条页面，再用于分析。这条路径在用户的明确边界外。仅用 `--no-embedding` 也无法让整套方法符合要求。没有证据表明上述项目正是用户回忆的唯一方案。
- **Karpathy [LLM Wiki 原始构想](https://gist.github.com/karpathy/442a6bf555914893e9891c11519de94f)** 是一份方法 gist，非完整成品。作者把原始资料、长期演进的 wiki 和维护规则分开，目录组织内容、日志记录变更，定期检查断链、矛盾与过时描述。其 Query 明确让模型查找相关页面再生成回答。本轮仅借鉴先维护关系、目录与变更日志的原则，不引入其智能体查找和合成流程。
- **2. [nashsu/llm_wiki](https://github.com/nashsu/llm_wiki)（[GPL 第三版许可文本](https://github.com/nashsu/llm_wiki/blob/main/LICENSE)）**。具体实现兼有来源跟踪、持久化导入队列、文件夹监测、重建目录与共享实体处理。原始文件删除时，仍有其他来源的实体仅移除该来源。其 [README 的查找与删除流程](https://raw.githubusercontent.com/nashsu/llm_wiki/main/README.md) 同时说明，默认关闭向量仍使用中英文分词、图关联和上下文组装。可借共享实体的撤销规则，不应作为满足用户条件的聊天产品直接接入。
- **3. [Graphiti](https://github.com/getzep/graphiti)（Apache-2.0）**。引擎依赖图数据库、模型和嵌入器，混合查找用于给智能体提供上下文。其[事实边实现](https://github.com/getzep/graphiti/blob/main/graphiti_core/edges.py) 列有 `episodes`、`valid_at`、`invalid_at`、`created_at`、`expired_at`，分开现实生效、失效与系统记录和替代的时间。值得借用时间语义，其运行流程排除。
- **4. [Microsoft GraphRAG](https://github.com/microsoft/graphrag)（MIT）**。[官方本地查询流程](https://microsoft.github.io/graphrag/query/local_search/) 明确将实体、结构化关系和文本单元组合之后扩展模型上下文，直接排除。这里的 Local Search 表示从相关实体出发的局部查询，不能理解为无需生成或仅本地执行。

### Inferences

- 由用户主动浏览预编译目录、按名称或类型筛选、打开关联文稿、查看主张变更历史，结果止于界面。权限允许和内容匹配都不能变成对模型调用的默认授权。若需要严格验证，第一版不接模型、向量、MCP 或后台智能体。生成视图依靠模板与明确的结构化记录，未核实的同现关系标为线索，不生成支持或反驳结论。
- Spark 应保存证据关系的有效期、录入时间、来源版本、原文锚点。发生更正时增加一条带日期的修订关系，保留旧主张的适用区间。发现多来源冲突时并列呈现。删去一个稿件时只撤销它贡献的断言与边，其他来源保留；权限收回时先立即屏蔽失权的所有派生视图，再在后台重算。不能把删除出处等同于推翻历史判断。

### Gaps

- 上述是公开资料审阅，无安装、网络费用估算、运行性能实测或软件许可适用性结论。GBrain 的测试原型效果不能视为 Spark 的效果。没有核实另一位姓 Tang 的 YC 人士与本问题有关。

## 哪些工具能独立完成目录、别名与断链维护

### Takeaway

文件级更新、局部重建、出处完整性、同名异物是不同问题。建议分别参考 Quartz 的编译、lychee 的离线检查和 OpenRefine 的实体消歧，把全库原始笔记保持为只读输入。

### Cited Findings

- **5. [Quartz](https://github.com/jackyzha0/quartz)（MIT）**。v5 [架构文档](https://github.com/jackyzha0/quartz/blob/v5/docs/advanced/architecture.md) 说明监听 Markdown 改动后，先修改已有内容映射，再让过滤与输出程序处理结果，不能说它完全按受影响的子图增量输出。[Obsidian 语法文档](https://github.com/jackyzha0/quartz/blob/v5/docs/plugins/ObsidianFlavoredMarkdown.md) 可核对双链、内嵌和块引用。[目录插件说明](https://github.com/quartz-community/content-index) 明示 5.1 起目录、RSS 等功能已进入核心，旧插件不应重复安装。[反向链接插件](https://github.com/quartz-community/backlinks) 提供指向当前页的引用列表。它面向静态站点，借用编译机制即可，不对外发布私人库。
- **6. [lychee](https://github.com/lycheeverse/lychee)（MIT 或 Apache-2.0）**。[官方配置示例](https://github.com/lycheeverse/lychee/blob/master/lychee.example.toml) 列出 `offline`、`include_wikilinks`、`include_fragments` 和根目录设置。可以在本机检查常规链接、WikiLinks 和片段。不同格式的片段支持有边界，不能声称能复现 Obsidian 的全套目标消歧、块 ID、跨库或插件查询。
- **7. [OpenRefine](https://github.com/OpenRefine/OpenRefine)（BSD-3-Clause）**。[归并操作说明](https://openrefine.org/docs/manual/cellediting) 要求用户批准聚类产生的合并，默认不因相似直接改写。[技术文档](https://openrefine.org/docs/technical-reference/clustering-in-depth) 解释默认 fingerprint 的字符规范化、分词、排序与去重。[实体对齐](https://openrefine.org/docs/manual/reconciling) 可对接外部服务，不能作为私有库默认路径。规则只适合提示相似，不能直接推导中英文实体等价。

### Inferences

- 建议维护文件级清单，分开记录稳定 ID、路径、内容摘要、解析规则版本。举例，文件改名只迁移路径和反向引用，内容改动只撤销来自该版本的边并重解析对应稿，规则变化再重算受影响类型。定期全量对账评估与增量输出是否一致，比较结果忽略运行时间与文件顺序。
- 别名的准入标准可从正文显式定义开始。多篇独立文稿给出同一全称及缩写，且不存在冲突定义，才建立带出处、语言和范围的稳定别名。词形相似或术语同现只建候选，不能自行合并，更不可拿两个同源译本充当两份独立确认。作者、机构、项目、文献以稳定 ID 区分，中文显示名不承担主键职责。
- 对原文锚点优先复用源稿已有的块 ID、标题和章节路径。没有明确锚点时保存段落序号和上下文摘要，改动后多解或失配则转为待核。目录能点开、原文段落仍在、段落确实支持主张分别验收。

### Gaps

- 无法从项目说明直接推断对当前 Obsidian 语法约定及全库吞吐量的表现。应用内部的写入保护、链接权限与版本检查必须单独验证。

## 近万份 Markdown 是否值得引入专门的图数据库

### Takeaway

优先验证 SQLite 中的实体、关系、断言、出处和别名表即可。跨系统确有 RDF 互操作要求再评估 Oxigraph。图可视化解决路径解释，不能替代来源或判断建模。

### Cited Findings

- **8. [SQLite GitHub 官方镜像](https://github.com/sqlite/sqlite)（公有领域）**。官方 [递归 CTE 第 3.3 节](https://www.sqlite.org/lang_with.html#queries_against_a_graph) 给出边表及两端索引，递归遍历两方向时用 UNION 去重，避免因环路无限访问。去重针对整行，有深度或路径列时仍要显式限制步数并检查访问集合。[事务文档](https://sqlite.org/lang_transaction.html) 给出提交回滚规则。原始开发仓在 Fossil，GitHub 是镜像。
- **9. [Oxigraph](https://github.com/oxigraph/oxigraph)（MIT 或 Apache-2.0）**。Rust RDF 数据库与 SPARQL 工具集，基于 RocksDB，可用库或命令行形式，README 明示仍在密集开发且 SPARQL 求值尚未充分优化。适合作为确有标准数据交换需求时的备选。
- **10. [Cytoscape.js](https://github.com/cytoscape/cytoscape.js)（核心 MIT）**。[官方文档](https://js.cytoscape.org/) 支持选择器、图形交互、广度优先等算法。它是图的浏览与分析组件，不提供文章清洗、原创归因或证据判定。
- **11. [Kuzu](https://github.com/kuzudb/kuzu)（MIT，已归档）**。仓库明确显示于 2025-10-10 归档并只读。即使嵌入式属性图与 Cypher 在能力上吻合，也不建议新项目直接依赖这个已归档的主仓。

### Inferences

- 先以一张边表连接对象，另用出处表表示同一条边可有多条来源；给起点、终点、来源文档与规范别名建索引。事务内替换受影响的出处，失败时恢复上一完整版本。通用关系不要与可验证断言混为一类。实体同现、引用、作者身份、评估对象、支持、削弱、适用限制和修订要可分辨。
- 界面默认展示主题或判断周围一到两步的局部关系，展开边直接打开对应整理稿。支持按时间、证据性质、来源层级过滤，保留表格视图。跨主题连接要显示依据。没有实测证明换数据库能修复遗漏。
- 验收同时报告跨语言同义词命中与误合并、关联路径的真实性、失权后的派生残留、正文锚点可回查率。将同源转载、同名异物、词形相似、词语同现但无支持关系设为负样本；针对新增、删除、改名、权限变化，比较全量和增量结果。所有验证均可不调用模型。

### Gaps

- GitHub 归档标志只是快照，不代表支持周期。未核定各项目所有传递依赖与插件许可，也没有对本机冷启动、内存、写放大或大图渲染作实测。不能据以上资料承诺成本和性能。
