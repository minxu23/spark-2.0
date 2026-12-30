# Spark Brain · Android 原生场景对照

以 Brain/scenes.js 为索引。每个场景对照展开、直板、外屏三种尺寸的浅深两色，外屏参考窄屏稿。已测量指亮度与边缘分布，不能据此判断排版、交互或内容等价。相同截图可能源于右栏默认已展开。候选接口不代表服务已接通。

|编号|场景|原型路径|对应 Android 页面|现有接口|核对项|验证|
|---|---|---|---|---|---|---|
| 1 | 晨报与新反证 · today | today | HomeScreens / BrainHome | Connection.edition · arrivals · Research.state | 对照日期、简报、阅读入口与空库状态 | 6/6 已测量，待人工签收 |
| 2 | 从收录开始 · intakeB | bStart | BrainQueue / SubscriptionsScreen | Subscriptions.candidates · collectSelected | 真实待选内容。合并展示限本批完整且正文相同的报道 | 6/6 已测量，待人工签收 |
| 3 | 入库与归并 · receiptB | bStart → bIngest | BrainQueue / SubscriptionsScreen | Subscriptions.candidates · collectSelected | 真实待选内容。合并展示限本批完整且正文相同的报道 | 6/6 已测量，待人工签收 |
| 4 | 研究资料清单 · caseShelf | bStart → bIngest → bShelf | HomeScreens / LibraryScreen / BrainHome | ShelfList · ShelfFilter | 按实际资料展示。大库使用隔离样例 | 6/6 已测量，待人工签收 |
| 5 | 对照实验用时 · change | b:change | BrainEvidence / ResearchScreens | ResearchFile.proofs · text · quote | 核对引文位置和失效隐藏。无同组计时数据时不生成图表 | 6/6 已测量，待人工签收 |
| 6 | 独立复测 · 关键原段 · sourceB | b:change → bDoc:18 | BrainEvidence / ResearchScreens | ResearchFile.proofs · text · quote | 核对引文位置和失效隐藏。无同组计时数据时不生成图表 | 6/6 已测量，待人工签收 |
| 7 | 原始研究 · 计时范围 · oldPaper | b:change → bDoc:18 → bDoc:20 | BrainEvidence / ResearchScreens | ResearchFile.proofs · text · quote | 核对引文位置和失效隐藏。无同组计时数据时不生成图表 | 6/6 已测量，待人工签收 |
| 8 | 同源报道 · retell | b:change → bDoc:18 → bDoc:19 | BrainEvidence / ResearchScreens | ResearchFile.proofs · text · quote | 核对引文位置和失效隐藏。无同组计时数据时不生成图表 | 6/6 已测量，待人工签收 |
| 9 | 背景材料 · contextB | b:change → bDoc:18 → bDoc:21 | BrainEvidence / ResearchScreens | ResearchFile.proofs · text · quote | 核对引文位置和失效隐藏。无同组计时数据时不生成图表 | 6/6 已测量，待人工签收 |
| 10 | 复核判断 · decision | b:change → bDoc:18 → b:decision | ResearchScreens | ResearchFile.review · judgementHistory · reschedule | 复核版本、历史、改期取消与证据权限 | 6/6 已测量，待人工签收 |
| 11 | 修订前后 · revision | b:change → bDoc:18 → b:decision → b:revision | ResearchScreens | ResearchFile.review · judgementHistory · reschedule | 复核版本、历史、改期取消与证据权限 | 6/6 已测量，待人工签收 |
| 12 | 确认新版本 · confirmB | b:change → bDoc:18 → b:decision → b:revision → b:confirmB | ResearchScreens | ResearchFile.review · judgementHistory · reschedule | 复核版本、历史、改期取消与证据权限 | 6/6 已测量，待人工签收 |
| 13 | 已保存第 3 版 · doneB | b:change → bDoc:18 → b:decision → b:revision → b:confirmB → bConfirm | ResearchScreens | ResearchFile.review · judgementHistory · reschedule | 复核版本、历史、改期取消与证据权限 | 6/6 已测量，待人工签收 |
| 14 | 判断版本记录 · history | b:change → bDoc:18 → b:decision → b:revision → b:confirmB → bConfirm → b:history | ResearchScreens | ResearchFile.review · judgementHistory · reschedule | 复核版本、历史、改期取消与证据权限 | 6/6 已测量，待人工签收 |
| 15 | 查看旧版 · archiveB | b:change → bDoc:18 → b:decision → b:revision → b:confirmB → bConfirm → b:history → bArchive:2 | ResearchScreens | ResearchFile.review · judgementHistory · reschedule | 复核版本、历史、改期取消与证据权限 | 6/6 已测量，待人工签收 |
| 16 | 恢复前核对 · restoreB | b:change → bDoc:18 → b:decision → b:revision → b:confirmB → bConfirm → b:history → bArchive:2 → b:restoreB | ResearchScreens | ResearchFile.review · judgementHistory · reschedule | 复核版本、历史、改期取消与证据权限 | 6/6 已测量，待人工签收 |
| 17 | 翌日 · 无重要变化 · quiet | b:change → bDoc:18 → b:decision → b:revision → b:confirmB → bConfirm → bTomorrow | BrainTracking / BrainHome | TrackingPlan · Subscriptions.state · Research.state | 进入页面时检查覆盖范围。本机可选系统提醒，未验证真机投递，不在后台联网抓取 | 6/6 已测量，待人工签收 |
| 18 | 已阅仍待复核 · seenB | b:change → back | BrainEvidence / ResearchScreens | ResearchFile.proofs · text · quote | 核对引文位置和失效隐藏。无同组计时数据时不生成图表 | 6/6 已测量，待人工签收 |
| 19 | 探索新线索 · discovery | b:discovery | BrainTracking / BrainHome | TrackingPlan · Subscriptions.state · Research.state | 进入页面时检查覆盖范围。本机可选系统提醒，未验证真机投递，不在后台联网抓取 | 6/6 已测量，待人工签收 |
| 20 | 到期待查证 · upcoming | b:upcoming | BrainTracking / BrainHome | TrackingPlan · Subscriptions.state · Research.state | 进入页面时检查覆盖范围。本机可选系统提醒，未验证真机投递，不在后台联网抓取 | 6/6 已测量，待人工签收 |
| 21 | 检查范围 · checks | b:checks | BrainTracking / BrainHome | TrackingPlan · Subscriptions.state · Research.state | 进入页面时检查覆盖范围。本机可选系统提醒，未验证真机投递，不在后台联网抓取 | 6/6 已测量，待人工签收 |
| 22 | 研究工作台 · review | tab:review | HomeScreens / ResearchScreens | Research.state · ResearchFile | 快速判断与正式保存分开 | 6/6 已测量，待人工签收 |
| 23 | 主题概览 · topicB | tab:review → b:topicB | HomeScreens / ResearchScreens | Research.state · ResearchFile | 快速判断与正式保存分开 | 6/6 已测量，待人工签收 |
| 24 | 研究框架与提问 · researchB | tab:review → b:topicB → b:researchB | BrainInquiry / BrainEvidence | ResearchFile · ResearchText | 本地查证及原段回看，未接入远端推理 | 6/6 已测量，待人工签收 |
| 25 | 先澄清 · clarifyB | tab:review → b:topicB → b:researchB → bSwitch:clarify → bSwitch:debate → bExample → bAsk | BrainInquiry / BrainEvidence | ResearchFile · ResearchText | 本地查证及原段回看，未接入远端推理 | 6/6 已测量，待人工签收 |
| 26 | 反方追问 · debateB | tab:review → b:topicB → b:researchB → bSwitch:clarify → bSwitch:debate → bExample → bAsk → bLab:cycle | BrainInquiry / BrainEvidence | ResearchFile · ResearchText | 本地查证及原段回看，未接入远端推理 | 6/6 已测量，待人工签收 |
| 27 | 查证结果 · answerB | tab:review → b:topicB → b:researchB → bSwitch:debate → bExample → bAsk → bLab:scope | BrainInquiry / BrainEvidence | ResearchFile · ResearchText | 本地查证及原段回看，未接入远端推理 | 6/6 已测量，待人工签收 |
| 28 | 证据和资料 · materialsB | tab:review → b:topicB → b:materialsB | BrainEvidence / ResearchScreens | ResearchFile.proofs · text · quote | 核对引文位置和失效隐藏。无同组计时数据时不生成图表 | 6/6 已测量，待人工签收 |
| 29 | 研究报告 · reportB | b:change → bDoc:18 → b:decision → b:revision → b:confirmB → bConfirm → b:reportB | BrainEvidence | ResearchFile.State.reports · ResearchFile.text | 锁定报告版本，当前判断原段与报告引用分开 | 6/6 已测量，待人工签收 |
| 30 | 报告 · 洞见 · insightB | b:change → bDoc:18 → b:decision → b:revision → b:confirmB → bConfirm → b:reportB → bReport:洞见 | BrainEvidence | ResearchFile.State.reports · ResearchFile.text | 锁定报告版本，当前判断原段与报告引用分开 | 6/6 已测量，待人工签收 |
| 31 | 报告 · 全文 · fullB | b:change → bDoc:18 → b:decision → b:revision → b:confirmB → bConfirm → b:reportB → bReport:全文 | BrainEvidence | ResearchFile.State.reports · ResearchFile.text | 锁定报告版本，当前判断原段与报告引用分开 | 6/6 已测量，待人工签收 |
| 32 | 保留原判断 · keepB | b:change → bDoc:18 → b:decision → b:keepB | ResearchScreens | ResearchFile.review · judgementHistory · reschedule | 复核版本、历史、改期取消与证据权限 | 6/6 已测量，待人工签收 |
| 33 | 安排复核 · deferB | b:change → bDoc:18 → b:decision → b:deferB | ResearchScreens | ResearchFile.review · judgementHistory · reschedule | 复核版本、历史、改期取消与证据权限 | 6/6 已测量，待人工签收 |
| 34 | 我的关注 · following | b:following | BrainTracking / BrainHome | TrackingPlan · Subscriptions.state · Research.state | 进入页面时检查覆盖范围。本机可选系统提醒，未验证真机投递，不在后台联网抓取 | 6/6 已测量，待人工签收 |
| 35 | 跟踪设置 · settingsBrain | b:following → b:settingsBrain | BrainTracking / BrainHome | TrackingPlan · Subscriptions.state · Research.state | 进入页面时检查覆盖范围。本机可选系统提醒，未验证真机投递，不在后台联网抓取 | 6/6 已测量，待人工签收 |
| 36 | 已暂缓 · delayed | b:change → bDoc:18 → b:decision → b:deferB → bLater | ResearchScreens | ResearchFile.review · judgementHistory · reschedule | 复核版本、历史、改期取消与证据权限 | 6/6 已测量，待人工签收 |
| 37 | 到期未决 · due | bState:due | BrainTracking / BrainHome | TrackingPlan · Subscriptions.state · Research.state | 进入页面时检查覆盖范围。本机可选系统提醒，未验证真机投递，不在后台联网抓取 | 6/6 已测量，待人工签收 |
| 38 | 部分来源离线 · partial | bState:partial | BrainTracking / BrainHome | TrackingPlan · Subscriptions.state · Research.state | 进入页面时检查覆盖范围。本机可选系统提醒，未验证真机投递，不在后台联网抓取 | 6/6 已测量，待人工签收 |
| 39 | 重复报道合并 · repost | b:change → bDoc:18 → b:decision → b:revision → b:confirmB → bConfirm → bState:repost | BrainQueue / SubscriptionsScreen | Subscriptions.candidates · collectSelected | 真实待选内容。合并展示限本批完整且正文相同的报道 | 6/6 已测量，待人工签收 |
| 40 | 原文撤权 · revoked | bState:revoked | BrainEvidence / ResearchScreens | ResearchFile.proofs · text · quote | 核对引文位置和失效隐藏。无同组计时数据时不生成图表 | 6/6 已测量，待人工签收 |
| 41 | 接着读 · resume | resume:3 | BrainHome / ReaderScreen | ReaderPage · ReadingStore | 核对读到的位置与返回，未做真实折叠 | 6/6 已测量，待人工签收 |
| 42 | 专注阅读 · focus | focus | BrainHome / ReaderScreen | ReaderPage · ReadingStore | 核对读到的位置与返回，未做真实折叠 | 6/6 已测量，待人工签收 |
| 43 | 全库搜索 · find | find | LibraryScreen / HomeScreens | ShelfFilter · ShelfList | 查询、来源、筛选和返回 | 6/6 已测量，待人工签收 |
| 44 | 随手记 · write | write | AddScreen | LocalLibrary | 核对输入和取消 | 6/6 已测量，待人工签收 |
| 45 | 书架 · shelf | tab:shelf | HomeScreens / LibraryScreen / BrainHome | ShelfList · ShelfFilter | 按实际资料展示。大库使用隔离样例 | 6/6 已测量，待人工签收 |
| 46 | 筛选与排序 · narrow | tab:shelf → narrow → year:2023 → status:unopened | LibraryScreen / HomeScreens | ShelfFilter · ShelfList | 查询、来源、筛选和返回 | 6/6 已测量，待人工签收 |
| 47 | 选择来源 · sources | tab:shelf → narrow → year:2023 → sourcePicker | LibraryScreen / HomeScreens | ShelfFilter · ShelfList | 查询、来源、筛选和返回 | 6/6 已测量，待人工签收 |
| 48 | 找回往年文章 · filtered | tab:shelf → demoSearch:推理成本 → narrow → year:2023 → applyScope | LibraryScreen / HomeScreens | ShelfFilter · ShelfList | 查询、来源、筛选和返回 | 6/6 已测量，待人工签收 |
| 49 | 阅读旧文 · article | tab:shelf → demoSearch:推理成本 → narrow → year:2023 → applyScope → openResult | ReaderScreen / ReaderContext / ReaderParts | ReaderPage · ReadingStore | 正文、右侧上下文及返回。阅读工具栏与原型尚有差异 | 6/6 已测量，待人工签收 |
| 50 | 收藏与分类 · library | tab:shelf → panelOpen:书架 | HomeScreens / LibraryScreen / BrainHome | ShelfList · ShelfFilter | 按实际资料展示。大库使用隔离样例 | 6/6 已测量，待人工签收 |
| 51 | 星标 · stars | cat:星标 | HomeScreens / LibraryScreen / BrainHome | ShelfList · ShelfFilter | 按实际资料展示。大库使用隔离样例 | 6/6 已测量，待人工签收 |
| 52 | 稍后再读 · later | cat:稍后再读 | HomeScreens / LibraryScreen / BrainHome | ShelfList · ShelfFilter | 按实际资料展示。大库使用隔离样例 | 6/6 已测量，待人工签收 |
| 53 | 剪藏 · clips | cat:剪藏 | HomeScreens / LibraryScreen / BrainHome | ShelfList · ShelfFilter | 按实际资料展示。大库使用隔离样例 | 6/6 已测量，待人工签收 |
| 54 | 随手记列表 · jots | cat:随手记 | HomeScreens / LibraryScreen / BrainHome | ShelfList · ShelfFilter | 按实际资料展示。大库使用隔离样例 | 6/6 已测量，待人工签收 |
| 55 | 节目目录 · 全部收录 · shows | cat:播客 | BrainMedia / MediaShelf / Gathered | Connection.gathered · ShelfFilter | 展开时默认显示对应范围，核对筛选与来源 | 6/6 已测量，待人工签收 |
| 56 | 按单集浏览 · episodesList | cat:播客 → catalogView:docs | BrainMedia / MediaShelf / Gathered | Connection.gathered · ShelfFilter | 展开时默认显示对应范围，核对筛选与来源 | 6/6 已测量，待人工签收 |
| 57 | 节目分类 · showTopics | cat:播客 → topicMenu | BrainMedia / MediaShelf / Gathered | Connection.gathered · ShelfFilter | 展开时默认显示对应范围，核对筛选与来源 | 6/6 已测量，待人工签收 |
| 58 | 单档节目 · program | cat:播客 → source:0 | BrainMedia / MediaShelf / Gathered | Connection.gathered · ShelfFilter | 展开时默认显示对应范围，核对筛选与来源 | 6/6 已测量，待人工签收 |
| 59 | 按会议浏览 · meet | cat:会议 | BrainMedia / MediaShelf / Gathered | Connection.gathered · ShelfFilter | 展开时默认显示对应范围，核对筛选与来源 | 6/6 已测量，待人工签收 |
| 60 | 会议年份 · meetYears | cat:会议 → topicMenu | BrainMedia / MediaShelf / Gathered | Connection.gathered · ShelfFilter | 展开时默认显示对应范围，核对筛选与来源 | 6/6 已测量，待人工签收 |
| 61 | 会议资料列表 · meetingDocs | cat:会议 → meetingView:docs | BrainMedia / MediaShelf / Gathered | Connection.gathered · ShelfFilter | 展开时默认显示对应范围，核对筛选与来源 | 6/6 已测量，待人工签收 |
| 62 | 单场会议 · meeting | cat:会议 → meeting:4 | BrainMedia / MediaShelf / Gathered | Connection.gathered · ShelfFilter | 展开时默认显示对应范围，核对筛选与来源 | 6/6 已测量，待人工签收 |
| 63 | 切换历届会议 · editions | cat:会议 → meeting:4 → panelOpen:历届 | BrainMedia / MediaShelf / Gathered | Connection.gathered · ShelfFilter | 展开时默认显示对应范围，核对筛选与来源 | 6/6 已测量，待人工签收 |
| 64 | 阅读演讲 · talk | cat:会议 → meeting:4 → read:4 | ReaderScreen / ReaderContext / ReaderParts | ReaderPage · ReadingStore | 正文、右侧上下文及返回。阅读工具栏与原型尚有差异 | 6/6 已测量，待人工签收 |
| 65 | 同场资料 · sameEvent | cat:会议 → meeting:4 → read:100005 → panelOpen:同场 | ReaderScreen / ReaderContext / ReaderParts | ReaderPage · ReadingStore | 正文、右侧上下文及返回。阅读工具栏与原型尚有差异 | 6/6 已测量，待人工签收 |
| 66 | 会议选材 · meetPick | cat:会议 → meeting:4 → multi → pickDoc:4 → pickDoc:100005 | BrainMaterials | Connection.contextList · Research.state | 本机材料清单保存引用。原段作为证据另行选择 | 6/6 已测量，待人工签收 |
| 67 | 论文 · 全部格式 · papers | cat:论文 | HomeScreens / LibraryScreen / BrainHome | ShelfList · ShelfFilter | 按实际资料展示。大库使用隔离样例 | 6/6 已测量，待人工签收 |
| 68 | 订阅源目录 · feeds | cat:信息 | InformationSources / LibraryScreen | ShelfList · Subscriptions | 来源、固定状态与右栏 | 6/6 已测量，待人工签收 |
| 69 | 订阅源分类 · feedTopics | cat:信息 → topicMenu | InformationSources / LibraryScreen | ShelfList · Subscriptions | 来源、固定状态与右栏 | 6/6 已测量，待人工签收 |
| 70 | 按分类查来源 · feedGroup | cat:信息 → topic:算力芯片 | InformationSources / LibraryScreen | ShelfList · Subscriptions | 来源、固定状态与右栏 | 6/6 已测量，待人工签收 |
| 71 | 已固定来源 · pinned | cat:信息 → topic:pinned | InformationSources / LibraryScreen | ShelfList · Subscriptions | 来源、固定状态与右栏 | 6/6 已测量，待人工签收 |
| 72 | 按文章浏览 · articles | cat:信息 → catalogView:docs | InformationSources / LibraryScreen | ShelfList · Subscriptions | 来源、固定状态与右栏 | 6/6 已测量，待人工签收 |
| 73 | 单个订阅源 · feed | cat:信息 → source:1 | InformationSources / LibraryScreen | ShelfList · Subscriptions | 来源、固定状态与右栏 | 6/6 已测量，待人工签收 |
| 74 | 阅读信息 · feedArticle | cat:信息 → source:1 → read:1 | ReaderScreen / ReaderContext / ReaderParts | ReaderPage · ReadingStore | 正文、右侧上下文及返回。阅读工具栏与原型尚有差异 | 6/6 已测量，待人工签收 |
| 75 | 同源文章 · peerArticles | cat:信息 → source:1 → read:1 → panelOpen:同源 | ReaderScreen / ReaderContext / ReaderParts | ReaderPage · ReadingStore | 正文、右侧上下文及返回。阅读工具栏与原型尚有差异 | 6/6 已测量，待人工签收 |
| 76 | 简报列表 · digests | cat:简报 | HomeScreens / LibraryScreen / BrainHome | ShelfList · ShelfFilter | 按实际资料展示。大库使用隔离样例 | 6/6 已测量，待人工签收 |
| 77 | 整理稿 · podcast | cat:播客 → source:0 → read:0 | ReaderScreen / ReaderContext / ReaderParts | ReaderPage · ReadingStore | 正文、右侧上下文及返回。阅读工具栏与原型尚有差异 | 6/6 已测量，待人工签收 |
| 78 | 小结 · summary | cat:播客 → source:0 → read:0 → version:小结 | ReaderScreen / ReaderContext / ReaderParts | ReaderPage · ReadingStore | 正文、右侧上下文及返回。阅读工具栏与原型尚有差异 | 6/6 已测量，待人工签收 |
| 79 | 中英对照 · bilingual | cat:播客 → source:0 → read:0 → lang:中英对照 | ReaderScreen / ReaderContext / ReaderParts | ReaderPage · ReadingStore | 正文、右侧上下文及返回。阅读工具栏与原型尚有差异 | 6/6 已测量，待人工签收 |
| 80 | 往期节目 · episodes | cat:播客 → source:0 → read:0 → panelOpen:往期 | ReaderScreen / ReaderContext / ReaderParts | ReaderPage · ReadingStore | 正文、右侧上下文及返回。阅读工具栏与原型尚有差异 | 6/6 已测量，待人工签收 |
| 81 | 章节目录 · chapters | cat:播客 → source:0 → read:0 → panelOpen:章节 | ReaderScreen / ReaderContext / ReaderParts | ReaderPage · ReadingStore | 正文、右侧上下文及返回。阅读工具栏与原型尚有差异 | 6/6 已测量，待人工签收 |
| 82 | 阅读笔记 · annotations | cat:播客 → source:0 → read:0 → panelOpen:笔记 | ReaderScreen / ReaderContext / ReaderParts | ReaderPage · ReadingStore | 正文、右侧上下文及返回。阅读工具栏与原型尚有差异 | 6/6 已测量，待人工签收 |
| 83 | 查看原话 · original | cat:播客 → source:0 → read:0 → quote | ReaderScreen / ReaderContext / ReaderParts | ReaderPage · ReadingStore | 正文、右侧上下文及返回。阅读工具栏与原型尚有差异 | 6/6 已测量，待人工签收 |
| 84 | 引用到复盘 · cite | cat:播客 → source:0 → read:0 → cite | ReaderScreen / ReaderContext / ReaderParts | ReaderPage · ReadingStore | 正文、右侧上下文及返回。阅读工具栏与原型尚有差异 | 6/6 已测量，待人工签收 |
| 85 | 研究主题 · topics | tab:review → topics | HomeScreens / ResearchScreens | Research.state · ResearchFile | 快速判断与正式保存分开 | 6/6 已测量，待人工签收 |
| 86 | 新建主题 · newTopic | tab:review → newTopic | HomeScreens / ResearchScreens | Research.state · ResearchFile | 快速判断与正式保存分开 | 6/6 已测量，待人工签收 |
| 87 | 跨分类选材 · select | tab:review → multiFromHome → pickDoc:3 → pickDoc:4 | BrainMaterials | Connection.contextList · Research.state | 本机材料清单保存引用。原段作为证据另行选择 | 6/6 已测量，待人工签收 |
| 88 | 已选资料 · basket | tab:review → multiFromHome → pickDoc:3 → pickDoc:4 → basket | BrainMaterials | Connection.contextList · Research.state | 本机材料清单保存引用。原段作为证据另行选择 | 6/6 已测量，待人工签收 |
| 89 | 研究材料 · materials | tab:review → multiFromHome → pickDoc:3 → pickDoc:4 → submitPicked → materials | BrainMaterials | Connection.contextList · Research.state | 本机材料清单保存引用。原段作为证据另行选择 | 6/6 已测量，待人工签收 |
| 90 | 逐条核对 · proofs | tab:review → proofs | ResearchScreens | ResearchFile.review · judgementHistory · reschedule | 复核版本、历史、改期取消与证据权限 | 6/6 已测量，待人工签收 |
| 91 | 复核判断 · judge | tab:review → judge | HomeScreens / ResearchScreens | Research.state · ResearchFile | 快速判断与正式保存分开 | 6/6 已测量，待人工签收 |
| 92 | 复核后 · verdict | tab:review → judge → decide:有待验证 | HomeScreens / ResearchScreens | Research.state · ResearchFile | 快速判断与正式保存分开 | 6/6 已测量，待人工签收 |
| 93 | 读书笔记 · notes | tab:review → notes | Sides / ReviewScreens | ReadingStore · Review | 核对笔记与报告列表 | 6/6 已测量，待人工签收 |
| 94 | 复盘报告 · reports | tab:review → reports | Sides / ReviewScreens | ReadingStore · Review | 核对笔记与报告列表 | 6/6 已测量，待人工签收 |
| 95 | 我的 · mine | tab:mine | MineScreen | MobileSession | 本机状态，未接入真实服务 | 6/6 已测量，待人工签收 |
| 96 | 订阅管理 · subs | tab:mine → subs | SubscriptionsScreen / BrainMedia | Subscriptions | 本地合成来源，未验证外网订阅 | 6/6 已测量，待人工签收 |
| 97 | 选择节目 · queue | tab:mine → subs → queue → select:8 → select:9 | BrainQueue / SubscriptionsScreen | Subscriptions.candidates · collectSelected | 真实待选内容。合并展示限本批完整且正文相同的报道 | 6/6 已测量，待人工签收 |
| 98 | 收录计划 · plan | tab:mine → subs → queue → select:8 → select:9 → plan | BrainQueue / SubscriptionsScreen | Subscriptions.candidates · collectSelected | 真实待选内容。合并展示限本批完整且正文相同的报道 | 6/6 已测量，待人工签收 |
| 99 | 整理任务 · tasks | tab:mine → subs → queue → select:8 → select:9 → plan → collect | BrainQueue / SubscriptionsScreen | Subscriptions.candidates · collectSelected | 真实待选内容。合并展示限本批完整且正文相同的报道 | 6/6 已测量，待人工签收 |
| 100 | 资料库同步 · sync | tab:mine → serviceLink → mxServicePick:Team → mxServicePair → back → librarySync | MineScreen / SyncViews | MobileSession | 仅核对隔离状态界面，没有执行同步 | 6/6 已测量，待人工签收 |
| 101 | 我的 Mac · mac | tab:mine → macLink | MineScreen / SyncViews | MobileSession | 仅核对隔离状态界面，没有执行同步 | 6/6 已测量，待人工签收 |
| 102 | 阅读与外观 · settings | tab:mine → appearance | StyleScreen | Appearance | 保留用户字体和独立阅读偏好 | 6/6 已测量，待人工签收 |
| 103 | 助手与模型 · assistant | tab:mine → assistant | AssistantScreen / FocusViews | MobileSession | 隔离配置界面，不发送模型请求 | 6/6 已测量，待人工签收 |
| 104 | 联网与花费 · costs | tab:mine → costs | AssistantScreen / FocusViews | MobileSession | 隔离配置界面，不发送模型请求 | 6/6 已测量，待人工签收 |
| 105 | 笔记与进度 · progress | tab:mine → myNotes | MineScreen | MobileSession | 本机状态，未接入真实服务 | 6/6 已测量，待人工签收 |
| 106 | 空资料库 · empty | empty | HomeScreens / BrainHome | Connection.edition · arrivals · Research.state | 对照日期、简报、阅读入口与空库状态 | 6/6 已测量，待人工签收 |
| 107 | 当日 · 已复核 · reviewedB | b:change → bDoc:18 → b:decision → b:revision → b:confirmB → bConfirm → tab:today | BrainTracking / BrainHome | TrackingPlan · Subscriptions.state · Research.state | 进入页面时检查覆盖范围。本机可选系统提醒，未验证真机投递，不在后台联网抓取 | 6/6 已测量，待人工签收 |
| 108 | 待新证据 · 已暂停跟踪 · pausedB | b:change → bDoc:18 → b:decision → b:deferB → bDefer:收到新证据时 → bLater → bTrack | BrainTracking / BrainHome | TrackingPlan · Subscriptions.state · Research.state | 进入页面时检查覆盖范围。本机可选系统提醒，未验证真机投递，不在后台联网抓取 | 6/6 已测量，待人工签收 |
| 109 | 单集收录 · singles | cat:播客 → podScope:single | BrainMedia / MediaShelf / Gathered | Connection.gathered · ShelfFilter | 展开时默认显示对应范围，核对筛选与来源 | 6/6 已测量，待人工签收 |
| 110 | 阅读单集 · 保留来源 · oneReader | cat:播客 → podScope:single → read:22 | ReaderScreen / ReaderContext / ReaderParts | ReaderPage · ReadingStore | 正文、右侧上下文及返回。阅读工具栏与原型尚有差异 | 6/6 已测量，待人工签收 |
| 111 | 从单集订阅节目 · oneJoin | cat:播客 → podScope:single → read:22 → oneJoin:22 | SubscriptionsScreen / BrainMedia | Subscriptions | 本地合成来源，未验证外网订阅 | 6/6 已测量，待人工签收 |
| 112 | 订阅后保留单集 · oneJoined | cat:播客 → podScope:single → read:22 → oneJoin:22 → oneConfirm:22 → oneShow:22 | SubscriptionsScreen / BrainMedia | Subscriptions | 本地合成来源，未验证外网订阅 | 6/6 已测量，待人工签收 |
| 113 | 收录播客单集 · oneAdd | cat:播客 → oneAdd | AddScreen | LocalLibrary | 单集预览、确认和阅读 | 6/6 已测量，待人工签收 |
| 114 | 单集预览 · onePreview | cat:播客 → oneAdd → oneExample | AddScreen | LocalLibrary | 单集预览、确认和阅读 | 6/6 已测量，待人工签收 |
| 115 | 单集收录完成 · oneSaved | cat:播客 → oneAdd → oneExample → oneAccept | AddScreen | LocalLibrary | 单集预览、确认和阅读 | 6/6 已测量，待人工签收 |
| 116 | 论文 · 有 PDF · hasPDF | cat:论文 → pdfFilter:pdf | HomeScreens / LibraryScreen / BrainHome | ShelfList · ShelfFilter | 按实际资料展示。大库使用隔离样例 | 6/6 已测量，待人工签收 |
| 117 | 论文 · 仅文字 · textPaper | cat:论文 → pdfFilter:text | HomeScreens / LibraryScreen / BrainHome | ShelfList · ShelfFilter | 按实际资料展示。大库使用隔离样例 | 6/6 已测量，待人工签收 |
| 118 | 导读与原页入口 · paperRead | cat:论文 → read:2 | ReaderScreen / ReaderContext / ReaderParts | ReaderPage · ReadingStore | 正文、右侧上下文及返回。阅读工具栏与原型尚有差异 | 6/6 已测量，待人工签收 |
| 119 | 查看 PDF 原页 · pdfOriginal | cat:论文 → pdfOpen:2 | FilesScreen | ReaderPage · PdfRenderer | 模拟器合成文件，目录为实际页码，支持夜间与原色切换 | 6/6 已测量，待人工签收 |
| 120 | PDF 翻页与目录 · pdfPage2 | cat:论文 → pdfOpen:2 → pdfPage:2 | FilesScreen | ReaderPage · PdfRenderer | 模拟器合成文件，目录为实际页码，支持夜间与原色切换 | 6/6 已测量，待人工签收 |
| 121 | 导入独立 PDF · pdfImport | cat:论文 → pdfImport | AddScreen | LocalLibrary | 模拟器文件选择与判重 | 6/6 已测量，待人工签收 |
| 122 | 导入后打开原页 · pdfImported | cat:论文 → pdfImport → pdfImportAccept | FilesScreen | ReaderPage · PdfRenderer | 模拟器合成文件，目录为实际页码，支持夜间与原色切换 | 6/6 已测量，待人工签收 |
| 123 | 单集 · 零星学习 · singlePlaylist | cat:播客 → podScope:playlist | BrainMedia / MediaShelf / Gathered | Connection.gathered · ShelfFilter | 展开时默认显示对应范围，核对筛选与来源 | 6/6 已测量，待人工签收 |
| 124 | 大库 · 上百档节目 · podcastScale | largeArchive → cat:播客 | BrainMedia / MediaShelf / Gathered | Connection.gathered · ShelfFilter | 展开时默认显示对应范围，核对筛选与来源 | 6/6 已测量，待人工签收 |
| 125 | 大库 · 上千篇论文 · paperScale | largeArchive → cat:论文 | HomeScreens / LibraryScreen / BrainHome | ShelfList · ShelfFilter | 按实际资料展示。大库使用隔离样例 | 6/6 已测量，待人工签收 |
| 126 | 选择收录范围 · podFilter | cat:播客 → podFilter | BrainMedia / MediaShelf / Gathered | Connection.gathered · ShelfFilter | 展开时默认显示对应范围，核对筛选与来源 | 6/6 已测量，待人工签收 |
| 127 | 已订阅且有收录 · podFollowing | cat:播客 → podScope:following | BrainMedia / MediaShelf / Gathered | Connection.gathered · ShelfFilter | 展开时默认显示对应范围，核对筛选与来源 | 6/6 已测量，待人工签收 |
| 128 | 未订阅的节目 · podUnfollowed | cat:播客 → podScope:unfollowed | BrainMedia / MediaShelf / Gathered | Connection.gathered · ShelfFilter | 展开时默认显示对应范围，核对筛选与来源 | 6/6 已测量，待人工签收 |
| 129 | 来源详情与自动检查 · subDetail | tab:mine → subs → subDetail:播客-studio | SubscriptionsScreen / BrainMedia | Subscriptions | 本地合成来源，未验证外网订阅 | 6/6 已测量，待人工签收 |
| 130 | 尚未收录 · subEmpty | tab:mine → subs → subPane:empty | SubscriptionsScreen / BrainMedia | Subscriptions | 本地合成来源，未验证外网订阅 | 6/6 已测量，待人工签收 |
| 131 | 订阅后的首次更新 · subEmptyDetail | tab:mine → subs → subDetail:播客-science | SubscriptionsScreen / BrainMedia | Subscriptions | 本地合成来源，未验证外网订阅 | 6/6 已测量，待人工签收 |
| 132 | 已暂停的来源 · subPaused | tab:mine → subs → subPane:paused | SubscriptionsScreen / BrainMedia | Subscriptions | 本地合成来源，未验证外网订阅 | 6/6 已测量，待人工签收 |
| 133 | 添加来源 · subAdd | tab:mine → subs → subAdd | SubscriptionsScreen / BrainMedia | Subscriptions | 本地合成来源，未验证外网订阅 | 6/6 已测量，待人工签收 |
| 134 | 确认新订阅 · subPreview | tab:mine → subs → subAdd → subPreview:43 | SubscriptionsScreen / BrainMedia | Subscriptions | 本地合成来源，未验证外网订阅 | 6/6 已测量，待人工签收 |
| 135 | 刷新后选择单集 · subChecked | tab:mine → subs → refresh | SubscriptionsScreen / BrainMedia | Subscriptions | 本地合成来源，未验证外网订阅 | 6/6 已测量，待人工签收 |
| 136 | 取消订阅前确认 · subStop | tab:mine → subs → subDetail:播客-studio → subStop:播客-studio | SubscriptionsScreen / BrainMedia | Subscriptions | 本地合成来源，未验证外网订阅 | 6/6 已测量，待人工签收 |
| 137 | 取消后仍可读 · subRetained | tab:mine → subs → subDetail:播客-studio → subStop:播客-studio → subConfirmStop → cat:播客 → source:0 | SubscriptionsScreen / BrainMedia | Subscriptions | 本地合成来源，未验证外网订阅 | 6/6 已测量，待人工签收 |
| 138 | 信息来源 · subFeeds | tab:mine → subs → subKind:信息 | SubscriptionsScreen / BrainMedia | Subscriptions | 本地合成来源，未验证外网订阅 | 6/6 已测量，待人工签收 |
