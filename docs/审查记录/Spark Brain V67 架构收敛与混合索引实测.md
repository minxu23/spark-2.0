# Spark Brain V67 · 架构收敛、原子证据分级与混合索引实测

本记录仅汇总本工作树（分支 `audit_spark_brain_progress`，基线 `56b9d5ae`）的实际自动化测试、构建、规模基准与本机 Ollama 端到端试跑数据。未改动 `~/Developer/Spark 2.0/.local/dev/brain` 或协调根登记表，未执行远端推送或真机安装。

## 变更范围

- **阶段 1（收敛与泛化）**：新增 `.convergent` 审阅策略，移除单一主题提示词硬编码；选材阶段通过 `ResearchRetrieval.expandedWindows` 自动补齐相邻量化窗口；同构模型团队限制退修轮次；新增 5 领域微基准（[BrainMicroBenchTests.swift](../../clients/apple/Shared/Tests/SparkCoreTests/BrainMicroBenchTests.swift)、[BrainSearchMicroBenchTests.swift](../../clients/apple/macOS/Tests/SparkMacTests/BrainSearchMicroBenchTests.swift)）。
- **阶段 2（原子证据与分级发布）**：JSON Schema 约束解码透传与 HTTP 400/422 回退、`SentenceBank`（`E<p>#S<s>` 句锚点）、`observations` / `analysis` 分离、`ConfidenceGrade`（`已核实` / `有条件推论` / `存在未决反证`）行内分级、默认 `.atomic` 跟踪策略与 2–3 次调用轻量主题卡（`ResearchPipeline.buildTopicCards`）。
- **阶段 3（持久混合索引与自动监控闭环）**：`BrainDocumentProvenance` 零模型提取 DOI/arXiv/视频/播客来源及归一化数值；`BrainPersistentIndex` 提供 SQLite FTS5（中文二元分词 + 英文 + 概念别名）与 Accelerate `vDSP_dotpr` 向量三路 RRF 融合检索、同源转述折叠与撤回/折叠级联清除；`BrainAutoMonitor` 零模型增量监控接入 `BrainTodayPanel`、`ResearchHistory` 与 `DeepReport`。
- **跨端共享主题页与移动端接线**：[TopicEvidenceView.swift](../../clients/apple/Shared/Sources/SparkMobile/TopicEvidenceView.swift) 渲染 `ConfidenceGrade` 行内徽标与 `counterAnchors`（`E<p>#S<s>`），并将 `.contested` 纳入「待核」筛选；[BrainResearch.swift](../../clients/apple/Shared/Sources/SparkMobile/BrainResearch.swift) 与 [BrainStudyView.swift](../../clients/apple/iOS/Spark/BrainStudyView.swift) 支持 `.atomic`（默认）/ `.convergent` / 传统审阅策略切换与断点恢复。

## 自动化测试与构建结果

| 验证项 | 结果 | 备注 |
|---|---|---|
| `SparkCore`（含新增 5 领域微基准、原子管线、轻量主题卡） | `165 / 165` 通过（24 suites） | 1 项 `replayPacketBoundaries` 因环境开关跳过 |
| `SparkMobile` `BrainStudyTests`（含 `ConfidenceGrade` 与 `counterAnchors` 投射） | `4 / 4` 通过 | 新增 `topicPageExposesAtomicConfidenceGradeAndCounterAnchors` |
| Python 离线回归 | `tools/brain_compare` 28、`test_replay_research.py` 2、`test_spark_delta.py` 26、`test_vault_index_audit.py` 5 | 共 `61` 项全部 `OK` |
| iOS 模拟器 `Spark` 构建（`generic/platform=iOS Simulator`，`CODE_SIGNING_ALLOWED=NO`） | `BUILD SUCCEEDED` | 含 `Spark` 与 `SparkShare` 两个目标 |

## 6,000 篇 `BrainPersistentIndex` 规模基准

通过 `SPARK_INDEX_BENCH=1` 运行 `BrainPersistentIndexTests/sixThousandDocumentHybridSearchBenchmark`（合成 12 个技术领域的 6,000 篇双语文档，含定量数值与每 10 篇 1 条 DOI，默认离线 `LocalBrainEmbedder`）：

| 指标 | 实测值 |
|---|---:|
| 文档数 / 原段数 | `6,000` / `6,000` |
| 首次冷建持久索引耗时（`added=6000`） | `81,686.5 ms`（约 `81.7 s`） |
| 热增量同步耗时（`reused=6000`，`added=0`，`updated=0`） | `146.4 ms` |
| 单篇撤回/折叠级联清除耗时（`purged=1`，剩余 `5,999`） | `145.5 ms` |
| 20 次中英文混合检索平均耗时（`limit=24`，FTS5 + `vDSP_dotpr` 三路 RRF） | `10.47 ms` |
| 混合检索 P50 / P95 耗时 | `9.96 ms` / `30.64 ms` |

## 本机 Ollama（`qwen3.8:27b-mlx`）端到端实测

通过 `SPARK_LIVE_OLLAMA=1` 运行 `BrainLiveOllamaTests/atomicAndLightweightLiveTrial`（4 篇分布式数据库乐观锁/悲观锁合成语料，含高争用 P99 反例与混合锁缺少跨月数据边界；通过 `LocalTasks.ask` 直连本机 `http://127.0.0.1:11434` 并透传 JSON Schema）：

| 路径 | 调用数 | 耗时 | 交付状态 | 统计字段 |
|---|---:|---:|---|---|
| `ResearchPipeline.buildTopicCards` | `2` | `41.99 s` | `正式报告` | `claims=6` |
| `ResearchPipeline`（`.atomic`，`chapterLimit=2`） | `10` | `167.49 s` | `正式报告` | `claims=10`（正文章节项分级：`verified=1`，`conditional=2`，`contested=3`） |

两项测试均在 `209.477 s` 总耗时内一次性通过（`1 / 1`）。其中 `.atomic` 未陷入多轮退修死循环，且保留了存在未决反证的 3 项判断供人工复核。

## 尚未验证的边界

- 本机 4 篇合成语料的 `qwen3.8:27b-mlx` 实测不能替代真实 6,000+ 篇资料库 + 外部检索池的多章长报告验收；V66 的历史失败口径（811.4 s、60 次调用、24/39 待核）仍作为不同规模与模型的对照基准保留。
- 6,000 篇基准使用的是离线 `LocalBrainEmbedder` 与单篇 1 段合成文本，真实资料库的多段长文（例如 23 万窗口规模）与 `OllamaBrainEmbedder` 向量耗时/内存需另行实测。
- 尚未在真机或 iOS 模拟器交互会话中逐页目视验收 `ConfidenceGrade` 行内徽标、未决反证句锚点与策略切换菜单。
- 尚未对云端路由的 HTTP 400/422 JSON Schema 回退路径做真实远端服务商验证。
