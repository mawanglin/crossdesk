# CrossDesk 飞牛 fpk 设计

日期：2026-12-01 · 作者：Cob · 状态：已与用户确认，待写实现计划

## 1. 目标

把 CrossDesk 打包成两个飞牛 fnOS **原生 fpk**（不用 Docker），所有依赖都放进 fpk，自用，不在意体积和开源协议：

| fpk | 作用 |
|---|---|
| `crossdesk-server` | 自建服务端：信令 `crossdesk_server`（含管理后台）、Coturn（STUN/TURN）、Web 控制端（浏览器里远控别的电脑） |
| `crossdesk-desktop` | 把 NAS 变成被控端：在 Debian 12 rootfs 里运行 Xvfb + Xfce 虚拟桌面和 CrossDesk |

两个包互相独立：只装被控端时可以连官方服务器或别的自建服务器。

**范围外**：Docker 部署、NAS GPU 硬件编码、发版（先只做本地构建，发版位置以后再定）、arm64 实机测试。

## 2. 仓库与分支

所有打包内容都在 fork 仓库 `mawanglin/crossdesk` 的 **`fnos` 分支**上，放在新目录 `fnos/` 下：

```
mawanglin.crossdesk/              fork 仓库；main 只同步上游
├── apps/ libs/ deps/ ...         上游代码；必要的小补丁直接提交在 fnos 分支上
└── fnos/
    ├── upstream/
    │   ├── crossdesk-server/     只读子模块 → kunkundi/crossdesk-server（admin-dashboard 分支，固定提交）
    │   └── crossdesk-web-client/ 只读子模块 → kunkundi/crossdesk-web-client（main，固定提交）
    ├── patches/                  对上游的小改动（patch 文件，构建时应用在临时副本上）
    ├── crossdesk-server/         服务端 fpk 目录（manifest、cmd、config、wizard、app、图标）
    ├── crossdesk-desktop/        被控端 fpk 目录
    ├── proxy/                    Go 网关代理（两个 fpk 共用，按启动参数决定功能）
    ├── frontend/                 自写的配置页和状态页
    ├── scripts/lib/              构建公共函数（chroot 执行、依赖库收集）
    ├── scripts/                  构建脚本
    ├── docs/                     设计文档和计划
    └── README.md
```

- `fnos` 分支从 `mcp` 分支（客户端 1.7.8，上游当前最新）切出，同步时跟踪 `upstream/mcp`。上游把新代码合回 `main` 后，改为跟踪 `upstream/main`。
- 两个上游仓库**不 fork**（2026-12-01 写计划时调整）：Web 控制端本身支持 `window.CROSSDESK_CONFIG`，不用改代码；服务端只需一个约 20 行的补丁，放在 `fnos/patches/`。子模块的推送地址设为 `DISABLE`。
- 绝不向上游提交任何东西。`upstream` 远端的推送地址已设为 `DISABLE`。
- 参考实现：`/workspace/Personal/fnos.fpk.rustdesk.server/rustdesk.server.fpk`，包括 manifest 写法、`cmd/main` 生命周期、网关代理、配置页的权限模型。

## 3. 构建

- 本机没有 Docker 服务，改为在 `~/.cache/crossdesk-fnos/bookworm-amd64` 这个 Debian 12 chroot 里编译（mmdebstrap 生成，glibc 2.36，与 fnOS 一致）。本机没有 binfmt_misc，arm64 用 chroot 里的 `crossbuild-essential-arm64` 交叉编译。
- 编译产物：
  - `crossdesk`（仓库根目录，xmake）
  - `crossdesk_server`（`fnos/upstream/crossdesk-server`，xmake）
  - `turnserver`（Coturn 4.17.x，源码编译）
  - `bwrap`（静态编译）
  - `crossdesk-gateway-proxy`（Go，静态编译）
- 服务端 fpk 自带依赖库：程序放 `app/bin/`，依赖的 `.so` 放 `app/lib/`，用 `patchelf --set-rpath '$ORIGIN/../lib'` 指过去。不能有 glibc 以外的系统库依赖。
- 被控端 rootfs 用 `mmdebstrap --variant=minbase` 生成（bookworm），包含：`xvfb xfce4 xfce4-terminal thunar dbus-x11 fonts-noto-cjk fcitx5 fcitx5-chinese-addons xauth x11-xserver-utils locales`，以及 CrossDesk 的运行时依赖。CrossDesk 本身装到 `/opt/crossdesk`。之后清理 apt 缓存、文档和不用的语言包。
- 入口脚本 `fnos/scripts/build.sh server|desktop`。服务端 fpk 体积小，x86_64 和 arm64 合在一个包里（`platform=all`，与 rustdesk.server.fpk 一致），产物为 `fnos/dist/fnos/crossdesk-server-<version>.fpk`；被控端按架构分包，产物为 `crossdesk-desktop-<version>-<arch>.fpk`。`dist/` 只保留最新 2 个版本，`dist/` 不提交进 git。
- 构建时自检：每个 ELF 文件跑 `ldd` 不能有 `not found`；在 rootfs 里运行 `crossdesk --version` 必须成功。

