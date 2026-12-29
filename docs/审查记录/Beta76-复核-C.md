# Beta 76 资料库与同步复核 C01–C11

> 本文记录分组检查当时的状态。后续核验见[安装版复验](Beta76-安装版复验.md)。

2026-12-28，工作树 `.local/media-main-1228`。旧版路径相对 `~/Developer/spark`。本轮只复制一次 `../../test_valut` 到独立 HOME `临时目录/b76C.9MOcjb/source`，迁移输出为同级 `output`。下表产物路径均相对该 HOME。未启动 GUI、联网、连接设备或访问生产服务。历史记录保留。

迁移使用 `tools/migrate_legacy_library.py source` 取得预览摘要，再用 `--expect` 和 `--copy` 发布。实际参数使用绝对路径。见 `preview2`、`published`，以及 `mig-red`、`mig-green`（43 项通过）。Shared 用真实 MacSync 和磁盘库，FakeMac 仅替代对端。安装目录 runtime 的副本只跑了离线服务模块测试（合成会话、临时 SQLite、模拟请求），没有运行安装版客户端或真实网络链路。

| 编号 | 1.0 依据 | 2.0 入口与产物 | 实测结果与限制 |
|---|---|---|---|
| C01 | core/layout.py 99–128 按首段分层 | 迁移 test_mixed_layout_preserves_distinct_sources_and_ambiguous_alias，mig-green | 根层、播客、会议同名稿分别保留，信息/论文与信息跟进共存，歧义历史不自动指派。未点选侧栏。 |
| C02 | core/manifest.py 94–95、174–184 四路径 | test_four_drafts_then_missing_english，published | 合成四稿逐一核对标记，移走英文稿仅报 speech_en_relative_path。副本 37 份清单，保护 231 稿，清单缺项 0。未操作切稿按钮。 |
| C03 | tests/test_vault_pack_ios.py 340–365 保留字节 | test_bom_crlf_quoted_metadata_and_notes_roundtrip，output | BOM、CRLF、单引号转义、脚注与末尾无换行均按字节保留。副本 387 个源文件逐个比对一致，24 个路径改变。标题重开另验。 |
| C04 | apps/mobile-ios/Spark/MarkAnchor.swift 293 总数与序号 | MacSyncTests.changedQuoteCountWaitsForUnambiguousRevision，green.log | 第二处被标注，总数改为 1、3、0 时均不误贴，恢复两处再同步两轮只落在第二段一次。仅验证配对入口。 |
| C05 | core/annotations.py 388–412 摘要批注保留 | MarkedTextIndexTests.missingAndAmbiguousQuotesKeepTheirNotesWithoutShiftingLaterNotes、MacSyncTests.theSummaryOfTheMacStaysWhenOnlyTheTextChanged，green.log | 丢失、歧义引文及备注分列，后续备注不串位，正文更新保留摘要。未调用生成服务，摘要重生成后双批注去重尚未验收。 |
| C06 | core/cable_sync.py 470–500、532–547 旧路径和删除基线 | MacSyncTests.editedPhoneArticleSurvivesRemoteDeletion、anotherLibraryOnTheMacTakesNothingAway、marksStayOnAnArticleThatIsRestoredAfterTheMacDeletedIt，green.log | 手机离线改稿未被远端删除，切库保留旧资料，恢复文章带回批注。删除检查与归档收进一次 actor 操作。未实机跨轮搬库。 |
| C07 | core/sync_apply.py 70–104 按基线识别重试与冲突 | MacSync.run → needs → fetch → LocalLibrary.receive，swift.log、red.log、green.log | 原 34 项通过。新增 editingWhileTheMacRespondsDoesNotLoseThePhoneRevision 在请求返回前改写手机正文，原实现覆盖改稿且推进版本戳，4 个断言失败。队列现携带检查时修订，返回时复核，写入时再校验。修复后 35 项通过，改稿保留、戳为空、下轮列冲突。中断重试为合成基线丢失，未强杀进程。 |
| C08 | core/filenames.py 14–54 字节预算 | 迁移长标题与 test_unicode_case_conflict，mig-green | 中文和 emoji 截断不拆码点，重复计算目标相同，重名阻断并保留原文。未跑订阅双语稿生产链路。 |
| C09 | tests/test_vault_pack_ios.py 262–284 附件精确匹配 | 迁移 links → protect_links，mig-red、mig-green、published | 修复前把括号说明并入 a b.png 文件名导致漏复制。修复后括号标题、中文空格、%20、%25FF 均核对字节，遮蔽与符号链接阻断。58 份镜像逐一比对源字节一致。仍有 94 条源端未解析候选（剪藏 54、播客 24、报告 15、信息 1），不等同于 94 张缺图。未补取外部内容。 |
| C10 | core/cable_sync.py 1081–1155 校验后接收 | MacSyncTests.aFileGoesOnWhereItStoppedAndAWrongOneIsRefused、duplicateAttachmentNameCannotAdvanceRevision，green.log。runtime/test_attachment_integrity.py，runtime.log | 断线续收字节一致，损坏内容拒收，同名冲突不推进修订。安装目录副本离线 Team、Cloud 各 6 项通过，覆盖错误摘要、重放与损坏读取。未实测手机上传。 |
| C11 | tests/test_cable_sync.py 810–862 清单最后提交 | MacSyncTests.incompleteBatchRetriesOnlyMissingArticle，green.log | 404 时另一篇可读且戳为空，恢复后只请求一次 article 再写戳。未实测拔线。 |

