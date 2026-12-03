# CrossDesk 服务器访问令牌 + 中继限流 设计

日期：2026-12-03 · 作者：Cob · 状态：已与用户逐节确认，待用户审阅全文后写实施计划

## 1. 目标

1. 只有持**有效访问令牌**的客户端才能使用自建的信令服务器（9099）和 TURN 中继（3478 + 50000–60000）。
2. 给中继带宽、中继分配数、信令连接数加上限，作为被滥用时的兜底。

背景：上游协议里服务器只校验设备 ID + 连接密码，不校验“谁可以用这台服务器”。任何人知道地址就能注册设备、拿 TURN 凭据、消耗中继带宽。本设计参考 RustDesk 的服务器 Key 和 NetBird 的 setup key：管理员按人或设备发放**可吊销**的令牌。

## 2. 范围

| 在范围内 | 不在范围内 |
|---|---|
| 服务端令牌存储、握手校验、吊销、统计 | 账号登录、同账号设备免密互连（以后可以在令牌基础上升级） |
| 中继限流、信令连接数限制 | 每个令牌的同时在线数限制 |
| 飞牛配置页、管理后台、`crossdesk-server-ctl` 三个管理入口 | |
| minirtc：令牌参数、401 识别、401 后停止自动重试 | |
| 全部客户端平台：桌面（Windows / macOS / Linux）、无界面、命令行 / MCP、安卓、iOS、鸿蒙（手机版和 PC 版）、Web 控制端、飞牛 crossdesk-desktop | |
| 各平台出包（iOS、鸿蒙不签名） | iOS / 鸿蒙签名，由用户自己用账号签名 |

## 3. 总体方案

令牌随 **WebSocket 握手地址**传递：`wss://<服务器>:<端口>/<原路径>?<原参数>&token=<令牌>`。服务端在 websocketpp 的握手校验钩子（validate handler）里检查：

| 握手地址里的令牌 | 开关 `CD_ALLOW_TOKENLESS` 关闭（默认） | 开关打开 |
|---|---|---|
| 有效 | 接受，连接绑定到该令牌 | 接受 |
| 无效或已吊销 | **401** | **401** |
| 缺失 | **401** | 接受（不绑定令牌） |

- 握手不通过，连接就建立不起来，客户端拿不到任何信令消息和 TURN 凭据。服务端只有这一个检查点。
- 选这个方案的原因：只有一个检查点，不会漏掉某种登录路径；Web 控制端也能用（浏览器的 WebSocket 不能自定义请求头）；官方原版客户端把 `?token=` 写进地址栏也能用（minirtc 原本就把地址里的路径和参数原样拼进 wss 地址）。
- 管理后台的 HTTP 请求（`/admin`、`/api/admin/*`）走 websocketpp 的 HTTP 处理，不经过这道检查，仍然靠管理员账号和密码。

## 4. 服务端（crossdesk-server）

代码以补丁形式放在 `fnos/patches/crossdesk-server/`，构建时打到临时副本上，不直接改上游子模块（沿用现有机制）。

### 4.1 令牌

- 格式：`cdt_` + 32 字节随机数的 base64url（不补 `=`），共 47 个字符。
- **明文存库，管理入口里一直可见、随时可复制**（与 RustDesk 的 Key 相同的取舍：拿到数据库文件就等于拿到全部令牌。数据库在服务用户私有目录里，权限 0700/0600）。
- 另存一列 SHA-256 作索引；校验时按哈希查找，再做常量时间比对。
- SQLite 新表（与上游同一个数据库文件）：
  - `access_tokens`：`id`、`name`（唯一，1–64 字符）、`token`、`token_sha256`（唯一索引）、`created_at`、`last_used_at`、`last_used_ip`、`revoked_at`（空表示有效）。
  - `access_token_devices`：`token_id`、`device_id`、`first_seen_at`、`last_seen_at`，主键 `(token_id, device_id)`。设备登录成功时写入或更新。
- `last_used_at` / `last_used_ip` 最多每 60 秒写一次库，避免每次握手都写。