## 4. 版本号

- `crossdesk-server` fpk：`<上游服务端标识>-cob.N`，例如 `1.7.8-cob.1`。服务端没有正式的版本号，所以跟配套的客户端版本走。
- `crossdesk-desktop` fpk：`<CrossDesk 客户端版本>-cob.N`，例如 `1.7.8-cob.1`。
- 上游升级后小版本号重新从 1 开始。

## 5. 服务端 fpk：`crossdesk-server`

### 5.1 进程与端口

| 进程 | 作用 | 监听 |
|---|---|---|
| `crossdesk_server` | 信令（WSS）、状态接口、管理后台 `/admin` | TCP `9099`（对外，可改） |
| `turnserver` | STUN/TURN | TCP+UDP `3478`（可改）；UDP `50000–60000` 媒体端口（可改） |
| `crossdesk-gateway-proxy` | 接飞牛网关 `${TRIM_APPDEST}/app.sock`：配置页、Web 控制端、反代管理后台 | 只用 unix socket |

- `cmd/main start|stop|status` 统一管理三个进程，以非 root 用户 `cdsvc` 运行（`config/privilege`）。Coturn 的启动参数照搬上游 `compose.yaml`，去掉 `--proc-user`/`--proc-group`，因为已经以 `cdsvc` 身份运行。
- 数据目录 `${TRIM_PKGVAR}`：
  - `settings.env`：全部配置。
  - `certs/`：当前使用的证书，文件名沿用上游的 `api.crossdesk.cn.key` 和 `api.crossdesk.cn_bundle.crt`。
  - `data/`：服务端数据库，对应上游的 `/var/lib/crossdesk`。
  - `logs/`：日志。
- 安装时生成 `COTURN_AUTH_SECRET` 和 `COTURN_STATELESS_NONCE_SECRET`（`openssl rand -hex 32`）。升级时保留，配置页不显示。
- 安装向导只放用户协议页，配置都在配置页改（rustdesk.server 的实测经验：靠向导传字段不可靠）。

### 5.2 网关路由

经网关访问时，统一前缀是 `/app/crossdesk-server`：

| 路径 | 内容 |
|---|---|
| `/` | 跳转到 `/config` |
| `/config`、`/config/api/*` | 自写配置页和它的接口 |
| `/web/` | Web 控制端的静态文件；`/web/config.js` 由代理按当前配置生成 |
| `/admin/*` | 反代到 `https://127.0.0.1:<端口>/admin`（不校验回环证书），并改写跳转地址和资源路径 |

### 5.3 Web 控制端

- 上游 `web_client.js` 已支持在加载前设置 `window.CROSSDESK_CONFIG` 来覆盖默认配置。打包时只在 `index.html` 里、`control.js` 之前插入 `<script src="config.js"></script>`。没有设置公网地址时，`config.js` 为空，保持上游行为。
- `config.js` 的内容为 `wss://<公网地址>:<信令端口>`。
- 浏览器直接连 NAS 的信令端口，所以证书必须被浏览器信任：用飞牛证书时开箱即用；用自签证书时，页面上提示需要先信任根证书。

### 5.4 配置页

- **所有已登录的飞牛账号可以查看**：公网地址、对内 IP、信令端口、STUN/TURN 端口、媒体端口范围、证书来源、管理后台是否启用、进程状态、最近 200 行日志、“客户端该怎么填”卡片（服务器地址和端口，一键复制）。
- **只有飞牛管理员可以修改**（判断网关注入的 `X-Trim-Isadmin=true`，后端对其他请求返回 403）：以上配置项、证书来源、管理后台账号密码、启动/停止/重启。保存后自动重启相关进程。
- 默认值：公网地址取所选证书里的域名（没有就留空，并提示必须填写）；对内 IP 取默认路由所在网卡的 IPv4。

### 5.5 证书

| 来源 | 行为 |
|---|---|
| 飞牛证书（默认） | 列出飞牛证书目录里的所有证书供选择。启动时，以及之后每 24 小时，检查所选证书是否有变化，有变化就复制到 `certs/` 并重启 `crossdesk_server` 和 `turnserver` |
| 自签证书 | 调用上游的 `generate_certs.sh <公网地址> certs/`。配置页提供根证书下载（`.crt`，以及给 iOS 用的 `.mobileconfig`）。公网地址改变时重新签发服务器证书，根证书不变 |

飞牛证书目录的具体位置和格式在实现阶段到 NAS 上核实，并记录到 README。

## 6. 被控端 fpk：`crossdesk-desktop`

### 6.1 结构与运行

```
app/
├── rootfs/          Debian 12 精简根文件系统（只读），CrossDesk 在 /opt/crossdesk
├── bin/bwrap
└── bin/crossdesk-gateway-proxy
```

