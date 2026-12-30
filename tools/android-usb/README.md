# Fold 7 数据线同步试验

Mac 的「同步到手机和平板」内置 Fold 7 连接入口。SparkUSB 使用 IOKit，只打开 USB 配件接口 0。AndroidCable 把 TLS 数据转到当前 Personal 服务的回环端口。Android 主包处理配件授权和状态。个人资料同步继续使用原配对、证书指纹和确认记录。产品运行无需 ADB、Python 或独立桥接进程。

## 使用

1. 在 Mac 上打开要同步的资料库，开启「同步到手机和平板」。解锁 Fold 7，使用可传输数据的 USB 线连接，只接这一部三星手机。请先结束文件传输。
2. 点击「连接 Fold 7…」并确认切换。手机上允许 Spark 使用配件，必要时在 Spark 内点「连接数据线」。如果 Mac 未发现手机，可在手机 USB 选项中选择文件传输后重试。
3. 首次配对请点击「添加手机或平板…」，在手机 Spark 扫码，核对两端数字并在 Mac 上确认。已配对的手机复用现有凭据。USB 接口就绪只表示可以收发，并不代表已经同步完成，请以设备列表的同步时间为准。
4. 任一端可断开数据线同步。关闭 Mac 同步时同时释放配件。恢复普通 USB 模式可拔插一次。断开数据线不会关闭现有局域网同步。无局域网时生成的回环配对地址仅适合数据线，之后如需局域网连接可在联网时重新配对。

## 隔离验证

从工作树根目录运行。需要 Android SDK、Gradle、Xcode 和一台已授权调试的 SM-F966B。只连一台设备，确认没有进行文件传输。先运行 `bash tools/android-usb/prepare.sh`，将输出的临时目录路径赋给 D。脚本从 HEAD 复制 Mac 端，将监听限制在回环地址。请勿对日常使用的 Mac 服务运行测试。

```sh
(cd clients/android && gradle --offline --no-configuration-cache -I ../../tools/android-usb/usb.gradle :app:assembleDebug :app:assembleDebugAndroidTest)
adb -d install --user 0 clients/android/app/build/outputs/apk/debug/app-debug.apk
adb -d install --user 0 clients/android/app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk
```

安装前核对 APK 包名分别以 .cableprobe 和 .cableprobe.test 结尾，每次使用全新的测试包。 如果设备上已有旧测试包，可用 Gradle 的 `-PsparkUsbProbeSuffix=cableprobeintegration` 设置新后缀，运行验证器时传入相同的 `SPARK_USB_PROBE_SUFFIX`，并在安装前核对两个新包的完整包名。原生试验先解锁，两端按提示允许本次连接。切换命令会中断现有 MTP 和调试连接。三星的 04e8:6860 并不唯一标识机型，先确认机型和接线。

```sh
adb -d shell getprop ro.product.model
python3 -B tools/android-usb/verify.py "$D" --native
```

验证器用 ADB 注入一次性测试链接、核对配对数字并启动测试，不映射数据端口。它只在隔离服务中批准标签和数字都匹配的测试请求。手机和 Mac 校验三轮结果、附件内容和上传次数。对照试验在普通 USB 模式下使用新安装的测试包运行 `python3 -B tools/android-usb/verify.py "$D"`，仅该路径会临时反向映射 19876。结束后卸载上述两个临时包，拔插恢复普通模式。临时目录含合成资料及测试配对状态，不提交或分享。

## 已配对设备的单次单向传库

常规面板运行双向同步。需要单次从 Mac 下发文章和本地附件时，可用 `bash tools/android-usb/prepare.sh --delivery` 构建独立工具。它使用仓库 HEAD 的 Mac 代码和回环监听，按当前共享目录和已配对设备名校验。先退出常规同步服务，避免并行执行双向同步。不要将个人目录、设备名和凭据写入仓库。

```sh
caffeinate -i "$D/build/debug/SparkMac" "$PERSONAL_STORE" "$LIBRARY_PATH" "$PHONE_LABEL" "$D"
```

PERSONAL_STORE 指 Mac 应用的 Personal 配置目录，LIBRARY_PATH 必须与其当前共享目录一致，PHONE_LABEL 必须唯一匹配有效配对。手机需安装支持 downloadOnly 的版本。此次只读服务不会处理配对、上传、删除或研究项目写入，不拉取网络图片。同步所需的临时账本和附件缓存随正常退出清理。手机保存本轮后发回 download_done，确认相同清单版本后程序退出。COMPLETED 依次显示目录篇数、正文请求次数、附件字节数、超限文件数、请求失败次数和 USB 下行字节数。此模式只影响本次连接，之后常规同步仍按双向规则工作。

## 桥接边界

旧版 bridge.py 仅保留作协议对照。使用 pyusb 1.3.1 和 libusb-package 1.0.30.1，独立安装到 "$D/lib" 后可在已切换模式下用 --accessory 代替 --native。不得与原生通道同时占用设备。

每帧一个 USB 传输，7 字节大端头包含类型、32 位通道号、16 位长度。类型 1 打开、2 传输、3 关闭。负载最多 15 KiB，含头长度为 64 的倍数时补一个零字节。Android 每次最多读取 16 KiB。关闭帧的通道 0 保留给 Mac 主动停止。其他通道号隔离上一连接迟到的数据。USB 断开后，本轮后续请求失败，下轮按连接状态重新检查 Mac 身份。
