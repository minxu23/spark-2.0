# Beta 76 订阅与媒体复核 B01–B11

> 本文记录分组检查当时的状态。后续核验见[安装版复验](Beta76-安装版复验.md)。

2026-12-28，工作树 `.local/media-main-1228`。旧版依据均相对 `~/Developer/spark`，下文 tracking、pipeline、local_asr 均在 `apps/summit/`。执行时独立 HOME、TMPDIR、SPARK_NO_BROWSER=1。临时证据目录 `临时目录/b76B.ywwB66`。未启动 GUI，未连接外部服务、真实账户、真机或模型。

## 验证边界

- 安装目录 runtime 的独立副本使用本机 Python 执行，未替换副本中的代码。既有离线测试 98 项通过（base.log），新测 3 项、4 个场景全部失败（red2.log）。首次沙箱内运行在 os.nice(10) 遇 PermissionError，放行隔离复测后才取得旧行为。源码现在允许无法降低优先级的 worker 继续按继承优先级执行。
- 真实进程入口为 python3 -B -m packages.episodes，向 stdin 提交 collect + allowAudio=true，读取 stdout 最后一条 JSON、下载器实参和 youtube-v1.lock。下载器为临时离线程序。新增用例见 tests/integration/test_media_worker_offline.py。服务 Session、SQLite、文件解析和子进程实际运行，网络、模型和识别结果按用例注入。任何模拟均不计安装版端到端通过。
- 源码 Python 最终合并回归 complete.log 140 项通过，包含全部新增测试。主组包括 test_subscription_flow、test_youtube_gate、test_cloud_episodes.Captions、test_asr_reuse、test_podcast_episodes 及新增 worker 测试。补测覆盖 test_subscription_fetch、音频排队、私有视频和中继前缓存复用。
- Mac 测试首次编译因并行工作中的 MacPictureCompatibilityTests.swift 与当前图片接口不匹配中断。第二次编译时并行变动的 CollectLinks.swift 尚未找到 PaperTitle。未改其他组文件。另用隔离源码快照，排除 MacPictureCompatibilityTests.swift 后执行，首批 7 组 50 项通过（scratch.log）。仅为源码离线测试，不代表当前整树打包或安装版 UI 通过。

## 逐项结果

| 项 | 1.0 依据 | 2.0 入口与产物 | 实测和限制 |
|---|---|---|---|
| B01 | tracking.py 335–355 首查十篇和同日跳过名单 | LibraryJobs.informationBatch 的 boundary、重开列表，Session.subscription_check 的 items | 服务端迟到新文与积压分类通过，仍按启用和检查时间区分。Mac 覆盖同日 40→10、重开追加后 11、未来日期和重复 ID。非线上源。 |
| B02 | tracking.py 358–422 原始列表缓存 600 秒，fresh 强制检查 | subscription_check → subscription_inbox、checking 和 feed_items | Team、Cloud 阻塞源重复点击只请求一次，快源先显示，慢源后补一条，退订后零行，同秒竞态不覆盖新结果。用 Event 和 0.5 秒等待验证，未实等线上超时。 |
| B03 | tracking.py 153–205、267–306 成功锚点、日期留一天、未完成保留 | PodcastBacklog、VideoRefresh 的可见行与失败状态，服务 retry | 服务失败项可重试并重开。Mac 检查无日期正倒序、跨午夜早晚、闰日、旧失败和中断。当前源码已有前一天余量，原清单描述已过时。未跨真机时区。 |
| B04 | tracking.py 208–233 相邻、同标题、同非零时长，优先已处理 | subscription_check 返回视频 ID、ignored 和 collected，Mac VideoRefresh.rows | 两种服务均已折叠相邻重传，600 与 601 秒、隔项和零时长不误折叠，已收录优先。旧清单称服务器仅按视频 ID 的描述已过时。输入为合成频道列表。 |
| B05 | tracking.py 273–279 只读匹配旧键，pipeline.py 3985 处理时迁移 | 新 test_valut 副本取 Markdown 经 put 入临时库，再由 RSS XML → discover → subscription_check 核对 document 和 state | runtime 副本 Team、Cloud 各 70/70 信息、24/24 播客均有文档并为 collected（replay.log）。变更 GUID、移动链接、跨账户和正文提及另有离线测试通过。Mac 检查同名歧义与 manifest 字节。RSS 由旧稿来源重建，未向站点请求。 |
| B06 | pipeline.py 1425–1437、1503–1539 共享互斥和退避 | channel_gate、Transcription、CaptionRelay、worker 回执与锁文件 | 旧 worker 退出 0 夹 429 时调用两次，退避 1→0。修后仅一次、youtube_limited、refused=true、1→2。进程互斥、崩溃恢复、5 秒间隔及模拟 60/120/240/300 秒通过。两端改为字幕文件和覆盖通过才清退避。沿用 2.0 已解析媒体地址长下载不占列表锁，未实下音频。 |
| B07 | pipeline.py 1281–1326、1404–1422 空列表二查，新长片待字幕 | captions.listing、confirmedTrack 与 worker 错误回执 | 空后有轨、二查限流、新长片双空 pending、180 秒双空 no_captions、损坏格式阻断通过。旧 worker 私有视频警告仍二次下载，修后一次即 youtube_access，无公共限流，退避仍 1。二查等待注入验证 10 秒，无真实验证页。 |
| B08 | pipeline.py 1177–1216 人工、原声识别、普通自动轨 | select → --sub-langs、VTT 文件、transcript | 无语言字段且人工 zh-CN、自动 zh_cn 同轨时，旧 worker 实选 en。两端统一大小写和分隔符比较副本，保留下载原键。源码 worker 选 zh-CN，回读“第一段真实文字。”，退避归零。配音、人工译文、简繁另有离线测试。未判断线上语义质量。 |
| B09 | pipeline.py 1664–1676、5489–5515 双阈值查缺尾 | captions.read、OfflineCapture.parseCaptionData、collect 回执及任务状态 | 900 秒节目只到 60 秒，NOTE 注释内另有 900 秒结束时间，旧 worker 返回全文字段。修后 captions_incomplete、无 transcript、保留退避。恰好 120 秒、恰好 20%、单超限、双超限和未知时长另测。服务可重试，未执行真实转写。 |
| B10 | local_asr.py 299–310、409–415，pipeline.py 5456–5460 优先复用识别 | Workspace 重开、submit、step、audit 及 EpisodeASRCache 文件 | 服务重开后只执行 summarize，审计有 asr_reused。换成员、禁听、改视频、篡改原文或正文、取消均不命中。Mac 用独立缓存检查换库和篡改。识别结果为夹具，未核实真实计费。 |
| B11 | cloud/processing/seam.py 57、253–281 公共订阅禁当场识别 | subscription_plan → confirm → start、worker.collect、automation.enqueue、job_audio | 有稿只取一次文字稿，坏稿获准才转音频，纯音频显式允许进识别通道。新增 60 条纯音频加 1 条文字稿，自动只排 1 条 collect，allowAudio=false，文字稿失败后音频队列 0。慢识别分队列通过，未运行识别模型。 |