- `cmd/main start` 用 `bwrap` 启动隔离环境：
  - `rootfs` 只读挂载到 `/`；自动生成 `/proc`、`/dev`、`/tmp`。
  - `${TRIM_PKGVAR}/home` 可写，挂到 `/home/cddesk`。
  - 和宿主机共享网络命名空间，P2P 和局域网直连才能用。
  - 宿主机的 `/etc/resolv.conf` 和 `/etc/localtime` 以只读方式挂进去。
  - 以非 root 用户 `cddesk` 运行。
- 隔离环境里执行：`/opt/crossdesk/bin/crossdesk --headless-size <分辨率> --headless-session startxfce4`，默认分辨率 `1920x1080`。
- 局域网直连默认开启，端口 `52888`（可改）。UDP 端口范围通过 `MINIRTC_DIRECT_UDP_PORT_RANGE` 设置，默认 `52890-52990`。
- **NAS 文件**：配置页可以选择要挂进去的共享目录，挂到 `/home/cddesk/NAS/<名字>`。默认**只读**，每个目录可以单独改成读写。
- `cmd/main stop` 先让 CrossDesk 正常退出，超时 10 秒后结束整个进程组。

### 6.2 连哪个服务器

状态页可以选择三种：
- 本机的 `crossdesk-server`（已安装时自动读取它的地址和端口）。
- 官方服务器。
- 自定义服务器（地址和端口）。

实现方式：写入 CrossDesk 的 `config.ini`，即 `server_host`、`server_port`、`self_hosted`，然后重启。自签证书时，把根证书放进 rootfs 运行时的信任目录（通过可写的覆盖目录挂载）。

### 6.3 状态页

- **显示**：设备 ID、当前连接密码（可复制）、在线状态、所连的服务器、分辨率、局域网直连的地址/端口/密码、进程状态、最近 200 行日志。
- **管理员可以操作**：重新随机生成密码、设置固定密码（6 位字母或数字）、改分辨率（需要重启桌面）、切换服务器、管理 NAS 目录挂载、启动/停止/重启。
- **补丁**（放在 `fnos` 分支，尽量小）：
  - CrossDesk 在无头模式下，每当状态变化时，把 `{id, password, online, server, lan:{addresses, port, password}}` 写到 `~/.crossdesk/status.json`，文件权限 600。
  - 改密码通过一个本地控制入口实现：补丁里加一个只监听隔离环境内 unix socket 的命令通道，复用无头控制台已有的 `password`/`random` 逻辑。
  - 具体接口在实现计划阶段读完代码后再定。

### 6.4 编码

软件编码（H.264/H.265），不处理 GPU 设备。

## 7. 安装、升级与卸载

- **安装**：创建用户，生成密钥和默认配置，然后启动。
- **升级**：保留 `${TRIM_PKGVAR}` 里的全部内容。
- **卸载**：停止进程、删除用户。`${TRIM_PKGVAR}` 由飞牛按卸载选项处理。不碰 NAS 上的其他容器和数据。
- 端口声明写在 `.sc` 文件里，让飞牛的防火墙页面能识别。

## 8. 错误处理

- `cmd/main start` 检查端口是否被占用。被占用时启动失败，并在日志和配置页上说明是哪个端口。
- 任何一个进程退出时，`cmd/main status` 都报告“异常”，配置页显示是哪个进程退出、退出码，以及最后几行日志。不自动无限重启：最多重启 3 次，重启间隔递增。
- 证书缺失或已过期时，服务端拒绝启动，配置页给出提示。
- 被控端连不上服务器时，状态页显示“离线”和原因（从 `status.json` 或日志里取）。

## 9. 测试

- **构建阶段**：`ldd` 检查；rootfs 里运行 `crossdesk --version`；代理的 Go 单元测试（权限判断、路径改写、`config.js` 生成）；Shell 脚本过一遍 `shellcheck`。
- **NAS 实测**（x86_64，需要用户先允许并提供 NAS 密码）：
  1. 安装服务端，配置页能打开，管理后台能登录。
  2. 桌面版 CrossDesk 连自建服务器成功，能走 P2P，也能强制中继。
  3. 安装被控端，从电脑和手机远控 NAS 上的 Xfce 桌面，中文显示和输入正常。
  4. 浏览器的 Web 控制端连上 NAS 桌面。
  5. 局域网 IP 直连。
  6. 证书切换（飞牛证书和自签证书）。
  7. 升级保留配置；卸载干净。
- **arm64**：只确认能构建，ELF 检查通过。

## 10. 已知风险

- 上游迭代很快，`mcp` 分支可能频繁变动。补丁要尽量小，便于 rebase。
- rootfs 约 400–600 MB，fpk 很大，安装和升级比较慢。
- 用 QEMU 构建 arm64 很慢。
- 飞牛证书目录的格式没有公开文档，可能随系统升级改变。证书读不到时回退到自签证书，并给出提示。
