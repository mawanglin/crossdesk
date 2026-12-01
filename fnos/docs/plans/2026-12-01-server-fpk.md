# CrossDesk 服务端 fpk 实现计划（计划 1/2）

> **面向 AI 代理的工作者：** 必需子技能：使用 superpowers:subagent-driven-development（推荐）或 superpowers:executing-plans 逐任务实现此计划。步骤使用复选框（`- [ ]`）语法来跟踪进度。

**目标：** 产出可安装到飞牛 fnOS 的原生 `crossdesk-server` fpk（x86_64 + arm64 合一），包含信令服务、Coturn、Web 控制端和飞牛配置页。

**架构：** 在本机的 Debian 12 chroot（glibc 2.36）里编译 `crossdesk_server` 和 `turnserver`，依赖的库放进 fpk 的 `lib/`，用 RPATH 指过去。Go 写的网关代理负责：接飞牛网关的 unix socket，提供配置页和 Web 控制端，反代上游管理后台。`cmd/main` 用 bash 监管三个进程。

**技术栈：** bash、mmdebstrap/chroot、xmake、autotools/cmake（Coturn）、Go 1.2x（只用标准库）、原生 HTML/JS、fnpack 1.2.3。

**规格：** `fnos/docs/specs/2026-12-01-fnos-fpk-design.md`。计划 2（被控端 fpk）在本计划完成并经 NAS 实测后再写。

---

## 与规格的两处偏差（已在规格文档里同步修改）

1. **上游不 fork**：`crossdesk-server` 和 `crossdesk-web-client` 以只读子模块的方式直接指向 kunkundi 的上游仓库。改动用 patch 文件保存在 `fnos/patches/<仓库>/`，构建时在一份临时副本上应用，不改子模块本身。原因：Web 控制端已支持 `window.CROSSDESK_CONFIG`，完全不用改代码；服务端只需一个约 20 行的补丁。不值得为此维护两个 fork 仓库。
2. **服务端 fpk 不分架构**：一个 fpk 同时包含 `bin/x86_64` 和 `bin/aarch64`（`platform=all`），由 `cmd/main` 按 `uname -m` 选择，与 rustdesk.server.fpk 的做法一致。被控端因为带 rootfs，体积大，仍然按架构分包。

## 构建环境的事实（2026-12-01 实测）

- 本机是 Ubuntu 26.04 容器（glibc 2.43），**没有 Docker 服务**。`sudo` 可用，`chroot` 可用，**没有 binfmt_misc**（不能用 QEMU 透明运行 arm64 程序）。
- `/config`（也就是 `$HOME`）是持久目录，`/usr` 是**易失**的：用 apt 装的东西在容器重置后会消失。构建脚本必须先探测工具，缺了再提示安装。
- 持久工具：`/config/.local/go/bin/go`、`/config/.local/bin/fnpack`（1.2.3），都不在默认的 `PATH` 里。
- **执行时更正**：容器没有 CAP_SYS_ADMIN，不能 mount；chroot 放在 ZFS 的 `/config` 上 dpkg 会报 EXDEV。因此构建环境放在 `/var/tmp/crossdesk-fnos/bookworm-amd64`（overlay，易失，`build-env.sh` 重建），编译用 bwrap 用户命名空间（`chroot_run`），装包用 `sudo chroot`（`chroot_root`），xmake 和包缓存在持久的 `~/.cache/crossdesk-fnos/home`。任务 3 及之后步骤里出现的 `~/.cache/crossdesk-fnos/bookworm-amd64` 一律以此为准，`chroot_umount` 已变为空操作。
- **arm64 策略**：在 amd64 chroot 里交叉编译，使用 `crossbuild-essential-arm64` 和 arm64 的 multiarch 开发库。无法运行 arm64 程序，所以只用 `file` 和 `readelf` 做检查。

## 文件结构

```
fnos/
├── .gitignore                         dist/、.build/
├── README.md                          怎么构建、怎么同步上游、目录说明
├── upstream/
│   ├── crossdesk-server/              子模块 → kunkundi/crossdesk-server（admin-dashboard 分支，固定提交）
│   └── crossdesk-web-client/          子模块 → kunkundi/crossdesk-web-client（main，固定提交）
├── patches/
│   └── crossdesk-server/0001-env-overridable-paths.patch
├── scripts/
│   ├── lib/common.sh                  公共函数：日志、探测工具、chroot 执行、架构名映射
│   ├── build-env.sh                   创建/更新 bookworm chroot 和交叉工具链
│   ├── build-server-bin.sh            编译 crossdesk_server（amd64/arm64）并收集依赖库
│   ├── build-coturn.sh                编译 turnserver（amd64/arm64）并收集依赖库
│   ├── build-proxy.sh                 编译 Go 代理（amd64/arm64）
│   ├── assemble-server.sh             把产物装配进 fpk 目录树
│   ├── build.sh                       总入口：build.sh server
│   └── tests/
│       ├── server-env-paths-test.sh   补丁的功能测试（在 chroot 里跑）
│       └── cmd-main-test.sh           cmd/main 的离线测试（假进程）
├── proxy/                             Go 模块 crossdesk-fnos-proxy
│   ├── go.mod
│   ├── main.go                        读环境变量、监听 socket、组装路由
│   ├── router.go                      去掉前缀、分发路由
│   ├── router_test.go
│   ├── settings.go                    settings.env 的读写和校验
│   ├── settings_test.go
│   ├── api.go                         /config/api/* 接口
│   ├── api_test.go
│   ├── webcfg.go                      /web/config.js 生成
│   └── webcfg_test.go
├── frontend/server-config/
│   ├── index.html
│   ├── app.js
│   └── style.css
└── crossdesk-server/                  fpk 目录（fnpack 的输入）
    ├── manifest
    ├── crossdesk-server.sc
    ├── ICON.PNG  ICON_256.PNG
    ├── config/privilege  config/resource
    ├── wizard/install  wizard/uninstall
    ├── cmd/main  cmd/common.sh  cmd/install_init  cmd/install_callback
    │   cmd/upgrade_init  cmd/upgrade_callback  cmd/uninstall_init  cmd/uninstall_callback
    │   cmd/config_init  cmd/config_callback
    └── app/                           构建时装配，不进 git（只有 ui/ 进 git）
        ├── ui/config  ui/images/cds1_{64,256}.png
        ├── bin/{x86_64,aarch64}/      crossdesk_server、turnserver、crossdesk-fnos-proxy
        ├── lib/{x86_64,aarch64}/      依赖的 .so
        ├── share/admin-web/           打过补丁的管理后台前端（改成相对路径）
        ├── share/web-client/          Web 控制端（注入了 config.js 引用）
        ├── share/server-config/       自写的配置页
        └── share/generate_certs.sh    上游的自签证书脚本
```

---

### 任务 1：fnos 目录骨架和 .gitignore

**文件：**
- 创建：`fnos/.gitignore`
- 创建：`fnos/README.md`

- [ ] **步骤 1：写 `.gitignore`**

```gitignore
dist/
.build/
crossdesk-server/app/bin/
crossdesk-server/app/lib/
crossdesk-server/app/share/
crossdesk-server/*.fpk
proxy/crossdesk-fnos-proxy
```

- [ ] **步骤 2：写 README 初版**

```markdown
# CrossDesk 飞牛 fpk

本目录只在 `fnos` 分支上，存放把 CrossDesk 打包成飞牛 fnOS 原生 fpk 的全部内容。

| fpk | 说明 | 状态 |
|---|---|---|
| `crossdesk-server` | 信令 + Coturn + Web 控制端 + 配置页（x86_64 / arm64 合一） | 开发中 |
| `crossdesk-desktop` | NAS 虚拟桌面被控端 | 计划中 |

## 构建

    bash fnos/scripts/build-env.sh        # 第一次，或容器重置后
    bash fnos/scripts/build.sh server     # → fnos/dist/fnos/crossdesk-server-<版本>.fpk

## 同步上游

    git fetch upstream
    git checkout main && git merge --ff-only upstream/main && git push github_2008 main
    git checkout fnos && git rebase upstream/mcp     # 上游合回 main 后改为 upstream/main
    git -C fnos/upstream/crossdesk-server fetch && git -C fnos/upstream/crossdesk-server checkout origin/admin-dashboard
    git -C fnos/upstream/crossdesk-web-client fetch && git -C fnos/upstream/crossdesk-web-client checkout origin/main
    bash fnos/scripts/build.sh server     # 补丁打不上会直接报错

设计：`docs/specs/2026-12-01-fnos-fpk-design.md`；计划：`docs/plans/`。
```

- [ ] **步骤 3：提交**

```bash
git add fnos/.gitignore fnos/README.md
git commit -m "[fnos] add packaging skeleton"
```

### 任务 2：公共函数库

**文件：**
- 创建：`fnos/scripts/lib/common.sh`

- [ ] **步骤 1：写 `common.sh`**

```bash
#!/bin/bash
# 构建脚本共用的函数。只被 source，不直接执行。
set -euo pipefail

FNOS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
REPO_DIR="$(cd "${FNOS_DIR}/.." && pwd)"
BUILD_DIR="${FNOS_DIR}/.build"
DIST_DIR="${FNOS_DIR}/dist/fnos"
CHROOT_DIR="${CROSSDESK_FNOS_CHROOT:-${HOME}/.cache/crossdesk-fnos/bookworm-amd64}"
CHROOT_SRC="/src"   # 仓库在 chroot 里的挂载点

log()  { printf '==> %s\n' "$*"; }
die()  { printf '错误：%s\n' "$*" >&2; exit 1; }

# 持久工具不在默认 PATH 里（/usr 易失，见 README）
for d in "${HOME}/.local/go/bin" "${HOME}/.local/bin"; do
  [ -d "$d" ] && case ":${PATH}:" in *":$d:"*) ;; *) PATH="$d:${PATH}" ;; esac
done
export PATH

need() { command -v "$1" >/dev/null 2>&1 || die "缺少命令 $1。$2"; }

# deb 架构名 → fpk 目录名 / GNU 三元组 / Go 架构
fpk_arch()  { case "$1" in amd64) echo x86_64 ;; arm64) echo aarch64 ;; *) die "未知架构 $1" ;; esac; }
gnu_triple(){ case "$1" in amd64) echo x86_64-linux-gnu ;; arm64) echo aarch64-linux-gnu ;; esac; }

# 在 chroot 里执行命令。仓库以只读方式绑到 /src，.build 以读写方式绑到 /build。
chroot_run() {
  [ -x "${CHROOT_DIR}/bin/bash" ] || die "chroot 不存在：${CHROOT_DIR}，先运行 fnos/scripts/build-env.sh"
  mkdir -p "${BUILD_DIR}"
  sudo mkdir -p "${CHROOT_DIR}${CHROOT_SRC}" "${CHROOT_DIR}/build"
  local m
  for m in proc sys dev; do
    mountpoint -q "${CHROOT_DIR}/$m" || sudo mount --rbind "/$m" "${CHROOT_DIR}/$m"
  done
  mountpoint -q "${CHROOT_DIR}${CHROOT_SRC}" || { sudo mount --bind "${REPO_DIR}" "${CHROOT_DIR}${CHROOT_SRC}"; sudo mount -o remount,bind,ro "${CHROOT_DIR}${CHROOT_SRC}"; }
  mountpoint -q "${CHROOT_DIR}/build" || sudo mount --bind "${BUILD_DIR}" "${CHROOT_DIR}/build"
  sudo cp /etc/resolv.conf "${CHROOT_DIR}/etc/resolv.conf"
  sudo chroot "${CHROOT_DIR}" /usr/bin/env -i HOME=/root PATH=/root/.local/bin:/usr/local/bin:/usr/bin:/bin \
    LANG=C.UTF-8 XMAKE_ROOT=y /bin/bash -lc "$*"
}

chroot_umount() {
  local m
  for m in build "${CHROOT_SRC#/}" dev sys proc; do
    mountpoint -q "${CHROOT_DIR}/$m" && sudo umount -R "${CHROOT_DIR}/$m" || true
  done
}

# 收集 ELF 的依赖库（不含 glibc 自己的库），拷到 $2，并把 ELF 的 RPATH 设成 $ORIGIN/../../lib/<arch>
# 用法：bundle_libs <elf> <libdir> <arch>   （在宿主机上执行，读 chroot 里的库）
GLIBC_LIBS_RE='^(ld-linux.*|libc\.so.*|libm\.so.*|libpthread\.so.*|libdl\.so.*|librt\.so.*|libresolv\.so.*|libutil\.so.*|libnsl\.so.*|libanl\.so.*)$'
bundle_libs() {
  local elf="$1" libdir="$2" arch="$3" triple lib path
  triple="$(gnu_triple "$arch")"
  mkdir -p "$libdir"
  for lib in $(readelf -d "$elf" | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p'); do
    [[ "$lib" =~ $GLIBC_LIBS_RE ]] && continue
    [ -e "${libdir}/${lib}" ] && continue
    path=""
    for cand in "${CHROOT_DIR}/usr/lib/${triple}/${lib}" "${CHROOT_DIR}/lib/${triple}/${lib}"; do
      [ -e "$cand" ] && { path="$cand"; break; }
    done
    [ -n "$path" ] || die "$(basename "$elf") 依赖的 ${lib} 在 chroot 里找不到"
    cp -L "$path" "${libdir}/${lib}"
    chmod 0644 "${libdir}/${lib}"
    bundle_libs "${libdir}/${lib}" "$libdir" "$arch"   # 递归处理库自己的依赖
  done
}
```