### 4.2 握手校验与限流

- 从握手请求的 query 里读 `token` 参数，其他参数忽略。出现多个 `token` 时，按无效处理。
- **失败封禁**：同一来源 IP 在 10 分钟内失败（401）30 次，封禁 10 分钟。封禁期间直接拒绝，不查库。阈值按“一台配错令牌的官方客户端约每 60–90 秒重试一次，10 分钟约 10 次”留出余量。令牌是 256 位随机数，猜不出来，封禁的作用主要是挡刷屏和省 CPU。
- 统计：内存里按小时分桶，记录最近 24 小时被拒绝的握手次数（区分“缺失”“无效或吊销”“封禁中”），供管理入口显示。服务重启后清零即可。

### 4.3 吊销

- 吊销后立即关闭该令牌绑定的所有在线 WebSocket 连接，之后的握手返回 401。可以恢复（清空 `revoked_at`）。
- 删除令牌时一并删除它的设备记录；在线连接同样立即断开。
- TURN 凭据有效期（`COTURN_CREDENTIAL_TTL_SECONDS`）从 3600 秒改为 **600 秒**：吊销后最多 10 分钟中继也失效。客户端会自动续期，正常使用不受影响。

### 4.4 日志

- 服务端任何日志都不记录完整的握手地址或令牌明文，令牌一律写成 `名称(cdt_xxxx…)`（只露前 8 位）。

### 4.5 令牌管理接口

所有接口都在 `/api/admin/tokens` 下，接受**两种身份**之一：

1. 管理后台的登录会话（cookie，沿用上游）。
2. **本机内部密钥**：请求头 `X-CrossDesk-Internal-Key: <CD_INTERNAL_KEY>`，且请求来源必须是 127.0.0.1 或 ::1。`CD_INTERNAL_KEY` 在安装或首次启动时随机生成（32 字节十六进制），写进 `settings.env`，通过环境变量交给服务端。没有管理员账号时，飞牛配置页和 `crossdesk-server-ctl` 就靠它管理令牌。

| 方法 | 路径 | 作用 |
|---|---|---|
| GET | `/api/admin/tokens` | 列表（含明文令牌、状态、时间、最后使用 IP、设备数）和最近 24 小时的拒绝统计 |
| POST | `/api/admin/tokens` `{name}` | 新建，返回完整记录 |
| POST | `/api/admin/tokens/{id}/rename` `{name}` | 改名 |
| POST | `/api/admin/tokens/{id}/revoke` | 吊销并断开在线连接 |
| POST | `/api/admin/tokens/{id}/restore` | 恢复 |
| POST | `/api/admin/tokens/{id}/delete` | 删除并断开在线连接 |
| GET | `/api/admin/tokens/{id}/devices` | 该令牌登录过的设备（设备 ID、首次和最后出现时间、当前是否在线） |

改动类接口只用 POST，因为上游按方法把非 POST 请求分到只读数据库。

错误统一返回 `{"error":"<代码>","message":"<中文说明>"}`，其中 `error` 为英文错误代码。名称重复返回 409，找不到返回 404。

### 4.6 新的服务端环境变量（由 `cmd/main` 从 `settings.env` 转交）

| 环境变量 | 来源配置 | 作用 |
|---|---|---|
| `CROSSDESK_ALLOW_TOKENLESS` | `CD_ALLOW_TOKENLESS` | 开关，`1` 表示放行不带令牌的客户端 |
| `CROSSDESK_INTERNAL_KEY` | `CD_INTERNAL_KEY` | 本机内部密钥 |
| `CROSSDESK_MAX_CONNECTIONS` | `CD_MAX_CONNECTIONS` | 上游已有 |
| `CROSSDESK_HANDSHAKE_SOURCE_PER_MINUTE` | `CD_CONN_PER_IP_PER_MIN` | 上游已有 |
| `COTURN_CREDENTIAL_TTL_SECONDS` | 固定 600 | 上游已有 |

## 5. 限流与连接数

