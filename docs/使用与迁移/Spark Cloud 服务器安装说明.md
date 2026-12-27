# Spark Cloud 服务器安装说明

面向服务器管理员。从源码生成安装包，再安装到自己的 Linux 服务器。安装包含 Cloud 服务和 Web 客户端，两者由同一个程序提供，成员用浏览器打开你的域名即可使用。

> 目前仍是 Beta。真实域名、真实账号和长时间运行尚未验收。先读[已知限制](#已知限制)，再决定是否放到公网。

部署到 Google Cloud 时，先看[部署到 Google Cloud](Spark%20Cloud%20部署到%20Google%20Cloud.md)，那里有从创建虚拟机开始的完整步骤。

## 需要准备

| 项目 | 要求 |
|---|---|
| 系统 | 使用 systemd 的 Linux。已在 Ubuntu 22.04、24.04、26.04 和 Debian 12、13 的容器中测试。Rocky Linux 10 测过安装、升级、备份和恢复，未测 nginx。其他发行版未测 |
| Python | 3.11 或更新版本。整理节目还需要 venv 模块和 ffmpeg |
| 内存 | 不整理节目或只取字幕时 2 GB 够用。要转写没有字幕的节目，建议 8 GB，转写时约占 3 GB |
| HTTPS | nginx，以及一个指向这台服务器的域名。自动申请证书还需要 certbot |
| 磁盘 | `/var/lib/spark-cloud` 须在本机磁盘上，不能放在 NFS 等网络盘，数据库锁在网络盘上不可靠 |
| 端口 | 对外开放 80 和 443，云主机还要在云厂商的防火墙里放行。自动续期证书一直需要 80。Spark Cloud 只监听本机的 18762，不要对外开放 |

Ubuntu 和 Debian 可以这样安装依赖：

```bash
sudo apt install git python3 python3-venv ffmpeg nginx certbot
```

系统自带的 Python 低于 3.11 时，另装新版本，再用 `SPARK_PYTHON` 指定路径，例如 `sudo SPARK_PYTHON=/usr/bin/python3.11 ./install.sh`。服务账号也要能运行这个 Python，因此不要用装在个人主目录里的版本。

## 编译安装包

```bash
git clone https://github.com/minxu23/spark-2.0.git
cd spark-2.0
bash deploy/cloud/build.sh
```

脚本检查全部服务代码，用临时数据试运行服务和 Web 客户端，通过后在 `dist/` 生成安装包和校验文件：

```text
dist/spark-cloud-<版本>.tar.gz
dist/spark-cloud-<版本>.tar.gz.sha256
```

编译不需要 root，也不联网。可以在另一台 Linux 或 Mac 上编译，再把这两个文件复制到服务器。源码相同，生成的安装包也相同。

## 安装

在两个文件所在的目录运行，把 `<版本>` 换成实际文件名：

```bash
sha256sum -c spark-cloud-<版本>.tar.gz.sha256
tar xzf spark-cloud-<版本>.tar.gz
cd spark-cloud-<版本>
sudo ./install.sh
```

安装程序先校验文件并试运行，再创建专用账号 `spark-cloud`、建立空的数据库、设置开机启动。端口 18762 被占用时，加上 `--port 其他端口`。

### 开启 HTTPS

先确认域名已解析到服务器，然后运行：

```bash
sudo spark-cloud https --domain spark.example.com --email you@example.com
```

首次申请证书时，certbot 会请你阅读并同意证书机构的条款。证书由 certbot 自动续期，续期后 nginx 自动重新加载。

已有证书时直接指定文件，不需要 certbot：

```bash
sudo spark-cloud https --domain spark.example.com --cert /路径/fullchain.pem --key /路径/privkey.pem
```

这条命令写入 `/etc/nginx/conf.d/spark-cloud.conf`，并按来源 IP 限制请求频率和连接数。使用其他反向代理时，自行转发到 `http://127.0.0.1:18762`，同时设置 16 MiB 的请求上限、限流和 HTTPS。RHEL 系列开启 SELinux 时，还需运行 `sudo setsebool -P httpd_can_network_connect 1`。

### 登录

```bash
sudo spark-cloud token
```

用浏览器打开你的域名，输入显示的管理员令牌。Mac 客户端在「资料与服务」中填写同一个 `https://` 地址和令牌。

管理员令牌可以管理成员和公共目录，请妥善保管，不要发给成员。

### 整理节目

```bash
sudo spark-cloud episodes
```

命令下载取字幕的工具和两个开源转写模型，共约 1.5 GB，核对校验值后重启服务。需要 6 GiB 可用磁盘。只想取字幕、不转写时，加 `--captions-only`。

之后每位成员在网页「我的 → 整理节目的模型」选择自己的模型，填写自己的密钥。翻译和小结的费用由模型服务商向成员收取。没有选模型的成员只得到文字稿。

两个转写模型是 NVIDIA 的 Parakeet TDT 0.6B v3（按 [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) 使用）和 Silero VAD（MIT）。

YouTube 经常改版，取字幕突然都失败时，再运行一次这条命令，会更新到最新的工具。已经下载的模型不会重新下载。不再需要时用 `--remove` 移除。

### 更换管理员令牌

怀疑令牌泄露时，在服务器上运行：

```bash
sudo spark-cloud rotate-token
```

服务会短暂停止，然后显示新令牌。旧令牌、管理员已配对的设备和所有未使用的邀请立即失效，成员的令牌不受影响。拿到旧令牌的人可能已经添加过成员，请在 Mac 客户端的「成员与设备」中检查并移除不认识的人。

只能在服务器上更换，拿到令牌的人无法通过网络更换它。

### 添加成员

```bash
sudo spark-cloud add-member
```

命令显示新成员的访问令牌，只显示一次。成员用它登录 Web 或 Mac 客户端。也可以在 Mac 客户端的「成员与设备」中邀请、移除和恢复成员。新成员可以在网页登录页或 Mac 客户端用邀请码加入，恢复原账号需要 Mac 客户端。

## 日常管理

| 要做的事 | 命令 |
|---|---|
| 查看版本和运行状态 | `sudo spark-cloud status` |
| 查看备份是否成功 | `sudo systemctl status spark-cloud-backup` |
| 查看日志 | `sudo journalctl -u spark-cloud` |
| 停止、启动 | `sudo systemctl stop spark-cloud`、`sudo systemctl start spark-cloud` |
| 备份 | `sudo spark-cloud backup`，也可以在后面写备份目录 |
| 恢复 | `sudo spark-cloud restore 备份文件` |
| 安装或更新节目处理工具 | `sudo spark-cloud episodes` |
| 更换管理员令牌 | `sudo spark-cloud rotate-token` |
| 卸载 | `sudo spark-cloud uninstall` |

**备份。** 每天凌晨 4 点左右自动备份到 `/var/backups/spark-cloud`，服务不停机。自动备份成功后，会删除该目录中超过 14 天的备份，包括升级前的备份。需要长期保留的请移到别处。用 `sudo systemctl list-timers spark-cloud-backup.timer` 查看下次时间。

请用上面的命令备份，不要直接复制数据目录里的 `service.sqlite`。服务运行时，最新的改动在旁边的 `service.sqlite-wal` 里。

备份需要约两倍于数据库的空间，另留 1 GiB。空间不足时不备份，也不删除旧备份。

备份与数据在同一台服务器上，请定期复制一份到其他机器。备份未加密，含全部成员的私人资料和管理员令牌，请限制访问。

**恢复。** 恢复会替换现有数据，原数据改名保留在 `/var/lib/spark-cloud/` 下。迁移到新服务器时，先在新服务器安装，再恢复备份。

资料会回到备份时的状态，备份之后撤回的权限不会恢复：已移除的成员、已更换的成员令牌、已解除的设备、已取消的共享和已撤回的公开内容仍然无效。备份之后改过的文稿会取消共享，备份时未用的邀请如果已经用过或撤回，也不能再用。

恢复前的数据已丢失或损坏，或在新服务器上恢复时，程序无法核对这些变动，会明确提示。这时要重新移除成员，并重新撤回共享和公开内容。

备份里的管理员令牌如果已在这台服务器上换掉，恢复时会自动再换一个新的。新服务器不知道旧服务器换过令牌，如果备份早于更换，恢复后请运行一次 `sudo spark-cloud rotate-token`。

成员的模型密钥不在备份里，恢复后要由本人重新填写。

旧数据不会自动删除，确认恢复无误后可自行清理。

**卸载。** 卸载只删除程序，数据、备份和设置都会保留。

每位成员每 24 小时的任务额度默认为 100，可在 `/etc/spark-cloud.env` 中修改 `SPARK_QUOTA`，然后运行 `sudo systemctl restart spark-cloud`。

## 升级

```bash
cd spark-2.0
git pull
bash deploy/cloud/build.sh
```

解压新安装包，再次运行 `sudo ./install.sh`。升级时服务会短暂停止。安装程序先备份数据，再切换到新版本。新版本不能正常启动时，自动换回原来的版本和数据。Web 客户端随服务一起升级，成员刷新页面即可。

升级后的数据不能直接交给旧版本使用。安装程序发现数据由更新的版本写过时会停下。要退回旧版本，先用旧安装包加 `--allow-older` 安装，再立即恢复升级前的备份。

## 文件位置

| 位置 | 内容 |
|---|---|
| `/opt/spark-cloud/` | 程序，保留当前和上一个版本 |
| `/opt/spark-cloud/episodes/` | 取字幕的工具和转写模型 |
| `/var/lib/spark-cloud/state/` | 数据库、管理员令牌和成员的模型密钥，仅服务账号和 root 可读 |
| `/var/backups/spark-cloud/` | 备份 |
| `/etc/spark-cloud.env` | 端口和任务额度 |
| `/etc/nginx/conf.d/spark-cloud.conf` | 域名、证书和限流 |

## 已知限制

**从云主机访问 YouTube 可能被拦。** 1.0 的服务器遇到过。被拦时可以让一台常开的 Mac 代取字幕和音频，见[Mac 代取字幕程序](Mac%20代取字幕程序.md)。没有代取的 Mac 时，节目任务会失败。YouTube 频道更新仍由服务器检查，也可能失败，其他订阅不受影响。

**转写很慢。** 在 4 核处理器上，英文约为说话速度的 5 倍，中文约 2 倍。核少时更慢，一次只转写一期。

**普通播客直接用订阅源里的音频地址转写**，播客自带 VTT 或 SRT 文字稿时先用文字稿。转写要在提交时允许，不会自动下载音频。只发布视频的播客、超过 500 MiB 的音频不处理。

**旧版 Mac 和手机客户端不认识成员自己的模型。** 选了模型的成员，要用新版客户端或网页提交节目，已经整理好的可以照常阅读。

**每个请求都要先取得数据库写锁。** 成员轮流使用，但单个请求很慢时，其他人仍要等它完成。

**每位成员最多存 2 GiB。** 可以在网页「我的 → 成员管理」更改所有人的上限，或给某人单独设置。管理员不受限制。

**磁盘将满时停止新增。** 剩余不足 512 MiB 时，服务不再接收新内容，仍可阅读、撤回和移除成员。

**没有告警。** 服务停止、备份失败或磁盘将满时不会发通知。请用自己的监控以 GET 请求检查 `https://你的域名/`（服务不支持 HEAD），并定期查看 `sudo spark-cloud status`。

**服务器管理员能读到所有资料。** 数据没有端到端加密，成员的模型密钥也能读到，请事先告诉成员。
