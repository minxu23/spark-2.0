# Spark 1.0 公共发布历史迁移

管理员可将已核实属于同一人的 Spark 1.0 公共发布记录导入 Spark 2.0 Cloud 的「我的发布历史」。导入的是本人可见的历史快照，不会重新公开。符合筛选条件的已撤回推荐可直接导入；若先前已导入未撤回版本，也可补记撤回时间。

## 1. 制作离线快照

在可信主机上，从旧服务实际使用的 SQLite 数据库执行 SQLite `.backup`。`query_only` 阻止该连接修改源库数据，SQLite 仍可管理日志文件。禁止在 WAL 模式下直接拷贝主库文件，已提交记录可能仍在 WAL 中。以下路径均为占位符。在已限制访问的目录下为每次操作创建新的工作目录，保留其绝对路径。

```sh
umask 077
PRIVATE_DIR='/absolute/private-dir'
SOURCE_DB='/absolute/legacy.sqlite'
WORK="$(mktemp -d "$PRIVATE_DIR/spark-history.XXXXXXXX")"
(
  cd "$WORK" &&
  test -f "$SOURCE_DB" &&
  sqlite3 "$SOURCE_DB" 'PRAGMA query_only=ON;' '.backup legacy.snapshot.sqlite' &&
  sqlite3 legacy.snapshot.sqlite \
    'PRAGMA locking_mode=EXCLUSIVE; PRAGMA journal_mode=DELETE; PRAGMA integrity_check;'
)
```

确认输出依次是 `exclusive`、`delete` 和 `ok`。关闭连接后确认快照旁没有 `-wal`、`-shm` 或 `-journal`。快照必须是独立普通文件，文件及其上级路径不得经过符号链接，文件也不得有硬链接。仅使用管理员确认可信的快照。快照可能含其他账号及非公开资料，应用完成前保持其内容不变，并与备份一起限制访问。

## 2. 核实账号映射并预览

- 独立核实旧 `accounts.id` 与目标 `members.id` 确属同一人。昵称只作署名，不能作为映射依据。迁移工具检查账号状态与绑定冲突，身份核实由管理员完成。
- 旧账号须为有效的 `user` 或 `editor`，且有非空白昵称，无停用、关闭或清理标记。目标须为已初始化的 Cloud，成员须为有效、未过期、无账号删除记录的 `owner` 或 `member`。映射一对一，标识只接受 1–128 个字母、数字、下划线或连字符。
- 停止目标 Cloud 及其他写入进程，保持停服直至离线验证或回滚完成。以服务目录所属的系统用户执行。目录须仅该用户可访问，且已有 `service.sqlite` 和 `service.lock` 两个安全的普通文件。工具会尝试独占服务锁，锁被占用时应先确认服务已完全退出。

从 Spark 2.0 仓库根目录运行。若快照由另一台可信主机提供，将 `WORK` 指向目标主机上受限的工作目录。

```sh
STATE='/absolute/cloud-state'
ACCOUNT='legacy-account-example'
MEMBER='cloud-member-example'
python3 -m packages.foundation.legacy_publications \
  --source "$WORK/legacy.snapshot.sqlite" --state "$STATE" \
  --account "$ACCOUNT" --member "$MEMBER"
```

默认预览以只读方式打开目标库，仅输出「新增 N，已存在 M」。复核数量符合预期再应用。`已存在` 包括可能补记撤回的记录，预览不会单独统计这类更新。

## 3. 备份并应用

在停服期间先备份目标库。每次另用一个尚未使用的备份文件名，检查输出为 `ok` 后才继续。备份可能含敏感数据，应保存在受限目录。

```sh
(
  cd "$WORK" &&
  test ! -e cloud.before.sqlite &&
  test -f "$STATE/service.sqlite" &&
  sqlite3 "$STATE/service.sqlite" 'PRAGMA query_only=ON;' '.backup cloud.before.sqlite' &&
  sqlite3 cloud.before.sqlite \
    'PRAGMA locking_mode=EXCLUSIVE; PRAGMA journal_mode=DELETE; PRAGMA integrity_check;'
)
```

确认备份检查返回 `ok` 后，使用与预览相同的快照和映射提交。

```sh
python3 -m packages.foundation.legacy_publications \
  --source "$WORK/legacy.snapshot.sqlite" --state "$STATE" \
  --account "$ACCOUNT" --member "$MEMBER" --apply
```

每次应用在单个事务内写入账号绑定、历史及 `legacy_publications_import` 审计事件。失败会回滚本次事务。历史以旧记录类型和 ID 去重，同一映射重跑不会重复插入，仍可见记录的标题、正文、署名和发布时间以首次导入为准。后续快照可把原为未撤回的记录补记为已撤回，旧快照重跑也不会清除已记录的撤回。即使新增为零，成功应用仍会写审计，首次应用还可建立绑定。

## 4. 验证与回滚

- 停服期间重跑同一快照和映射的预览，确认新增为零，并核对已有数、账号绑定、审计事件及预期补记的 `withdrawn` 时间。对目标库运行只读 `PRAGMA integrity_check` 并确认返回 `ok`。
- 恢复服务后，以目标成员查看「我的发布历史」（`publication_history`），翻到历史段，抽查类型、标题、内容、旧署名、发布时间和撤回状态。确认其他成员看不到这批快照，公共广场（`publication_list`）也没有新增这些记录。历史条目不支持通过现行撤回操作修改。
- 工具没有逐条撤销命令。需要回滚时，先停服并用 SQLite `.backup` 保留当前库到一个新的受限文件，再从已验证的迁移前备份恢复。全库恢复会一并回退备份之后的其他写入，应先确认影响范围。用 SQLite 恢复，避免手工替换 WAL 主库或混用日志文件。

```sh
(
  cd "$WORK" &&
  test ! -e cloud.before-restore.sqlite &&
  test -f "$STATE/service.sqlite" &&
  sqlite3 "$STATE/service.sqlite" 'PRAGMA query_only=ON;' '.backup cloud.before-restore.sqlite' &&
  sqlite3 cloud.before-restore.sqlite \
    'PRAGMA locking_mode=EXCLUSIVE; PRAGMA journal_mode=DELETE; PRAGMA integrity_check;'
)
```

确认保护备份检查返回 `ok` 后执行恢复。复核输出为 `ok`，并抽查迁移前状态后再恢复服务。

```sh
(
  cd "$WORK" &&
  test -f "$STATE/service.sqlite" &&
  test -f cloud.before.sqlite &&
  sqlite3 "$STATE/service.sqlite" '.restore cloud.before.sqlite' &&
  sqlite3 "$STATE/service.sqlite" 'PRAGMA query_only=ON; PRAGMA integrity_check;'
)
```

## 范围与限制

仅提取指定旧账号的公开批注、公开读后感和未隐藏推荐，排除被封禁或在旧广场被隐藏的条目。标题优先取旧广场的有效标题，缺失时用旧路径的文件名主干。工具不读取旧资料文件，不迁移附件、原文、权限或分享关系，也不追踪后续变化。重跑时，明确设为私密、隐藏或被封禁的已导入条目会清空展示内容并永久隐藏。撤回时间可以补记。快照缺少某条记录不足以证明已经删除，该记录会继续保留。