## 补充复核

- 从旧版 tracking.py、pipeline.py 仅提取相关函数和常量离线执行（legacy.log），不加载应用配置，历史与排队输入置空。B01 同日 40 条挡 30，B03 三月一日前一天为 20240229，B04 保留被忽略项、异长、隔项及两条零时长，B07 短片 180/181 秒分界和第七天均符合预期，B08 显式中文优先时选 zh-CN 人工稿，B09 四个边界结果依次为否、否、是、是。该结果仅代表旧版函数。
- B09 再经 Team、Cloud 两套独立 Workspace.submit → step → worker 实进程 → 重开 SQLite → status → retry，均为 failed / captions_incomplete，正文为空，job_audio 为 0，重试同 ID 变 queued（retry.log）。授权听音频仍不把截断误当无字幕。
- B10、B11 新增 RSS 复测。runtime 副本沿用节目 ID 时，即使官方文字稿上线或音频地址改变，两次均跳过执行、复用旧识别（stale.log）。音频失败后新增文字稿再重试，也仍执行 transcribe（retryred.log）。源码按同成员、请求及任务保存的音频、时长、文字稿、格式和页面共同匹配。已有文字稿时清除上次遗留的音频排队标志。相同媒体复用，新增稿件走 collect，更换音频走 transcribe，原任务重试优先读新稿。若内容原地替换且所有字段均未变，离线无法判断。媒体地址变更可能导致额外一次识别。复测使用真实任务库和离线 Worker，未调用识别服务。

## B11 补充 · Planet Money 的“仅链接”在刷新后消失

主控提供安装版现象。普通 RSS 识别 355 期，第一期 The most economic holiday movie (Classic) 选择仅收录链接，二次刷新后归为库中已有，仅链接筛选为空。只读查看所给测试样本后复制单个文件到隔离目录。原稿包含 1446 秒时长、订阅键、简介、原文、远程媒体链接，没有本地音频或字幕字段。

1.0 的 tracking.py 208–233、279–306 区分 YouTube 重传及已处理状态，cloud/processing/seam.py 253–281 按允许转写的范围调用处理流程。未找到与 2.0 完全同名的旧筛选器，故以实际保存内容判断。

Mac 的 LocalTasks.storeResults 原先无条件返回 stored，FeedResult.discover 对普通 RSS 命中路径统一返回 known。修复后保存 RSS 媒体链接或明确选择链接时写 spark_rss_link，刷新按文档重建状态。旧格式认订阅键和尾部媒体链接，已落地音频或字幕优先。普通 RSS 保留“仅链接”和打开入口，含在已收录计数中，不进入 YouTube 的补下载逻辑。纯 RSS 播客列表只提供链接及实际存在的 VTT 操作。YouTube 仍提供字幕、授权回退转写、视频与字幕、仅链接四种模式。

最终 Mac 离线回归 rss2.log 共 10 组 59 项通过，包含此前 50 项。SubscriptionPlanTests.rssLinkSurvivesCheckCollectRefreshAndReopen 用合成 355 期调用 LibraryJobs.checkSubscriptions → collect(.link) → 再检查 → 重扫库，已收录 1、仅链接 1、路径不变且无本地音频。去除新标记后按旧格式重扫仍命中，原文未被刷新改写。rssLegacyFooterDoesNotOverrideSavedAudioOrTranscript 验证已补音频或字幕不误归类。独立临时测试 planetMoneyRealFile 读取所给样本的逐字节副本，旧格式判定为仅链接。该样本没有原 RSS 全量响应，355 期回放与单文件判定分开验证。未访问 NPR 或启动安装版界面，待主控用新构建复查。
