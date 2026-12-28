# 使用与故障排查

## 安装内容

安装以当前登录用户运行，不使用 root。`install` 生成适合当前用户的 plist，不发布包含个人绝对路径的预制配置。

| 内容 | 路径 |
|---|---|
| CLI 软链接 | `~/.local/bin/pairhop` |
| 原生可执行文件 | `~/Library/Application Support/ChromeICloudPairingHelper/pairing-helper` |
| 状态及最近 200 次结果 | 同目录 `state.json`、`attempts.jsonl` |
| LaunchAgent | `~/Library/LaunchAgents/com.zhangjiawei.chrome-icloud-pairing.plist` |

程序目录权限为 700，配置及记录文件为 600。命令链接已有其他归属时，安装会拒绝覆盖；卸载只删除仍指向本工具的命令链接，保留用户的 `.local/bin` 和 shell 配置。

技术名称 `pairing-helper`、安装目录和签名标识沿用早期版本，目的是保留 macOS 已有的授权关系；日常命令名称为 `pairhop`。

## 更新或重装

运行目标版本 README 中的版本固定安装命令。安装会停止旧服务、替换二进制、重新生成配置并启动。不会修改 Chrome、iCloud 数据或扩展文件。

`pairhop install` 从当前正在运行的二进制重新安装，不联网检查版本。卸载后软链接也会删除；再次安装需要重新执行发布版安装命令。

## 权限

所有管理命令都可在终端运行；macOS 的首次授权必须由用户操作系统设置。源码构建、修改签名身份或路径可能触发重新授权。不要通过修改 TCC 数据库来跳过系统授权。

安装后允许辅助功能中的 `pairing-helper`，再运行：

```sh
pairhop stop
pairhop start
pairhop status
```

若系统仍显示未授权，检查列表中的文件是否来自上面的正式安装路径。CLI 状态第一行是当前 launchd 状态；后面的 JSON 是带 `updatedAt` 时间戳的快照。`status` 只读，不刷新监听或遍历 Chrome；快照反映最近一次状态记录，空闲时不会持续更新。

## 不输入或输入中止

1. 先运行 `pairhop status`，检查权限和 `automaticInputEnabled`。
2. 确认当前是 Google Chrome 和 Apple 的官方扩展，且系统配对码与六格输入界面同时存在。
3. 六格必须全部为空、第一格获得焦点。触发配对后避免切换应用、点击、按键或切换输入法，等待助手完成。
4. 若已中止，可继续手动配对，或关闭当前配对窗口并重新触发。助手不会清空表单或移动焦点。

状态中 `lastSkipReason`、`lastAttempt.reason` 记录简短原因，不含验证码。`confirmed` 表示看到了官方已连接界面的正向证据；`submitted_unconfirmed` 只表示六位已发送，未确认连接；`aborted` 表示提前停止。不要把输入完成等同于连接成功。

### v0.1.3 的自动检测与补发

运行 `pairhop version` 核对版本。旧版用户可按[安装或更新](../README.md#安装或更新)升级。

**扩展已显示「你的密码已与 iCloud 钥匙串同步」时，当前连接已建立。** 这个页面没有重新配对按钮。如需测试，先保存未完成的工作，按 `⌘Q` 完全退出 Chrome 后重开。进入熟悉的网站登录页，点一下用户名或密码框，在出现的提示中选择「启用密码自动填充」，也可点 Chrome 工具栏的「iCloud 密码」图标。出现系统窗口和六格后，等待约 3 秒，不用提交网站登录。如果依旧显示已同步，等下次扩展自然要求配对即可，无需退出 iCloud 或重装扩展。

每位按键发出后，助手会短暂提高读回频率。收到焦点通知也会立即核对六格。若值和焦点不同步，助手会暂时等候。只有在本次请求刚发出的那一位始终没有显示，焦点仍在对应空格，且重新核对窗口、来源、整组输入和用户活动均通过时，才补发该位。整次请求最多补发一次。六格读回正确或提交后表单清空时，助手只等扩展确认连接。详见[判定条件和验证](input-recovery.md)。

六位都已读回时，如果原定检查明显晚到，助手会在等待连接的前半秒短暂补查。补查只读取原弹窗，看到官方连接提示且输入框已消失才判定成功。用户操作、弹窗关闭或超时都可能使本次结果记为未确认。

运行 `pairhop status`，查看 `lastAttempt` 中的以下字段。旧记录可能没有新增字段。

| 字段 | 含义 |
|---|---|
| `enteredDigits` | 已发出按键的位置数，补发同一位不重复计数 |
| `acknowledgedDigits` | 实际从六格中连续读回、与来源一致的位数。扩展可能在最后一次读回之前就切到连接结果 |
| `retryCount` | 实际补发次数，取值为 0 或 1 |
| `inputActivity` | 因硬件输入中断时记录 `keyboard`、`modifier` 或 `mouse`，不记录按键内容 |
| `readyToInputMS` | 输入框就绪至读回六位的毫秒数。若表单先消失且随后确认连接，则以看到确认的时刻计 |
| `observedToInputMS` | 发现请求至输入完成的毫秒数。已读回六位且确认连接时，用下面一项减去这一项得到确认等待时间 |
| `observedToConfirmedMS` | 从发现请求到扩展确认连接的总毫秒数，包含输入前后的等待 |
| `timing` | 就绪到最后一次发送的耗时、调度等待、权限等待、重新核验及读回耗时，还有焦点唤醒与读回次数。仅记录每次请求的汇总值 |
| `confirmation` | 检查次数、累计扫描耗时、最长一次常规等待、最后一次未确认检查开始至读到成功的间隔，以及触发确认的检查类型。系统可能把两种定时器一起唤醒 |

出现 `user_input_detected`、`foreground_changed` 或 `request_changed` 时，助手会停止输入。`input_progress_timeout` 表示在等待时间内仍未看到可继续输入的进度和焦点。若需报告问题，只需提供版本、结果类别、原因和上述计数，无需发送验证码或界面截图。

Chrome 关闭时 `chromeProcesses: 0` 正常。首版只匹配已验证的简体中文和英语连接文案；其他语言可能出现已输入但无法确认的状态。

`observedProcessIDs` 列出当前监听的 Chrome / Apple 帮助程序进程编号；`pendingRegistrations` 和 `registrationFailures` 区分暂时注册失败与系统不支持的通知。启动阶段会有限重试；若持续显示 `waiting_for_accessibility`，先保留 `status` 输出，再运行 `pairhop diagnose` 主动刷新并检查。

## 诊断模式

```sh
pairhop install --diagnostic
pairhop diagnose
# 恢复自动输入
pairhop install
```

诊断模式不发送数字。`diagnose` 会主动刷新监听并检查界面，自动模式下也可能让当前待处理请求继续；`status` 只读现有快照，不改变监听状态。这两种命令都不是后台周期扫描。

## 卸载

```sh
pairhop uninstall
```

这会停止并停用自动启动，删除本工具的安装文件及记录。macOS 管理的辅助功能授权项可能仍留在列表里，可自行删除。Chrome 扩展和钥匙串数据不属于本工具，不随卸载删除。
