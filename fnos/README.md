# CrossDesk 飞牛 fpk

本目录只在 `fnos` 分支上，存放把 CrossDesk 打包成飞牛 fnOS 原生 fpk 的全部内容。

| fpk | 说明 | 状态 |
|---|---|---|
| `crossdesk-server` | 信令 + Coturn + Web 控制端 + 配置页（x86_64 / arm64 合一） | 开发中 |
| `crossdesk-desktop` | NAS 虚拟桌面被控端 | 计划中 |

## 构建

    bash fnos/scripts/build-env.sh        # 第一次，或容器重置后
    bash fnos/scripts/build.sh server     # → fnos/dist/fnos/crossdesk-server-<版本>.fpk

本机 /usr 是易失的（容器重置会丢 apt 装的包），Go 和 fnpack 放在 ~/.local；构建在 Debian 12 环境 /var/tmp/crossdesk-fnos/bookworm-amd64（易失，用 build-env.sh 重建；xmake 和包缓存在持久的 ~/.cache/crossdesk-fnos/home） 里进行。

## 同步上游

    git fetch upstream
    git checkout main && git merge --ff-only upstream/main && git push github_2008 main
    git checkout fnos && git rebase upstream/mcp     # 上游合回 main 后改为 upstream/main
    git -C fnos/upstream/crossdesk-server fetch && git -C fnos/upstream/crossdesk-server checkout origin/admin-dashboard
    git -C fnos/upstream/crossdesk-web-client fetch && git -C fnos/upstream/crossdesk-web-client checkout origin/main
    bash fnos/scripts/build.sh server     # 补丁打不上会直接报错

设计：`docs/specs/2026-12-01-fnos-fpk-design.md`；计划：`docs/plans/`。