- [ ] **步骤 2：语法检查**

运行：`bash -n fnos/scripts/lib/common.sh && echo OK`
预期：`OK`

- [ ] **步骤 3：提交**

```bash
git add fnos/scripts/lib/common.sh
git commit -m "[fnos] add build helper library"
```

### 任务 3：构建环境脚本

**文件：**
- 创建：`fnos/scripts/build-env.sh`

- [ ] **步骤 1：写 `build-env.sh`**

```bash
#!/bin/bash
# 创建或更新 Debian 12 构建 chroot（glibc 2.36，与 fnOS 一致），并装好 amd64 原生和 arm64 交叉编译所需的包。
# 可重复执行。
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

if [ ! -x "${CHROOT_DIR}/bin/bash" ]; then
  command -v mmdebstrap >/dev/null || { log "安装 mmdebstrap（装在易失的 /usr，容器重置后需重装）"; sudo apt-get install -y mmdebstrap debian-archive-keyring; }
  log "创建 chroot：${CHROOT_DIR}"
  mkdir -p "$(dirname "${CHROOT_DIR}")"
  sudo mmdebstrap --variant=minbase --include=build-essential bookworm "${CHROOT_DIR}" http://deb.debian.org/debian
fi

log "安装构建依赖（amd64 + arm64 multiarch）"
chroot_run '
set -e
dpkg --print-foreign-architectures | grep -qx arm64 || dpkg --add-architecture arm64
apt-get update -q
apt-get install -y -q --no-install-recommends \
  ca-certificates curl git unzip xz-utils pkg-config cmake ninja-build file patchelf \
  autoconf automake libtool perl python3 \
  libssl-dev libevent-dev libsqlite3-dev \
  crossbuild-essential-arm64 libssl-dev:arm64 libevent-dev:arm64 libsqlite3-dev:arm64
if ! command -v xmake >/dev/null; then
  curl -fsSL https://xmake.io/shget.text | bash -s -- v3.0.5
fi
xmake --version | head -1
'
chroot_umount
log "构建环境就绪"
```

- [ ] **步骤 2：运行并验证**

运行：`bash fnos/scripts/build-env.sh`
预期：最后输出 `xmake v3.0.5...` 和 `==> 构建环境就绪`，没有报错。

运行：`sudo chroot ~/.cache/crossdesk-fnos/bookworm-amd64 sh -c 'ldd --version|head -1; aarch64-linux-gnu-gcc --version|head -1; ls /usr/lib/aarch64-linux-gnu/libevent-2.1.so.7'`
预期：`GLIBC 2.36`、`aarch64-linux-gnu-gcc (Debian 12.2.0...)`，库文件存在。

- [ ] **步骤 3：提交**

```bash
git add fnos/scripts/build-env.sh
git commit -m "[fnos] add bookworm build environment script"
```

### 任务 4：加入上游子模块

**文件：**
- 修改：`.gitmodules`
- 创建：`fnos/upstream/crossdesk-server`、`fnos/upstream/crossdesk-web-client`（子模块）

- [ ] **步骤 1：添加子模块并固定提交**

```bash
git submodule add -b admin-dashboard https://github.com/kunkundi/crossdesk-server.git fnos/upstream/crossdesk-server
git submodule add -b main https://github.com/kunkundi/crossdesk-web-client.git fnos/upstream/crossdesk-web-client
git -C fnos/upstream/crossdesk-server log -1 --format='%h %ad %s' --date=short
git -C fnos/upstream/crossdesk-web-client log -1 --format='%h %ad %s' --date=short
```

预期：服务端是 `479068d 2026-09-07 ...`（或更新的提交），Web 控制端是 2026-12-01 的提交。

- [ ] **步骤 2：防止误推送子模块**

```bash
git -C fnos/upstream/crossdesk-server remote set-url --push origin DISABLE
git -C fnos/upstream/crossdesk-web-client remote set-url --push origin DISABLE
```

- [ ] **步骤 3：提交**

```bash
git add .gitmodules fnos/upstream
git commit -m "[fnos] add crossdesk-server and web-client as read-only submodules"
```

### 任务 5：服务端补丁——路径可通过环境变量覆盖

**文件：**
- 创建：`fnos/patches/crossdesk-server/0001-env-overridable-paths.patch`
- 测试：`fnos/scripts/tests/server-env-paths-test.sh`

上游的 `src/main.cpp:41-44` 把日志、证书和数据库路径写死在 `/var/...` 下。改成先读 `CROSSDESK_LOG_DIR`、`CROSSDESK_CERTS_DIR`、`CROSSDESK_DB_PATH`，没有设置时保持原来的默认值。

- [ ] **步骤 1：写失败的测试**

`fnos/scripts/tests/server-env-paths-test.sh`：

```bash
#!/bin/bash
# 用法：server-env-paths-test.sh <crossdesk_server 可执行文件>
# 在临时目录里运行服务端：证书目录不存在时，它应该报告“我们指定的”目录，并把日志写进“我们指定的”日志目录。
set -u
BIN="$1"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
CROSSDESK_LOG_DIR="$T/logs" CROSSDESK_CERTS_DIR="$T/nocerts" CROSSDESK_DB_PATH="$T/db/x.db" \
  timeout 10 "$BIN" 19099 >"$T/out.txt" 2>&1
rc=$?
fail() { echo "FAIL: $1"; echo '--- stdout/stderr'; cat "$T/out.txt"; echo '--- logs'; cat "$T"/logs/* 2>/dev/null; exit 1; }
[ "$rc" -ne 124 ] || fail "进程没有在证书缺失时退出"
[ -d "$T/logs" ] || fail "没有使用 CROSSDESK_LOG_DIR"
grep -rq "$T/nocerts" "$T/out.txt" "$T/logs" || fail "报错信息里没有 CROSSDESK_CERTS_DIR"
echo PASS
```

- [ ] **步骤 2：在未打补丁的源码上编译并运行，确认失败**

```bash
source fnos/scripts/lib/common.sh
rm -rf fnos/.build/srv-src && cp -a fnos/upstream/crossdesk-server fnos/.build/srv-src && rm -rf fnos/.build/srv-src/.git
chroot_run 'cd /build/srv-src && xmake f -m release -y && xmake build -y crossdesk_server && cp build/linux/x86_64/release/crossdesk_server /build/srv-test-bin'
chroot_run 'bash /src/fnos/scripts/tests/server-env-paths-test.sh /build/srv-test-bin'
chroot_umount
```

预期：`FAIL: 没有使用 CROSSDESK_LOG_DIR`（未打补丁时它会尝试写 `/var/log/crossdesk`）。
注意：xmake 第一次会从网上下载并编译 openssl、sqlite3 等依赖，需要 10–20 分钟。

- [ ] **步骤 3：写补丁**

在 `fnos/.build/srv-src/src/main.cpp` 里把：

```cpp
int main(int argc, char* argv[]) {
  std::string port = "9090";
  std::string log_dir = "/var/log/crossdesk";
  std::string certs_dir = "/var/lib/crossdesk/certs";
  std::string db_path = "/var/lib/crossdesk/db/crossdesk-server.db";
```

改为：

```cpp
static std::string EnvOr(const char* name, const char* fallback) {
  const char* v = std::getenv(name);
  return (v != nullptr && v[0] != '\0') ? std::string(v) : std::string(fallback);
}

int main(int argc, char* argv[]) {
  std::string port = "9090";
  // fnOS 打包：路径可用环境变量覆盖，未设置时保持上游默认值。
  std::string log_dir = EnvOr("CROSSDESK_LOG_DIR", "/var/log/crossdesk");
  std::string certs_dir = EnvOr("CROSSDESK_CERTS_DIR", "/var/lib/crossdesk/certs");
  std::string db_path =
      EnvOr("CROSSDESK_DB_PATH", "/var/lib/crossdesk/db/crossdesk-server.db");
```

并在文件顶部的 `#include <cstdint>` 前加一行 `#include <cstdlib>`。然后生成补丁：

```bash
cd fnos/.build && diff -u ../upstream/crossdesk-server/src/main.cpp srv-src/src/main.cpp \
  | sed -e '1s|^--- .*|--- a/src/main.cpp|' -e '2s|^+++ .*|+++ b/src/main.cpp|' \
  > ../patches/crossdesk-server/0001-env-overridable-paths.patch; cd -
```

如果数据库所在目录不存在，上游会不会自己创建？在 `src/device_db_manager/` 里搜 `create_directories`。没有的话，由 `cmd/main` 预先创建目录（任务 10 已经包含）。

- [ ] **步骤 4：重新编译并运行测试，确认通过**

```bash
chroot_run 'cd /build/srv-src && xmake build -y crossdesk_server && cp build/linux/x86_64/release/crossdesk_server /build/srv-test-bin && bash /src/fnos/scripts/tests/server-env-paths-test.sh /build/srv-test-bin'
chroot_umount
```

预期：`PASS`

- [ ] **步骤 5：提交**

```bash
git add fnos/patches/crossdesk-server/0001-env-overridable-paths.patch fnos/scripts/tests/server-env-paths-test.sh
git commit -m "[fnos] patch crossdesk-server paths to be env-overridable"
```

### 任务 6：编译 crossdesk_server（amd64 + arm64）

**文件：**
- 创建：`fnos/scripts/build-server-bin.sh`

- [ ] **步骤 1：写脚本**

```bash
#!/bin/bash
# 编译 crossdesk_server。用法：build-server-bin.sh <amd64|arm64>
# 输出：fnos/.build/out/<fpk_arch>/bin/crossdesk_server 和 .../lib/*.so
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
ARCH="${1:?用法：build-server-bin.sh <amd64|arm64>}"
FA="$(fpk_arch "$ARCH")"
SRC="${BUILD_DIR}/srv-src-${ARCH}"
OUT="${BUILD_DIR}/out/${FA}"

log "准备 crossdesk-server 源码副本并打补丁（${ARCH}）"
rm -rf "$SRC" && cp -a "${FNOS_DIR}/upstream/crossdesk-server" "$SRC" && rm -rf "$SRC/.git"
for p in "${FNOS_DIR}"/patches/crossdesk-server/*.patch; do
  patch -d "$SRC" -p1 --forward --batch < "$p" || die "补丁打不上：$(basename "$p")（上游可能已改动，需要更新补丁）"
done

if [ "$ARCH" = amd64 ]; then
  XF="-m release -y"
else
  XF="-m release -y -p linux -a arm64 --cross=aarch64-linux-gnu- --toolchain=cross"
fi
chroot_run "cd /build/$(basename "$SRC") && xmake f ${XF} && xmake build -y crossdesk_server"
chroot_umount

BIN="$(find "$SRC/build" -type f -name crossdesk_server -path '*release*' | head -1)"
[ -n "$BIN" ] || die "没找到编译产物"
mkdir -p "$OUT/bin" "$OUT/lib"
install -m 0755 "$BIN" "$OUT/bin/crossdesk_server"
bundle_libs "$OUT/bin/crossdesk_server" "$OUT/lib" "$ARCH"
patchelf --set-rpath '$ORIGIN/../../lib/'"$FA" "$OUT/bin/crossdesk_server"
file "$OUT/bin/crossdesk_server"
log "crossdesk_server（${FA}）完成；附带的库：$(ls "$OUT/lib" | tr '\n' ' ')"
```

注意 RPATH 是 `$ORIGIN/../../lib/<arch>`，因为程序装在 `app/bin/<arch>/`，库装在 `app/lib/<arch>/`。

- [ ] **步骤 2：编译 amd64 并验证**

运行：`bash fnos/scripts/build-server-bin.sh amd64`
预期：`file` 输出含 `x86-64`。之后运行：

```bash
mkdir -p /tmp/cds-verify/bin/x86_64 && cp fnos/.build/out/x86_64/bin/crossdesk_server /tmp/cds-verify/bin/x86_64/ && cp -r fnos/.build/out/x86_64/lib /tmp/cds-verify/
sudo cp -r /tmp/cds-verify ~/.cache/crossdesk-fnos/bookworm-amd64/tmp/ && sudo chroot ~/.cache/crossdesk-fnos/bookworm-amd64 sh -c 'ldd /tmp/cds-verify/bin/x86_64/crossdesk_server | grep -c "not found"'
```

预期：`0`

- [ ] **步骤 3：编译 arm64 并验证**

运行：`bash fnos/scripts/build-server-bin.sh arm64`
预期：`file` 输出含 `ARM aarch64`，`readelf -d fnos/.build/out/aarch64/bin/crossdesk_server | grep RUNPATH` 显示 `$ORIGIN/../../lib/aarch64`。

如果 xmake 的交叉编译参数不对（报找不到编译器），改用 `xmake f -p cross --sdk=/usr --cross=aarch64-linux-gnu- -m release -y` 重试，并把能用的参数写回脚本。