在飞牛配置页和 `crossdesk-server-ctl set` 里新增以下配置项，改完自动重启生效：

| 配置项 | 含义 | 实现 | 默认 |
|---|---|---|---|
| `CD_ALLOW_TOKENLESS` | 允许不带令牌的客户端 | 服务端环境变量 | `0` |
| `CD_TURN_SESSION_MBPS` | 单个中继会话带宽上限（Mbps） | coturn `--max-bps`（换算成字节/秒 = Mbps × 125000） | 0 = 不限 |
| `CD_TURN_TOTAL_MBPS` | 中继总带宽上限（Mbps） | coturn `--bps-capacity`（同样换算） | 0 = 不限 |
| `CD_TURN_DEVICE_QUOTA` | 每份中继凭据（用户名 = 过期时间:设备 ID）同时占用的分配数 | coturn `--user-quota`（按 TURN 用户名计数） | 10 |
| `CD_TURN_TOTAL_QUOTA` | 中继分配总数 | coturn `--total-quota` | 200 |
| `CD_MAX_CONNECTIONS` | 信令同时在线连接数 | 服务端环境变量 | 500 |
| `CD_CONN_PER_IP_PER_MIN` | 每 IP 每分钟新建连接数 | 服务端环境变量 | 60 |

- 校验：带宽 0–100000 的整数；配额 0–100000（0 表示不限，只对两个带宽项和两个配额项有意义）；`CD_MAX_CONNECTIONS` 1–100000；`CD_CONN_PER_IP_PER_MIN` 20–10000（上游会把小于 20 的值抬到 20）。
- 值为 0 时不向 coturn 传对应参数。
- 飞牛版 `cmd/main` 启动服务前执行 `ulimit -n "$(ulimit -H -n)"`，把文件数软上限提到硬上限。Linux 版的 systemd 服务已经是 `LimitNOFILE=65535`。

## 6. 管理入口

### 6.1 飞牛配置页（`fnos/frontend/server-config` + Go 代理）

- 新增“访问令牌”一栏，**仅飞牛管理员可见、可操作**（沿用 `X-Trim-Isadmin` 判断）。
- 内容：令牌列表（名称、令牌默认打码，可点击显示或复制、状态、创建时间、最后使用时间和 IP、设备数）；新建、改名、吊销、恢复、删除；展开查看设备；页面顶部显示最近 24 小时的拒绝次数。
- 每个令牌给出两种填写示例：新客户端填“访问令牌”输入框；官方原版客户端在服务器地址里填 `<公网地址>/?token=<令牌>`。
- Go 代理新增 `/config/api/tokens…` 路由，用 `CD_INTERNAL_KEY` 转发到 `https://127.0.0.1:<信令端口>/api/admin/tokens…`。
- 设置区新增第 5 节的 7 个配置项。`CD_ALLOW_TOKENLESS=1` 时，页面顶部显示醒目警告。
- 令牌数为 0 且开关关闭时，页面顶部提示“还没有访问令牌，所有客户端都会被拒绝，请先创建”。

### 6.2 管理后台

- 新增页面 `/admin/tokens`（导航新增“令牌”），功能同 6.1，风格沿用上游已有页面。改动以补丁形式放在 `fnos/patches/crossdesk-server/`（后台网页文件在上游的 `src/admin/web`）。
- 总览页在开关打开时显示警告。

### 6.3 `crossdesk-server-ctl`（通用 Linux 版）

- 新增命令：`token list`、`token add <名称>`（输出完整令牌）、`token show <名称或前缀>`、`token revoke <名称或前缀>`、`token restore <名称或前缀>`、`token delete <名称或前缀>`。通过 curl 带 `CD_INTERNAL_KEY` 调用本机接口，所以要求服务在运行。
- `set` 新增第 5 节的 7 个配置项：`allow_tokenless`、`turn_session_mbps`、`turn_total_mbps`、`turn_device_quota`、`turn_total_quota`、`max_connections`、`conn_per_ip_per_min`。
- `init` 在服务首次启动后自动创建名为“默认”的令牌并显示。如果此时服务还没运行，则提示 `systemctl enable --now` 之后运行 `token add 默认`。
- `info` 显示令牌数量；开关打开时显示警告。

