# Beta76 复核 A01–A14｜剪藏

> 本文记录分组检查当时的状态。后续核验见[安装版复验](Beta76-安装版复验.md)。

工作目录为 `.local/media-main-1228`。本次使用独立 HOME 和 TMPDIR、`SPARK_NO_BROWSER=1`，隔离目录为 `临时目录/spark-beta76-A.O18vCf4U`，其中 `vault` 来自 `../../test_valut` 的新副本。源码回归使用合成响应和临时资料库，失败时按调用入口核对正文、原始链接、附件字节、读取结果和任务提示。

主会话在已安装 Beta76 复现了两项：同一公众号短链带中文逗号和不带标点时被计为两条并落盘两份，404 只显示未完成数。主会话还复现了直链 `https://arxiv.org/pdf/1706.03762` 的标题被截为 `1706`。已安装 runtime 的隔离副本只运行了 Team CLI 的 `--help`，输出见 `runtime-help.log`。GUI、系统分享和实际网站的安装版验证由主控负责。下表的源码测试和安装版观察分别记录。

| 编号 | Spark 1.0 依据 | Spark 2.0 入口与核对产物 | 结果与限制 |
|---|---|---|---|
| A01 | `core/user_agent.py`、`core/sources.py:794–818` 对精确公众号主机选择浏览器标识。 | `SitePages.articleURL / weChatArticle`；核对精确主机和跳转限制。 | 见 Shared 日志 `onlyPublicWeChatArticles`、`aViewOnAnotherSiteIsNotRead`。两项离线测试通过。真实站点请求标识和现场验证未实测。 |
| A02 | `apps/mobile-ios/Shared/Clipper.swift:82–88,354–367` 从公众号正文节点取文并分型验证页。 | `PageLook.run → SitePages.weChatResult`；WebKit 合成页面核对卡片过滤和验证报错。批量收录将首个失败原因显示在任务汇总，并保留失败链接。 | 见 Shared 日志 `weChatContainerExcludesCardsAndReportsVerificationAfterRedirect`，Mac 日志 `pagesAreSavedOnceAndUnreadLinksComeBack`。Shared 的验证页错误分型通过；带卡片的 WebKit 夹具受环境限制返回 WKErrorDomain Code 5。Mac 的 404 汇总、原链接保留、其他文章照常写入均通过。404 缺提示为安装版已复现，修补后的安装版待验。 |
| A03 | `apps/mobile-ios/Shared/Clipper.swift:99–111,145–164,178–193` 合并简介、正文图和脚本图。 | `WeChatPage.page → PagePictures.take` 核对顺序、变体和实际图片文件；Mac `CollectLinks → OfflineCapture.images → LibraryAsset.read` 核对附件。 | 见 Shared `weChatPictureNotesKeepIntroOrderAndOneReferencePerImage`、Mac `collectedWeChatClipReportsUnreadableImagesAndReaderGetsTheValidAttachment`。Shared 短图文提取和两张图片文件验证通过；Mac 用例通过，已核对附件落盘及读取。 |
| A04 | `apps/mobile-ios/Shared/ClipLink.swift:13–49` 分享链接裁去句末标点。 | `LinkIntake` 先规范化公众号短链；新增和旧库记录共用页面键。验证同批、含逗号的旧记录、二次提交及长链签名落盘。 | 安装 Beta76 已复现重复两份。Mac `weChatDeduplicatesWithinAndAcrossBatchesWithoutChangingSignedLinks` 通过；Shared `longWeChatLinkPreservesSignedQueryAndRejectsAnotherPart` 通过。历史记录如果只留下跳转后的长链，现有记录无法反推没有保存的短链。 |
| A05 | `apps/mobile-ios/Shared/XHS.swift:49–80,94–171` 与 `tests/test_xhs_clip.py:302–356` 覆盖初始状态、OG 和失效页。 | `WebCapture.read → Clipper.captureForMac → RedNote`；双 ID 夹具核对标题与正文，Shared 核对 OG 视频和登录页。 | 见 Mac `macUsesRedNoteReaderWithTheRequestedNoteID`、Shared `redNoteMatchesDesktopIDAndSupportsOGVideo`。Mac 专用入口和 Shared ID、OG、登录拦截用例通过。真实小红书页面未访问。 |
| A06 | `core/clips.py:1017–1049,1071–1112,1493` 按文件 ID 刷新签名并保留旧附件名。 | 移动端 `PagePictures.take` 刷新地址并核对站点级 Referer；Mac `PictureBackfill` 对旧附件补存同名文件并比对 Markdown 字节。 | 见 Shared `signedRedNotePicturesRefreshByFileIDAndKeepOneAttachment` 通过，Mac 旧文补图 `refreshedRedNoteBackfillPublishesUnderTheLegacyName` 通过。Mac 新剪藏现在也在普通尺寸候选用尽后刷新一次原页，按原文件 ID 对齐地址。Mac `aNewRedNoteClipRefreshesAnExpiredImageByIdentity` 通过，磁盘里只写入匹配 ID 的附件。 |
| A07 | `apps/mobile-ios/Shared/Clipper.swift:145–177`、`core/clips.py:1082–1164` 原图失败尝试 640。 | Mac `OfflineCapture.images` 对同源图片和已批准的 CDN 下载；拒绝伪装成图片的响应，尝试备选地址，对仍失败者统计并留原地址。 | 见 Mac `aWeChatThumbnailBackfillsTheOriginalMacPathAfterSizeOrStatusFailure` 与 `collectedWeChatClipReportsUnreadableImagesAndReaderGetsTheValidAttachment`。Shared 和 Mac 的 640 回退通过。Mac 收录一篇、漏图提示一张，合成 PNG 已落盘，阅读器能读出与夹具一致的字节并解码；坏图保留原地址。另验证了同篇 27 张图写入年度附件目录。实际 CDN 状态未访问。 |
| A08 | `core/clips.py:1207,1279–1369`、`tests/test_clip_lookalikes.py` 区分字节去重、视觉近似及跨段引用。 | `PagePictureSource.duplicates → OfflineCapture.images`；相邻合并、隔段保留，Mac 测试使用可解码图片字节。 | 见 Mac `newMacClipUsesAllowedCDNAndPreservesDistantRepeats`、Shared `exactAndScaledImagesShareTheLargestFileAcrossParagraphs`。Mac 相邻去重、隔段复用和 Shared 同字节、近似图去重通过；真实长文图序仍待安装版核对。 |
| A09 | `core/html_markdown.py:345–355,461–471,506` 处理 srcset 和懒加载节点。 | `SparkCapture.WebCapture.capture` 和 `FeedText.markdown`，比对占位图、大图、带逗号地址和懒加载容器的 Markdown。 | 见 Shared `captureChoosesSrcsetAndRendersLazyContainersInAFixture`、`feedChoosesSrcsetAndRendersLazyContainers`。Feed HTML 转换通过；WebKit 夹具受 WKErrorDomain Code 5 阻断。Mac 其他网页的取图保留同站范围；Android 和真实 Substack 未验。 |
| A10 | `core/clip_capture.py:161–184`、`apps/mobile-ios/Shared/XPost.swift:15–30` 有专用取帖和通用续读。 | `WebCapture.read → Clipper` 注入 404 和异常 JSON，核对回退正文及双失败时的原原因；Shared 核对正常贴素材。 | 见 Mac `xContinuesWithOrdinaryReadingAndKeepsOriginalFailureIfItAlsoFails` 和 Shared `aPostKeepsItsWordsQuotePicturesAndFilm`。Mac 的 404/异常 JSON 回退和 Shared 正常贴、失效贴通过。实际 X 与接口未访问。 |
| A11 | `core/sources.py:1665–1705`、`tests/test_fetch_fallbacks.py:250–309` 只走唯一论文入口，PDF 保存原件。 | `WebCapture.readForArchive → CollectLinks`，核对封面原标题、PDF 入论文类、扫描文本和原件；直链入口改用 `PaperTitle.choose`。 | 见 Mac `implicitPaperArchivesOriginalPDFThroughCollectionAndSharing`、Shared 论文封面和隐式 PDF 测试。Mac 隐式 PDF 的附件字节和论文分类核对通过；Shared 的唯一论文按钮、歧义不跳转、无扩展名 PDF 和扫描 PDF 用例通过。直链标题原问题由用户在安装版复现，主控提供的 `PaperTitle` 源码用例已通过。 |
| A12 | `core/sources.py:1597–1644`、`tests/test_fetch_fallbacks.py:41–121` 对验证页和指定响应有界重试。 | `CapturePolicy.retry` 合成状态；`LibraryJobs.collect` 封装 404，核对任务汇总及保留原链接。 | 见 Shared `A12BoundedRetries`、`A12ChallengeVersusArticle` 和 Mac `pagesAreSavedOnceAndUnreadLinksComeBack`。Shared 状态重试通过；验证页对比 WebKit 夹具受 WKErrorDomain Code 5 阻断。真实离线切换和外站状态未做安装版验证。 |
| A13 | `apps/mobile-ios/Shared/Clipper.swift:54–66`、`core/sources.py:1647–1662,1677–1705` 只升 HTTPS，限制跳数及循环。 | `CapturePolicy` 相对刷新、循环、降级夹具；核对最终地址作为基址的规则。 | `navigationRejectsCyclesDowngradesAndExcessHops` 通过；相对资源 WebKit 夹具受 WKErrorDomain Code 5 阻断，实际重定向链待验。 |
| A14 | `apps/macos/Sources/Spark/ArticleLogin.swift:8–44`、`apps/macos/Tests/SparkTests/ArticleLoginTests.swift:68–94` 限制 Cookie 作用域和降级。 | `ArticleBrowser → WebCapture.readVisibleArticle` 验证隔离 WebView、同站门槛、仅正文和原稿保留。 | 见 Mac `A14PrivateArticleStaysOnSite`、`A14PrivateSessionKeepsTextOnly`。同域、端口、降级和隔离存储门槛通过；正文读取用例因离屏 WebKit 未完成导航而中止。实际登录及真实 Cookie 未参与。 |

系统分享单独归主控。A 组提供给分享入口的图片落盘 API 为 `OfflineCapture.images`，返回 `SavedPictures.text`、`missing`、`notice`。离线测试应显式写 `fetch:`；小红书原页刷新可另以 `refresh:` 注入。

Shared 完整筛选首轮共执行 37 项，32 项通过。5 项 WebKit 夹具失败，同时日志有进程扩展权限拒绝，结果按环境受限记录。日志为 `shared.log`，改为独立验证导航规则并去掉阻断的 WebKit 夹具后，33 项通过，见 `shared-offline.log`。Spark 1.0 的本地 Python 解释器在独立 HOME 下找不到 pytest，旧版依据以源码为准。

Mac 最终隔离回归完成 19 项，全部通过，见 `mac-offline-rerun.log`。较早一轮日志 `mac-replay.log` 保留了离屏登录正文用例的环境阻断记录。

另外，`StagedOpeningTests/isolatedLaunches` 使用 `test_valut` 的工作副本完成三轮隔离打开。三轮均识别出 164 篇资料，后两轮分别复用 131 和 129 条索引记录，并验证剪藏更新、删除、增补后的查询结果。日志为 `vault-open.log`。这项验证使用源码构建的测试入口。