- [ ] **步骤 4：提交**

```bash
git add fnos/scripts/build-server-bin.sh
git commit -m "[fnos] build crossdesk_server for amd64 and arm64"
```

### 任务 7：编译 Coturn

**文件：**
- 创建：`fnos/scripts/build-coturn.sh`

- [ ] **步骤 1：写脚本**

```bash
#!/bin/bash
# 编译 coturn 的 turnserver。用法：build-coturn.sh <amd64|arm64>
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
ARCH="${1:?用法：build-coturn.sh <amd64|arm64>}"
FA="$(fpk_arch "$ARCH")"
COTURN_TAG="${COTURN_TAG:-4.19.2}"
SRC="${BUILD_DIR}/coturn-${ARCH}"
OUT="${BUILD_DIR}/out/${FA}"

[ -d "$SRC/.git" ] || git clone -q --depth 1 -b "$COTURN_TAG" https://github.com/coturn/coturn.git "$SRC"
if [ "$ARCH" = amd64 ]; then
  CM=""
else
  CM="-DCMAKE_SYSTEM_NAME=Linux -DCMAKE_SYSTEM_PROCESSOR=aarch64 -DCMAKE_C_COMPILER=aarch64-linux-gnu-gcc -DCMAKE_CXX_COMPILER=aarch64-linux-gnu-g++ -DCMAKE_FIND_ROOT_PATH=/usr/aarch64-linux-gnu -DPKG_CONFIG_EXECUTABLE=/usr/bin/aarch64-linux-gnu-pkg-config"
fi
chroot_run "set -e; cd /build/$(basename "$SRC") && rm -rf b && cmake -S . -B b -G Ninja -DCMAKE_BUILD_TYPE=Release ${CM} \
  -DCMAKE_DISABLE_FIND_PACKAGE_PostgreSQL=ON -DCMAKE_DISABLE_FIND_PACKAGE_MySQL=ON -DCMAKE_DISABLE_FIND_PACKAGE_hiredis=ON \
  -DCMAKE_DISABLE_FIND_PACKAGE_MongoDB=ON -DCMAKE_DISABLE_FIND_PACKAGE_Prometheus=ON && cmake --build b --target turnserver"
chroot_umount

mkdir -p "$OUT/bin" "$OUT/lib"
install -m 0755 "$(find "$SRC/b" -type f -name turnserver | head -1)" "$OUT/bin/turnserver"
bundle_libs "$OUT/bin/turnserver" "$OUT/lib" "$ARCH"
patchelf --set-rpath '$ORIGIN/../../lib/'"$FA" "$OUT/bin/turnserver"
file "$OUT/bin/turnserver"
log "turnserver（${FA}）完成"
```

- [ ] **步骤 2：编译两个架构**

运行：`bash fnos/scripts/build-coturn.sh amd64 && bash fnos/scripts/build-coturn.sh arm64`
预期：两个 `file` 输出分别含 `x86-64` 和 `ARM aarch64`。

运行（amd64 冒烟测试）：

```bash
sudo rm -rf ~/.cache/crossdesk-fnos/bookworm-amd64/tmp/cds && sudo cp -r fnos/.build/out ~/.cache/crossdesk-fnos/bookworm-amd64/tmp/cds
sudo chroot ~/.cache/crossdesk-fnos/bookworm-amd64 /tmp/cds/x86_64/bin/turnserver --version
```

预期：输出 `Coturn-4.19.2 ...`

如果 4.19.2 用 cmake 构建失败，改用 `./configure && make`（coturn 两种方式都支持），并相应修改脚本。

- [ ] **步骤 3：提交**

```bash
git add fnos/scripts/build-coturn.sh
git commit -m "[fnos] build coturn turnserver for amd64 and arm64"
```

### 任务 8：Go 代理——settings.env 读写和校验

**文件：**
- 创建：`fnos/proxy/go.mod`
- 创建：`fnos/proxy/settings.go`
- 测试：`fnos/proxy/settings_test.go`

settings.env 的格式：每行 `KEY=VALUE`，值不加引号，只允许下面列出的键。这个文件同时被 bash `source` 读取，所以写入时要拒绝换行、引号、`$` 和反引号。

| 键 | 默认值 | 校验 |
|---|---|---|
| `CD_PUBLIC_HOST` | 空 | 主机名或 IP，`^[A-Za-z0-9.:-]{1,253}$` |
| `CD_INTERNAL_IP` | 安装时探测 | IPv4 |
| `CD_SIGNAL_PORT` | `9099` | 1–65535 |
| `CD_TURN_PORT` | `3478` | 1–65535 |
| `CD_MIN_PORT` | `50000` | 1024–65535，且小于 `CD_MAX_PORT` |
| `CD_MAX_PORT` | `60000` | 1024–65535 |
| `CD_CERT_SOURCE` | `selfsigned` | `selfsigned` 或 `fnos` |
| `CD_FNOS_CERT` | 空 | `^[A-Za-z0-9._*-]{0,253}$` |
| `CD_ADMIN_USER` | 空 | `^[A-Za-z0-9_.-]{0,64}$` |
| `CD_ADMIN_PASS` | 空 | 可打印 ASCII，不含 `"'$\`` 和空格，0–128 位 |
| `COTURN_AUTH_SECRET`、`COTURN_STATELESS_NONCE_SECRET` | 安装时生成 | 只能由 `cmd` 脚本写入；接口既不返回也不接受 |

- [ ] **步骤 1：写失败的测试**

`fnos/proxy/go.mod`：

```
module crossdesk-fnos-proxy

go 1.22
```

`fnos/proxy/settings_test.go`：

```go
package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestParseSettingsIgnoresCommentsAndBlankLines(t *testing.T) {
	p := filepath.Join(t.TempDir(), "settings.env")
	os.WriteFile(p, []byte("# c\n\nCD_SIGNAL_PORT=9099\nCD_PUBLIC_HOST=nas.example.com\n"), 0o600)
	m, err := ParseSettings(p)
	if err != nil {
		t.Fatal(err)
	}
	if m["CD_SIGNAL_PORT"] != "9099" || m["CD_PUBLIC_HOST"] != "nas.example.com" {
		t.Fatalf("got %v", m)
	}
}

func TestValidateRejectsBadValues(t *testing.T) {
	cases := map[string]string{
		"CD_SIGNAL_PORT": "70000",
		"CD_PUBLIC_HOST": "a b",
		"CD_ADMIN_PASS":  "x$(reboot)",
		"CD_CERT_SOURCE": "letsencrypt",
		"CD_INTERNAL_IP": "999.1.1.1",
	}
	for k, v := range cases {
		if err := ValidateUpdate(map[string]string{k: v}, DefaultSettings()); err == nil {
			t.Errorf("%s=%q 应被拒绝", k, v)
		}
	}
}

func TestValidateRejectsSecretKeys(t *testing.T) {
	if err := ValidateUpdate(map[string]string{"COTURN_AUTH_SECRET": "x"}, DefaultSettings()); err == nil {
		t.Fatal("接口不能修改密钥")
	}
}

func TestValidatePortRangeOrder(t *testing.T) {
	cur := DefaultSettings()
	if err := ValidateUpdate(map[string]string{"CD_MIN_PORT": "60001"}, cur); err == nil {
		t.Fatal("MIN 大于 MAX 应被拒绝")
	}
}

func TestWriteSettingsKeepsSecretsAndIsAtomic(t *testing.T) {
	p := filepath.Join(t.TempDir(), "settings.env")
	os.WriteFile(p, []byte("COTURN_AUTH_SECRET=abc\nCD_SIGNAL_PORT=9099\n"), 0o600)
	cur, _ := ParseSettings(p)
	if err := WriteSettings(p, cur, map[string]string{"CD_SIGNAL_PORT": "9100"}); err != nil {
		t.Fatal(err)
	}
	b, _ := os.ReadFile(p)
	s := string(b)
	if !strings.Contains(s, "COTURN_AUTH_SECRET=abc\n") || !strings.Contains(s, "CD_SIGNAL_PORT=9100\n") {
		t.Fatalf("内容不对：%s", s)
	}
	if fi, _ := os.Stat(p); fi.Mode().Perm() != 0o600 {
		t.Fatalf("权限应为 600，实际 %v", fi.Mode().Perm())
	}
}

func TestPublicViewHidesSecretsAndPassword(t *testing.T) {
	v := PublicView(map[string]string{"COTURN_AUTH_SECRET": "s", "CD_ADMIN_PASS": "p", "CD_ADMIN_USER": "u"})
	if _, ok := v["COTURN_AUTH_SECRET"]; ok {
		t.Fatal("不能返回密钥")
	}
	if v["CD_ADMIN_PASS"] != "" || v["CD_ADMIN_PASS_SET"] != "true" {
		t.Fatalf("密码只能返回是否已设置：%v", v)
	}
}
```

- [ ] **步骤 2：运行确认失败**

运行：`cd fnos/proxy && go test ./...`
预期：编译失败，提示 `undefined: ParseSettings` 等。

- [ ] **步骤 3：实现 `settings.go`**

```go
package main

import (
	"bufio"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
)

var secretKeys = map[string]bool{"COTURN_AUTH_SECRET": true, "COTURN_STATELESS_NONCE_SECRET": true}

var (
	reHost  = regexp.MustCompile(`^[A-Za-z0-9.:-]{1,253}$`)
	reCert  = regexp.MustCompile(`^[A-Za-z0-9._*-]{0,253}$`)
	reUser  = regexp.MustCompile(`^[A-Za-z0-9_.-]{0,64}$`)
	rePass  = regexp.MustCompile(`^[!#%&()*+,\-./0-9:;<=>?@A-Z\[\]^_a-z{|}~]{0,128}$`)
)

func DefaultSettings() map[string]string {
	return map[string]string{
		"CD_PUBLIC_HOST": "", "CD_INTERNAL_IP": "", "CD_SIGNAL_PORT": "9099", "CD_TURN_PORT": "3478",
		"CD_MIN_PORT": "50000", "CD_MAX_PORT": "60000", "CD_CERT_SOURCE": "selfsigned", "CD_FNOS_CERT": "",
		"CD_ADMIN_USER": "", "CD_ADMIN_PASS": "",
	}
}

func ParseSettings(path string) (map[string]string, error) {
	m := DefaultSettings()
	f, err := os.Open(path)
	if err != nil {
		if os.IsNotExist(err) {
			return m, nil
		}
		return nil, err
	}
	defer f.Close()
	sc := bufio.NewScanner(f)
	for sc.Scan() {
		line := strings.TrimSpace(sc.Text())
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		k, v, ok := strings.Cut(line, "=")
		if ok {
			m[strings.TrimSpace(k)] = strings.TrimSpace(v)
		}
	}
	return m, sc.Err()
}

func port(v string, min int) error {
	n, err := strconv.Atoi(v)
	if err != nil || n < min || n > 65535 || strconv.Itoa(n) != v {
		return fmt.Errorf("端口必须是 %d–65535 的整数", min)
	}
	return nil
}

func validateOne(k, v string) error {
	switch k {
	case "CD_PUBLIC_HOST":
		if v != "" && !reHost.MatchString(v) {
			return fmt.Errorf("公网地址格式不对")
		}
	case "CD_INTERNAL_IP":
		if ip := net.ParseIP(v); v != "" && (ip == nil || ip.To4() == nil) {
			return fmt.Errorf("对内 IP 必须是 IPv4")
		}
	case "CD_SIGNAL_PORT", "CD_TURN_PORT":
		return port(v, 1)
	case "CD_MIN_PORT", "CD_MAX_PORT":
		return port(v, 1024)
	case "CD_CERT_SOURCE":
		if v != "selfsigned" && v != "fnos" {
			return fmt.Errorf("证书来源只能是 selfsigned 或 fnos")
		}
	case "CD_FNOS_CERT":
		if !reCert.MatchString(v) {
			return fmt.Errorf("证书名格式不对")
		}
	case "CD_ADMIN_USER":
		if !reUser.MatchString(v) {
			return fmt.Errorf("用户名只能用字母、数字和 _.-")
		}
	case "CD_ADMIN_PASS":
		if !rePass.MatchString(v) {
			return fmt.Errorf("密码不能含空格、引号、$ 和反引号，最长 128 位")
		}
	default:
		return fmt.Errorf("不允许修改 %s", k)
	}
	return nil
}

// ValidateUpdate 校验一次修改（只含要改的键），cur 是当前全部配置。
func ValidateUpdate(upd, cur map[string]string) error {
	for k, v := range upd {
		if secretKeys[k] {
			return fmt.Errorf("不允许修改 %s", k)
		}
		if err := validateOne(k, v); err != nil {
			return fmt.Errorf("%s：%w", k, err)
		}
	}
	merged := map[string]string{}
	for k, v := range cur {
		merged[k] = v
	}
	for k, v := range upd {
		merged[k] = v
	}
	lo, _ := strconv.Atoi(merged["CD_MIN_PORT"])
	hi, _ := strconv.Atoi(merged["CD_MAX_PORT"])
	if lo >= hi {
		return fmt.Errorf("媒体端口范围的起点必须小于终点")
	}
	if (merged["CD_ADMIN_USER"] == "") != (merged["CD_ADMIN_PASS"] == "") {
		return fmt.Errorf("管理后台的用户名和密码要么都填，要么都不填")
	}
	return nil
}

