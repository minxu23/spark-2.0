# Spark Brain 客户端契约 v1

[合成案例](brain-v1.json)　·　[Swift 原生契约测试](../../../clients/apple/Shared/Tests/SparkCoreTests/BrainClientContractTests.swift)　·　[跨端校验脚本](verify.py)　·　[验收记录](../../../docs/审查记录/Spark%20Brain%20V74%20跨主题验收.md)

Apple 和 Android 共用下列读模型。文件是离线联调样本，顶层 schema 为样本版本。接入时保留客户端自己的导航、字号、分栏和返回行为。生产端传输、设备间接力与后台推送另行接入。作用域由当前登录空间、成员和授权资料确定。禁止把本地路径、源文、提示词、密钥或私人笔记加入事件。

## 1　任务与恢复

[BrainTaskEvent](../../../clients/apple/Shared/Sources/SparkCore/BrainDeliveryContract.swift) 从 ResearchStream.event 读取。topic 关联主题，task 标识本次任务。以这两个键恢复，不能按题目或当前显示位置找回。读断点前重新确认资料版本、模型和范围。已完成任务读取档案，恢复预览不应创建第二份档案。

| 字段 | 语义 |
| --- | --- |
| phase | sources、reading、outline、chapters、review、finalCheck、paused、finished。finished 只表示管线返回，签发另看 edition.state |
| selected / written / checked | 入选原段数、已形成章节数、曾有有效核查回执的判断数。均按当前任务计数，不用来推算剩余时间或签发 |
| waiting | 正在等待的请求，attempt 只在任务内有效。sinceMS 用 Unix 毫秒。stage 是说明文字，禁止按本地化字符串分支 |
| latest | 最近完整稿的版本键。首次成稿前可缺省。核查、暂停与断点预览期间可以保持不变 |
| resumed / needsNewAuthorization | 从断点重建及当前是否须重新确认。续研与外部查证始终需要单独授权 |

示例中 waiting 和 resumed 的 task 与 latest 相同。离开后重新打开仍可取回初稿。恢复的等待列表为空，不能把离开前的请求显示成仍在执行。输入、选材和原文定位由客户端保留在本地，事件不携带输入正文。

## 2　版本与签发

[BrainEditionContract](../../../clients/apple/Shared/Sources/SparkCore/BrainDeliveryContract.swift) 只接受当前可读的研究档案。id 和 parent 标识同一任务内的本版与直接前版。archive 和 parentArchive 连接独立档案，后者允许分支。跨报告不能直接比较 C1.1 等局部编号。changes 相对直接前版，reason 为引擎生成的安全原因，详细异议另行核验本地权限。恢复历史保留原版本与记录。

- draft 为初稿，partial 为未签发阶段稿，published 需要引擎完成终审以及当前有效依据，legacy 为缺少关键签发信息的旧档。字段缺失、未知枚举与无法核实的状态一律停用签发相关动作。
- direct、affected、supported 只计算正文，按判断 ID 互斥。direct 是直接待核，affected 只包含因上游待核而受影响的判断。supported 表示有当前依据的其余判断。三组在样本中分别为 24、8、7。前两组并集 32，整份报告仍为 partial。
- 流程计时来自 ResearchTrace.Milestones。draftMS、mainReviewMS、publishedMS 各自独立，可缺省。completedMS 只记录管线结束。计时从本次引擎启动算起，断点回放和上游选材必须单列。

## 3　证据与权限

[BrainEvidenceContract](../../../clients/apple/Shared/Sources/SparkCore/BrainEvidenceContract.swift) 按 archive 和 claim 读取。每次操作都由已验证的本机资料重新生成 permitted。客户端携带的旧对象不能授予权限。

- cards 中的 id 绑定文档、修订、段落、偏移、长度和内容摘要。document、revision 是不透明键。paragraph、passage、sentences 和 counterSentences 从 1 开始。offset 从 0 开始，length 与 offset 都按 Swift Character 的扩展字素簇计数。跨语言定位应使用引擎的 quote 返回值，不能按 UTF-16 截取。
- clauses 的每个 part 要有一组完整依据。alternatives 外层为“或”，内层为“且”。样本中的前两份材料须共同使用，第三份可单独替代。撤掉第一份后保留第三份，不能把第二份单独提升为充分依据。
- links 描述重复观测 repeated、共享样本 sharedSample、同一文档 sameDocument、相关作品 relatedWork、分别观测 separateObservation 或未知 unknown。分别观测仍须核查适用范围。样本中第一、第二篇同源，第三篇的测量口径不同。boundary 显示该差别，不能自动改写旧结论。
- allowed、changed、denied 是同一判断在授权可用、原文变动和撤权后的快照。access 还可为 unlocated。canOpen 控制原文入口，canConfirm 仅允许请求复核当前证据，不能签发报告。提交前必须再次执行 revalidate。禁止沿用缓存原文和旧动作。即使仍有一组替代证据，旧确认也随撤权失效。
- 读过和暂缓分别写入 Tracking。保留原因或确认子版由 Decisions 记录。修订只能接受独立完成复核的子版，恢复追加历史。外部访问须另行授权。requiresNewExternalConsent 始终为真。

## 验证

从仓库根运行 `python3 -B contracts/schemas/brain/verify.py`。Swift 的 BrainClientContractTests 会从原生对象重新构造案例并逐字段比较。合成数据只固定档案 UUID 和等待时间。未知字段可忽略，关键字段缺失必须按不可执行处理。