### 6.4 配置项的写入和校验

- 新配置项的校验写在 Go 代理的 `settings.go`（飞牛配置页和 `crossdesk-fnos-proxy set` 共用）。
- `CD_INTERNAL_KEY` 与 `COTURN_AUTH_SECRET` 一样属于密钥：不允许通过接口修改，不在 `PublicView` 里返回；`write_default_settings` 生成，已有配置缺少时由 `cmd/main` 启动前补上。

## 7. minirtc

新建 fork **`mawanglin/minirtc`**，在 `cob` 分支提交改动；`fnos` 分支的 `.gitmodules` 把 `deps/submodules/minirtc` 指向 GitHub 上的这个 fork（各平台构建和 CI 都从 GitHub 拉取）。

和 crossdesk 仓库一样，在三台 Gitea（`bird.virson.cn`、`main.virson.cn`、`nas.virson.cn`，端口 10088，路径 `home/mawanglin.minirtc`）上也各建一个同名仓库。minirtc 的本地仓库按 crossdesk 的命名添加远端（`github_2008`、`gitea_bird`、`gitea_jdxb`、`gitea_local`），`cob` 分支推到全部远端。Gitea 有现成镜像同步的就沿用，没有的直接推送。

1. **令牌参数**：`MiniRtcParams` 新增 `char access_token[128]`。非空时，连接前把 `token=<令牌>` 追加到 wss 地址的 query（地址已有 query 时用 `&` 连接；地址里已经带了 `token` 参数时以参数字段为准，替换掉原来的）。服务器地址字符串本身不变。
2. **识别 401**：握手失败时读取 HTTP 响应码。是 401 就上报新的信令状态 `MiniRtcSignalUnauthorized`，并**停止自动重连**，直到应用调用重连接口（用户修改设置或手动重试）。其他失败照旧按退避重试。
3. **日志**：任何日志都不包含令牌（现有日志只写主机名和端口，新增代码同样如此）。
4. 单元测试：query 合并（无 query、已有 query、已有 token、IPv6 主机）；401 时状态和不重连。

## 8. 客户端

统一行为：

- 在“自定义服务器”设置里，紧挨服务器地址和端口新增“访问令牌”输入框，与地址存在同一处（配置文件、SharedPreferences、UserDefaults、Preferences 等）。
- 连接时把令牌填进 `MiniRtcParams.access_token`。留空就不带，行为和官方一致。
- 收到 `MiniRtcSignalUnauthorized` 时显示“访问令牌无效或缺失，请在设置里检查”，修改设置后自动重连。
- 版本号：`1.7.8-cob.1` 起。

| 平台 | 代码位置 | 改动 |
|---|---|---|
| 桌面端（Windows / macOS / Linux） | `apps/desktop`：服务器设置窗口、`config_center`、连接参数组装处 | 输入框、保存、传参、401 提示 |
| 无界面模式 | `apps/desktop/src/platform/linux/headless` | 控制台命令 `settings set access_token <令牌>`（空值表示清除）；`status` 显示“令牌无效”状态 |
| 命令行 / MCP | `apps/cli`、`apps/mcp`、`libs/controller` | 参数 `--token`、环境变量 `CROSSDESK_TOKEN`，以及历史服务器配置里的令牌字段 |
| 安卓 | `apps/android`（Java + `native/rtc_bridge.cpp`） | 设置页输入框、保存、传参、提示 |
| iOS | `apps/ios`（Swift） | 同上 |
| 鸿蒙手机版和 PC 版 | `apps/harmony`（ArkTS + `native/`） | 同上 |
| Web 控制端 | 上游 `crossdesk-web-client`，补丁放 `fnos/patches/crossdesk-web-client/`，在 `assemble-server.sh` 里打上 | 页面上加令牌输入框，存在 `localStorage`；把 `token` 追加到 `signalingUrl`；收到关闭码或连接失败时提示检查令牌 |
| 飞牛 crossdesk-desktop | `fnos/crossdesk-desktop` 状态页和 `fnos/proxy/desktop.go` | 新增配置 `CDD_TOKEN`。它用的是官方无界面客户端，启动时用 `settings set server_host <地址>/?token=<令牌>` 写进地址，**不用重新编译**；以后换成我们自己编译的无界面版本时改用 `access_token` |

