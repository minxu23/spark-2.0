# 研究引擎实测 · AI 数据中心的交付瓶颈

## 验收结论

适合用来做初步选材和生成有据可查的简报。不能据此决定是否支付提前交付溢价。九章写完、模型判定通过，并不能保证推论成立。最突出的问题是把规划风险延伸成合同违约，把不同地区的证据拼成同一项目的事实。

## 实现与边界

- Mac「复盘 → 整理成报告 → 深度报告」可以选择外部摘要。只对单独输入的公开词检索 OpenAlex。也可让配置的报告模型生成最多三组公开查询，核对后再检索。每组取前八个结果，过滤没有可用摘要的条目，由用户选择后进入取证。研究开始后不会自行发送私人问题到外网。未接入厂商托管的 Deep Research 任务或任意网站抓取。
- 可勾选把结论、引文、原稿和复核记录保存在 Application Support 下按本机库身份分隔的 JSON 中。文件位于 Spark/Research，未额外加密。留档的是生成时的草稿，编辑器修改不会同步到档案。尚未保存中途运行状态。
- 「复盘 → 整理成报告 → 研究档案与校准」打开期间每分钟在本机扫描标题和摘要，筛出尚未核对的文章，包括之前未选的旧文章。最多列出 12 篇，每篇按词项匹配至多六条判断。核对后调用一次报告模型，提交原判断与文章前 12,000 字，保留新增引句和修订建议，旧稿不改。未实现后台常驻、定时云端调用及自动发布。中英文跨语言召回仍弱。
- 档案按正文自然段记录判断编号、类型、证据编号和待复查状态。对预测词、不同年份、两个下界相减有保守检查。没有原子命题级拆分或通用时态、统计推理验证。
- 本轮为 Apple 共享引擎和 Mac 入口。没有改动 iPad 原生界面。未安装应用、验证图形界面或调用付费云模型。

## 实验控制

使用单独端口的本机 Ollama、qwen3.8:27b-mlx、温度 0.2、上下文 32768，关闭思考。独立 Swift 驱动直接调用 ResearchPipeline。九个调查方向事先给定，模型生成具体章名。输入是从九份公开资料挑选的 32 个英文片段，非整库自动发现，未包含模拟台账。基础资料通过公开网页和检索取得，另通过 OpenAlex 实测检索新增论文。没有访问私人资料库。

最终路径共 45 个步骤。规划及取证 2 步，九章独立质疑、写作和复核 27 步，写作格式重试 1 步，逐章跨章检查 9 步，修订复查 2 步，洞见、摘要、摘要格式重试和终审共 4 步。旧版摘要逐字复制洞见，重试截断。更改为独立综合后复用原始前 41 步输入输出，最后 4 步重新请求。上述数量不含失败实验、额外校准。测试驱动限定每章三段、每段约 80 字，真实输出比预期更短。正式客户端已取消这条额外的短段提示，未用放宽后的提示重跑九章。

正文 27 段，约 1,319 个汉字，统计仅包含九章正文和章名中的汉字。引用 9 份资料，26 个不同证据编号逐条回查都匹配选段。三条含预测或条件的事实段落被档案分流到待复核。档案归类为事实 8、观点 9、假设 10。原始标签仍保留，以便检查模型误判。

## 需要拦截的错误

| 核查对象 | 模型表现 | 独立意见 |
|---|---|---|
| [美国能源部](https://www.energy.gov/articles/doe-releases-new-report-evaluating-increase-electricity-demand-data-centers) | 4.4% 数据正确，但段落只引了另一句 | 需要把每个数字与实际引句绑定 |
| [IEA 风险情景](https://www.iea.org/reports/energy-and-ai/executive-summary) | 推演成实质违约 | 需要合同承诺日期和条款，且风险比例有条件 |
| [IEA 电网措施](https://www.iea.org/reports/modernising-grids-in-the-age-of-electricity/executive-summary) | 审查移除了缺少出处的设备老化解释 | 330 GW 涵盖多种项目，不能理解为可立即交付的数据中心容量 |
| [CoreWeave 年报](https://www.sec.gov/Archives/edgar/data/1769628/000176962826000104/crwv-20251231.htm) | 将签约与活跃容量的差额用于证明交付瓶颈，审阅两次放行 | 必须限定同一批次、同一到期窗口 |
| [微软 Atlanta](https://blogs.microsoft.com/blog/2025/11/12/infinite-scale-the-architecture-behind-the-azure-ai-superfactory/) | 洞见混入欧洲电网条件 | 将项目和地区标识作为跨章合并条件 |
| [NVIDIA 系统验证](https://docs.nvidia.com/dgx-superpod/administration-guide-dgx-superpod/latest/system-health.html) | 区分节点健康与应用表现 | 有采购价值。验收阈值仍需双方事先约定 |

## 增量验证

[CoreWeave 新披露](https://www.sec.gov/Archives/edgar/data/1769628/000162828026077548/coreweave-finalprosupp.htm)匹配 C7.1 至 C7.3。模型将新的观察时点视为推翻历史，并把两个下界相减。引入检查后用原始回复回放，前两条分别变成新增时间点和证据不足。第三条仍然对延期风险推断过度。

[负载灵活性论文](https://arxiv.org/abs/2606.25098)来自八条公开摘要中的一条。首次校准引文过长且缺理由，校验拒收。收窄到自动匹配的 C6.2 再请求，模型提供 130 kW 试验原句，判断为削弱，未替换正文。调度灵活性与电网侧扩容是两类措施，尚不足以直接验证园区规模可行性。

## 验证

在独立 Swift 构建目录运行 DeepReportTests、ResearchHistoryTests、ReviewReportExcerptTests、ReviewRoutingTests、ReviewContinuityTests、ReviewSceneTests、ModelConnectionTests、ModelRoutingTests。8 组 51 项通过。离线验收页通过脚本语法、视图数量及引用映射检查，未做真机交互验收。
