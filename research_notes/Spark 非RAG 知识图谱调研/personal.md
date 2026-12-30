# 个人知识库与可追溯的关系导航

## 哪些项目保留原文并说明两条笔记为何相连

### Takeaway

优先组合 Breadcrumbs 的关系来源、Foam 的段落入口和 Dataview 的变更处理。图形界面可后置。下列十个仓库逐一以 GitHub 仓库元数据核验，检查时均未标记归档。版本是各自 Releases 页标为 Latest 的观察值，未归档或有发行记录都不代表维护承诺。以下为公开文档和源代码比对，未安装、未做实库性能测试。

### Cited Findings

- [Breadcrumbs](https://github.com/michaelpporter/breadcrumbs)（MIT，[4.24.0](https://github.com/michaelpporter/breadcrumbs/releases)）。老地址 SkepticMystic/breadcrumbs 已跳转。将 Obsidian 属性、标签、列表、文件夹等变成有方向、有类型的边。节点记录目标是否存在和显示别名，边记录字段、是否明确写出、构建来源、推导规则和推导轮次。矩阵视图按类型分组进出关系。大图视图有展开限制，生成列表索引的 10,000 项上限不能当成完整覆盖保证。[关系字段和遍历](https://breadcrumbs-docs.michaelpporter.com/concepts/) [仓库功能及限制](https://github.com/michaelpporter/breadcrumbs#limits)
- [Dataview](https://github.com/blacksmithgu/obsidian-dataview)（MIT，[0.5.70](https://github.com/blacksmithgu/obsidian-dataview/releases)）。直接索引 Markdown 的 YAML 文首属性和行内字段，可用声明式查询列出特定资料。代码监听元数据解析、改名和删除。删除会清理页面、标签和链接，改名更新索引映射，首次载入缓存会检查文件修改时间与索引版本。依赖 Obsidian 的元数据事件，不是拿来就能运行的 Swift 库。[字段](https://github.com/blacksmithgu/obsidian-dataview/blob/master/README.md#L68-L95) [事件处理](https://github.com/blacksmithgu/obsidian-dataview/blob/master/src/data-index/index.ts#L95-L117) [改名和缓存验证](https://github.com/blacksmithgu/obsidian-dataview/blob/master/src/data-index/index.ts#L165-L209)
- [Foam](https://github.com/foambubble/foam)（[MIT](https://github.com/foambubble/foam/blob/main/LICENSE)，[VS Code 扩展 0.53.0](https://github.com/foambubble/foam/releases)）。文件保持标准 Markdown，支持双链、反链、标题、段落和列表项的块锚点，可查看孤立笔记。文件夹能解析到 index.md 或 README.md，且同名 Markdown 文件优先。默认会跟随改名写回 Wiki 链接，可关掉。Spark 只读检查可借用解析规则，导入 Obsidian 库时不能假设两者对重名的优先级一致。[Foam 文档](https://docs.foam.md/) [链接与改名细则](https://docs.foam.md/features/wikilinks/) [孤立笔记](https://docs.foam.md/tools/orphans/)
- [ExcaliBrain](https://github.com/zsviczian/excalibrain)（MIT，[0.2.19](https://github.com/zsviczian/excalibrain/releases)）。在 Obsidian 中用 Dataview 字段明确关系，也可把正链推为子节点、反链推为父节点，互链视作同伴。依赖 Dataview 和 Excalidraw。此规则适合移动视角，单向引用无法据此推断因果或支持关系。[关系定义](https://github.com/zsviczian/excalibrain/blob/master/README.md#L5-L23)
- [Juggl](https://github.com/HEmile/juggl)（GPL-3.0，[1.5.0](https://github.com/HEmile/juggl/releases)）。可按需展开局部图、保存工作区、给边加类型标签并与 Breadcrumbs 集成。适合借鉴 iPad 上围绕当前文章查看邻居的手法。插件的可视能力不等于能够判断两段证据的关系。[局部图和工作区](https://github.com/HEmile/juggl/blob/main/README.md#L19-L38)

### Inferences

- 推荐把一个原文版本、一个稳定段落、一个研究概念和一个可争议的判断分别标识。边最少记录关系、方向、原文版本、原段定位、关系来源、建立时间和失效状态。原文明确陈述、人工确认、确定性规则推导、仅仅共同出现应分开显示。[Breadcrumbs 的显式与推导边](https://breadcrumbs-docs.michaelpporter.com/concepts/) 可作为最小参照。两个机构在同一段出现只能标为共同提及。禁止将 A 支持 B、B 支持 C 机械闭包为 A 支持 C。
- 以英国议会新闻为例，读者从 AI 研发加速主题沿“接受评估的机构 → 评估方 → 报告 → 披露争议”进入同一材料。每条关系独立挂原段和来源。新闻只支持报道所述的争议或限制，不能据此判定加速幅度。缺少原始报告时保留待核节点，不能虚构已有该文件。这是 Spark 设计推演，十个项目没有被证实能自动恢复此路径。
- 在整理时形成可浏览专题页、别名表、反向索引、关系清单及缺失项。查看时仅按确定的键和显式链接展示条目，由人跳回原稿。不切块送模型、不生成查询答案、不调用向量检索。候选别名不自动合并同名机构。治理顺序为原文可回查、关系可核对、最后再画图。

### Gaps

- 未实测移动端与万篇中文混排库的速度。未证实这些工具能可靠识别中英同义、论文版本、转载同源或相互矛盾的判断。Foam 和 Obsidian 的同名文件、转义、相对路径、标题和块 ID 规则须用相同样本比较。只有已有稳定锚点才能直接跳到该位置，不应为了定位批量写回原库。

## 哪些项目有可借用的身份、增量更新和多路径组织机制

### Takeaway

Org-roam 是值得深读的底层样本。它把可重建的数据库与用户持有的源文件区分开。Logseq、思源、Trilium 和 Semantic MediaWiki 可参考其组织能力，不宜为支持这些能力迁移现有书库。

### Cited Findings

- [Org-roam](https://github.com/org-roam/org-roam)（GPL-3.0 或更高，[2.3.1](https://github.com/org-roam/org-roam/releases)）。原文是 Emacs Org。数据库将文件内容指纹、节点 ID、标题层级和原文位置、别名、引用键、链接目的与类型分表记录。同步比较当前文件与缓存指纹，在事务中清理删除项和更新变更项，可以强制重建。这里最有用的是区分“文档身份、别名、引用、文件版本”，而非移植其 Org 解析器。[表结构](https://github.com/org-roam/org-roam/blob/main/org-roam-db.el#L160-L217) [同步逻辑](https://github.com/org-roam/org-roam/blob/main/org-roam-db.el#L599-L630)
- [Logseq](https://github.com/logseq/logseq)（AGPL-3.0，[Desktop 2.0.4 标注 Beta Testing](https://github.com/logseq/logseq/releases)）。DB 版本统一页面和块的属性操作。官方明确区分数据库图和旧文件图，数据库版标为 beta，并建议先用测试图和备份。可借其块级标注，不宜把数据库版当作现有 Markdown 目录的原位读写器。[DB 版本说明](https://github.com/logseq/logseq#-database-version) [属性文档](https://github.com/logseq/docs/blob/master/db-version.md#properties)
- [思源 SiYuan](https://github.com/siyuan-note/siyuan)（AGPL-3.0，[3.9.1](https://github.com/siyuan-note/siyuan/releases)）。细粒度块引用、嵌入与双向链接适合核证。普通笔记本使用 JSON 形式的 .sy 文件，支持导出 Markdown 不等于保留现有 Markdown 文件作为主记录。[功能](https://github.com/siyuan-note/siyuan/blob/master/README.md#L72-L105) [存储说明](https://github.com/siyuan-note/siyuan/blob/master/README.md#L490-L501)
- [TriliumNext/Trilium](https://github.com/TriliumNext/Trilium)（AGPL-3.0，[0.109.0](https://github.com/TriliumNext/Trilium/releases)）。同一笔记可出现在树的多处，另有属性、关系图、版本和 Markdown 导入导出。适合借鉴一篇材料被多个专题引用但只保留一个来源身份。建议仅借鉴笔记模型，完全排除其可选 AI 助手和外部模型集成。[功能及边界](https://github.com/TriliumNext/Trilium/blob/main/README.md#L40-L61)
- [Semantic MediaWiki](https://github.com/SemanticMediaWiki/SemanticMediaWiki)（[GPL-2.0 或更高](https://github.com/SemanticMediaWiki/SemanticMediaWiki#license)，[7.5.2](https://github.com/SemanticMediaWiki/SemanticMediaWiki/releases)）。作为 MediaWiki 扩展在页面中存储、查询和导出结构数据，适合学习“同一处结构数据支撑多个目录”。需要 MediaWiki 运行环境。[项目介绍](https://github.com/SemanticMediaWiki/SemanticMediaWiki#semantic-mediawiki)

### Inferences

- 对 Spark 建议以文档稳定 ID 关联来源，另存版本指纹和段落定位。无法可靠区分移动和复制时不合并。保留原文和人工确认关系，计算出的目录和反链允许重建。动用撤权、删除、改名、正文替换、同文多路径和同名不同稿的合成用例，检验全量和增量所得的节点、边、原段地址一致，撤权后的关系与缓存不可见。此建议借用 [Org-roam 的更新机制](https://github.com/org-roam/org-roam/blob/main/org-roam-db.el#L599-L630) 与 [Dataview 的事件处理](https://github.com/blacksmithgu/obsidian-dataview/blob/master/src/data-index/index.ts#L95-L117)。
- 评价指标以原文到达率、歧义率、独立来源计数、过期关系残留数和错误关系抽检为主。统计完整性用底层清单，图视图只展示邻接关系，分页可视化不能隐含全量统计。以上均是设计建议。

### Gaps

- 本轮只核验公开功能、资料格式、仓库归档标记、发行记录与许可证标识，没有审查许可证兼容性或分发义务，不能据此声称可复制源码。没有单项工具实测可以代替 Spark 的全文定位与来源追踪。不能由发布时间推断后续维护能力。