## 9. 构建与分发

| 平台 | 构建位置 | 签名 |
|---|---|---|
| Windows / macOS 桌面 | NAS 上的 `win-build` / `mac-build` 虚拟机 | 不签名 |
| Linux 桌面和无界面版 | 本机或 GitHub Actions | 不需要 |
| 安卓 | GitHub Actions（`build-android.yml`） | 自用签名密钥（生成后存在本机，不进仓库） |
| iOS | GitHub Actions 或 `mac-build` 虚拟机 | 不签名；产出把 `.app` 放进 `Payload/` 打包的 `.ipa`，用户自己用 Apple ID 重新签名 |
| 鸿蒙手机版和 PC 版 | `mac-build` 虚拟机 | 不签名，产出 `*-unsigned.hap`。构建工具（DevEco Studio 或命令行工具）需要用户登录华为账号下载，下载后由我装进虚拟机 |
| 服务端 fpk 和 Linux 包 | 本机（`build.sh server`） | 不需要 |

## 10. 上线步骤

开关**一律默认关闭，升级即生效**，所以升级服务器到配好所有设备之间会断线。文档和发布说明里附这份清单：

1. 先把新客户端装到各设备（或者准备在官方客户端的地址栏里写令牌）。
2. 升级服务器（飞牛在应用中心手动安装；Linux 装新包）。此刻所有设备掉线。
3. 在飞牛配置页（或 `ctl token add`）为每台设备或每个人建令牌，例如“Cob 电脑”“Cob 手机”“NAS 桌面”。
4. 各设备填入令牌；NAS 桌面在 crossdesk-desktop 状态页填。
5. 在配置页确认最近的拒绝次数不再增加。

## 11. 测试

| 层面 | 内容 | 方法 |
|---|---|---|
| 服务端单元测试 | 令牌增删改、吊销、恢复；握手校验 3 × 2 种组合；失败封禁和解封；日志不含令牌；内部密钥只接受本机来源 | 按上游 `tests/` 写 C++ 测试 |
| 服务端集成 | 握手 101 / 401；吊销后在线连接断开；带限流参数的 coturn 能启动；`ulimit` 生效 | curl 模拟 WebSocket 握手；扩展 `linux-server-smoke.sh`（Debian 11/12、Rocky 9） |
| 配置和管理 | 新配置项的校验；配置页令牌接口转发和仅管理员可用；`ctl token` 各命令 | Go 单元测试、`cmd-main-test.sh`、冒烟测试 |
| minirtc | query 合并；401 后状态和不重连 | minirtc 单元测试 |
| 真实客户端 | 本地编译的无界面客户端：带有效令牌能上线；无效令牌显示未授权且不再重试；官方 deb 把令牌写进地址也能上线 | 本机实测 |
| 各平台 | 能编译出包；能写单元测试的平台测设置保存和传参 | GitHub Actions、虚拟机 |
| 真机 | 电脑、手机连 NAS；NAS 桌面上线；吊销后掉线 | 用户操作，我在 NAS 上看日志 |

## 12. 实施方式

- 实施计划拆成小任务，**优先交给 Codex 实现**（`codex exec`）。我写任务说明、审查改动、运行测试；不合格的打回 Codex 修改或我自己修。
- 需要用户授权的操作由我执行，并按规定先问：连接 NAS、推送远端、在 GitHub 和三台 Gitea 上新建 minirtc 仓库（已获同意）、生成签名密钥。
- 推送遵守全局规则：每个远端失败最多重试 2 次，最后汇总成功与失败的情况和原因。