## 补验

- C03 在旧稿重新打开时又发现一个字节比对无法识别的问题。取 Mac 的 Article.local 标题解析段单独执行，源字段 `title: '甲''乙'` 在迁移工具中解为 `甲'乙`，原阅读入口却显示 `甲''乙`。只对 title 字段增加单引号转义和 JSON 双引号解码，未改变其他字段和原稿。片段复测见 front-red、front-green。
- C04–C07、C10–C11 的最终共享层复跑见 green2.log 和 summary.log，后者包含前者，合计 37 项通过。C05 另跑 ArticleSummaryTests.revisedSummaryAndBodyKeepNotesWithoutGuessing 和 aHighlightInTheSummaryStaysThere。摘要、正文隔离，三条批注序列化再读后各保留一次，只有仍可唯一定位的一条显示，移除和重复项未错贴。此处为改稿后的阅读定位，未验生成调用。
- C09 对 54 条剪藏未解析候选按文件名查找，源副本迁移清单中均无同名文件。保留缺项，不从其他库补齐。

## Mac 源码入口实测

工作树持续变化，前三次构建分别遇到 InformationBody.isExcerpt、PaperTitle 和 OfflineCapture.images 编译或链接问题。固定 Apple 与 ingestion 的源码副本到 `fixed` 后，只在临时副本移出无法编译的 AcquisitionTests.swift、MacPictureCompatibilityTests.swift、InformationCompatibilityTests.swift，前两者为剪藏闭包签名不一致，后者为并发隔离诊断。未改工作树中的这三份测试。固定副本里的 LocalLibrary.swift、MacSync.swift、MigrationBindingTests.swift 与工作树逐文件 cmp 一致。非全套构建验收。

- C01、C03 通过 MigrationBindingTests.reopenCopiedLibrary 调用 LocalLibrary.scan → load，分别以 SPARK_MIGRATION_TEST_COPY 指定 output（fixed4.log）和 source（fixed5.log）。两次均为 162 篇，跳过 0 篇，信息 71、会议 43、播客 30、剪藏 13、报告 2、简报 1、论文 1、随手记 1。分类名与来源同名、旧版分组测试也通过。
- C02、C03 的 migratedDraftsAndQuotedTitleReopen 真实落盘并重开四稿和随手记。按标签取得四个不同正文标记，标题与脚注正确。LegacyLinkTests 的代码示例、指向其他稿件和有效伴随链接用例通过。未点 UI。
- C04、C06 的 ExactMarksTests、BindingFilesTests 通过。whatAnOlderSparkStoredMovesOutAndIsKept 实际改名后重扫，文章 ID、批注、星标与 50% 进度保留。测试使用独立偏好域。
- fixed4.log 有一项失败，LocalLibraryTests.watchTellsOfAnotherProgramsFiles 在第 146 行创建 LibraryWatch 返回 nil，未进入外部文件复制，原因未确认。fixed5.log 显式排除该项后复查源副本。两次都跳过依赖其他样例的 projectSampleLibrary、legacySample，不计通过。没有验证安装版 GUI 自动刷新。