// WriteSettings 把 cur 和 upd 合并后原子写入（先写临时文件再改名），权限 600。
func WriteSettings(path string, cur, upd map[string]string) error {
	merged := map[string]string{}
	for k, v := range cur {
		merged[k] = v
	}
	for k, v := range upd {
		merged[k] = v
	}
	keys := make([]string, 0, len(merged))
	for k := range merged {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	var b strings.Builder
	b.WriteString("# 由 crossdesk-server 配置页维护，请勿手动加引号\n")
	for _, k := range keys {
		if strings.ContainsAny(merged[k], "\n\r\"'`$") {
			return fmt.Errorf("%s 含非法字符", k)
		}
		fmt.Fprintf(&b, "%s=%s\n", k, merged[k])
	}
	tmp, err := os.CreateTemp(filepath.Dir(path), ".settings-*")
	if err != nil {
		return err
	}
	defer os.Remove(tmp.Name())
	if _, err := tmp.WriteString(b.String()); err != nil {
		tmp.Close()
		return err
	}
	if err := tmp.Chmod(0o600); err != nil {
		tmp.Close()
		return err
	}
	if err := tmp.Close(); err != nil {
		return err
	}
	return os.Rename(tmp.Name(), path)
}

// PublicView 返回可以给页面看的配置：去掉密钥，密码只返回是否已设置。
func PublicView(m map[string]string) map[string]string {
	out := map[string]string{}
	for k, v := range m {
		if secretKeys[k] {
			continue
		}
		out[k] = v
	}
	out["CD_ADMIN_PASS_SET"] = strconv.FormatBool(m["CD_ADMIN_PASS"] != "")
	out["CD_ADMIN_PASS"] = ""
	return out
}
```

- [ ] **步骤 4：运行确认通过**

运行：`cd fnos/proxy && go test ./... -run 'Settings|Validate|PublicView' -v`
预期：6 个测试全部 `PASS`。

- [ ] **步骤 5：提交**

```bash
git add fnos/proxy/go.mod fnos/proxy/settings.go fnos/proxy/settings_test.go
git commit -m "[fnos] proxy: settings.env parsing and validation"
```

### 任务 9：Go 代理——路由、config.js、配置接口、管理后台反代

**文件：**
- 创建：`fnos/proxy/webcfg.go`、`fnos/proxy/webcfg_test.go`
- 创建：`fnos/proxy/api.go`、`fnos/proxy/api_test.go`
- 创建：`fnos/proxy/router.go`、`fnos/proxy/router_test.go`
- 创建：`fnos/proxy/main.go`

**路由**（以下都是去掉 `GATEWAY_PREFIX` 之后的路径）：

| 路径 | 处理 |
|---|---|
| `/` | 302 跳到 `<前缀>/config/` |
| `/config/api/info` GET | 返回 `{settings: PublicView, isAdmin, status, clientHint, certs, logTail}` |
| `/config/api/settings` POST | 只限管理员：校验、写入，然后执行 `CTL_CMD restart` |
| `/config/api/action` POST `{action: start|stop|restart}` | 只限管理员 |
| `/config/api/rootca` GET | 下载自签根证书 `certs/api.crossdesk.cn_root.crt`（不存在时返回 404） |
| `/config/*` | 静态文件，目录为 `CONFIG_HTML_DIR` |
| `/web/config.js` | 由 webcfg 生成 |
| `/web/*` | 静态文件，目录为 `WEB_DIR` |
| `/admin`、`/admin/*`、`/api/admin/*` | 反代到 `https://127.0.0.1:<CD_SIGNAL_PORT>`，不校验证书；302 跳转地址加上前缀 |

- [ ] **步骤 1：写 webcfg 的失败测试**

`fnos/proxy/webcfg_test.go`：

```go
package main

import (
	"strings"
	"testing"
)

func TestWebConfigJS(t *testing.T) {
	js := WebConfigJS(map[string]string{"CD_PUBLIC_HOST": "nas.example.com", "CD_SIGNAL_PORT": "9099", "CD_TURN_PORT": "3478"})
	for _, want := range []string{
		`window.CROSSDESK_CONFIG`,
		`"signalingUrl":"wss://nas.example.com:9099"`,
		`"urls":["stun:nas.example.com:3478"]`,
	} {
		if !strings.Contains(js, want) {
			t.Fatalf("缺少 %s：\n%s", want, js)
		}
	}
}

func TestWebConfigJSBracketsIPv6(t *testing.T) {
	js := WebConfigJS(map[string]string{"CD_PUBLIC_HOST": "2001:db8::1", "CD_SIGNAL_PORT": "9099", "CD_TURN_PORT": "3478"})
	if !strings.Contains(js, `wss://[2001:db8::1]:9099`) {
		t.Fatal(js)
	}
}

func TestWebConfigJSEmptyHostKeepsUpstreamDefault(t *testing.T) {
	if js := WebConfigJS(map[string]string{"CD_PUBLIC_HOST": ""}); !strings.Contains(js, "未设置公网地址") || strings.Contains(js, "CROSSDESK_CONFIG =") {
		t.Fatal(js)
	}
}
```

- [ ] **步骤 2：运行确认失败**

运行：`cd fnos/proxy && go test ./... -run WebConfig`
预期：`undefined: WebConfigJS`

- [ ] **步骤 3：实现 `webcfg.go`**

```go
package main

import (
	"encoding/json"
	"net"
	"strings"
)

func hostPort(host, port string) string {
	if strings.Contains(host, ":") && net.ParseIP(host) != nil {
		host = "[" + host + "]"
	}
	return host + ":" + port
}

// WebConfigJS 生成 Web 控制端在 web_client.js 之前加载的配置脚本。
func WebConfigJS(s map[string]string) string {
	host := s["CD_PUBLIC_HOST"]
	if host == "" {
		return "// 未设置公网地址：Web 控制端使用上游默认服务器。请在配置页填写公网地址。\n"
	}
	cfg := map[string]any{
		"signalingUrl": "wss://" + hostPort(host, s["CD_SIGNAL_PORT"]),
		"iceServers":   []map[string]any{{"urls": []string{"stun:" + hostPort(host, s["CD_TURN_PORT"])}}},
	}
	b, _ := json.Marshal(cfg)
	return "window.CROSSDESK_CONFIG = Object.assign({}, window.CROSSDESK_CONFIG || {}, " + string(b) + ");\n"
}
```

- [ ] **步骤 4：运行确认通过**

运行：`cd fnos/proxy && go test ./... -run WebConfig -v`
预期：3 个测试 `PASS`。

- [ ] **步骤 5：写 api 和 router 的失败测试**

`fnos/proxy/api_test.go`：

```go
package main

import (
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

type fakeCtl struct{ calls []string }

func (f *fakeCtl) Run(action string) error { f.calls = append(f.calls, action); return nil }
func (f *fakeCtl) Status() map[string]string {
	return map[string]string{"crossdesk_server": "running"}
}

func newTestAPI(t *testing.T) (*API, *fakeCtl, string) {
	dir := t.TempDir()
	settings := filepath.Join(dir, "settings.env")
	os.WriteFile(settings, []byte("COTURN_AUTH_SECRET=s\nCD_PUBLIC_HOST=nas.example.com\n"), 0o600)
	ctl := &fakeCtl{}
	return &API{SettingsFile: settings, CertDir: filepath.Join(dir, "certs"), LogFile: filepath.Join(dir, "app.log"), Ctl: ctl}, ctl, settings
}

func TestInfoForNonAdminHidesSecrets(t *testing.T) {
	api, _, _ := newTestAPI(t)
	rr := httptest.NewRecorder()
	api.ServeHTTP(rr, httptest.NewRequest("GET", "/config/api/info", nil))
	body := rr.Body.String()
	if rr.Code != 200 || strings.Contains(body, "COTURN_AUTH_SECRET") || !strings.Contains(body, `"isAdmin":false`) {
		t.Fatalf("%d %s", rr.Code, body)
	}
}

func TestSettingsPostRequiresAdmin(t *testing.T) {
	api, ctl, _ := newTestAPI(t)
	rr := httptest.NewRecorder()
	api.ServeHTTP(rr, httptest.NewRequest("POST", "/config/api/settings", strings.NewReader(`{"CD_SIGNAL_PORT":"9100"}`)))
	if rr.Code != http.StatusForbidden || len(ctl.calls) != 0 {
		t.Fatalf("非管理员应 403，实际 %d", rr.Code)
	}
}

func TestSettingsPostAsAdminWritesAndRestarts(t *testing.T) {
	api, ctl, settings := newTestAPI(t)
	req := httptest.NewRequest("POST", "/config/api/settings", strings.NewReader(`{"CD_SIGNAL_PORT":"9100"}`))
	req.Header.Set("X-Trim-Isadmin", "true")
	rr := httptest.NewRecorder()
	api.ServeHTTP(rr, req)
	b, _ := os.ReadFile(settings)
	if rr.Code != 200 || !strings.Contains(string(b), "CD_SIGNAL_PORT=9100") || len(ctl.calls) != 1 || ctl.calls[0] != "restart" {
		t.Fatalf("%d %s %v", rr.Code, b, ctl.calls)
	}
}

func TestSettingsPostRejectsInvalid(t *testing.T) {
	api, ctl, _ := newTestAPI(t)
	req := httptest.NewRequest("POST", "/config/api/settings", strings.NewReader(`{"CD_SIGNAL_PORT":"abc"}`))
	req.Header.Set("X-Trim-Isadmin", "true")
	rr := httptest.NewRecorder()
	api.ServeHTTP(rr, req)
	if rr.Code != http.StatusBadRequest || len(ctl.calls) != 0 {
		t.Fatalf("应 400，实际 %d", rr.Code)
	}
}

func TestActionWhitelist(t *testing.T) {
	api, ctl, _ := newTestAPI(t)
	req := httptest.NewRequest("POST", "/config/api/action", strings.NewReader(`{"action":"rm -rf"}`))
	req.Header.Set("X-Trim-Isadmin", "true")
	rr := httptest.NewRecorder()
	api.ServeHTTP(rr, req)
	if rr.Code != http.StatusBadRequest || len(ctl.calls) != 0 {
		t.Fatalf("应 400，实际 %d", rr.Code)
	}
}
```

`fnos/proxy/router_test.go`：

```go
package main

import (
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func newTestRouter(t *testing.T, adminUpstream string) *Router {
	api, _, _ := newTestAPI(t)
	web := t.TempDir()
	os.WriteFile(filepath.Join(web, "index.html"), []byte("WEB"), 0o644)
	cfg := t.TempDir()
	os.WriteFile(filepath.Join(cfg, "index.html"), []byte("CFG"), 0o644)
	return &Router{Prefix: "/app/crossdesk-server", API: api, ConfigDir: cfg, WebDir: web, AdminUpstream: adminUpstream}
}

func get(h http.Handler, path string) *httptest.ResponseRecorder {
	rr := httptest.NewRecorder()
	h.ServeHTTP(rr, httptest.NewRequest("GET", path, nil))
	return rr
}

func TestRootRedirectsToConfig(t *testing.T) {
	rr := get(newTestRouter(t, ""), "/app/crossdesk-server/")
	if rr.Code != http.StatusFound || rr.Header().Get("Location") != "/app/crossdesk-server/config/" {
		t.Fatalf("%d %s", rr.Code, rr.Header().Get("Location"))
	}
}

func TestStaticAndConfigJS(t *testing.T) {
	r := newTestRouter(t, "")
	if b := get(r, "/app/crossdesk-server/config/").Body.String(); b != "CFG" {
		t.Fatal(b)
	}
	if b := get(r, "/app/crossdesk-server/web/").Body.String(); b != "WEB" {
		t.Fatal(b)
	}
	rr := get(r, "/app/crossdesk-server/web/config.js")
	if !strings.Contains(rr.Body.String(), "wss://nas.example.com:9099") || !strings.HasPrefix(rr.Header().Get("Content-Type"), "application/javascript") {
		t.Fatalf("%s %s", rr.Header().Get("Content-Type"), rr.Body.String())
	}
}

func TestAdminProxyStripsPrefixAndRewritesRedirect(t *testing.T) {
	up := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/admin" {
			http.Redirect(w, r, "/admin/", http.StatusFound)
			return
		}
		w.Write([]byte("UP:" + r.URL.Path))
	}))
	defer up.Close()
	r := newTestRouter(t, up.URL)
	if b := get(r, "/app/crossdesk-server/api/admin/stats").Body.String(); b != "UP:/api/admin/stats" {
		t.Fatal(b)
	}
	if loc := get(r, "/app/crossdesk-server/admin").Header().Get("Location"); loc != "/app/crossdesk-server/admin/" {
		t.Fatal(loc)
	}
}

func TestPathTraversalBlocked(t *testing.T) {
	if rr := get(newTestRouter(t, ""), "/app/crossdesk-server/web/../../etc/passwd"); rr.Code == 200 && strings.Contains(rr.Body.String(), "root:") {
		t.Fatal("目录穿越")
	}
}
```

- [ ] **步骤 6：运行确认失败**

运行：`cd fnos/proxy && go test ./...`
预期：`undefined: API`、`undefined: Router`

- [ ] **步骤 7：实现 `api.go`**

```go
package main

import (
	"bufio"
	"encoding/json"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
)

// Controller 抽象 cmd/main 的调用，便于测试。
type Controller interface {
	Run(action string) error         // start | stop | restart
	Status() map[string]string       // 进程名 → running | stopped | failed:<退出码>
}

// ShellCtl 调用 cmd/main，读取 run/<名字>.state。
type ShellCtl struct{ CtlCmd, RunDir string }

func (s ShellCtl) Run(action string) error {
	cmd := exec.Command(s.CtlCmd, action)
	cmd.Env = os.Environ()
	return cmd.Run()
}

func (s ShellCtl) Status() map[string]string {
	out := map[string]string{}
	for _, n := range []string{"crossdesk_server", "turnserver"} {
		b, err := os.ReadFile(filepath.Join(s.RunDir, n+".state"))
		if err != nil {
			out[n] = "stopped"
			continue
		}
		out[n] = strings.TrimSpace(string(b))
	}
	return out
}

type API struct {
	SettingsFile string
	CertDir      string
	LogFile      string
	FnosCertDirs []string // 飞牛证书目录（任务 13 在 NAS 上核实后填写）
	Ctl          Controller
}

func isAdmin(r *http.Request) bool { return r.Header.Get("X-Trim-Isadmin") == "true" }

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(code)
	json.NewEncoder(w).Encode(v)
}

func tail(path string, n int) []string {
	f, err := os.Open(path)
	if err != nil {
		return nil
	}
	defer f.Close()
	var lines []string
	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 64*1024), 1024*1024)
	for sc.Scan() {
		lines = append(lines, sc.Text())
		if len(lines) > n {
			lines = lines[1:]
		}
	}
	return lines
}

func (a *API) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	switch {
	case r.URL.Path == "/config/api/info" && r.Method == http.MethodGet:
		a.info(w, r)
	case r.URL.Path == "/config/api/settings" && r.Method == http.MethodPost:
		a.settings(w, r)
	case r.URL.Path == "/config/api/action" && r.Method == http.MethodPost:
		a.action(w, r)
	case r.URL.Path == "/config/api/rootca" && r.Method == http.MethodGet:
		w.Header().Set("Content-Disposition", `attachment; filename="crossdesk-root-ca.crt"`)
		http.ServeFile(w, r, filepath.Join(a.CertDir, "api.crossdesk.cn_root.crt"))
	default:
		writeJSON(w, http.StatusNotFound, map[string]string{"error": "not found"})
	}
}

func (a *API) info(w http.ResponseWriter, r *http.Request) {
	s, err := ParseSettings(a.SettingsFile)
	if err != nil {
		writeJSON(w, 500, map[string]string{"error": err.Error()})
		return
	}
	writeJSON(w, 200, map[string]any{
		"settings":  PublicView(s),
		"isAdmin":   isAdmin(r),
		"status":    a.Ctl.Status(),
		"certs":     ListFnosCerts(a.FnosCertDirs),
		"clientHint": map[string]string{"host": s["CD_PUBLIC_HOST"], "port": s["CD_SIGNAL_PORT"]},
		"logTail":   tail(a.LogFile, 200),
	})
}

func (a *API) settings(w http.ResponseWriter, r *http.Request) {
	if !isAdmin(r) {
		writeJSON(w, 403, map[string]string{"error": "需要飞牛管理员"})
		return
	}
	var upd map[string]string
	if err := json.NewDecoder(io.LimitReader(r.Body, 64*1024)).Decode(&upd); err != nil {
		writeJSON(w, 400, map[string]string{"error": "请求格式不对"})
		return
	}
	cur, err := ParseSettings(a.SettingsFile)
	if err == nil {
		err = ValidateUpdate(upd, cur)
	}
	if err != nil {
		writeJSON(w, 400, map[string]string{"error": err.Error()})
		return
	}
	if err := WriteSettings(a.SettingsFile, cur, upd); err != nil {
		writeJSON(w, 500, map[string]string{"error": err.Error()})
		return
	}
	if err := a.Ctl.Run("restart"); err != nil {
		writeJSON(w, 500, map[string]string{"error": "已保存，但重启失败：" + err.Error()})
		return
	}
	writeJSON(w, 200, map[string]string{"ok": "已保存并重启"})
}

func (a *API) action(w http.ResponseWriter, r *http.Request) {
	if !isAdmin(r) {
		writeJSON(w, 403, map[string]string{"error": "需要飞牛管理员"})
		return
	}
	var req struct{ Action string }
	json.NewDecoder(io.LimitReader(r.Body, 4096)).Decode(&req)
	switch req.Action {
	case "start", "stop", "restart":
	default:
		writeJSON(w, 400, map[string]string{"error": "不支持的操作"})
		return
	}
	if err := a.Ctl.Run(req.Action); err != nil {
		writeJSON(w, 500, map[string]string{"error": err.Error()})
		return
	}
	writeJSON(w, 200, map[string]string{"ok": req.Action})
}

// ListFnosCerts 列出飞牛证书目录下的子目录名（每个子目录是一张证书）。目录不存在时返回空。
func ListFnosCerts(dirs []string) []string {
	var out []string
	for _, d := range dirs {
		ents, err := os.ReadDir(d)
		if err != nil {
			continue
		}
		for _, e := range ents {
			if e.IsDir() {
				out = append(out, e.Name())
			}
		}
	}
	return out
}
```

- [ ] **步骤 8：实现 `router.go`**

```go
package main

import (
	"crypto/tls"
	"net/http"
	"net/http/httputil"
	"net/url"
	"strings"
)

type Router struct {
	Prefix        string
	API           *API
	ConfigDir     string
	WebDir        string
	AdminUpstream string // 例如 https://127.0.0.1:9099；为空时管理后台返回 503
}

func (rt *Router) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	p := strings.TrimPrefix(r.URL.Path, rt.Prefix)
	if p == "" {
		p = "/"
	}
	switch {
	case p == "/":
		http.Redirect(w, r, rt.Prefix+"/config/", http.StatusFound)
	case strings.HasPrefix(p, "/config/api/"):
		c := r.Clone(r.Context())
		c.URL.Path = p
		rt.API.ServeHTTP(w, c)
	case p == "/web/config.js":
		s, _ := ParseSettings(rt.API.SettingsFile)
		w.Header().Set("Content-Type", "application/javascript; charset=utf-8")
		w.Header().Set("Cache-Control", "no-store")
		w.Write([]byte(WebConfigJS(s)))
	case strings.HasPrefix(p, "/config/"):
		http.StripPrefix(rt.Prefix+"/config", http.FileServer(http.Dir(rt.ConfigDir))).ServeHTTP(w, r)
	case strings.HasPrefix(p, "/web/"):
		http.StripPrefix(rt.Prefix+"/web", http.FileServer(http.Dir(rt.WebDir))).ServeHTTP(w, r)
	case p == "/admin" || strings.HasPrefix(p, "/admin/") || strings.HasPrefix(p, "/api/admin/"):
		rt.admin(w, r, p)
	default:
		http.NotFound(w, r)
	}
}

func (rt *Router) admin(w http.ResponseWriter, r *http.Request, p string) {
	if rt.AdminUpstream == "" {
		http.Error(w, "管理后台未启用", http.StatusServiceUnavailable)
		return
	}
	target, _ := url.Parse(rt.AdminUpstream)
	rp := httputil.NewSingleHostReverseProxy(target)
	// 回环连接，上游证书的主机名是公网域名，不做校验
	rp.Transport = &http.Transport{TLSClientConfig: &tls.Config{InsecureSkipVerify: true}}
	orig := rp.Director
	rp.Director = func(req *http.Request) {
		orig(req)
		req.URL.Path = p
		req.URL.RawPath = ""
		req.Host = target.Host
	}
	rp.ModifyResponse = func(resp *http.Response) error {
		if loc := resp.Header.Get("Location"); strings.HasPrefix(loc, "/") && !strings.HasPrefix(loc, "//") {
			resp.Header.Set("Location", rt.Prefix+loc)
		}
		return nil
	}
	rp.ServeHTTP(w, r)
}
```

- [ ] **步骤 9：实现 `main.go`**

```go
// crossdesk-fnos-proxy：飞牛网关和 crossdesk-server fpk 之间的代理。
// 环境变量：GATEWAY_SOCKET GATEWAY_PREFIX SETTINGS_FILE CONFIG_HTML_DIR WEB_DIR CERT_DIR LOG_FILE CTL_CMD RUN_DIR FNOS_CERT_DIRS（冒号分隔）
package main

import (
	"log"
	"net"
	"net/http"
	"os"
	"strings"
)

func mustEnv(k string) string {
	v := os.Getenv(k)
	if v == "" {
		log.Fatalf("缺少环境变量 %s", k)
	}
	return v
}

func main() {
	sock := mustEnv("GATEWAY_SOCKET")
	api := &API{
		SettingsFile: mustEnv("SETTINGS_FILE"),
		CertDir:      mustEnv("CERT_DIR"),
		LogFile:      mustEnv("LOG_FILE"),
		Ctl:          ShellCtl{CtlCmd: mustEnv("CTL_CMD"), RunDir: mustEnv("RUN_DIR")},
	}
	if d := os.Getenv("FNOS_CERT_DIRS"); d != "" {
		api.FnosCertDirs = strings.Split(d, ":")
	}
	rt := &Router{Prefix: mustEnv("GATEWAY_PREFIX"), API: api, ConfigDir: mustEnv("CONFIG_HTML_DIR"), WebDir: mustEnv("WEB_DIR")}
	s, _ := ParseSettings(api.SettingsFile)
	if s["CD_ADMIN_USER"] != "" {
		rt.AdminUpstream = "https://127.0.0.1:" + s["CD_SIGNAL_PORT"]
	}
	os.Remove(sock)
	ln, err := net.Listen("unix", sock)
	if err != nil {
		log.Fatalf("监听 %s 失败：%v", sock, err)
	}
	os.Chmod(sock, 0o666) // 飞牛网关可能以其他用户身份连接
	log.Printf("crossdesk-fnos-proxy 监听 %s，前缀 %s", sock, rt.Prefix)
	log.Fatal(http.Serve(ln, rt))
}
```

注意：管理后台的上游地址只在启动时读一次。改设置后 `cmd/main restart` 会连代理一起重启，所以没问题。

- [ ] **步骤 10：运行全部测试**

运行：`cd fnos/proxy && go vet ./... && go test ./... -v`
预期：全部 `PASS`，`go vet` 没有输出。

- [ ] **步骤 11：提交**

```bash
git add fnos/proxy
git commit -m "[fnos] proxy: routing, config API, web config.js, admin reverse proxy"
```

### 任务 10：fpk 骨架和生命周期脚本

**文件：**
- 创建：`fnos/crossdesk-server/manifest`、`crossdesk-server.sc`、`config/privilege`、`config/resource`、`wizard/install`、`wizard/uninstall`、`app/ui/config`
- 创建：`fnos/crossdesk-server/cmd/common.sh`、`cmd/main`、`cmd/install_callback`、`cmd/upgrade_callback`、`cmd/uninstall_callback`，以及空的 `cmd/install_init`、`cmd/upgrade_init`、`cmd/uninstall_init`、`cmd/config_init`、`cmd/config_callback`
- 测试：`fnos/scripts/tests/cmd-main-test.sh`

- [ ] **步骤 1：写静态文件**

`manifest`：

```
appname=crossdesk-server
version=1.7.8-cob.1
display_name=CrossDesk 服务器
desc=在飞牛上自建 CrossDesk 远程桌面服务：信令、STUN/TURN 中继、浏览器远程控制，带配置页和管理后台。
source=thirdparty
maintainer=Cob
micro_app=true
platform=all
install_type=root
os_min_version=1.1.3100
desktop_uidir=ui
desktop_applaunchname=crossdesk-server.main
ctl_stop=true
checkport=false
disable_authorization_path=true
changelog=1.7.8-cob.1：首个版本。
```

`crossdesk-server.sc`（媒体端口范围在 fnOS 的防火墙页面按默认值声明，改了范围需要用户自己放行）：

```
[CrossDesk 服务器]
title="CrossDesk 服务器"
desc="CrossDesk 信令与 STUN/TURN 中继"
port_forward="yes"
src.ports="9099/tcp,3478/tcp,3478/udp,50000:60000/udp"
dst.ports="9099/tcp,3478/tcp,3478/udp,50000:60000/udp"
```

`config/privilege`：

```json
{
  "defaults": { "run-as": "user" },
  "username": "cdsvc",
  "groupname": "cdsvc"
}
```

`config/resource`：

```json
{ "port-config": { "protocol-file": "crossdesk-server.sc" } }
```

`wizard/install`：

```json
[
  {
    "stepTitle": "说明",
    "items": [
      {
        "type": "tips",
        "helpText": "本应用在 NAS 上运行 CrossDesk 信令服务和 Coturn 中继，会开放 TCP 9099、TCP/UDP 3478 和 UDP 50000–60000。安装后打开应用，在配置页填写公网地址、选择证书。"
      }
    ]
  }
]
```

`wizard/uninstall`：

```json
[
  {
    "stepTitle": "卸载选项",
    "items": [
      {
        "type": "switch",
        "field": "cd_keep_data",
        "label": "保留设置、证书和设备数据库（关闭则彻底清除，不可恢复）",
        "initValue": "true"
      }
    ]
  }
]
```

`app/ui/config`：

```json
{
  ".url": {
    "crossdesk-server.main": {
      "title": "CrossDesk 服务器",
      "icon": "images/cds1_{0}.png",
      "type": "iframe",
      "protocol": "",
      "gatewayPrefix": "/app/crossdesk-server",
      "gatewaySocket": "app.sock",
      "url": "/app/crossdesk-server",
      "allUsers": true,
      "control": { "accessPerm": "readonly" }
    }
  }
}
```

图标：`ICON.PNG`（64×64）、`ICON_256.PNG`（256×256），以及内容相同的 `app/ui/images/cds1_64.png`、`cds1_256.png`。从 `apps/desktop/src/gui/ui/icons/` 或 `docs/images/crossdesk-banner.svg` 里的 CrossDesk 图标转换（用 `cairosvg` 或 Python PIL），必须是 RGBA PNG。

- [ ] **步骤 2：写 `cmd/common.sh`**（`main` 和各回调都 source 它）

```bash
#!/bin/bash
# crossdesk-server fpk 公共变量和函数
set -u
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:${PATH}"

case "$(uname -m)" in
  x86_64)  FA=x86_64 ;;
  aarch64) FA=aarch64 ;;
  *) echo "不支持的架构：$(uname -m)" > "${TRIM_TEMP_LOGFILE:-/dev/stderr}"; exit 1 ;;
esac

APP="${TRIM_APPDEST}"
BIN="${APP}/bin/${FA}"
SHARE="${APP}/share"
VAR="${TRIM_PKGVAR}"
SETTINGS="${VAR}/settings.env"
CERT_DIR="${VAR}/certs"
DATA_DIR="${VAR}/data"
LOG_DIR="${VAR}/logs"
RUN_DIR="${VAR}/run"
LOG_FILE="${LOG_DIR}/app.log"
APP_SOCK="${APP}/app.sock"
# 飞牛证书目录：任务 13 在 NAS 上核实后填写
FNOS_CERT_DIRS="${FNOS_CERT_DIRS:-}"

log_msg() { echo "$(date '+%F %T') $*" >> "$LOG_FILE" 2>/dev/null; }

load_settings() {
  CD_PUBLIC_HOST=""; CD_INTERNAL_IP=""; CD_SIGNAL_PORT=9099; CD_TURN_PORT=3478
  CD_MIN_PORT=50000; CD_MAX_PORT=60000; CD_CERT_SOURCE=selfsigned; CD_FNOS_CERT=""
  CD_ADMIN_USER=""; CD_ADMIN_PASS=""; COTURN_AUTH_SECRET=""; COTURN_STATELESS_NONCE_SECRET=""
  # shellcheck disable=SC1090
  [ -f "$SETTINGS" ] && . "$SETTINGS"
}

default_internal_ip() {
  ip -4 route get 1.1.1.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p' | head -1
}
```

- [ ] **步骤 3：写 `cmd-main-test.sh` 失败测试**

测试思路：用一个假的 `TRIM_APPDEST`，在 `bin/<arch>/` 下放假的 `crossdesk_server`、`turnserver`、`crossdesk-fnos-proxy`（都是 `exec sleep 1000` 的 shell 脚本；其中 `turnserver` 可以通过环境变量 `FAKE_CRASH=1` 改成立即 `exit 3`），然后检查 `start` / `status` / `stop` 的行为和 `.state` 文件。

```bash
#!/bin/bash
# cmd/main 的离线测试：假进程代替真程序。
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
PKG="$(cd "$HERE/../../crossdesk-server" && pwd)"
T="$(mktemp -d)"; trap 'bash "$PKG/cmd/main" stop >/dev/null 2>&1; rm -rf "$T"' EXIT
export TRIM_APPDEST="$T/app" TRIM_PKGVAR="$T/var" TRIM_TEMP_LOGFILE="$T/err.txt"
FA="$(uname -m)"
mkdir -p "$TRIM_APPDEST/bin/$FA" "$TRIM_APPDEST/share" "$TRIM_PKGVAR/certs"
for b in crossdesk_server crossdesk-fnos-proxy; do printf '#!/bin/sh\nexec sleep 1000\n' > "$TRIM_APPDEST/bin/$FA/$b"; done
printf '#!/bin/sh\n[ "${FAKE_CRASH:-0}" = 1 ] && exit 3\nexec sleep 1000\n' > "$TRIM_APPDEST/bin/$FA/turnserver"
chmod +x "$TRIM_APPDEST/bin/$FA"/*
touch "$TRIM_PKGVAR/certs/api.crossdesk.cn.key" "$TRIM_PKGVAR/certs/api.crossdesk.cn_bundle.crt"
printf 'CD_PUBLIC_HOST=nas.example.com\nCD_INTERNAL_IP=127.0.0.1\nCD_SIGNAL_PORT=19099\nCD_TURN_PORT=13478\nCOTURN_AUTH_SECRET=a\nCOTURN_STATELESS_NONCE_SECRET=b\n' > "$TRIM_PKGVAR/settings.env"
fail() { echo "FAIL: $1"; cat "$TRIM_PKGVAR/logs/app.log" 2>/dev/null; exit 1; }

bash "$PKG/cmd/main" start || fail "start 返回非 0"
sleep 1
bash "$PKG/cmd/main" status || fail "全部运行时 status 应返回 0"
[ "$(cat "$TRIM_PKGVAR/run/turnserver.state")" = running ] || fail "turnserver.state 应为 running"
bash "$PKG/cmd/main" stop || fail "stop 返回非 0"
sleep 1
pgrep -f "sleep 1000" -u "$(id -u)" -a | grep -q "$T" && fail "stop 后还有残留进程"
bash "$PKG/cmd/main" status && fail "停止后 status 应返回非 0"

FAKE_CRASH=1 bash "$PKG/cmd/main" start
sleep 8   # 重启 3 次，间隔 1+2+4 秒
grep -q '^failed:3' "$TRIM_PKGVAR/run/turnserver.state" || fail "连续崩溃后应记录 failed:3，实际 $(cat "$TRIM_PKGVAR/run/turnserver.state")"
bash "$PKG/cmd/main" status && fail "有进程失败时 status 应返回非 0"
echo PASS
```

运行：`bash fnos/scripts/tests/cmd-main-test.sh`
预期：失败，提示 `cmd/main` 不存在。

- [ ] **步骤 4：写 `cmd/main`**

```bash
#!/bin/bash
# start | stop | restart | status
# 三个进程各由一个监管循环（supervise）运行：异常退出最多重启 3 次（间隔 1、2、4 秒），
# 之后在 run/<名字>.state 里记下 failed:<退出码>。监管循环用 setsid 起在独立进程组里，stop 时整组结束。
# shellcheck disable=SC1091
. "$(dirname "$0")/common.sh"

supervise() {  # supervise <名字> <命令...>
  local name="$1"; shift
  local tries=0 delay=1 rc
  while :; do
    echo running > "${RUN_DIR}/${name}.state"
    "$@" >> "${LOG_DIR}/${name}.log" 2>&1
    rc=$?
    [ -f "${RUN_DIR}/stopping" ] && { echo stopped > "${RUN_DIR}/${name}.state"; exit 0; }
    log_msg "${name} 退出，退出码 ${rc}"
    if [ "$tries" -ge 3 ]; then
      echo "failed:${rc}" > "${RUN_DIR}/${name}.state"
      exit 1
    fi
    tries=$((tries + 1)); sleep "$delay"; delay=$((delay * 2))
  done
}

start_one() {  # start_one <名字> <命令...>
  local name="$1" pidf="${RUN_DIR}/$1.pid"
  if [ -f "$pidf" ] && kill -0 "$(cat "$pidf")" 2>/dev/null; then return 0; fi
  setsid bash -c "$(declare -f supervise log_msg); RUN_DIR='${RUN_DIR}' LOG_DIR='${LOG_DIR}' LOG_FILE='${LOG_FILE}'; supervise \"\$@\"" _ "$@" \
    < /dev/null > /dev/null 2>&1 &
  echo $! > "$pidf"
  log_msg "${name} 已启动（监管进程 $!）"
}

stop_one() {
  local name="$1" pidf="${RUN_DIR}/$1.pid" pid n=0
  [ -f "$pidf" ] || return 0
  pid="$(cat "$pidf")"
  kill -TERM -- "-${pid}" 2>/dev/null
  while kill -0 "$pid" 2>/dev/null && [ "$n" -lt 10 ]; do sleep 1; n=$((n + 1)); done
  kill -KILL -- "-${pid}" 2>/dev/null
  rm -f "$pidf"
  echo stopped > "${RUN_DIR}/${name}.state"
}

port_busy() { ss -Hltnu 2>/dev/null | awk '{print $5}' | grep -Eq "[:.]$1\$"; }

check_ready() {
  [ -n "$CD_PUBLIC_HOST" ] || { log_msg "未设置公网地址，信令和中继不启动（配置页仍可用）"; return 1; }
  [ -s "${CERT_DIR}/api.crossdesk.cn.key" ] && [ -e "${CERT_DIR}/api.crossdesk.cn_bundle.crt" ] \
    || { log_msg "证书缺失：${CERT_DIR}"; return 1; }
  local p
  for p in "$CD_SIGNAL_PORT" "$CD_TURN_PORT"; do
    port_busy "$p" && { log_msg "端口 ${p} 已被占用"; echo "端口 ${p} 已被占用" > "${TRIM_TEMP_LOGFILE:-/dev/null}"; return 1; }
  done
  return 0
}

do_start() {
  mkdir -p "$RUN_DIR" "$LOG_DIR" "$DATA_DIR/db" "$CERT_DIR"
  rm -f "${RUN_DIR}/stopping"
  load_settings
  start_one proxy env GATEWAY_SOCKET="$APP_SOCK" GATEWAY_PREFIX=/app/crossdesk-server \
    SETTINGS_FILE="$SETTINGS" CONFIG_HTML_DIR="${SHARE}/server-config" WEB_DIR="${SHARE}/web-client" \
    CERT_DIR="$CERT_DIR" LOG_FILE="$LOG_FILE" CTL_CMD="${APP}/../cmd/main" RUN_DIR="$RUN_DIR" \
    FNOS_CERT_DIRS="$FNOS_CERT_DIRS" "${BIN}/crossdesk-fnos-proxy"
  check_ready || return 0   # 配置未就绪时只起代理，让用户去配置页填写
  start_one crossdesk_server env CROSSDESK_LOG_DIR="$LOG_DIR" CROSSDESK_CERTS_DIR="$CERT_DIR" \
    CROSSDESK_DB_PATH="${DATA_DIR}/db/crossdesk-server.db" CROSSDESK_ADMIN_WEB_DIR="${SHARE}/admin-web" \
    EXTERNAL_IP="$CD_PUBLIC_HOST" COTURN_PUBLIC_HOST="$CD_PUBLIC_HOST" COTURN_PORT="$CD_TURN_PORT" \
    COTURN_AUTH_SECRET="$COTURN_AUTH_SECRET" ADMIN_USERNAME="$CD_ADMIN_USER" ADMIN_PASSWORD="$CD_ADMIN_PASS" \
    CROSSDESK_GEOIP_LOOKUP=0 "${BIN}/crossdesk_server" "$CD_SIGNAL_PORT"
  start_one turnserver "${BIN}/turnserver" -n --listening-port="$CD_TURN_PORT" \
    --listening-ip="$CD_INTERNAL_IP" --relay-ip="$CD_INTERNAL_IP" \
    --external-ip="$(getent ahostsv4 "$CD_PUBLIC_HOST" | awk 'NR==1{print $1}')/${CD_INTERNAL_IP}" \
    --min-port="$CD_MIN_PORT" --max-port="$CD_MAX_PORT" --fingerprint --use-auth-secret --dtls \
    --static-auth-secret="$COTURN_AUTH_SECRET" --realm=crossdesk \
    --stateless-nonce-secret="$COTURN_STATELESS_NONCE_SECRET" \
    --cert="${CERT_DIR}/api.crossdesk.cn_bundle.crt" --pkey="${CERT_DIR}/api.crossdesk.cn.key" \
    --log-file=stdout --log-min-level=warning --new-log-timestamp --cli=false --no-multicast-peers
}

do_stop() {
  mkdir -p "$RUN_DIR"; touch "${RUN_DIR}/stopping"
  stop_one turnserver; stop_one crossdesk_server; stop_one proxy
  rm -f "$APP_SOCK"
}

do_status() {
  local n s bad=0
  for n in proxy crossdesk_server turnserver; do
    s="$(cat "${RUN_DIR}/${n}.state" 2>/dev/null || echo stopped)"
    [ "$s" = running ] || bad=1
  done
  # 只有代理在跑（等待配置）也算“运行中”，让飞牛显示应用已启动，用户才能打开配置页
  if [ "$bad" = 1 ] && [ "$(cat "${RUN_DIR}/proxy.state" 2>/dev/null)" = running ]; then
    load_settings
    check_ready >/dev/null 2>&1 || return 0
  fi
  return "$bad"
}

case "${1:-}" in
  start)   do_start ;;
  stop)    do_stop ;;
  restart) do_stop; do_start ;;
  status)  do_status; exit $? ;;
  *) echo "用法：$0 start|stop|restart|status"; exit 1 ;;
esac
exit 0
```

注意：`--external-ip` 必须是 IP，所以用 `getent ahostsv4` 把域名解析成 IPv4。解析不到时 coturn 会报错退出，状态会显示 `failed`，在 NAS 实测（任务 14）里核对日志提示是否清楚。

- [ ] **步骤 5：运行测试确认通过**

运行：`bash fnos/scripts/tests/cmd-main-test.sh`
预期：`PASS`。如果 `status` 的“只有代理在跑”的分支让崩溃测试误判为成功，调整 `do_status`：只在 `check_ready` 失败（配置未就绪）时才返回 0，`failed:*` 状态一律返回 1。

- [ ] **步骤 6：写安装、升级、卸载回调**

`cmd/install_callback`（以 root 执行）：

```bash
#!/bin/bash
# 首次安装：建目录、生成密钥和默认配置、生成自签证书。
# shellcheck disable=SC1091
. "$(dirname "$0")/common.sh"
install -d -m 0750 -o "$TRIM_USERNAME" -g "$TRIM_GROUPNAME" "$VAR" "$CERT_DIR" "$DATA_DIR" "$DATA_DIR/db" "$LOG_DIR" "$RUN_DIR"
chgrp "$TRIM_GROUPNAME" "$APP" && chmod g+wx "$APP"   # 代理要在应用目录下创建 app.sock
if [ ! -f "$SETTINGS" ]; then
  umask 077
  cat > "$SETTINGS" <<EOF
# 由 crossdesk-server 配置页维护，请勿手动加引号
CD_PUBLIC_HOST=
CD_INTERNAL_IP=$(default_internal_ip)
CD_SIGNAL_PORT=9099
CD_TURN_PORT=3478
CD_MIN_PORT=50000
CD_MAX_PORT=60000
CD_CERT_SOURCE=selfsigned
CD_FNOS_CERT=
CD_ADMIN_USER=
CD_ADMIN_PASS=
COTURN_AUTH_SECRET=$(openssl rand -hex 32)
COTURN_STATELESS_NONCE_SECRET=$(openssl rand -hex 32)
EOF
  chown "$TRIM_USERNAME:$TRIM_GROUPNAME" "$SETTINGS"
fi
exit 0
```

`cmd/upgrade_callback`：内容与 `install_callback` 相同（已有的 `settings.env` 不会被覆盖，目录权限会被修正）。直接写成 `exec "$(dirname "$0")/install_callback"`。

`cmd/uninstall_callback`：

```bash
#!/bin/bash
# shellcheck disable=SC1091
. "$(dirname "$0")/common.sh"
rm -rf "$RUN_DIR" "$APP_SOCK"
if [ "${cd_keep_data:-true}" = "false" ]; then
  rm -rf "$VAR"/*
fi
exit 0
```

其余 `cmd/install_init`、`cmd/upgrade_init`、`cmd/uninstall_init`、`cmd/config_init`、`cmd/config_callback` 都写成：

```bash
#!/bin/bash
exit 0
```

- [ ] **步骤 7：shellcheck**

运行：`shellcheck -x fnos/crossdesk-server/cmd/* fnos/scripts/*.sh fnos/scripts/lib/*.sh fnos/scripts/tests/*.sh`（本机没有的话执行 `sudo apt-get install -y shellcheck`）
预期：没有 error 级问题。warning 逐个修掉，或者加注释说明后用 `disable`。

- [ ] **步骤 8：提交**

```bash
git add fnos/crossdesk-server fnos/scripts/tests/cmd-main-test.sh
git commit -m "[fnos] crossdesk-server fpk skeleton and lifecycle scripts"
```

### 任务 11：证书生成接入 cmd/main

**文件：**
- 修改：`fnos/crossdesk-server/cmd/main`（`do_start` 开头）
- 修改：`fnos/crossdesk-server/cmd/common.sh`（加 `prepare_certs`）

- [ ] **步骤 1：在 `common.sh` 末尾加 `prepare_certs`**

```bash
# 准备证书。selfsigned：没有证书，或者公网地址变了，就用上游脚本签发（根证书保留不变）。
# fnos：从飞牛证书目录复制（任务 13 实现）。
prepare_certs() {
  load_settings
  [ -n "$CD_PUBLIC_HOST" ] || return 0
  case "$CD_CERT_SOURCE" in
    fnos)
      copy_fnos_cert && return 0
      log_msg "读取飞牛证书失败，回退到自签证书"
      ;;
  esac
  local stamp="${CERT_DIR}/.selfsigned-host"
  if [ ! -s "${CERT_DIR}/api.crossdesk.cn.key" ] || [ "$(cat "$stamp" 2>/dev/null)" != "$CD_PUBLIC_HOST" ]; then
    log_msg "为 ${CD_PUBLIC_HOST} 签发自签证书"
    bash "${SHARE}/generate_certs.sh" "$CD_PUBLIC_HOST" "$CERT_DIR" >> "$LOG_FILE" 2>&1 \
      && echo "$CD_PUBLIC_HOST" > "$stamp"
  fi
}

copy_fnos_cert() { return 1; }   # 任务 13 替换为真实实现
```

先读一遍上游 `fnos/upstream/crossdesk-server/docker/generate_certs.sh`，确认：参数是不是 `<IP 或域名> <输出目录>`？已有根证书时会不会复用？如果它总是重新生成根证书，就在打包时（任务 12 的装配步骤）用 `fnos/patches/crossdesk-server/0002-reuse-root-ca.patch` 改成“根证书已存在就复用”，并把这个补丁加入版本库。

- [ ] **步骤 2：`do_start` 在 `load_settings` 之后调用 `prepare_certs`**

```bash
  load_settings
  prepare_certs
  load_settings
```

- [ ] **步骤 3：在 chroot 里验证脚本能签发证书**

```bash
T=$(mktemp -d); cp fnos/upstream/crossdesk-server/docker/generate_certs.sh $T/
sudo cp -r $T ~/.cache/crossdesk-fnos/bookworm-amd64/tmp/gc
sudo chroot ~/.cache/crossdesk-fnos/bookworm-amd64 sh -c 'apt-get install -y -q openssl >/dev/null; bash /tmp/gc/generate_certs.sh nas.example.com /tmp/gc/out && ls /tmp/gc/out && openssl x509 -in /tmp/gc/out/api.crossdesk.cn_bundle.crt -noout -ext subjectAltName'
```

预期：列出 `api.crossdesk.cn.key`、`api.crossdesk.cn_bundle.crt`、`api.crossdesk.cn_root.crt`，SAN 里有 `nas.example.com`。如果脚本只支持 IP（SAN 只写 `IP:`），就写补丁 `0002`，让它在参数不是 IP 时写 `DNS:`。

- [ ] **步骤 4：重新运行 cmd-main 测试**

运行：`bash fnos/scripts/tests/cmd-main-test.sh`
预期：`PASS`（测试里证书文件已预先存在，并且 `CD_CERT_SOURCE` 默认为 `selfsigned`。测试里的 `.selfsigned-host` 不存在，会尝试签发，而 `share/generate_certs.sh` 不存在，这只会记日志，不会让测试失败。如果失败了，就在测试里预先写好 `.selfsigned-host`）。

- [ ] **步骤 5：提交**

```bash
git add fnos/crossdesk-server/cmd fnos/patches
git commit -m "[fnos] self-signed certificate preparation"
```

### 任务 12：配置页前端和装配脚本、总入口

**文件：**
- 创建：`fnos/frontend/server-config/index.html`、`app.js`、`style.css`
- 创建：`fnos/scripts/build-proxy.sh`、`fnos/scripts/assemble-server.sh`、`fnos/scripts/build.sh`

- [ ] **步骤 1：配置页**

`index.html` 的结构：页头（标题、运行状态徽标）→“客户端怎么填”卡片（服务器地址、端口、复制按钮；自签证书时显示“下载根证书”链接 `api/rootca`）→ 入口按钮（“Web 远程控制”打开 `../web/`，“管理后台”打开 `../admin/`，管理后台没启用时按钮置灰并说明原因）→ 设置表单（各字段，非管理员时整个表单 `disabled`，并提示“需要飞牛管理员”）→ 启停按钮 → 日志（`<pre>`，最近 200 行）。所有路径都用相对路径（页面地址是 `<前缀>/config/`）。

`app.js`：

```js
const $ = (id) => document.getElementById(id);
const FIELDS = ["CD_PUBLIC_HOST", "CD_INTERNAL_IP", "CD_SIGNAL_PORT", "CD_TURN_PORT", "CD_MIN_PORT", "CD_MAX_PORT",
  "CD_CERT_SOURCE", "CD_FNOS_CERT", "CD_ADMIN_USER", "CD_ADMIN_PASS"];
let original = {};

async function load() {
  const r = await fetch("api/info", { cache: "no-store" });
  const info = await r.json();
  original = info.settings;
  for (const f of FIELDS) if ($(f)) $(f).value = info.settings[f] ?? "";
  $("CD_ADMIN_PASS").placeholder = info.settings.CD_ADMIN_PASS_SET === "true" ? "已设置，留空表示不修改" : "未设置";
  const sel = $("CD_FNOS_CERT");
  sel.replaceChildren(new Option("（不使用）", ""), ...(info.certs || []).map((c) => new Option(c, c)));
  sel.value = info.settings.CD_FNOS_CERT || "";
  $("form").querySelectorAll("input,select,button").forEach((el) => (el.disabled = !info.isAdmin));
  $("admin-only").hidden = info.isAdmin;
  $("hint-host").textContent = info.clientHint.host || "（请先填写公网地址）";
  $("hint-port").textContent = info.clientHint.port;
  $("rootca").hidden = info.settings.CD_CERT_SOURCE !== "selfsigned";
  $("admin-link").classList.toggle("disabled", !info.settings.CD_ADMIN_USER);
  $("status").textContent = Object.entries(info.status).map(([k, v]) => `${k}: ${v}`).join("  ");
  $("log").textContent = (info.logTail || []).join("\n");
}

async function post(path, body) {
  const r = await fetch(path, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) });
  const j = await r.json().catch(() => ({}));
  if (!r.ok) throw new Error(j.error || r.statusText);
  return j;
}

$("form").addEventListener("submit", async (e) => {
  e.preventDefault();
  const upd = {};
  for (const f of FIELDS) {
    const v = $(f).value.trim();
    if (f === "CD_ADMIN_PASS" && v === "") continue;      // 留空表示不改密码
    if (v !== (original[f] ?? "")) upd[f] = v;
  }
  if (!Object.keys(upd).length) return toast("没有修改");
  try { await post("api/settings", upd); toast("已保存，服务已重启"); load(); }
  catch (err) { toast("保存失败：" + err.message, true); }
});

for (const a of ["start", "stop", "restart"]) {
  $("btn-" + a).addEventListener("click", async () => {
    try { await post("api/action", { action: a }); setTimeout(load, 1500); }
    catch (err) { toast(err.message, true); }
  });
}
$("copy").addEventListener("click", () => navigator.clipboard?.writeText(`${$("hint-host").textContent}:${$("hint-port").textContent}`));

function toast(msg, bad) { const t = $("toast"); t.textContent = msg; t.className = bad ? "bad" : "ok"; t.hidden = false; setTimeout(() => (t.hidden = true), 4000); }

load();
setInterval(load, 10000);
```

注意：`CD_ADMIN_USER` 和 `CD_ADMIN_PASS` 要么都填、要么都不填（后端会校验）。只改用户名、密码留空不改时，前端要把原密码视为“已设置”：所以要额外判断，当 `CD_ADMIN_PASS_SET === "true"` 且只改了用户名时，后端的合并结果里密码仍然是原值，校验能通过。这个行为由后端的合并逻辑保证，不需要前端处理。

`index.html` 里元素的 id 必须和 `app.js` 用到的一一对应：`status`、`hint-host`、`hint-port`、`copy`、`rootca`、`admin-link`、`form`、`admin-only`、`toast`、`log`、`btn-start`、`btn-stop`、`btn-restart`，再加上 `FIELDS` 里每个字段（`CD_CERT_SOURCE` 和 `CD_FNOS_CERT` 用 `<select>`，前者的选项是 `selfsigned`/`fnos`）。样式写在 `style.css`，跟随系统深色模式（`prefers-color-scheme`）。

- [ ] **步骤 2：`build-proxy.sh`**

```bash
#!/bin/bash
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
need go "Go 应在 ~/.local/go"
( cd "${FNOS_DIR}/proxy" && go test ./... )
for a in amd64 arm64; do
  fa="$(fpk_arch "$a")"; mkdir -p "${BUILD_DIR}/out/${fa}/bin"
  ( cd "${FNOS_DIR}/proxy" && CGO_ENABLED=0 GOOS=linux GOARCH="$a" go build -trimpath -ldflags '-s -w' -o "${BUILD_DIR}/out/${fa}/bin/crossdesk-fnos-proxy" . )
done
log "proxy 完成"
```

- [ ] **步骤 3：`assemble-server.sh`**

```bash
#!/bin/bash
# 把 .build/out 和前端资源装配进 fnos/crossdesk-server/app/
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
PKG="${FNOS_DIR}/crossdesk-server"
APPD="${PKG}/app"
rm -rf "${APPD}/bin" "${APPD}/lib" "${APPD}/share"
for fa in x86_64 aarch64; do
  for b in crossdesk_server turnserver crossdesk-fnos-proxy; do
    [ -x "${BUILD_DIR}/out/${fa}/bin/${b}" ] || die "缺少 ${fa}/${b}，先运行对应的构建脚本"
  done
  install -d "${APPD}/bin/${fa}" "${APPD}/lib/${fa}"
  cp -a "${BUILD_DIR}/out/${fa}/bin/." "${APPD}/bin/${fa}/"
  cp -a "${BUILD_DIR}/out/${fa}/lib/." "${APPD}/lib/${fa}/"
done
install -d "${APPD}/share"

# 管理后台前端：改成相对路径，让它能在网关前缀下工作
cp -a "${FNOS_DIR}/upstream/crossdesk-server/src/admin/web" "${APPD}/share/admin-web"
sed -i 's#"/admin/assets/#"assets/#g' "${APPD}/share/admin-web/index.html"
sed -i -e "s#'/admin/assets/#'assets/#g" -e "s#'/api/admin/#'../api/admin/#g" -e 's#`/api/admin/#`../api/admin/#g' \
  "${APPD}/share/admin-web/admin.js"
if grep -nE "[\"'\`]/(admin|api/admin)/" "${APPD}/share/admin-web/"*.{html,js}; then
  die "管理后台前端里还有绝对路径（见上），需要补充替换规则"
fi

# Web 控制端：在 control.js 之前插入 config.js
cp -a "${FNOS_DIR}/upstream/crossdesk-web-client" "${APPD}/share/web-client"
rm -rf "${APPD}/share/web-client/.git" "${APPD}/share/web-client/tests" "${APPD}/share/web-client/docs"
sed -i 's#\(<script src="control.js\)#<script src="config.js"></script>\n    \1#' "${APPD}/share/web-client/index.html"
grep -q 'src="config.js"' "${APPD}/share/web-client/index.html" || die "没能在 index.html 里插入 config.js"

cp -a "${FNOS_DIR}/frontend/server-config" "${APPD}/share/server-config"
install -m 0755 "${FNOS_DIR}/upstream/crossdesk-server/docker/generate_certs.sh" "${APPD}/share/generate_certs.sh"
for p in "${FNOS_DIR}"/patches/crossdesk-server/0002-*.patch; do
  [ -e "$p" ] && patch -d "${APPD}/share" -p2 --batch < "$p"
done
chmod 0755 "${PKG}"/cmd/*
log "装配完成：$(du -sh "${APPD}" | cut -f1)"
```

注意：如果任务 11 写了 `0002` 补丁（针对 `docker/generate_certs.sh`），补丁里的路径是 `a/docker/generate_certs.sh`，所以要用 `-p2` 并把它应用在 `share/` 目录里，或者直接写成对 `share/generate_certs.sh` 的 `patch` 调用。以实际能打上为准，打不上必须报错。

先看一下 `admin.js` 里的 URL 写法：第 750 行是模板字符串 `` `/api/admin/overview?...` ``，第 927 行是 `` `/api/admin/sessions/...` ``，所以上面的 sed 已经覆盖了反引号。替换后用浏览器实测（任务 14）。

- [ ] **步骤 4：`build.sh` 总入口**

```bash
#!/bin/bash
# 用法：build.sh server [--skip-native]
#   --skip-native：跳过 C/C++ 编译，复用 .build/out 里已有的产物（只改了脚本或前端时用）
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
[ "${1:-}" = server ] || die "用法：build.sh server [--skip-native]"
need fnpack "fnpack 应在 ~/.local/bin"
need patchelf "sudo apt-get install -y patchelf"
PKG="${FNOS_DIR}/crossdesk-server"
VERSION="$(sed -n 's/^version=//p' "${PKG}/manifest")"
TARGET="${DIST_DIR}/crossdesk-server-${VERSION}.fpk"
[ -e "$TARGET" ] && die "已存在 ${TARGET}，请先在 manifest 里提升版本号"

if [ "${2:-}" != --skip-native ]; then
  for a in amd64 arm64; do
    bash "${FNOS_DIR}/scripts/build-server-bin.sh" "$a"
    bash "${FNOS_DIR}/scripts/build-coturn.sh" "$a"
  done
fi
bash "${FNOS_DIR}/scripts/build-proxy.sh"
bash "${FNOS_DIR}/scripts/tests/cmd-main-test.sh"
bash "${FNOS_DIR}/scripts/assemble-server.sh"

log "自检：架构和依赖"
for fa in x86_64 aarch64; do
  for b in crossdesk_server turnserver; do
    f="${PKG}/app/bin/${fa}/${b}"
    file "$f" | grep -q "$( [ $fa = x86_64 ] && echo x86-64 || echo aarch64 )" || die "${fa}/${b} 架构不对"
    readelf -d "$f" | grep -q 'RUNPATH.*\$ORIGIN/../../lib/'"$fa" || die "${fa}/${b} 的 RUNPATH 不对"
  done
done
sudo rm -rf "${CHROOT_DIR}/tmp/selfcheck" && sudo cp -a "${PKG}/app" "${CHROOT_DIR}/tmp/selfcheck"
nf="$(sudo chroot "${CHROOT_DIR}" sh -c 'for f in /tmp/selfcheck/bin/x86_64/*; do ldd "$f"; done' | grep -c 'not found' || true)"
[ "$nf" = 0 ] || die "x86_64 程序有 ${nf} 个依赖找不到"
sudo rm -rf "${CHROOT_DIR}/tmp/selfcheck"

log "fnpack 打包"
( cd "${FNOS_DIR}" && fnpack build --directory crossdesk-server )
mkdir -p "$DIST_DIR"
mv "${FNOS_DIR}/crossdesk-server.fpk" "$TARGET"
log "产物：${TARGET}（$(du -h "$TARGET" | cut -f1)）"

# 只保留最新 2 个版本
mapfile -t old < <(ls -1t "${DIST_DIR}"/crossdesk-server-*.fpk | tail -n +3)
if [ "${#old[@]}" -gt 0 ]; then
  log "清理旧版本：${old[*]}"
  rm -f "${old[@]}"
fi
```

确认 `fnpack build` 的输出文件名和位置：rustdesk.server 的经验是输出在当前目录、文件名是 `<appname>.fpk`。如果不一样，按实际情况调整 `mv` 那一行。

- [ ] **步骤 5：完整构建一次**

运行：`bash fnos/scripts/build.sh server`
预期：最后输出 `产物：.../fnos/dist/fnos/crossdesk-server-1.7.8-cob.1.fpk（xxM）`。
如果 fnpack 不接受带 `-cob.1` 的版本号，改成 `1.7.8.1`，同步修改规格文档的第 4 节，并告诉用户。

- [ ] **步骤 6：提交**

```bash
git add fnos/frontend fnos/scripts
git commit -m "[fnos] server config page, assembly and build entry"
```

### 任务 13：飞牛证书接入（需要连 NAS）

**前提：** 按全局规定，先说明要做什么、征得用户允许，再索要 NAS 密码。密码只临时放在 `SSH_ASKPASS` 脚本里，用完删除，不写进任何文件。

**文件：**
- 修改：`fnos/crossdesk-server/cmd/common.sh`（`FNOS_CERT_DIRS`、`copy_fnos_cert`）
- 修改：`fnos/README.md`（记录飞牛证书目录的格式）

- [ ] **步骤 1：在 NAS 上只读查看证书存放位置**（不修改任何东西）

```bash
ssh -p 9933 admin@10.4.0.10 'echo PASS | sudo -S -p "" sh -c "ls -la /usr/trim/var/trim_connect/ssls 2>/dev/null; find / -xdev \( -name \"*.crt\" -o -name \"fullchain*\" \) -path \"*trim*\" 2>/dev/null | head -30"'
```

（`PASS` 由临时的 askpass 方式提供，不要明文写在命令里。）记录：证书目录、每张证书的子目录结构、证书和私钥的文件名、文件权限（`cdsvc` 用户能不能读）。

- [ ] **步骤 2：实现**

根据步骤 1 的结果：
- 在 `common.sh` 里把 `FNOS_CERT_DIRS` 设成核实过的目录。
- 写 `copy_fnos_cert`：在 `${FNOS_CERT_DIRS}/${CD_FNOS_CERT}/` 下找证书链和私钥（如果有多个按时间命名的子目录，取最新的）；用 `openssl x509 -checkend 0` 确认没过期；内容和 `certs/` 里现有的不一样时，复制成 `api.crossdesk.cn_bundle.crt` 和 `api.crossdesk.cn.key`（权限 600）。成功返回 0，否则返回 1。
- 如果 `cdsvc` 读不了飞牛的证书目录：`cmd/main` 是以 `cdsvc` 身份运行的，所以证书要由 root 复制。改成在 `install_callback`/`upgrade_callback`（root 执行）里安装一个 root 的 systemd timer，每天执行 `cmd/cert-sync`（root）复制证书，并在证书变化后调用 `cmd/main restart`。卸载时删除这个 timer。这一段要写清楚，并在 README 里说明。
- `do_start` 已经调用 `prepare_certs`，再加上每天检查：可以在 `supervise` 外再起一个 `cert_watch` 监管项（`while sleep 86400; do prepare_certs && 证书有变化 && "${APP}/../cmd/main" restart; done`）。如果采用了上面 root timer 的方案，就不需要这个。

- [ ] **步骤 3：README 记录飞牛证书目录的格式和刷新机制，提交**

```bash
git add fnos/crossdesk-server/cmd fnos/README.md
git commit -m "[fnos] use fnOS-managed certificates"
```

### 任务 14：NAS 实测

**前提：** 同任务 13（同一个会话里已经授权过就不用再问，但最终回复里必须列出在 NAS 上做过的所有事）。

- [ ] **步骤 1：重新构建并上传**

`bash fnos/scripts/build.sh server`（版本号先 +1），然后 `scp -P 9933 fnos/dist/fnos/crossdesk-server-<版本>.fpk admin@10.4.0.10:/tmp/`。

- [ ] **步骤 2：让用户在飞牛应用中心手动安装**（“手动安装 → 选择 fpk”。上传到 NAS 的那份文件也可以用 `appcenter-cli install-local`，但需要先在 NAS 上确认这条命令存在）

- [ ] **步骤 3：逐项核对，并记录结果**

| 检查 | 方法 | 预期 |
|---|---|---|
| 配置页 | 飞牛桌面打开应用 | 显示配置页；非管理员账号表单是只读的 |
| 填公网地址并保存 | 配置页 | 三个进程都是 running；`ss -ltnu` 能看到 9099、3478 |
| 信令 TLS | 本机运行 `openssl s_client -connect 10.4.0.10:9099 -servername <公网地址>` | 握手成功，证书主机名正确 |
| 桌面版 CrossDesk 连自建服务 | 设置里填服务器地址和端口 | 显示已连接，能拿到 ID |
| 远控 | 两台电脑互连 | 能看到画面；强制中继模式也能连上 |
| Web 控制端 | 配置页 → Web 远程控制 | 能登录信令，能连上一台桌面 |
| 管理后台 | 设置管理员账号后，配置页 → 管理后台 | 能登录；能看到在线设备 |
| 异常处理 | 把 3478 端口占用后重启 | 配置页显示端口被占用 |
| 升级 | 版本号 +1 重新安装 | 设置和证书都保留 |
| 卸载 | 关闭“保留数据” | `${TRIM_PKGVAR}` 被清空，进程全部退出 |

- [ ] **步骤 4：把发现的问题逐个修复并提交**；把真机验证结论写进 `fnos/README.md` 的“验证状态”一节。

---

## 自检记录

- 规格覆盖：
  - 5.1 进程/端口 → 任务 10
  - 5.2 网关路由 → 任务 9
  - 5.3 Web 控制端 → 任务 9 + 12
  - 5.4 配置页和权限 → 任务 9 + 12
  - 5.5 证书 → 任务 11 + 13
  - 第 7 节 安装/升级/卸载 → 任务 10
  - 第 8 节 错误处理 → 任务 10（端口占用、重启 3 次、证书缺失）
  - 第 9 节 测试 → 各任务的测试 + 任务 14
  - 第 3 节 构建 → 任务 2/3/6/7/12
  - 第 4 节 版本号 → 任务 10/12
  - 第 6 节 被控端 → 计划 2
- 已知需要在执行时核实的事实（都写进了对应的步骤）：xmake 交叉编译参数、coturn 的构建方式、`generate_certs.sh` 的参数和根证书复用、fnpack 的输出位置和版本号格式、飞牛证书目录。
