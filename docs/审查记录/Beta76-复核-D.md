# Beta76 D01–D08 复核

> 本文记录分组检查当时的状态。后续核验见[安装版复验](Beta76-安装版复验.md)。

在 `.local/media-main-1228` 对照 Spark 1.0 源码和测试。资料样本来自 `../../test_valut` 的新副本，并使用独立 HOME、临时目录和 `SPARK_NO_BROWSER=1`。边界测试使用合成 RSS、固定模型响应和临时偏好套件。未接生产、付费服务或真机。

安装版只尝试启动已安装 runtime 的副本。Team 的服务入口到达 `127.0.0.1` 监听时被当前沙箱拒绝，错误为 `PermissionError: [Errno 1] Operation not permitted`。未启动 Cloud 或原生界面。下列源码测试均不计作安装版验收。

| 编号 | Spark 1.0 依据 | Spark 2.0 入口与产物 | 实测与限制 |
| --- | --- | --- | --- |
| D01 | `core/clip_compose.py` 的 `level_chars`、`summary_skip`。`tests/test_summary_skip.py` 的 299/300、翻译独立判定。 | 信息、剪藏的 `EpisodeSupplementMenu` 调用 `ContentProcessing.Document.summaryInput`。修正 `ArticleSummaryInput` 对多行引用译文、空白分段与 CRLF 的处理，避免把译文计入摘要门槛。 | 合成输入核对摘要材料及请求次数。2.0 的普通信息、剪藏尚未找到对应 1.0 补翻译的入口，未验证翻译请求数。 |
| D02 | `tests/test_summary_skip.py` 的纯图、短图文以及论文例外。`core/clip_compose.py` 的论文提示词。 | `ContentProcessing.articleSummary` 从授权资料库打开本地附件，经 Vision OCR 提供证据。论文使用独立导读提示词。新增实际 PNG 附件识别用例。 | 核对纯图与短图文进入生成路径、论文提示词和参考文献剔除。图片证据仍限本地 OCR。纯视觉图片且无可用文字时，现有流程无法生成摘要。对合成 PNG 的真实 Vision 调用返回 `nilError`，快速模式也报 `Failed to create CVPixelBuffer`。实际 OCR 用例由 `SPARK_TEST_VISION_OCR=1` 单独执行。未使用真实模型或验证扣费。 |
| D03 | `tests/test_substack_paid.py:53–97` 的末块、同篇、其他文章、自定义域名和 RSS 约束。 | `FeedParser.parse` 和 `LocalTasks.sync` 落盘。`ArticleBody.appending` 检查手动补取。修正补正文时把指向其他文章的 “Read more” 误判为本篇导语。同篇尾链后只剩译文时仍认作导语。 | 使用合成 RSS 和网页回包。核对付费标记、同篇拒绝、其他篇正文保留，以及归档后是否具备摘要资格。共享网页抽取器的 `endsInTeaser` 在不足 2,000 字符时仍未检查尾链是否指向本篇，短全文需由网页组在可用 WebKit 环境继续检验。未联网访问站点。 |
| D04 | `tests/test_substack_paid.py:98–114` 和提交 `b639668` 要求重抓失败、缩短或划线异常时保护旧稿。 | `LocalTasks.update`、`ArticleBody.appending`、`ContentProcessing.Document.summaryInput`。已确认补取成功的全文可重写摘要，摘要材料限于补取正文，旧导语与原始状态字段保留。 | 合成摘要、预告和网络错误检查原文件、批注及状态。补取成功用例重开归档、检查生成材料并写回摘要。未执行真实站点重抓。 |
| D05 | `core/tag_organize.py:1729–1746`、`tests/test_tag_organize_refusal_history.py:21–27`。 | `ReviewAgent.answer` 将工具请求或方案转成一轮只读检索，再生成带出处的答复。现有实现优先用方案。 | 用固定规划及回答回包核对纯工具、回复加工具、工具加方案，观察证据和执行次数。验证限 Mac 复盘的只读检索协议。 |
| D06 | `core/tag_organize.py:1556–1558` 过滤旧助手的固定拒绝句式。 | `ReviewAsk`、`ReviewScope.history`、`ReviewTurn.context`。保留用户原话和正常回答，过滤旧助手拒绝，仍校验选材范围。 | 用固定会话和权限变化核对回放，观察获准与撤权时的传输次数。验证限本机复盘历史。 |
| D07 | `core/tag_organize.py:1565`、`tests/test_agent_model_setting.py:25–31`。 | 模型设置的 `LibraryJobs.setProvider` 与 `ReviewScope.Targets.review`。确认已经推断出的服务时保留旧问答与规划模型。推断限于识别出的厂商前缀，明确选择其他服务时维持既有规则。 | 独立偏好套件模拟升级和重开，固定传输核对服务目标、模型名和鉴权头归属。生产凭据、预算及账单未验证。 |
| D08 | `core/tag_organize.py:1107–1126` 记录别名差异，失败时恢复受影响键。 | `Organization.combine`、持久化组织记录和 `Workspace.undoOrganization`。新增真实读写盘与重开检查。 | 注入批量操作中途失败，并核对成功、撤销、无关别名与冲突拒绝。检查原 Markdown 全字节相等。覆盖本机偏好映射，安装版按钮尚待验证。 |

## 执行记录

- 整个 Mac 测试目标首轮编译遇到图片组接口不一致，重试又遇到 `YouTubeGateTests.swift` 引用已变动的 `Transcription.downloadCaptions`。在独立源码快照只排除了 `MacPictureCompatibilityTests.swift`。快照中的 YouTube 测试已能编译。
- 本机日志目录 `临时目录/spark-beta76-d.6Fem17`。首轮带 WebKit 的源码回归选中 34 个用例，其中两项网页加载失败。两项均收到 `WKErrorDomain Code=5`，系统同时记录 LaunchServices 沙箱扩展被拒。后续源码复跑不含这两个用例。
- `isolatedLaunches` 在资料副本通过首开、重开和修改后的第三次打开，三轮均读取 164 篇资料，缓存复用数为 0、131、129。该证据来自源码测试中的 `LibrarySession.restore`。

- 最终隔离源码回归选中 31 个用例，30 个通过，1 个 Vision 实机识别用例跳过，0 个失败。日志为 `result-mac.log`。首轮 WebKit 失败记录在 `isolated-mac.log`，Vision 尝试记录在 `verified-mac.log` 和 `ocr-matrix.log`，安装版服务启动记录在 `installed.log`。
