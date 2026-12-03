# CrossDesk Server for Linux

把 [CrossDesk](https://github.com/kunkundi/crossdesk) 自托管服务端打成通用 Linux 安装包（deb / rpm / tar.gz），不依赖 Docker，所有依赖都包含在包里：

- **crossdesk_server**：信令服务和管理后台（上游 `cli` 分支）
- **coturn**：STUN / TURN 中继
- **Web 控制端**：浏览器里远程控制，用 HTTPS 提供

和飞牛 fpk 用的是同一套程序和启动脚本，只是没有飞牛的网页配置页，改用 `crossdesk-server-ctl` 命令配置。

## 系统要求

- x86_64 或 arm64，需要 systemd（没有 systemd 时可以用 `crossdesk-server-ctl start` 或 `run`）
- 发行版不限：包里自带 glibc 2.36。系统 glibc 较旧时（Debian 11、Ubuntu 20.04/22.04、RHEL/Rocky/Alma 8/9 等）自动改用自带的；系统 glibc 够新时直接用系统的
- 需要 `openssl`、`iproute2`、`util-linux`（deb / rpm 会自动安装）

## 安装

```bash
# Debian / Ubuntu
sudo apt install ./crossdesk-server_<版本>_amd64.deb
# RHEL / Rocky / Alma / Fedora / openEuler
sudo dnf install ./crossdesk-server-<版本>.x86_64.rpm
# 其他发行版
tar -xzf crossdesk-server_<版本>_linux_amd64.tar.gz && sudo ./crossdesk-server_*/install.sh

sudo crossdesk-server-ctl init --public-host desk.example.com     # 缺少的项会交互询问
sudo systemctl enable --now crossdesk-server
sudo crossdesk-server-ctl info                                    # 客户端填写的地址、需开放的端口
```

`init` 的常用参数：

| 参数 | 说明 | 默认 |
|---|---|---|
| `--public-host` | 客户端连接的域名或公网 IP | 必填 |
| `--internal-ip` | 本机网卡的 IPv4（TURN 监听和中继用）。云服务器上一般是内网 IP | 默认路由网卡的地址 |
| `--signal-port` | 信令和管理后台端口（TCP） | 9099 |
| `--turn-port` | STUN / TURN 端口（UDP + TCP） | 3490 |
| `--min-port` / `--max-port` | TURN 中继端口范围（UDP） | 50000 / 60000 |
| `--web-port` | Web 控制端 HTTPS 端口，`0` 表示不启用 | 9098 |
| `--cert` | 证书来源：`selfsigned` 自签，或 `file` 用已有证书 | selfsigned |
| `--cert-file` / `--key-file` | `file` 模式的证书（fullchain）和私钥 | |
| `--admin-user` / `--admin-pass` | 管理后台账号，两项都留空则不启用管理后台 | 不启用 |
| `--web-user` / `--web-pass` | Web 控制端的登录账号，两项都留空则打开页面不需要登录 | 不需要登录（终端里 `init` 会询问） |

以后修改配置用 `set`，会自动重启服务，例如：`sudo crossdesk-server-ctl set signal_port=9443 web_port=0`。

升级会保留已有的 TURN 端口。要将旧安装切换到 3490，请运行 `sudo crossdesk-server-ctl set turn_port=3490`。

## 证书

- **自签（默认）**：首次启动时生成根证书和服务器证书（地址变了会自动重签，根证书不变）。客户端「自定义服务器」里需要粘贴根证书：`sudo crossdesk-server-ctl ca`。
- **已有证书（推荐，有域名时）**：如 certbot 签发的 Let's Encrypt 证书：

  ```bash
  sudo crossdesk-server-ctl set cert=file \
    cert_file=/etc/letsencrypt/live/desk.example.com/fullchain.pem \
    key_file=/etc/letsencrypt/live/desk.example.com/privkey.pem
  # 服务以 crossdesk 用户运行，要能读到证书：
  sudo setfacl -R -m u:crossdesk:rX /etc/letsencrypt/live /etc/letsencrypt/archive
  ```

  服务每小时检查一次证书文件，续期后自动重启加载新证书。证书不能放在 `/home` 下（服务启用了 `ProtectHome`）。

## 端口

需要在防火墙 / 安全组 / 路由器上开放（以默认端口为例）：

| 端口 | 用途 |
|---|---|
| TCP 9099 | 信令、管理后台 |
| UDP + TCP 3490 | STUN / TURN |
| UDP 50000–60000 | TURN 中继 |
| TCP 9098 | Web 控制端（不启用可不开） |

- 管理后台：`https://<地址>:9099/admin`
- Web 控制端：`https://<地址>:9098/`

## 访问令牌

服务器默认**只接受带有效访问令牌的客户端**：没有令牌，或令牌无效、已吊销，连接时就会被拒绝（HTTP 401），拿不到信令和中继。

```bash
sudo crossdesk-server-ctl token add "Cob 的手机"     # 新建并显示令牌
sudo crossdesk-server-ctl token list                 # 列表
sudo crossdesk-server-ctl token revoke "Cob 的手机"  # 吊销：用它的设备立即断开
```

- 新版客户端：在“自定义服务器”的“访问令牌”里填写。
- 官方原版客户端：把服务器地址写成 `desk.example.com/?token=<令牌>`。
- 同一 IP 10 分钟内令牌校验失败 30 次，封禁 10 分钟。
- 临时允许不带令牌的客户端（不建议）：`sudo crossdesk-server-ctl set allow_tokenless=on`。

## 限流

| 配置 | 含义 | 默认 |
|---|---|---|
| `turn_session_mbps` | 单个中继会话带宽上限（Mbps），0 不限 | 0 |
| `turn_total_mbps` | 中继总带宽上限（Mbps），0 不限 | 0 |
| `turn_device_quota` | 每份中继凭据同时占用的分配数，0 不限 | 10 |
| `turn_total_quota` | 中继分配总数，0 不限 | 200 |
| `max_connections` | 信令最大连接数 | 500 |
| `conn_per_ip_per_min` | 每 IP 每分钟新建连接数（20–10000） | 60 |

例如上行 100M 的家庭宽带：`sudo crossdesk-server-ctl set turn_total_mbps=60`。

## Web 控制端的登录密码

Web 控制端只是一个网页版客户端：打开页面后，要连某台设备仍然必须输入它的设备 ID 和连接密码。
但没设登录密码时，任何知道地址的人都能打开页面，**部署在公网时建议设置**：

```bash
sudo crossdesk-server-ctl set web_user=viewer web_pass='你的密码'   # 设置（立即生效，服务会重启一次）
sudo crossdesk-server-ctl set web_user= web_pass=                   # 取消
```

- 浏览器会弹出系统登录框（HTTP Basic 认证，走 HTTPS，不会明文传输）。
- 同一 IP 连续输错 10 次，锁定 15 分钟。
- 密码只能用字母、数字和 `_.,:@%+=/^-`，最长 128 位；用户名不能含冒号。
- 想彻底不对外提供网页，可以 `set web_port=0` 关闭 Web 控制端。

## 管理

```bash
sudo crossdesk-server-ctl status              # 服务和各进程状态
sudo crossdesk-server-ctl logs server         # server | turn | web | app
sudo crossdesk-server-ctl restart
```

| 路径 | 内容 |
|---|---|
| `/opt/crossdesk-server` | 程序 |
| `/etc/crossdesk-server/settings.env` | 配置（含 TURN 密钥，权限 600） |
| `/var/lib/crossdesk-server` | 证书、数据库、日志、升级前备份 |

## 升级与卸载

- 升级：直接安装新版本的包（tar.gz 版重新运行 `install.sh`）。升级前会自动停服并备份配置、数据库和证书到 `/var/lib/crossdesk-server/backup`（保留最近 3 份），升级后自动启动。
- 卸载：`sudo apt remove crossdesk-server` / `sudo dnf remove crossdesk-server` / `sudo ./uninstall.sh`，配置和数据保留。
  彻底删除：`sudo apt purge crossdesk-server`，或 `sudo ./uninstall.sh --purge`；rpm 卸载后手动删除 `/etc/crossdesk-server` 和 `/var/lib/crossdesk-server`。

## 许可

各组件许可见 `/opt/crossdesk-server/licenses`：crossdesk-server 和 Web 控制端为 LGPL-3.0，coturn 为 BSD-3-Clause，glibc 为 LGPL-2.1+。
