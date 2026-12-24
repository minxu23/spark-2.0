# Spark Cloud 部署到 Google Cloud

面向服务器管理员。在一台 Compute Engine 虚拟机上安装 Spark Cloud，成员用浏览器打开你的域名即可使用。本文只写 Google Cloud 上要做的事和完整的安装顺序，每条管理命令的细节见[服务器安装说明](Spark%20Cloud%20服务器安装说明.md)。

示例域名是 `spark.example.com`，请换成实际域名。大写的 `PROJECT_ID`、`REGION`、`ZONE` 和 `SERVER_IP` 也要替换。创建虚拟机、IP、磁盘和快照会产生费用。

> 还没有在真实的 Google Cloud 虚拟机上装过。安装程序已在下面标明的系统上试装，本文的 gcloud 参数已对照命令行帮助核对。

## 选择系统

需要能用 systemd 的 Linux 虚拟机。Cloud Run、GKE 和 Container-Optimized OS 不适用：数据存在本机的 SQLite 数据库里，只能运行一个实例。

| 系统 | 自带 Python | 在容器中测试的内容 | 安装依赖 |
|---|---|---|---|
| Ubuntu 24.04 LTS，推荐 | 3.12 | 安装、升级、备份、恢复、开启 HTTPS、申请测试证书 | `sudo apt install git python3 python3-venv ffmpeg nginx certbot` |
| Ubuntu 26.04 LTS | 3.14 | 同上，未申请证书 | 同上 |
| Debian 12、13 | 3.11、3.13 | 同上，未申请证书 | 同上 |
| Ubuntu 22.04 LTS | 3.10，太旧 | 装上 Python 3.11 后测过 | 同上，另装 `python3.11` |
| Rocky Linux 10 | 3.12 | 安装、升级、备份、恢复，未测 nginx 和 SELinux | 见[Rocky Linux 和 RHEL](#rocky-linux-和-rhel) |

整理节目的工具在 Ubuntu 24.04 上装过完整版，在 Ubuntu 26.04 上装过只取字幕的版本，其他系统没有装过。

已经有服务器时，用下面的命令查看系统和 Python 版本：

```bash
. /etc/os-release; echo "$PRETTY_NAME"; python3 --version
```

## 不要和 Spark 1.0 装在同一台

1.0 的部署脚本也使用 Google Cloud，默认系统是 Debian 13。请为 2.0 另建一台虚拟机：

- 1.0 用 Caddy 占用 443，2.0 用 nginx，两者不能同时监听。
- 1.0 的防火墙关闭了 80，2.0 申请和续期证书需要 80。
- 两个版本的账号和数据互不相通，2.0 不会读取或迁移 1.0 服务器上的数据。

1.0 的服务器和域名保持不变。2.0 的资源名不要与 1.0 的重复，1.0 的默认名称以 `spark-` 开头，例如 `spark-server` 和 `spark-ip`。

## 准备服务器

已有虚拟机时跳过创建命令，核对下表：

| 项目 | 要求 |
|---|---|
| 外部 IP | 静态地址。临时地址在虚拟机停止后会变，域名会失效 |
| 防火墙 | 对所有来源放行 TCP 80 和 443。不要放行 18762 |
| 配置 | 要转写没有字幕的节目，用 `e2-standard-2`（2 核、8 GB 内存）。只取字幕时 `e2-small`（2 GB）够用，也更便宜。磁盘从 30 GB 起步 |
| 磁盘 | 使用永久性磁盘或 Hyperdisk。不能用本地 SSD，虚拟机停止后数据可能丢失，也不能用 Filestore 等网络盘 |
| 服务账号 | 不需要。Spark Cloud 不调用 Google Cloud 接口，不附加服务账号可减少服务器被入侵后的影响 |

在本地终端或 Cloud Shell 创建一台新的：

```bash
gcloud config set project PROJECT_ID

# 静态地址，第二条命令显示它，即 SERVER_IP
gcloud compute addresses create spark-cloud --region=REGION
gcloud compute addresses describe spark-cloud --region=REGION --format='value(address)'

# 只对带 spark-cloud 标签的虚拟机放行网页端口
gcloud compute firewall-rules create spark-cloud-web \
    --network=default --direction=INGRESS --allow=tcp:80,tcp:443 \
    --source-ranges=0.0.0.0/0 --target-tags=spark-cloud

gcloud compute instances create spark-cloud \
    --zone=ZONE --machine-type=e2-standard-2 --address=SERVER_IP \
    --image-family=ubuntu-2404-lts-amd64 --image-project=ubuntu-os-cloud \
    --boot-disk-size=30GB --no-boot-disk-auto-delete \
    --tags=spark-cloud --no-service-account --no-scopes \
    --shielded-secure-boot --shielded-vtpm --shielded-integrity-monitoring \
    --metadata=enable-oslogin=TRUE --deletion-protection
```

`ZONE` 必须在 `REGION` 之内。不使用 `default` 网络时，把 `--network` 换成实际网络，并在创建虚拟机时用 `--subnet` 指定子网。`--no-boot-disk-auto-delete` 保留虚拟机删除后的磁盘，`--deletion-protection` 防止误删虚拟机。使用 OS Login 登录并运行 sudo，需要 Compute OS Admin Login 角色，经 IAP 登录还需要 IAP-secured Tunnel User 角色。

**SSH。** `default` 网络通常允许任何来源连接 22 端口。建议只放行 IAP 的地址段 `35.235.240.0/20`，再用 `gcloud compute ssh spark-cloud --zone=ZONE --tunnel-through-iap` 登录。`default-allow-ssh` 规则对整个网络生效，修改前先确认没有其他机器依赖它。

## 设置域名

在域名的 DNS 里添加 A 记录，指向 `SERVER_IP`。虚拟机没有 IPv6 地址时不要添加 AAAA 记录，否则申请证书可能失败。域名走 CDN 或代理时，申请证书前先关闭代理。

```bash
dig +short spark.example.com
```

显示 `SERVER_IP` 后再继续。以 `.dev` 和 `.app` 结尾的域名，浏览器只允许 HTTPS，开启 HTTPS 之前打不开网页是正常的。

## 安装

登录虚拟机，依次运行：

```bash
sudo apt update
sudo apt install git python3 python3-venv ffmpeg nginx certbot

git clone https://github.com/minxu23/spark-2.0.git
cd spark-2.0
bash deploy/cloud/build.sh

cd dist
sha256sum -c spark-cloud-*.tar.gz.sha256
tar xzf spark-cloud-*.tar.gz
cd spark-cloud-*/
sudo ./install.sh
```

然后开启 HTTPS，邮箱用于接收证书机构的通知：

```bash
sudo spark-cloud https --domain spark.example.com --email you@example.com
```

最后安装整理节目的工具。它要下载约 1.5 GB，测试时用了约 6 分钟，完成后服务会重启：

```bash
sudo spark-cloud episodes
```

服务器只有 2 GB 内存时，改用 `sudo spark-cloud episodes --captions-only`，只取字幕，不转写。

### Rocky Linux 和 RHEL

按 [EPEL 官方说明](https://docs.fedoraproject.org/en-US/epel/)启用 EPEL 后安装 certbot。整理节目还需要 ffmpeg，它不在系统自带的软件源里，要从 RPM Fusion 等来源安装。9 系列自带的 Python 是 3.9，需要另装 `python3.11`，安装程序会自动找到它。

```bash
sudo dnf install git python3 nginx certbot
sudo systemctl enable --now nginx
sudo setsebool -P httpd_can_network_connect 1
```

系统启用了 firewalld 时，还要放行 `http` 和 `https`。这些步骤没有实测。

## 检查

1. 运行 `sudo spark-cloud status`，「服务」和「Web」应为正常，「节目整理」应为可用。
2. 从另一台设备打开域名，应显示登录页，没有证书警告。
3. 运行 `sudo certbot renew --dry-run`，确认证书能自动续期。
4. 从另一台设备运行 `curl -m 5 http://SERVER_IP:18762/`，应当连接失败。
5. 运行 `sudo spark-cloud token` 取得管理员令牌，登录网页。令牌可以管理全部成员，请通过可靠的渠道交给负责人，不要写进邮件、工单或文档。
6. 重启一次虚拟机，再做第 1、2 步。

## 备份和监控

**备份。** 程序每天凌晨 4 点左右备份到本机，保留 14 天。Google Cloud 的虚拟机通常使用 UTC，即北京时间中午 12 点，可用 `sudo timedatectl set-timezone Asia/Shanghai` 修改。

本机备份和数据在同一块磁盘上，磁盘损坏会一起丢失，所以再设置每日快照。快照时间用 UTC，下面的 05:00 在 UTC 服务器完成备份之后。改过服务器时区的，要相应调整。

```bash
gcloud compute resource-policies create snapshot-schedule spark-cloud-daily \
    --region=REGION --daily-schedule --start-time=05:00 --max-retention-days=14
gcloud compute disks add-resource-policies spark-cloud \
    --zone=ZONE --resource-policies=spark-cloud-daily
```

快照含全部成员的资料、模型密钥和管理员令牌，请限制项目中能读取快照和磁盘的人。

**监控。** 程序不会主动告警。可以用 Google Cloud 的可用性检查从外部访问网页，再在 Cloud Monitoring 中为它设置通知：

```bash
gcloud monitoring uptime create spark-cloud --resource-type=uptime-url \
    --resource-labels=host=spark.example.com,project_id=PROJECT_ID \
    --protocol=https --path=/ --validate-ssl=true --period=5
```

它查不出备份失败和磁盘将满，请定期运行 `sudo spark-cloud status`。

## 升级

```bash
cd ~/spark-2.0
git pull
rm -rf dist
bash deploy/cloud/build.sh
cd dist
tar xzf spark-cloud-*.tar.gz
cd spark-cloud-*/
sudo ./install.sh
```

升级会先自动备份，新版本不能启动时换回原来的版本和数据。

## 在 Google Cloud 上的限制

**YouTube 频道可能更新失败。** YouTube 会限制来自云服务器的访问，有开发者报告[部署到 Google Cloud 后读取字幕被拦](https://dev.to/evanlin/avoiding-youtube-blocking-on-gcp-using-a-proxy-30f1)，1.0 的服务器也遇到过，它的做法是由获得授权的成员代取字幕。2.0 可以由一台常开的 Mac 代取，见[Mac 代取字幕程序](Mac%20代取字幕程序.md)。频道更新和取字幕能否正常，要装好后用实际频道试。被拦时程序会延长等待时间再试。其他来源不受影响。

**转写较慢，一次只处理一期。** 核少时更慢，用法和限制见[整理节目](Spark%20Cloud%20服务器安装说明.md#整理节目)。YouTube 拦截这台服务器时，由 Mac 代取，换更大的机器不能解决。

其余限制见[已知限制](Spark%20Cloud%20服务器安装说明.md#已知限制)。
