# CrossDesk 飞牛 fpk / 通用 Linux 包

本目录只在 `fnos` 分支上，存放把 CrossDesk 打包成飞牛 fnOS 原生 fpk 的全部内容，以及服务端的通用 Linux 安装包。

| 包 | 说明 | 状态 |
|---|---|---|
| `crossdesk-server` fpk | 信令 + Coturn + Web 控制端 + 配置页（x86_64 / arm64 合一） | 真机测试中 |
| `crossdesk-server` deb / rpm / tar.gz | 同一套服务端的通用 Linux 版（amd64 / arm64），用 `crossdesk-server-ctl` 配置，见 [linux/README.md](linux/README.md) | 已在 Debian 11/12、Rocky 9 测试 |
| `crossdesk-desktop` fpk | NAS 虚拟桌面被控端（Debian 12 rootfs + Xfce） | 真机测试中（x86_64） |
| 客户端 rpm | 把 CI 的 Linux 客户端 deb（普通版、XFCE 虚拟桌面版，amd64 / arm64）转成 rpm，内容相同；需要 glibc ≥ 2.31（RHEL / Rocky 9 及以上），XFCE 版在 RHEL 系要先装 EPEL；不支持客户端内置的自动更新 | x86_64 已在 Rocky 9 测试 |

## 构建

    bash fnos/scripts/build-env.sh        # 第一次，或容器重置后
    bash fnos/scripts/build.sh server     # → fnos/dist/fnos/crossdesk-server-<版本>.fpk
                                          #   和 fnos/dist/linux/ 下的 tar.gz / deb / rpm（amd64 + arm64）
    bash fnos/scripts/build.sh linux-server   # 只重打通用 Linux 包
    bash fnos/scripts/build.sh desktop amd64  # → fnos/dist/fnos/crossdesk-desktop-<版本>-amd64.fpk

通用 Linux 包要 `nfpm`（`GOBIN=~/.local/bin go install github.com/goreleaser/nfpm/v2/cmd/nfpm@v2.43.4`）。
它和 fpk 共用 `crossdesk-server/cmd/` 的启动脚本（`CD_PLATFORM=linux` 区分），额外带上 Debian 12 的 glibc，系统 glibc 低于 2.36 时经自带的 ld.so 启动。
发布前在干净的系统里跑冒烟测试（真实程序，需要 sudo）：

    bash fnos/scripts/tests/linux-server-smoke.sh <rootfs> fnos/dist/linux/<包>   # deb / rpm / tar.gz

rootfs 可用 `mmdebstrap` 生成 Debian 11/12，或解开 Rocky 官方的 Container-Base 镜像。

客户端安装包从 GitHub Actions 收集，Linux 客户端会顺带转出 rpm（上游只打 deb）：

    bash fnos/scripts/collect-clients.sh <run_id> <版本，如 v1.7.8-3-20261203>   # → fnos/dist/clients/<版本>/
    bash fnos/scripts/pack-client-rpm.sh fnos/dist/clients/<版本>                # 单独补 rpm
    bash fnos/scripts/tests/linux-client-rpm-smoke.sh <Rocky rootfs> <crossdesk rpm> [XFCE 版 rpm]

本机 /usr 是易失的（容器重置会丢 apt 装的包），Go 和 fnpack 放在 ~/.local；构建在 Debian 12 环境 /var/tmp/crossdesk-fnos/bookworm-amd64（易失，用 build-env.sh 重建；xmake 和包缓存在持久的 ~/.cache/crossdesk-fnos/home） 里进行。

## 同步上游

    git fetch upstream
    git checkout main && git merge --ff-only upstream/main && git push github_2008 main
    git checkout fnos && git rebase upstream/mcp     # 上游合回 main 后改为 upstream/main
    git -C fnos/upstream/crossdesk-server fetch && git -C fnos/upstream/crossdesk-server checkout origin/cli
    git -C fnos/upstream/crossdesk-web-client fetch && git -C fnos/upstream/crossdesk-web-client checkout origin/main
    bash fnos/scripts/build.sh server     # 补丁打不上会直接报错

## 安装与升级

在飞牛应用中心“手动安装”上传 fpk，**升级也在应用中心里做**。
不要用 `appcenter-cli install-local` 升级：它会先卸载旧版，再从只有 root 能进的临时目录运行新版的 `install_init`；本应用的生命周期脚本以应用用户 `cdsvc` 身份运行，进不去这个目录，安装会失败并回滚，**数据目录也会被一起删掉**（2026-12-02 真机实测，失败了两次）。
`appcenter-cli install-fpk` 只能用于首次安装。

从 `1.7.8-cob.12` 起，新安装的 STUN/TURN 端口默认为 TCP/UDP 3490。升级会保留原有端口，可在应用配置页修改。

## 证书

配置页“证书来源”二选一：

- **自签证书**（默认）：启动时自动签发，SAN 含公网地址和对内 IP；根证书长期复用，客户端只需信任一次（配置页可下载根证书）。
- **飞牛证书**：从 `/usr/trim/var/trim_connect/ssls/<证书名>/<时间戳>/` 取最新一次签发的证书（优先 `fullchain.crt`）和私钥。
  这些文件属主是 `root:www-data`、权限 0660。生命周期回调以应用用户身份运行，没法改权限，所以运行用户 `cdsvc` 通过 `config/privilege` 的 `join-groups` 加入 `www-data` 组来读取（这个组对证书有读写权限，本应用只读）。
  运行中每小时检查一次，证书续期或更换后自动重启服务加载新证书。读取失败时回退到自签证书，并记在日志里。

设计：`docs/specs/2026-12-01-fnos-fpk-design.md`；计划：`docs/plans/`。
