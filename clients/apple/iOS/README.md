# Spark 2.0 iPhone 与 iPad 版

试用版。划线、笔记和进度可以在自己的设备之间同步，也可以编辑、归档和恢复自己的文章，规则见[移动端 20C 开工方案](../../../docs/产品规格/移动端20C开工方案.md)。需要 iOS 17 或更新版本，与 Spark 1.0 并存。界面在 `Spark/`，颜色和开关在 `Look/`（和系统分享共用，数值在 `SparkMobile` 的 `Tones.swift`），系统分享里的 Spark在 `ShareExtension/`（只存进与 App 共用的应用组，不联网），配对和阅读的逻辑在 [`../Shared`](../Shared) 的 `SparkMobile`，可以直接在 Mac 上测试：

```bash
swift test --package-path clients/apple/Shared
```

## 装到自己的设备

1. 新建 `Config/Local.xcconfig`，写一行 `DEVELOPMENT_TEAM = <你的 Team ID>`。Git 会忽略这个文件。别人的团队登记过的 App 标识不能再用，要在这个文件里再写一行 `SPARK_BUNDLE_ID = <自己的标识>`，系统分享、应用组和钥匙串会跟着变。换了标识就是另一个 App，资料库是空的。
2. 用 Xcode 打开 `Spark.xcodeproj`，接上设备，选中它后运行。
3. 首次打开前，在设备的「设置 → 通用 → VPN 与设备管理」里信任自己的开发者账号。

免费账号安装的版本 7 天后失效，重新运行一次即可。最多 3 台设备，每台最多 3 个这样安装的 App，Spark 1.0 也占一个。

怎样连接 Team 见[使用说明](../../../docs/使用与迁移/基线版使用说明.md#用手机连接-team)。没有真机时，`tools/pairing-live.py` 可以启动一个只含合成资料的临时 Team，用来在模拟器里走完整个流程，里面有分类、简报、讨论、报告、任务和研究项目的样例。
