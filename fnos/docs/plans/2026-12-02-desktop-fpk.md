# crossdesk-desktop fpk 实现计划（计划 2）

> **面向 AI 代理的工作者：** 必需子技能：使用 superpowers:subagent-driven-development（推荐）或 superpowers:executing-plans 逐任务实现此计划。步骤使用复选框（`- [ ]`）语法来跟踪进度。

**目标：** 把 NAS 变成 CrossDesk 被控端：飞牛原生 fpk，在随包的 Debian 12 rootfs 里用 bwrap 跑 Xvfb + Xfce + 官方 CrossDesk 无头模式，飞牛桌面里有一个状态页显示设备 ID/密码并能改密码、切服务器、改分辨率。

**架构：**
- rootfs 用 mmdebstrap 生成，装上上游**官方 DEB**（`crossdesk-virtual-desktop-xfce` 1.7.8-1），不自己编译客户端、不打补丁。
- 控制通道用 CrossDesk 无头控制台自带的 stdin 命令（`status`、`password xxx`、`random`、`settings set …`、`quit`）：
  - 宿主侧把一个命名管道（FIFO）接到它的 stdin，Go 代理往管道里写命令；
  - 外面套一层 `script` 提供伪终端，控制台才会显示密码；
  - 代理再从控制台输出日志里解析 ID、密码和在线状态。
- 运行方式照搬已在真机验证过的 `fnos.fpk.wechat`：
  - rootfs 打成 `rootfs.tgz` 放在 app 里，安装时解压到 `TRIM_PKGVAR`；
  - 用 rootfs 自带的 ld.so 运行 rootfs 自带的 bwrap。

**技术栈：** Bash、bubblewrap、mmdebstrap、Go 1.27（标准库，复用 `fnos/proxy`）、原生 HTML/JS、fnpack 1.2.3。

---

## 与设计文档（§6）的差异

可行性验证（2026-12-02，本机 bwrap）的结论，以及据此对设计的调整：

| 设计文档 | 本计划 | 原因 |
|---|---|---|
| 自己编译 `crossdesk`，打补丁写 `status.json` 和加控制 socket | 用官方 DEB；控制走 stdin 命令，状态解析控制台输出 | 验证中控制台在伪终端下直接输出 `设备 ID: 319332049`、`连接密码: juHD0C`、`状态: 在线`。stdin 命令都能用，`quit` 能正常退出。自己编译要 Rust、Slint，arm64 还得交叉编译，代价大 |
| 配置页自选 NAS 目录挂载，默认只读 | 用飞牛“应用设置 → 文件夹授权”（`TRIM_DATA_ACCESSIBLE_PATHS`），挂到 `/mnt/<名字>`，读写权限由飞牛控制 | wechat 包已验证这条路，权限由系统管，不用自己做目录选择器 |
| 服务器可选“本机 crossdesk-server（自动读取）” | 只有“官方”和“自定义（地址+端口）”两种 | 服务端的 `settings.env` 是 0600，被控端读不到。自定义里填 `nas.virson.cn:9099` 就行 |
| 局域网直连地址/端口/密码显示在状态页 | 本计划不做显示；端口在 `.sc` 里声明，任务 9 真机确认是否监听 | 控制台不输出局域网直连信息，要打补丁才能拿到，先不做 |
| 自签证书时“把根证书放进信任目录” | 状态页可粘贴一份根证书 PEM，启动时拼到 CA 证书包里，盖住 rootfs 的 `/etc/ssl/certs/ca-certificates.crt` | 两个应用的运行用户不同，被控端读不到服务端的证书目录 |

**验证中发现、DEB 依赖里没写的运行时库**（必须装，否则 Slint 启动时 panic 退出，退出码 134）：
- `libxkbcommon-x11-0`
- `libgl1-mesa-dri`
- `libegl-mesa0`
- `libglx-mesa0`

## 文件结构

```
fnos/
├── crossdesk-desktop/                 fpk 目录
│   ├── manifest                       appname=crossdesk-desktop, platform=x86（arm64 包由任务 10 生成）
│   ├── crossdesk-desktop.sc           端口声明
│   ├── ICON.PNG / ICON_256.PNG
│   ├── config/privilege               run-as user，用户 cddesk
│   ├── config/resource                端口文件 + data-share（共享文件夹 CrossDesk）
│   ├── wizard/install、wizard/uninstall
│   ├── cmd/common.sh                  公共变量与函数（ensure_rootfs、load_settings、console_send）
│   ├── cmd/launch.sh                  宿主侧：拼 bwrap 参数，前台运行沙箱
│   ├── cmd/mounts.sh                  授权文件夹 → /mnt/<名字>（取自 wechat，已验证）
│   ├── cmd/main                       start|stop|restart|status
│   ├── cmd/install_callback 等回调
│   └── app/ui/config + images/cdd1_{64,256}.png
├── proxy/
│   ├── console.go / console_test.go   解析控制台输出
│   ├── desktop.go / desktop_test.go   被控端状态页 API 与路由
│   └── main.go                        PROXY_MODE=desktop 时走 desktop 路由
├── frontend/desktop-status/           状态页 index.html、app.js（样式复用 server-config/style.css）
├── scripts/
│   ├── build-desktop-rootfs.sh <amd64|arm64>
│   ├── assemble-desktop.sh <amd64|arm64>
│   ├── tools/fix_links.py             取自 wechat
│   ├── tests/desktop-rootfs-smoke.sh  在 bwrap 里起无头桌面，断言能拿到 ID
│   ├── tests/desktop-cmd-test.sh      cmd/main 离线测试（假 launch）
│   └── build.sh                       增加 desktop 分支
└── .github/workflows/fnos-desktop-arm64.yml（任务 10，在仓库根目录）
```

运行期目录（`TRIM_PKGVAR`）：

```
settings.env      CDD_SIZE、CDD_SERVER、CDD_HOST、CDD_PORT
rootfs/<id>/      解压后的 rootfs（.complete 标记）
home/             沙箱里的 /home/cddesk
ca/extra.pem      可选：额外信任的根证书
ca/bundle.pem     启动时生成：rootfs CA 包 + extra.pem
run/              console.in（FIFO）、*.pid、*.state、cmd.lock
logs/             app.log、console.log、proxy.log、desktop.log
passwd、group、machine-id
```

---

### 任务 1：rootfs 构建脚本

**文件：**
- 创建：`fnos/scripts/tools/fix_links.py`（从 `/workspace/Personal/fnos.fpk.wechat/tools/fix_links.py` 原样复制，作者 Cob 自己的代码）
- 创建：`fnos/scripts/build-desktop-rootfs.sh`
- 修改：`fnos/.gitignore`（加 `crossdesk-desktop/app/rootfs.tgz`、`crossdesk-desktop/app/rootfs.id`、`crossdesk-desktop/*.fpk`、`crossdesk-desktop.fpk`）

- [ ] **步骤 1：复制 fix_links.py**

```bash
mkdir -p fnos/scripts/tools
cp /workspace/Personal/fnos.fpk.wechat/tools/fix_links.py fnos/scripts/tools/fix_links.py
```

- [ ] **步骤 2：写 build-desktop-rootfs.sh**

```bash
#!/bin/bash
# 生成被控端 rootfs 并打成 fnos/.build/desktop-<arch>/rootfs.tgz + rootfs.id。
# 用法：build-desktop-rootfs.sh <amd64|arm64>
# - 官方 DEB 固定版本和 sha256；DEB 依赖里没写、但 Slint 运行时 dlopen 的库（libxkbcommon-x11、mesa）显式装上。
# - rootfs 放在 /var/tmp（overlay），ZFS 上 dpkg 会报 EXDEV。
# - arm64 需要能运行 aarch64 程序的环境（原生 arm64 机器，或有 qemu binfmt 的机器）；本机没有，见任务 10。
# shellcheck source=lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
set -euo pipefail
ARCH="${1:?用法：build-desktop-rootfs.sh <amd64|arm64>}"
CD_VER="v1.7.8-1-20261201"
case "$ARCH" in
  amd64) DEB_SHA=bcc14e74517aa5a3f2a7560d9ac67f00a9d8977d976306a42df7da4e0c258528 ;;
  arm64) DEB_SHA=7d8f1918d49545be8e18ad34d2680ce3e5912195fc2dda7567fef2f63cc7a4ac ;;
  *) die "不支持的架构：$ARCH" ;;
esac
DEB="crossdesk-virtual-desktop-xfce-linux-${ARCH}-${CD_VER}.deb"
DEB_URL="https://github.com/kunkundi/crossdesk/releases/download/${CD_VER}/${DEB}"
WORK="${DESKTOP_WORK:-/var/tmp/crossdesk-fnos/desktop-${ARCH}}"
ROOTFS="${WORK}/rootfs"
OUT="${BUILD_DIR}/desktop-${ARCH}"
mkdir -p "${BUILD_DIR}/debs" "$OUT"

if [ ! -f "${BUILD_DIR}/debs/${DEB}" ]; then
  log "下载 ${DEB}"
  curl -fsSL -o "${BUILD_DIR}/debs/${DEB}.part" "$DEB_URL"
  mv "${BUILD_DIR}/debs/${DEB}.part" "${BUILD_DIR}/debs/${DEB}"
fi
echo "${DEB_SHA}  ${BUILD_DIR}/debs/${DEB}" | sha256sum -c - >/dev/null || die "${DEB} 校验失败"

PACKAGES="ca-certificates,tzdata,locales,bubblewrap,bsdutils,procps,dbus,dbus-x11,xauth,xvfb,xfce4,xfce4-terminal,x11-xserver-utils"
PACKAGES="${PACKAGES},fonts-noto-cjk,fcitx5,fcitx5-chinese-addons,libxkbcommon-x11-0,libxkbcommon0,libgl1-mesa-dri,libegl-mesa0,libglx-mesa0"

if [ ! -f "${ROOTFS}/.built" ]; then
  log "生成 rootfs（${ARCH}）：${ROOTFS}"
  sudo rm -rf "$ROOTFS"; sudo mkdir -p "$WORK"
  sudo cp "${BUILD_DIR}/debs/${DEB}" "${WORK}/crossdesk.deb"
  sudo mmdebstrap --mode=root --variant=apt --arch="$ARCH" \
    --aptopt='APT::Install-Recommends "false"' \
    --include="$PACKAGES" \
    --keyring=/usr/share/keyrings/debian-archive-keyring.gpg \
    --dpkgopt='path-exclude=/usr/share/man/*' --dpkgopt='path-exclude=/usr/share/doc/*' --dpkgopt='path-exclude=/usr/share/info/*' \
    --customize-hook="copy-in ${WORK}/crossdesk.deb /tmp" \
    --customize-hook='chroot "$1" sh -c "DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends /tmp/crossdesk.deb && rm -f /tmp/crossdesk.deb"' \
    --customize-hook='chroot "$1" sh -c "printf \"zh_CN.UTF-8 UTF-8\nen_US.UTF-8 UTF-8\n\" > /etc/locale.gen && locale-gen"' \
    bookworm "$ROOTFS" \
    "deb http://deb.debian.org/debian bookworm main" \
    "deb http://deb.debian.org/debian bookworm-updates main" \
    "deb http://deb.debian.org/debian-security bookworm-security main"
  sudo touch "${ROOTFS}/.built"
fi

log "整理 rootfs"
sudo bash -e -o pipefail -c "
  cd '${ROOTFS}'
  mkdir -p home/cddesk mnt opt/fnos
  for f in resolv.conf hosts timezone localtime passwd group machine-id; do rm -f etc/\$f; touch etc/\$f; done
  rm -rf dev && mkdir dev
  find . -xdev \\( -type b -o -type c -o -type p -o -type s \\) -delete
  rm -rf var/cache/* var/lib/apt/lists/* var/log/*
  find usr/share/locale -mindepth 1 -maxdepth 1 ! -name 'zh_CN' ! -name 'zh_TW' ! -name 'en*' ! -name 'locale.alias' -exec rm -rf {} +
  find . -xdev -perm /6000 -type f -exec chmod ug-s {} +
  rm -f .built.tmp
"
sudo python3 "${FNOS_DIR}/scripts/tools/fix_links.py" "$ROOTFS"
[ -x "${ROOTFS}/usr/bin/bwrap" ] || die "rootfs 里没有 bwrap"
[ -x "${ROOTFS}/usr/lib/crossdesk/crossdesk-bin" ] || die "rootfs 里没有 crossdesk"

log "打包 rootfs.tgz"
sudo tar --numeric-owner --exclude=./.built -C "$ROOTFS" -czf "${OUT}/rootfs.tgz.part" .
sudo chown "$(id -u):$(id -g)" "${OUT}/rootfs.tgz.part"
mv "${OUT}/rootfs.tgz.part" "${OUT}/rootfs.tgz"
echo "cd-${ARCH}-$(date -u +%Y%m%d%H%M%S)" > "${OUT}/rootfs.id"
log "完成：${OUT}/rootfs.tgz（$(du -h --apparent-size "${OUT}/rootfs.tgz" | cut -f1)），id $(cat "${OUT}/rootfs.id")"
```

- [ ] **步骤 3：运行并检查**

运行：`bash fnos/scripts/build-desktop-rootfs.sh amd64`
预期：
- 最后一行打印 `完成：…/rootfs.tgz（约 250–350M），id cd-amd64-…`；
- `fix_links.py` 打印摘要，退出码 0。

- [ ] **步骤 4：shellcheck 并提交**

```bash
shellcheck -x fnos/scripts/build-desktop-rootfs.sh
git add fnos/scripts/build-desktop-rootfs.sh fnos/scripts/tools/fix_links.py fnos/.gitignore
git commit -m "[fnos] desktop: rootfs build from official CrossDesk deb (pinned sha256)"
```

### 任务 2：rootfs 冒烟测试

**文件：**
- 创建：`fnos/scripts/tests/desktop-rootfs-smoke.sh`

- [ ] **步骤 1：写测试**

```bash
#!/bin/bash
# 在 bwrap 里起无头 Xfce + CrossDesk，60 秒内必须拿到设备 ID（需要能连官方服务器）。
# 用法：desktop-rootfs-smoke.sh [rootfs 目录]（默认 /var/tmp/crossdesk-fnos/desktop-amd64/rootfs）
set -u
R="${1:-/var/tmp/crossdesk-fnos/desktop-amd64/rootfs}"
T="$(mktemp -d)"; trap 'kill "$feeder" 2>/dev/null; rm -rf "$T"' EXIT
mkdir -p "$T/home"; mkfifo "$T/in"
printf 'root:x:0:0:root:/root:/bin/sh\ncddesk:x:%s:%s::/home/cddesk:/bin/bash\n' "$(id -u)" "$(id -g)" > "$T/passwd"
printf 'root:x:0:\ncddesk:x:%s:\n' "$(id -g)" > "$T/group"
( sleep 40; echo status; sleep 3; echo quit; sleep 30 ) > "$T/in" & feeder=$!
timeout 70 env -i PATH=/usr/bin:/bin bwrap --unshare-user --ro-bind "$R" / --bind "$T/home" /home/cddesk \
  --ro-bind "$T/passwd" /etc/passwd --ro-bind "$T/group" /etc/group --proc /proc --dev /dev --tmpfs /tmp --tmpfs /run \
  --ro-bind /etc/resolv.conf /etc/resolv.conf --share-net --die-with-parent \
  --setenv HOME /home/cddesk --setenv USER cddesk --setenv LANG zh_CN.UTF-8 \
  script -qfec "crossdesk --headless-size 1280x720 --headless-session startxfce4" /dev/null < "$T/in" > "$T/out" 2>&1
rc=$?
out="$(sed 's/\x1b\[[0-9;]*[a-zA-Z]//g; s/\r//g' "$T/out")"
echo "$out" | tail -12
[ "$rc" = 0 ] || { echo "FAIL: 退出码 $rc"; exit 1; }
echo "$out" | grep -Eq '^设备 ID: [0-9]+' || { echo "FAIL: 没拿到设备 ID"; exit 1; }
echo "$out" | grep -Eq '^连接密码: [A-Za-z0-9]{6}$' || { echo "FAIL: 没拿到密码"; exit 1; }
echo PASS
```

- [ ] **步骤 2：运行**

运行：`bash fnos/scripts/tests/desktop-rootfs-smoke.sh`
预期：输出里有 `设备 ID: <数字>`、`连接密码: <6 位>`，最后一行 `PASS`。退出码 134 说明缺运行时库，回任务 1 补包。

- [ ] **步骤 3：提交**

```bash
git add fnos/scripts/tests/desktop-rootfs-smoke.sh
git commit -m "[fnos] desktop: rootfs smoke test (headless id/password via pty)"
```

### 任务 3：控制台输出解析（Go）

**文件：**
- 创建：`fnos/proxy/console.go`
- 测试：`fnos/proxy/console_test.go`

- [ ] **步骤 1：写失败的测试**

```go
package main

import "testing"

func TestParseConsoleTakesLatestBlock(t *testing.T) {
	text := "CrossDesk 无头控制台\r\n\x1b[0m状态: 未连接服务器\r\n设备 ID: 等待分配\r\n连接密码: 等待分配\r\n" +
		"\n状态: 在线\n设备 ID: 319332049\n连接密码: juHD0C\nstatus\n"
	got := ParseConsole(text)
	want := ConsoleStatus{Known: true, Online: true, ID: "319332049", Password: "juHD0C"}
	if got != want {
		t.Fatalf("%+v", got)
	}
}

func TestParseConsoleWaitingAndOffline(t *testing.T) {
	got := ParseConsole("状态: 未连接服务器\n设备 ID: 等待分配\n连接密码: 等待分配\n")
	if !got.Known || got.Online || got.ID != "" || got.Password != "" {
		t.Fatalf("%+v", got)
	}
	if got := ParseConsole("随便什么\n"); got.Known {
		t.Fatalf("%+v", got)
	}
}

func TestParseConsoleRejectsBadValues(t *testing.T) {
	got := ParseConsole("状态: 在线\n设备 ID: 12<script>\n连接密码: 1234567\n")
	if got.ID != "" || got.Password != "" {
		t.Fatalf("不合法的值不应采用：%+v", got)
	}
}
```

- [ ] **步骤 2：运行确认失败**

运行：`cd fnos/proxy && PATH=/config/.local/go/bin:$PATH go test -run ParseConsole ./...`
预期：编译失败，`undefined: ParseConsole`。

- [ ] **步骤 3：实现**

```go
package main

import (
	"regexp"
	"strings"
)

// ConsoleStatus 是从 CrossDesk 无头控制台输出里解析出的最新状态。
// 控制台在 LANG=zh_CN.UTF-8 下输出中文标签（localization_data.h 的 console_*）。
type ConsoleStatus struct {
	Known    bool   `json:"known"`    // 至少见过一次“状态:”行
	Online   bool   `json:"online"`   // 状态: 在线
	ID       string `json:"id"`       // 设备 ID，未分配为空
	Password string `json:"password"` // 连接密码（6 位字母数字），未分配为空
}

var (
	reANSI    = regexp.MustCompile(`\x1b\[[0-9;?]*[A-Za-z]`)
	reID      = regexp.MustCompile(`^[0-9A-Za-z_-]{1,32}$`)
	rePwdVal  = regexp.MustCompile(`^[A-Za-z0-9]{6}$`)
)

// ParseConsole 按出现顺序扫描所有行，后出现的状态块覆盖前面的。
func ParseConsole(text string) ConsoleStatus {
	var st ConsoleStatus
	for _, line := range strings.Split(reANSI.ReplaceAllString(text, ""), "\n") {
		line = strings.TrimSpace(strings.TrimRight(line, "\r"))
		key, val, ok := strings.Cut(line, ": ")
		if !ok {
			continue
		}
		switch key {
		case "状态":
			st = ConsoleStatus{Known: true, Online: val == "在线"}
		case "设备 ID":
			if reID.MatchString(val) {
				st.ID = val
			}
		case "连接密码":
			if rePwdVal.MatchString(val) {
				st.Password = val
			}
		}
	}
	return st
}
```

注意：“状态”行开启一个新块并清空 ID 和密码，这样状态块之间不会串值。`等待分配` 不匹配正则，所以保持为空。

- [ ] **步骤 4：运行确认通过**

运行：`cd fnos/proxy && PATH=/config/.local/go/bin:$PATH go test -run ParseConsole -v ./...`
预期：3 个测试 PASS。

- [ ] **步骤 5：提交**

```bash
git add fnos/proxy/console.go fnos/proxy/console_test.go
git commit -m "[fnos] proxy: parse CrossDesk headless console status"
```

### 任务 4：被控端状态页 API（Go）

**文件：**
- 创建：`fnos/proxy/desktop.go`
- 测试：`fnos/proxy/desktop_test.go`
- 修改：`fnos/proxy/main.go`（按 `PROXY_MODE` 选路由）

接口（都在网关前缀 `/app/crossdesk-desktop` 之下）：

| 方法 路径 | 权限 | 说明 |
|---|---|---|
| GET `/` | 所有人 | 302 到 `<前缀>/status/` |
| GET `/status/*` | 所有人 | 状态页静态文件（`STATUS_HTML_DIR`） |
| GET `/status/api/info` | 所有人 | `{isAdmin, state, console:{known,online,id,password}, settings, logTail}`；**非管理员拿不到 password 和 logTail** |
| POST `/status/api/password` | 管理员 | `{"password":"abc123"}` 或 `{"random":true}`，写进控制台 FIFO |
| POST `/status/api/settings` | 管理员 | 改 `CDD_SIZE/CDD_SERVER/CDD_HOST/CDD_PORT/CDD_CA`，保存后异步 restart |
| POST `/status/api/action` | 管理员 | `start|stop|restart`，异步 |

- [ ] **步骤 1：写失败的测试**

```go
package main

import (
	"bufio"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
)

type fakeDesktopCtl struct{ actions []string }

func (f *fakeDesktopCtl) Run(a string) error           { f.actions = append(f.actions, a); return nil }
func (f *fakeDesktopCtl) Status() map[string]string    { return map[string]string{"desktop": "running"} }

func newTestDesktop(t *testing.T) (*DesktopAPI, *fakeDesktopCtl, string) {
	dir := t.TempDir()
	os.WriteFile(filepath.Join(dir, "settings.env"), []byte("CDD_SIZE=1920x1080\nCDD_SERVER=official\nCDD_HOST=\nCDD_PORT=\n"), 0o600)
	os.WriteFile(filepath.Join(dir, "console.log"), []byte("状态: 在线\n设备 ID: 123456789\n连接密码: abc123\n"), 0o600)
	ctl := &fakeDesktopCtl{}
	return &DesktopAPI{
		SettingsFile: filepath.Join(dir, "settings.env"), ConsoleLog: filepath.Join(dir, "console.log"),
		ConsoleFIFO: filepath.Join(dir, "console.in"), CADir: filepath.Join(dir, "ca"),
		LogFile: filepath.Join(dir, "app.log"), Ctl: ctl,
	}, ctl, dir
}

func doReq(h http.Handler, method, path, body string, admin bool) *httptest.ResponseRecorder {
	r := httptest.NewRequest(method, path, strings.NewReader(body))
	if admin {
		r.Header.Set("X-Trim-Isadmin", "true")
	}
	rr := httptest.NewRecorder()
	h.ServeHTTP(rr, r)
	return rr
}

func TestDesktopInfoHidesPasswordFromNonAdmin(t *testing.T) {
	api, _, _ := newTestDesktop(t)
	var j struct {
		Console ConsoleStatus `json:"console"`
		LogTail []string      `json:"logTail"`
	}
	json.Unmarshal(doReq(api, "GET", "/status/api/info", "", false).Body.Bytes(), &j)
	if j.Console.ID != "123456789" || j.Console.Password != "" || j.LogTail != nil {
		t.Fatalf("%+v", j)
	}
	json.Unmarshal(doReq(api, "GET", "/status/api/info", "", true).Body.Bytes(), &j)
	if j.Console.Password != "abc123" {
		t.Fatalf("%+v", j)
	}
}

func TestDesktopPasswordWritesConsoleCommand(t *testing.T) {
	api, _, _ := newTestDesktop(t)
	if rr := doReq(api, "POST", "/status/api/password", `{"password":"Xy12ab"}`, true); rr.Code != 503 {
		t.Fatalf("FIFO 不存在时应 503，实际 %d", rr.Code)
	}
	if err := syscall.Mkfifo(api.ConsoleFIFO, 0o600); err != nil {
		t.Fatal(err)
	}
	f, _ := os.OpenFile(api.ConsoleFIFO, os.O_RDWR, 0) // 模拟 launch.sh 持有的读端
	defer f.Close()
	if rr := doReq(api, "POST", "/status/api/password", `{"password":"Xy12ab"}`, true); rr.Code != 200 {
		t.Fatalf("%d %s", rr.Code, rr.Body.String())
	}
	if rr := doReq(api, "POST", "/status/api/password", `{"random":true}`, true); rr.Code != 200 {
		t.Fatal(rr.Code)
	}
	sc := bufio.NewScanner(f)
	sc.Scan()
	if sc.Text() != "password Xy12ab" {
		t.Fatal(sc.Text())
	}
	sc.Scan()
	if sc.Text() != "random" {
		t.Fatal(sc.Text())
	}
	for _, bad := range []string{`{"password":"12345"}`, `{"password":"abc12\n"}`, `{"password":"abc 12"}`} {
		if rr := doReq(api, "POST", "/status/api/password", bad, true); rr.Code != 400 {
			t.Fatalf("%s 应 400，实际 %d", bad, rr.Code)
		}
	}
	if rr := doReq(api, "POST", "/status/api/password", `{"random":true}`, false); rr.Code != 403 {
		t.Fatal(rr.Code)
	}
}

func TestDesktopSettingsValidateSaveRestart(t *testing.T) {
	api, ctl, dir := newTestDesktop(t)
	ok := `{"CDD_SERVER":"custom","CDD_HOST":"nas.example.com","CDD_PORT":"9099","CDD_SIZE":"1600x900"}`
	if rr := doReq(api, "POST", "/status/api/settings", ok, true); rr.Code != 200 {
		t.Fatalf("%d %s", rr.Code, rr.Body.String())
	}
	b, _ := os.ReadFile(filepath.Join(dir, "settings.env"))
	for _, want := range []string{"CDD_SERVER=custom", "CDD_HOST=nas.example.com", "CDD_PORT=9099", "CDD_SIZE=1600x900"} {
		if !strings.Contains(string(b), want) {
			t.Fatalf("缺 %s：%s", want, b)
		}
	}
	if len(ctl.actions) != 1 || ctl.actions[0] != "restart" {
		t.Fatal(ctl.actions)
	}
	for _, bad := range []string{
		`{"CDD_SERVER":"custom","CDD_HOST":"","CDD_PORT":"9099"}`,
		`{"CDD_HOST":"a;b"}`, `{"CDD_PORT":"70000"}`, `{"CDD_SIZE":"1921x1080"}`, `{"CDD_SIZE":"100x100"}`,
		`{"CDD_SERVER":"evil"}`, `{"CDD_CA":"not a cert"}`, `{"OTHER":"x"}`,
	} {
		if rr := doReq(api, "POST", "/status/api/settings", bad, true); rr.Code != 400 {
			t.Fatalf("%s 应 400，实际 %d", bad, rr.Code)
		}
	}
	ca := `{"CDD_CA":"-----BEGIN CERTIFICATE-----\nMIIB\n-----END CERTIFICATE-----\n"}`
	if rr := doReq(api, "POST", "/status/api/settings", ca, true); rr.Code != 200 {
		t.Fatalf("%d %s", rr.Code, rr.Body.String())
	}
	if b, _ := os.ReadFile(filepath.Join(dir, "ca", "extra.pem")); !strings.HasPrefix(string(b), "-----BEGIN CERTIFICATE-----") {
		t.Fatal(string(b))
	}
	if rr := doReq(api, "POST", "/status/api/settings", `{"CDD_CA":""}`, true); rr.Code != 200 {
		t.Fatal(rr.Code)
	}
	if _, err := os.Stat(filepath.Join(dir, "ca", "extra.pem")); !os.IsNotExist(err) {
		t.Fatal("CDD_CA 为空应删除 extra.pem")
	}
}
```

- [ ] **步骤 2：运行确认失败**

运行：`cd fnos/proxy && PATH=/config/.local/go/bin:$PATH go test -run Desktop ./...`
预期：编译失败，`undefined: DesktopAPI`。

- [ ] **步骤 3：实现 desktop.go**

```go
package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"syscall"
)

// DesktopAPI 是 crossdesk-desktop 状态页的后端。
// 控制台命令写进 ConsoleFIFO（launch.sh 把它接到 CrossDesk 无头控制台的 stdin），
// 状态从 ConsoleLog（script 记录的控制台输出）解析。
type DesktopAPI struct {
	SettingsFile string
	ConsoleLog   string
	ConsoleFIFO  string
	CADir        string
	LogFile      string
	Ctl          Controller
	mu           sync.Mutex
}

var (
	desktopKeys  = []string{"CDD_SIZE", "CDD_SERVER", "CDD_HOST", "CDD_PORT"}
	reSize       = regexp.MustCompile(`^([0-9]{3,4})x([0-9]{3,4})$`)
	reDeskHost       = regexp.MustCompile(`^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$`)
	errNoConsole = errors.New("桌面没有运行")
)

func validSize(v string) bool {
	m := reSize.FindStringSubmatch(v)
	if m == nil {
		return false
	}
	w, _ := strconv.Atoi(m[1])
	h, _ := strconv.Atoi(m[2])
	return w%2 == 0 && h%2 == 0 && w >= 320 && h >= 320 && w <= 8192 && h <= 8192
}

// ValidateDesktop 校验一次更新合并后的完整配置。
func ValidateDesktop(upd, cur map[string]string) error {
	m := map[string]string{}
	for _, k := range desktopKeys {
		m[k] = cur[k]
	}
	for k, v := range upd {
		if k == "CDD_CA" {
			continue
		}
		known := false
		for _, dk := range desktopKeys {
			known = known || dk == k
		}
		if !known {
			return fmt.Errorf("不支持的设置：%s", k)
		}
		m[k] = strings.TrimSpace(v)
	}
	if !validSize(m["CDD_SIZE"]) {
		return errors.New("分辨率格式为 宽x高，偶数，320～8192")
	}
	switch m["CDD_SERVER"] {
	case "official":
	case "custom":
		if !reDeskHost.MatchString(m["CDD_HOST"]) {
			return errors.New("请填写服务器地址（域名或 IP）")
		}
		if p, err := strconv.Atoi(m["CDD_PORT"]); err != nil || p < 1 || p > 65535 {
			return errors.New("端口应为 1～65535")
		}
	default:
		return errors.New("服务器只能选 official 或 custom")
	}
	if m["CDD_HOST"] != "" && !reDeskHost.MatchString(m["CDD_HOST"]) {
		return errors.New("服务器地址不合法")
	}
	if ca, ok := upd["CDD_CA"]; ok && ca != "" {
		ca = strings.TrimSpace(ca)
		if len(ca) > 16*1024 || !strings.HasPrefix(ca, "-----BEGIN CERTIFICATE-----") || !strings.HasSuffix(ca, "-----END CERTIFICATE-----") {
			return errors.New("根证书应为 PEM 格式（-----BEGIN CERTIFICATE----- 开头），不超过 16 KB")
		}
	}
	return nil
}

// ConsoleSend 把一行命令写进控制台 FIFO。没有读端（桌面没运行）时返回 errNoConsole。
func (a *DesktopAPI) ConsoleSend(line string) error {
	f, err := os.OpenFile(a.ConsoleFIFO, os.O_WRONLY|syscall.O_NONBLOCK, 0)
	if err != nil {
		return errNoConsole
	}
	defer f.Close()
	_, err = f.Write([]byte(line + "\n"))
	return err
}

func (a *DesktopAPI) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	switch {
	case r.URL.Path == "/status/api/info" && r.Method == http.MethodGet:
		a.info(w, r)
	case r.URL.Path == "/status/api/password" && r.Method == http.MethodPost:
		a.password(w, r)
	case r.URL.Path == "/status/api/settings" && r.Method == http.MethodPost:
		a.settings(w, r)
	case r.URL.Path == "/status/api/action" && r.Method == http.MethodPost:
		a.action(w, r)
	default:
		writeJSON(w, http.StatusNotFound, map[string]string{"error": "not found"})
	}
}

func (a *DesktopAPI) info(w http.ResponseWriter, r *http.Request) {
	s, err := ParseSettings(a.SettingsFile)
	if err != nil {
		writeJSON(w, 500, map[string]string{"error": err.Error()})
		return
	}
	admin := isAdmin(r)
	cs := ParseConsole(strings.Join(tail(a.ConsoleLog, 400), "\n"))
	out := map[string]any{"isAdmin": admin, "state": a.Ctl.Status()["desktop"], "settings": map[string]string{}}
	view := out["settings"].(map[string]string)
	for _, k := range desktopKeys {
		view[k] = s[k]
	}
	_, caErr := os.Stat(filepath.Join(a.CADir, "extra.pem"))
	view["CDD_CA_SET"] = strconv.FormatBool(caErr == nil)
	if !admin {
		cs.Password = ""
	} else {
		out["logTail"] = tail(a.LogFile, 200)
	}
	out["console"] = cs
	writeJSON(w, 200, out)
}

func (a *DesktopAPI) password(w http.ResponseWriter, r *http.Request) {
	if !isAdmin(r) {
		writeJSON(w, 403, map[string]string{"error": "需要飞牛管理员"})
		return
	}
	var req struct {
		Password string `json:"password"`
		Random   bool   `json:"random"`
	}
	if err := json.NewDecoder(io.LimitReader(r.Body, 4096)).Decode(&req); err != nil {
		writeJSON(w, 400, map[string]string{"error": "请求格式不对"})
		return
	}
	cmd := "random"
	if !req.Random {
		if !rePwdVal.MatchString(req.Password) {
			writeJSON(w, 400, map[string]string{"error": "密码应为 6 位字母或数字"})
			return
		}
		cmd = "password " + req.Password
	}
	if err := a.ConsoleSend(cmd); err != nil {
		code := 500
		if errors.Is(err, errNoConsole) {
			code = 503
		}
		writeJSON(w, code, map[string]string{"error": err.Error()})
		return
	}
	writeJSON(w, 200, map[string]string{"ok": "已提交，几秒后刷新可看到新密码"})
}

func (a *DesktopAPI) settings(w http.ResponseWriter, r *http.Request) {
	if !isAdmin(r) {
		writeJSON(w, 403, map[string]string{"error": "需要飞牛管理员"})
		return
	}
	var upd map[string]string
	if err := json.NewDecoder(io.LimitReader(r.Body, 64*1024)).Decode(&upd); err != nil {
		writeJSON(w, 400, map[string]string{"error": "请求格式不对"})
		return
	}
	a.mu.Lock()
	defer a.mu.Unlock()
	cur, err := ParseSettings(a.SettingsFile)
	if err != nil {
		writeJSON(w, 500, map[string]string{"error": err.Error()})
		return
	}
	if err := ValidateDesktop(upd, cur); err != nil {
		writeJSON(w, 400, map[string]string{"error": err.Error()})
		return
	}
	if ca, ok := upd["CDD_CA"]; ok {
		delete(upd, "CDD_CA")
		p := filepath.Join(a.CADir, "extra.pem")
		if ca == "" {
			os.Remove(p)
		} else {
			os.MkdirAll(a.CADir, 0o700)
			if err := os.WriteFile(p+".tmp", []byte(strings.TrimSpace(ca)+"\n"), 0o600); err == nil {
				err = os.Rename(p+".tmp", p)
			}
			if err != nil {
				writeJSON(w, 500, map[string]string{"error": err.Error()})
				return
			}
		}
	}
	for k, v := range upd {
		upd[k] = strings.TrimSpace(v)
	}
	if len(upd) > 0 {
		if err := WriteSettings(a.SettingsFile, cur, upd); err != nil {
			writeJSON(w, 500, map[string]string{"error": err.Error()})
			return
		}
	}
	if err := a.Ctl.Run("restart"); err != nil {
		writeJSON(w, 500, map[string]string{"error": "已保存，但重启失败：" + err.Error()})
		return
	}
	writeJSON(w, 200, map[string]string{"ok": "已保存，桌面正在重启"})
}

func (a *DesktopAPI) action(w http.ResponseWriter, r *http.Request) {
	if !isAdmin(r) {
		writeJSON(w, 403, map[string]string{"error": "需要飞牛管理员"})
		return
	}
	var req struct{ Action string }
	if err := json.NewDecoder(io.LimitReader(r.Body, 4096)).Decode(&req); err != nil {
		writeJSON(w, 400, map[string]string{"error": "请求格式不对"})
		return
	}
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
	writeJSON(w, 200, map[string]string{"ok": req.Action + " 已提交"})
}

// DesktopRouter：/ → 状态页；/status/api/* → API；/status/* → 静态文件。
type DesktopRouter struct {
	Prefix  string
	API     *DesktopAPI
	PageDir string
}

func (rt *DesktopRouter) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	p := strings.TrimPrefix(r.URL.Path, rt.Prefix)
	switch {
	case p == "" || p == "/":
		http.Redirect(w, r, rt.Prefix+"/status/", http.StatusFound)
	case strings.HasPrefix(p, "/status/api/"):
		c := r.Clone(r.Context())
		c.URL.Path = p
		rt.API.ServeHTTP(w, c)
	case strings.HasPrefix(p, "/status/"):
		http.StripPrefix(rt.Prefix+"/status", http.FileServer(noListFS{http.Dir(rt.PageDir)})).ServeHTTP(w, r)
	default:
		http.NotFound(w, r)
	}
}
```

`ShellCtl.Status()` 读的是服务端的两个状态文件。被控端要读 `desktop.state`，所以给 `ShellCtl` 加一个字段 `Names []string`，为空时沿用原来的 `crossdesk_server`、`turnserver`。修改 `fnos/proxy/api.go` 的 `ShellCtl`：

```go
type ShellCtl struct {
	CtlCmd, RunDir, LogFile string
	Names                   []string // 要报告状态的服务名；为空时用服务端的 crossdesk_server、turnserver
}

func (s ShellCtl) Status() map[string]string {
	names := s.Names
	if len(names) == 0 {
		names = []string{"crossdesk_server", "turnserver"}
	}
	out := map[string]string{}
	for _, n := range names {
		b, err := os.ReadFile(filepath.Join(s.RunDir, n+".state"))
		if err != nil {
			out[n] = "stopped"
			continue
		}
		out[n] = strings.TrimSpace(string(b))
	}
	return out
}
```

- [ ] **步骤 4：main.go 按模式选路由**

把 `fnos/proxy/main.go` 里构造 `api`、`rt` 的部分换成：

```go
	var handler http.Handler
	if os.Getenv("PROXY_MODE") == "desktop" {
		run := mustEnv("RUN_DIR")
		handler = &DesktopRouter{
			Prefix:  mustEnv("GATEWAY_PREFIX"),
			PageDir: mustEnv("STATUS_HTML_DIR"),
			API: &DesktopAPI{
				SettingsFile: mustEnv("SETTINGS_FILE"),
				ConsoleLog:   mustEnv("CONSOLE_LOG"),
				ConsoleFIFO:  filepath.Join(run, "console.in"),
				CADir:        mustEnv("CA_DIR"),
				LogFile:      mustEnv("LOG_FILE"),
				Ctl:          ShellCtl{CtlCmd: mustEnv("CTL_CMD"), RunDir: run, LogFile: mustEnv("LOG_FILE"), Names: []string{"desktop"}},
			},
		}
	} else {
		// 原有服务端逻辑：构造 api、rt，handler = rt
	}
```

之后的 `http.Serve(ln, rt)` 改成 `http.Serve(ln, handler)`。文件头注释补上被控端模式的环境变量：`PROXY_MODE=desktop STATUS_HTML_DIR CONSOLE_LOG CA_DIR`。

- [ ] **步骤 5：运行全部测试**

运行：`cd fnos/proxy && PATH=/config/.local/go/bin:$PATH gofmt -l . && go vet ./... && go test -race -count=1 ./...`
预期：`gofmt -l` 无输出，`ok crossdesk-fnos-proxy`。

- [ ] **步骤 6：提交**

```bash
git add fnos/proxy
git commit -m "[fnos] proxy: desktop mode (status, password via console FIFO, settings, actions)"
```

### 任务 5：fpk 骨架

**文件：** `fnos/crossdesk-desktop/` 下的 manifest、`.sc`、`config/*`、`wizard/*`、`app/ui/config`、图标。

- [ ] **步骤 1：manifest**

```
appname               = crossdesk-desktop
version               = 1.7.8-cob.1
display_name          = CrossDesk 远程桌面
desc                  = 把 NAS 变成可被远程控制的 Xfce 桌面（CrossDesk 被控端）
platform              = x86
source                = thirdparty
maintainer            = Cob
distributor           = Cob
micro_app             = true
install_type          = root
os_min_version        = 1.1.3100
desktop_uidir         = ui
desktop_applaunchname = crossdesk-desktop.main
ctl_stop              = true
checkport             = false
disable_authorization_path = false
```

`disable_authorization_path=false`：要让应用设置里出现“文件夹授权”。

- [ ] **步骤 2：crossdesk-desktop.sc**

```
[crossdesk-desktop]
title="CrossDesk 远程桌面"
desc="局域网直连与点对点媒体端口"
port_forward="yes"
src.ports="52888/tcp,52888/udp,52890:52990/udp"
dst.ports="52888/tcp,52888/udp,52890:52990/udp"
```

- [ ] **步骤 3：config/privilege 与 config/resource**

```json
{
  "defaults": { "run-as": "user" },
  "username": "cddesk",
  "groupname": "cddesk"
}
```

```json
{
  "port-config": { "protocol-file": "crossdesk-desktop.sc" },
  "data-share": {
    "shares": [
      { "name": "CrossDesk", "permission": { "rw": ["cddesk"] } }
    ]
  }
}
```

- [ ] **步骤 4：wizard/install、wizard/uninstall**

`wizard/install`：

```json
[
  {
    "stepTitle": "安装说明",
    "items": [
      { "type": "tips", "helpText": "安装包含一个约 700 MB 的 Debian 桌面环境，首次启动会先解压，需要一两分钟。装好后在飞牛桌面打开“CrossDesk 远程桌面”查看设备 ID 和密码。要访问 NAS 上的其他文件夹，请在“应用设置 → 文件夹授权”里添加，桌面里在 /mnt 下。" }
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
        "field": "cdd_delete_data",
        "label": "同时删除桌面主目录、设置和设备身份（不可恢复；关闭则保留，重装后设备 ID 不变）",
        "initValue": "false"
      }
    ]
  }
]
```

- [ ] **步骤 5：app/ui/config 和图标**

```json
{
  ".url": {
    "crossdesk-desktop.main": {
      "title": "CrossDesk 远程桌面",
      "icon": "images/cdd1_{0}.png",
      "type": "iframe",
      "protocol": "",
      "gatewayPrefix": "/app/crossdesk-desktop",
      "gatewaySocket": "app.sock",
      "url": "/app/crossdesk-desktop",
      "allUsers": true,
      "control": { "accessPerm": "readonly" }
    }
  }
}
```

```bash
D=fnos/crossdesk-desktop
mkdir -p $D/config $D/wizard $D/cmd $D/app/ui/images
cp apps/desktop/resources/linux/crossdesk_64x64.png $D/ICON.PNG
cp apps/desktop/resources/linux/crossdesk_256x256.png $D/ICON_256.PNG
cp apps/desktop/resources/linux/crossdesk_64x64.png $D/app/ui/images/cdd1_64.png
cp apps/desktop/resources/linux/crossdesk_256x256.png $D/app/ui/images/cdd1_256.png
```

- [ ] **步骤 6：提交**

```bash
git add fnos/crossdesk-desktop
git commit -m "[fnos] crossdesk-desktop fpk skeleton (manifest, ports, privilege, wizards, ui)"
```

### 任务 6：生命周期脚本与沙箱启动

**文件：**
- 创建：`fnos/crossdesk-desktop/cmd/common.sh`、`cmd/launch.sh`、`cmd/mounts.sh`、`cmd/main`
- 创建：`cmd/install_callback`、`cmd/upgrade_callback`、`cmd/uninstall_init`、`cmd/uninstall_callback`、`cmd/install_init`、`cmd/upgrade_init`、`cmd/config_init`、`cmd/config_callback`
- 测试：`fnos/scripts/tests/desktop-cmd-test.sh`

- [ ] **步骤 1：mounts.sh**

```bash
cp /workspace/Personal/fnos.fpk.wechat/fnos/app/bin/mounts.sh fnos/crossdesk-desktop/cmd/mounts.sh
```

- [ ] **步骤 2：common.sh**

```bash
#!/bin/bash
# shellcheck disable=SC2034  # 变量由 source 本文件的脚本使用
# crossdesk-desktop 公共变量和函数
set -u
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:${PATH}"
case "$(uname -m)" in
  x86_64) FA=x86_64; LIBARCH=x86_64-linux-gnu ;;
  aarch64) FA=aarch64; LIBARCH=aarch64-linux-gnu ;;
  *) echo "不支持的架构：$(uname -m)" > "${TRIM_TEMP_LOGFILE:-/dev/stderr}"; exit 1 ;;
esac
CMD_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CTL_CMD="${CMD_DIR}/main"
APP="${TRIM_APPDEST}"
VAR="${TRIM_PKGVAR}"
SETTINGS="${VAR}/settings.env"
HOME_DIR="${VAR}/home"
CA_DIR="${VAR}/ca"
LOG_DIR="${VAR}/logs"
RUN_DIR="${VAR}/run"
LOG_FILE="${LOG_DIR}/app.log"
CONSOLE_LOG="${LOG_DIR}/console.log"
FIFO="${RUN_DIR}/console.in"
APP_SOCK="${APP}/app.sock"

log_msg() { echo "$(date '+%F %T') $*" >> "$LOG_FILE" 2>/dev/null; }

load_settings() {
  CDD_SIZE=1920x1080; CDD_SERVER=official; CDD_HOST=""; CDD_PORT=""
  # shellcheck disable=SC1090
  [ -f "$SETTINGS" ] && . "$SETTINGS"
  return 0
}

# rootfs.tgz 在安装后首次启动时解压到 ${VAR}/rootfs/<id>，其他 id 的旧目录删掉（升级后释放空间）。
ensure_rootfs() {
  local id archive base dest old
  id="$(cat "${APP}/rootfs.id")"
  [[ "$id" =~ ^[A-Za-z0-9._-]+$ && "$id" != .* ]] || { log_msg "rootfs.id 无效：$id"; return 1; }
  archive="${APP}/rootfs.tgz"; base="${VAR}/rootfs"; dest="${base}/${id}"
  if [ ! -f "${dest}/.complete" ]; then
    log_msg "解压运行环境 ${id}"
    rm -rf "$dest" "${dest}.partial"; mkdir -p "${dest}.partial"
    tar -xzf "$archive" -C "${dest}.partial" --no-same-owner --delay-directory-restore >> "$LOG_FILE" 2>&1 \
      || { rm -rf "${dest}.partial"; log_msg "解压运行环境失败"; return 1; }
    touch "${dest}.partial/.complete"; mv "${dest}.partial" "$dest"
    log_msg "运行环境 ${id} 解压完成"
  fi
  for old in "$base"/*; do [ "$old" = "$dest" ] || rm -rf "$old"; done
  ROOTFS="$dest"
  return 0
}

# 往控制台 FIFO 写一行命令；没有读端时立即失败（不阻塞）
console_send() {
  [ -p "$FIFO" ] || return 1
  timeout 2 bash -c 'printf "%s\n" "$1" > "$2"' _ "$1" "$FIFO"
}
```

- [ ] **步骤 3：launch.sh（前台运行，由 cmd/main 的监管循环调用）**

```bash
#!/bin/bash
# 宿主侧：在 bwrap 沙箱里运行 CrossDesk 无头桌面（前台，退出即桌面结束）。
# stdin 来自 run/console.in（FIFO，以读写方式打开，所以永远不会读到 EOF），
# 外面套 script 提供伪终端，控制台才会显示密码；输出写到 logs/console.log。
# shellcheck source=common.sh
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"
# shellcheck source=mounts.sh
. "${CMD_DIR}/mounts.sh"
set -eu
load_settings
ensure_rootfs || exit 1
LIBDIR="${ROOTFS}/usr/lib/${LIBARCH}"
LOADER="$(ls "${LIBDIR}"/ld-linux-*.so.* | head -n 1)"
mkdir -p "$HOME_DIR" "$RUN_DIR" "$CA_DIR"

uid="$(id -u)"; gid="$(id -g)"
printf 'root:x:0:0:root:/root:/bin/sh\ncddesk:x:%s:%s:CrossDesk:/home/cddesk:/bin/bash\n' "$uid" "$gid" > "${VAR}/passwd"
printf 'root:x:0:\ncddesk:x:%s:\n' "$gid" > "${VAR}/group"
[ -s "${VAR}/machine-id" ] || { od -An -tx1 -N16 /dev/urandom | tr -d ' \n'; echo; } > "${VAR}/machine-id"

# 额外信任的根证书：拼到 rootfs 的 CA 包后面，盖住沙箱里的 /etc/ssl/certs/ca-certificates.crt
ca_args=()
if [ -s "${CA_DIR}/extra.pem" ]; then
  cat "${ROOTFS}/etc/ssl/certs/ca-certificates.crt" "${CA_DIR}/extra.pem" > "${CA_DIR}/bundle.pem"
  ca_args=(--ro-bind "${CA_DIR}/bundle.pem" /etc/ssl/certs/ca-certificates.crt)
fi

# 共享文件夹（data-share）挂到 ~/NAS；文件夹授权里的目录挂到 /mnt/<名字>
SHARE="${TRIM_DATA_SHARE_PATHS:-}"; SHARE="${SHARE%%:*}"
mount_args=(--tmpfs /mnt)
[ -n "$SHARE" ] && [ -d "$SHARE" ] && mkdir -p "${HOME_DIR}/NAS" && mount_args+=(--bind "$SHARE" /home/cddesk/NAS)
while IFS=$'\t' read -r src dest; do mount_args+=(--bind "$src" "$dest"); done < <(accessible_mounts "$SHARE")

[ -p "$FIFO" ] || { rm -f "$FIFO"; mkfifo -m 600 "$FIFO"; }
: > "$CONSOLE_LOG"

# 服务器设置：在控制台读到之前先写进 FIFO（管道缓冲），顺序必须是 地址 → 端口 → 自托管开关
exec 3<> "$FIFO"
if [ "$CDD_SERVER" = custom ]; then
  printf 'settings set server_host %s\nsettings set server_port %s\nsettings set self_hosted on\n' "$CDD_HOST" "$CDD_PORT" >&3
else
  printf 'settings set self_hosted off\n' >&3
fi

unset LD_PRELOAD LD_LIBRARY_PATH
exec "$LOADER" --library-path "$LIBDIR" "${ROOTFS}/usr/bin/bwrap" \
  --unshare-user --unshare-ipc --unshare-uts --unshare-pid --new-session --die-with-parent \
  --hostname crossdesk-nas \
  --ro-bind "$ROOTFS" / --dev /dev --tmpfs /dev/shm --proc /proc \
  --tmpfs /tmp --tmpfs /run --tmpfs /var/tmp \
  --bind "$HOME_DIR" /home/cddesk "${mount_args[@]}" "${ca_args[@]}" \
  --ro-bind "${VAR}/passwd" /etc/passwd --ro-bind "${VAR}/group" /etc/group \
  --ro-bind "${VAR}/machine-id" /etc/machine-id \
  --ro-bind-try /etc/resolv.conf /etc/resolv.conf --ro-bind-try /etc/hosts /etc/hosts \
  --ro-bind-try /etc/localtime /etc/localtime --ro-bind-try /etc/timezone /etc/timezone \
  --clearenv --setenv HOME /home/cddesk --setenv USER cddesk --setenv LANG zh_CN.UTF-8 \
  --setenv PATH /usr/local/bin:/usr/bin:/bin \
  --setenv GTK_IM_MODULE fcitx --setenv QT_IM_MODULE fcitx --setenv XMODIFIERS @im=fcitx \
  --setenv MINIRTC_DIRECT_UDP_PORT_RANGE 52890-52990 \
  --chdir /home/cddesk \
  script -qfec "crossdesk --headless-size ${CDD_SIZE} --headless-session startxfce4" /dev/null \
  <&3 >> "$CONSOLE_LOG" 2>&1
```

- [ ] **步骤 4：cmd/main**

```bash
#!/bin/bash
# start | stop | restart | status
# 两个服务：proxy（状态页后端）和 desktop（launch.sh），各由一个监管循环运行：
# 异常退出最多重启 3 次（间隔 1、2、4 秒），之后 state 记 failed:<退出码>。
# stop：先往控制台发 quit，让 CrossDesk 正常退出，10 秒后整组结束。
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"
LAUNCH="${LAUNCH_CMD:-${CMD_DIR}/launch.sh}"
PROXY_BIN="${PROXY_BIN:-${APP}/bin/${FA}/crossdesk-fnos-proxy}"

# shellcheck disable=SC2329
supervise() {
  local name="$1"; shift
  local tries=0 delay=1 rc
  while :; do
    echo running > "${RUN_DIR}/${name}.state"
    "$@" >> "${LOG_DIR}/${name}.log" 2>&1
    rc=$?
    [ -f "${RUN_DIR}/stopping" ] && { echo stopped > "${RUN_DIR}/${name}.state"; exit 0; }
    log_msg "${name} 退出，退出码 ${rc}"
    if [ "$tries" -ge 3 ]; then echo "failed:${rc}" > "${RUN_DIR}/${name}.state"; exit 1; fi
    tries=$((tries + 1)); sleep "$delay"; delay=$((delay * 2))
  done
}
pid_alive() { [ -f "$1" ] && kill -0 "$(cat "$1" 2>/dev/null)" 2>/dev/null; }
start_one() {
  local name="$1"; shift
  local pidf="${RUN_DIR}/${name}.pid"
  pid_alive "$pidf" && return 0
  setsid bash -c "$(declare -f supervise log_msg); RUN_DIR='${RUN_DIR}' LOG_DIR='${LOG_DIR}' LOG_FILE='${LOG_FILE}'; supervise \"\$@\"" \
    _ "$name" "$@" < /dev/null > /dev/null 2>&1 9>&- &
  echo $! > "$pidf"
  log_msg "${name} 已启动（监管进程 $!）"
}
stop_one() {  # stop_one <名字> <优雅等待秒数>
  local name="$1" wait="$2" pidf="${RUN_DIR}/$1.pid" pid n=0
  if [ -f "$pidf" ]; then
    pid="$(cat "$pidf")"
    if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
      while kill -0 "$pid" 2>/dev/null && [ "$n" -lt "$wait" ]; do sleep 1; n=$((n + 1)); done
      kill -TERM -- "-${pid}" 2>/dev/null; sleep 1
      kill -KILL -- "-${pid}" 2>/dev/null
    fi
    rm -f "$pidf"
  fi
  echo stopped > "${RUN_DIR}/${name}.state"
}

do_start() {
  mkdir -p "$RUN_DIR" "$LOG_DIR" "$HOME_DIR" "$CA_DIR"
  rm -f "${RUN_DIR}/stopping"
  start_one proxy env PROXY_MODE=desktop GATEWAY_SOCKET="$APP_SOCK" GATEWAY_PREFIX=/app/crossdesk-desktop \
    SETTINGS_FILE="$SETTINGS" STATUS_HTML_DIR="${APP}/share/desktop-status" CONSOLE_LOG="$CONSOLE_LOG" \
    CA_DIR="$CA_DIR" LOG_FILE="$LOG_FILE" CTL_CMD="$CTL_CMD" RUN_DIR="$RUN_DIR" "$PROXY_BIN"
  start_one desktop bash "$LAUNCH"
}
do_stop() {
  mkdir -p "$RUN_DIR"; touch "${RUN_DIR}/stopping"
  if pid_alive "${RUN_DIR}/desktop.pid"; then console_send quit || true; stop_one desktop 10; else stop_one desktop 0; fi
  stop_one proxy 0
  rm -f "$APP_SOCK"
}
svc_state() {
  local s; s="$(cat "${RUN_DIR}/$1.state" 2>/dev/null || echo stopped)"
  case "$s" in failed:*) echo "$s" ;; running) pid_alive "${RUN_DIR}/$1.pid" && echo running || echo stopped ;; *) echo stopped ;; esac
}
do_status() { [ "$(svc_state proxy)" = running ] && [ "$(svc_state desktop)" = running ]; }
with_lock() {
  mkdir -p "$RUN_DIR"; exec 9> "${RUN_DIR}/cmd.lock"
  flock -w 60 9 || { log_msg "另一个操作正在进行"; exit 1; }
}
case "${1:-}" in
  start)   with_lock; do_start ;;
  stop)    with_lock; do_stop ;;
  restart) with_lock; do_stop; do_start ;;
  status)  do_status; exit $? ;;
  *) echo "用法：$0 start|stop|restart|status"; exit 1 ;;
esac
exit 0
```

- [ ] **步骤 5：回调**

`cmd/install_callback`（以应用用户身份运行）：

```bash
#!/bin/bash
# 首次安装 / 升级：建目录、写默认配置。rootfs 在 cmd/main start 时（launch.sh）按需解压。
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"
mkdir -p "$VAR" "$HOME_DIR" "$CA_DIR" "$LOG_DIR" "$RUN_DIR"
chmod 0750 "$VAR"
chmod g+wx "$APP" 2>/dev/null || true   # 代理要在应用目录下创建 app.sock
if [ ! -f "$SETTINGS" ]; then
  umask 077
  printf '# 由 crossdesk-desktop 状态页维护\nCDD_SIZE=1920x1080\nCDD_SERVER=official\nCDD_HOST=\nCDD_PORT=\n' > "$SETTINGS"
fi
exit 0
```

`cmd/upgrade_callback`：`exec "$(dirname "$0")/install_callback"`

`cmd/uninstall_init`：

```bash
#!/bin/bash
# 卸载前置：先停桌面，再按卸载向导决定是否删数据（只有明确选了删除才删；命令行流程没有向导答案）。
set -u
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:${PATH}"
"/var/apps/${TRIM_APPNAME:-crossdesk-desktop}/cmd/main" stop >/dev/null 2>&1 || true
if [ "${cdd_delete_data:-false}" = "true" ] && [ -n "${TRIM_PKGVAR:-}" ]; then
  rm -rf "${TRIM_PKGVAR:?}"/*
fi
exit 0
```

`cmd/uninstall_callback`：

```bash
#!/bin/bash
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"
rm -rf "$RUN_DIR" "$APP_SOCK"
exit 0
```

`cmd/install_init`、`cmd/upgrade_init`、`cmd/config_init`、`cmd/config_callback`：内容都是 `#!/bin/bash` 加 `exit 0`。

```bash
chmod +x fnos/crossdesk-desktop/cmd/*
```

- [ ] **步骤 6：写离线测试 desktop-cmd-test.sh**

```bash
#!/bin/bash
# shellcheck disable=SC2016
# crossdesk-desktop cmd/main 离线测试：假 launch（读 FIFO，收到 quit 退出）+ 假 proxy。
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
PKG="$(cd "$HERE/../../crossdesk-desktop" && pwd)"
T="$(mktemp -d)"
cleanup() { bash "$PKG/cmd/main" stop >/dev/null 2>&1; rm -rf "$T"; }
trap cleanup EXIT
export TRIM_APPDEST="$T/app" TRIM_PKGVAR="$T/var"
V="$TRIM_PKGVAR"; MAIN="$PKG/cmd/main"
mkdir -p "$TRIM_APPDEST" "$V"
printf '#!/bin/sh\nexec sleep 1000\n' > "$T/proxy"; chmod +x "$T/proxy"
cat > "$T/launch.sh" <<'EOF'
. "$(dirname "$MAIN_REAL")/common.sh"
[ -p "$FIFO" ] || mkfifo "$FIFO"
exec 3<> "$FIFO"
echo "状态: 在线" >> "$CONSOLE_LOG"; echo "设备 ID: 111222333" >> "$CONSOLE_LOG"; echo "连接密码: abc123" >> "$CONSOLE_LOG"
while read -r line <&3; do
  echo "收到 $line" >> "$CONSOLE_LOG"
  [ "$line" = quit ] && exit 0
  [ "$line" = crash ] && exit 7
done
EOF
export LAUNCH_CMD="$T/launch.sh" PROXY_BIN="$T/proxy" MAIN_REAL="$MAIN"
fail() { echo "FAIL: $1"; cat "$V/logs/app.log" "$V/logs/console.log" 2>/dev/null; exit 1; }
state() { cat "$V/run/$1.state" 2>/dev/null; }

echo "== 1. start 起 proxy 和 desktop，status 为 0"
bash "$MAIN" start || fail "start 非 0"; sleep 1
bash "$MAIN" status || fail "status 应为 0"
[ "$(state desktop)" = running ] || fail "desktop 应 running"

echo "== 2. 命令经 FIFO 送达"
. "$PKG/cmd/common.sh"
console_send "password Xy12ab" || fail "console_send 失败"; sleep 1
grep -q '收到 password Xy12ab' "$V/logs/console.log" || fail "FIFO 命令没送达"

echo "== 3. stop 先发 quit，desktop 正常退出"
bash "$MAIN" stop || fail "stop 非 0"
grep -q '收到 quit' "$V/logs/console.log" || fail "stop 应先发 quit"
bash "$MAIN" status && fail "停止后 status 应非 0"
[ "$(state desktop)" = stopped ] || fail "desktop 应 stopped"

echo "== 4. desktop 反复崩溃：failed:7"
bash "$MAIN" start; sleep 1
for i in 1 2 3 4; do console_send crash; sleep $((i + 1)); done
for i in $(seq 1 15); do case "$(state desktop)" in failed:*) break ;; esac; sleep 1; done
[ "$(state desktop)" = failed:7 ] || fail "应 failed:7，实际 $(state desktop)"
bash "$MAIN" status && fail "失败时 status 应非 0"
bash "$MAIN" stop
echo PASS
```

- [ ] **步骤 7：运行测试与 shellcheck**

运行：

```bash
bash fnos/scripts/tests/desktop-cmd-test.sh
shellcheck -x fnos/crossdesk-desktop/cmd/{common.sh,launch.sh,mounts.sh,main,install_callback,uninstall_init,uninstall_callback} fnos/scripts/tests/desktop-cmd-test.sh
```

预期：最后一行 `PASS`；shellcheck 无输出。

- [ ] **步骤 8：提交**

```bash
git add fnos/crossdesk-desktop/cmd fnos/scripts/tests/desktop-cmd-test.sh
git commit -m "[fnos] crossdesk-desktop lifecycle: bwrap launch with console FIFO, supervise, offline test"
```

### 任务 7：状态页前端

**文件：**
- 创建：`fnos/frontend/desktop-status/index.html`、`app.js`
- 样式：打包时复制 `fnos/frontend/server-config/style.css`（不另写）

- [ ] **步骤 1：index.html**

```html
<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>CrossDesk 远程桌面</title>
  <link rel="stylesheet" href="style.css">
</head>
<body>
  <header><h1>CrossDesk 远程桌面</h1><span id="badge" class="badge">读取中…</span></header>
  <main>
    <section class="card">
      <h2>连接这台 NAS</h2>
      <p class="muted">在另一台设备的 CrossDesk 里输入下面的设备 ID 和密码。</p>
      <div class="hint">
        <div><span class="label">设备 ID</span><code id="cid">—</code></div>
        <div><span class="label">密码</span><code id="cpwd">—</code></div>
        <button id="copy" type="button" class="secondary">复制</button>
      </div>
      <p id="server-line" class="muted"></p>
      <div class="links admin">
        <button id="btn-random" type="button" class="secondary">随机生成新密码</button>
        <input id="newpwd" maxlength="6" placeholder="6 位字母或数字" autocomplete="off">
        <button id="btn-setpwd" type="button" class="secondary">设为固定密码</button>
      </div>
    </section>
    <section class="card">
      <h2>设置</h2>
      <p id="admin-only" class="warn" hidden>需要飞牛管理员才能修改设置和查看密码。</p>
      <form id="form">
        <div class="row">
          <label>服务器
            <select id="CDD_SERVER"><option value="official">官方服务器</option><option value="custom">自建服务器</option></select>
          </label>
          <label>桌面分辨率<input id="CDD_SIZE" placeholder="1920x1080"></label>
        </div>
        <div class="row custom">
          <label>服务器地址<input id="CDD_HOST" placeholder="例如 nas.example.com" autocomplete="off"></label>
          <label>信令端口<input id="CDD_PORT" inputmode="numeric" placeholder="9099"></label>
        </div>
        <label class="custom">自签证书的根证书（自建服务器用自签证书时粘贴；留空不修改）
          <textarea id="CDD_CA" rows="4" placeholder="-----BEGIN CERTIFICATE-----"></textarea>
        </label>
        <p id="ca-state" class="muted custom"></p>
        <p class="muted">保存后桌面会重启，正在进行的远程连接会断开。</p>
        <button type="submit">保存</button>
      </form>
    </section>
    <section class="card">
      <h2>运行</h2>
      <div id="state" class="status"></div>
      <div class="links admin">
        <button id="btn-start" type="button" class="secondary">启动</button>
        <button id="btn-stop" type="button" class="secondary">停止</button>
        <button id="btn-restart" type="button" class="secondary">重启</button>
      </div>
      <details class="admin"><summary>最近日志</summary><pre id="log"></pre></details>
    </section>
  </main>
  <div id="toast" hidden></div>
  <script src="app.js"></script>
</body>
</html>
```

- [ ] **步骤 2：app.js**

```js
"use strict";
const $ = (id) => document.getElementById(id);
const FIELDS = ["CDD_SERVER", "CDD_SIZE", "CDD_HOST", "CDD_PORT"];
const STATE = { running: "运行中", stopped: "已停止" };
let original = {}, editing = false;

function toggleCustom() {
  document.querySelectorAll(".custom").forEach((el) => (el.hidden = $("CDD_SERVER").value !== "custom"));
}

async function load() {
  let info;
  try {
    const r = await fetch("api/info", { cache: "no-store" });
    info = await r.json();
    if (!r.ok) throw new Error(info.error || r.statusText);
  } catch {
    $("badge").textContent = "无法连接（可能正在重启）"; $("badge").className = "badge warn"; return;
  }
  const s = info.settings || {}, c = info.console || {};
  original = s;
  if (!editing) { for (const f of FIELDS) $(f).value = s[f] ?? ""; $("CDD_CA").value = ""; toggleCustom(); }
  $("ca-state").textContent = s.CDD_CA_SET === "true" ? "已设置额外根证书（粘贴新的会替换；清空并保存“-”可删除）" : "未设置额外根证书";
  document.querySelectorAll(".admin").forEach((el) => (el.hidden = !info.isAdmin));
  $("form").querySelectorAll("input,select,textarea,button").forEach((el) => (el.disabled = !info.isAdmin));
  $("admin-only").hidden = !!info.isAdmin;
  $("cid").textContent = c.id || "等待分配";
  $("cpwd").textContent = info.isAdmin ? (c.password || "等待分配") : "仅管理员可见";
  $("server-line").textContent = "当前服务器：" + (s.CDD_SERVER === "custom" ? `${s.CDD_HOST}:${s.CDD_PORT}` : "官方服务器");
  const st = info.state || "stopped";
  $("state").textContent = "桌面：" + (st.startsWith("failed:") ? `异常退出（退出码 ${st.slice(7)}）` : STATE[st] || st);
  const b = $("badge");
  if (st.startsWith("failed:")) { b.textContent = "异常"; b.className = "badge bad"; }
  else if (st === "running" && c.online) { b.textContent = "在线"; b.className = "badge ok"; }
  else if (st === "running") { b.textContent = c.known ? "未连接服务器" : "启动中"; b.className = "badge warn"; }
  else { b.textContent = "已停止"; b.className = "badge"; }
  $("log").textContent = (info.logTail || []).join("\n");
}

async function post(path, body) {
  let r;
  try {
    r = await fetch(path, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) });
  } catch { return { ok: "已提交，正在重启" }; }
  const j = await r.json().catch(() => ({}));
  if (!r.ok) throw new Error(j.error || r.statusText);
  return j;
}
function act(fn) { return async () => { try { toast((await fn()).ok || "已提交"); setTimeout(load, 3000); } catch (e) { toast(e.message, true); } }; }

$("CDD_SERVER").addEventListener("change", toggleCustom);
$("form").addEventListener("focusin", () => (editing = true));
$("form").addEventListener("submit", async (e) => {
  e.preventDefault();
  const upd = {};
  for (const f of FIELDS) { const v = $(f).value.trim(); if (v !== (original[f] ?? "")) upd[f] = v; }
  const ca = $("CDD_CA").value.trim();
  if (ca === "-") upd.CDD_CA = ""; else if (ca) upd.CDD_CA = ca;
  if (!Object.keys(upd).length) return toast("没有修改");
  try { toast((await post("api/settings", upd)).ok); editing = false; setTimeout(load, 5000); }
  catch (err) { toast("保存失败：" + err.message, true); }
});
$("btn-random").addEventListener("click", act(() => post("api/password", { random: true })));
$("btn-setpwd").addEventListener("click", act(() => post("api/password", { password: $("newpwd").value.trim() })));
for (const a of ["start", "stop", "restart"]) {
  $("btn-" + a).addEventListener("click", act(() => {
    if (a === "stop" && !confirm("停止后本页面也会关闭，之后需要在飞牛应用中心里重新启动本应用。确定停止？")) return Promise.resolve({ ok: "已取消" });
    return post("api/action", { action: a });
  }));
}
$("copy").addEventListener("click", async () => {
  const text = `设备 ID：${$("cid").textContent}  密码：${$("cpwd").textContent}`;
  try { await navigator.clipboard.writeText(text); toast("已复制"); } catch { toast("复制失败，请手动复制", true); }
});
let tt;
function toast(msg, bad) { const t = $("toast"); t.textContent = msg; t.className = bad ? "bad" : "ok"; t.hidden = false; clearTimeout(tt); tt = setTimeout(() => (t.hidden = true), 4000); }
load();
setInterval(load, 5000);
```

- [ ] **步骤 3：提交**

```bash
git add fnos/frontend/desktop-status
git commit -m "[fnos] desktop status page (id/password, server, resolution, CA, controls)"
```

### 任务 8：组装与构建入口

**文件：**
- 创建：`fnos/scripts/assemble-desktop.sh`
- 修改：`fnos/scripts/build.sh`（加 `desktop [amd64|arm64]` 分支）
- 修改：`fnos/.gitignore`（加 `crossdesk-desktop/app/bin/`、`crossdesk-desktop/app/share/`）

- [ ] **步骤 1：assemble-desktop.sh**

```bash
#!/bin/bash
# 组装 crossdesk-desktop/app：代理、状态页、rootfs.tgz、rootfs.id。
# 用法：assemble-desktop.sh <amd64|arm64>
# shellcheck source=lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
set -euo pipefail
ARCH="${1:?用法：assemble-desktop.sh <amd64|arm64>}"
FA="$(fpk_arch "$ARCH")"
PKG="${FNOS_DIR}/crossdesk-desktop"
SRC="${BUILD_DIR}/desktop-${ARCH}"
[ -s "${SRC}/rootfs.tgz" ] && [ -s "${SRC}/rootfs.id" ] || die "先运行 build-desktop-rootfs.sh ${ARCH}"
[ -x "${BUILD_DIR}/out/${FA}/bin/crossdesk-fnos-proxy" ] || die "先运行 build-proxy.sh"
rm -rf "${PKG}/app/bin" "${PKG}/app/share" "${PKG}/app/rootfs.tgz" "${PKG}/app/rootfs.id"
install -d "${PKG}/app/bin/${FA}" "${PKG}/app/share/desktop-status"
install -m 0755 "${BUILD_DIR}/out/${FA}/bin/crossdesk-fnos-proxy" "${PKG}/app/bin/${FA}/"
cp "${FNOS_DIR}/frontend/desktop-status/"*.{html,js} "${PKG}/app/share/desktop-status/"
cp "${FNOS_DIR}/frontend/server-config/style.css" "${PKG}/app/share/desktop-status/"
cp "${SRC}/rootfs.tgz" "${SRC}/rootfs.id" "${PKG}/app/"
case "$ARCH" in amd64) plat=x86 ;; arm64) plat=arm ;; esac
sed -i "s/^platform .*/platform              = ${plat}/" "${PKG}/manifest"
log "组装完成：$(du -sh --apparent-size "${PKG}/app" | cut -f1)"
```

`fpk_arch` 在 `fnos/scripts/lib/common.sh` 里已有：amd64 → x86_64，arm64 → aarch64。

- [ ] **步骤 2：build.sh 加 desktop 分支**

在 `fnos/scripts/build.sh` 的参数分派里加：

```bash
  desktop)
    ARCH="${2:-amd64}"
    bash "${FNOS_DIR}/scripts/build-proxy.sh"
    bash "${FNOS_DIR}/scripts/tests/desktop-cmd-test.sh"
    bash "${FNOS_DIR}/scripts/build-desktop-rootfs.sh" "$ARCH"
    [ "$ARCH" = amd64 ] && bash "${FNOS_DIR}/scripts/tests/desktop-rootfs-smoke.sh" "/var/tmp/crossdesk-fnos/desktop-amd64/rootfs"
    bash "${FNOS_DIR}/scripts/assemble-desktop.sh" "$ARCH"
    ver="$(sed -n 's/^version *= *//p' "${FNOS_DIR}/crossdesk-desktop/manifest")"
    ( cd "${BUILD_DIR}" && rm -f crossdesk-desktop.fpk && fnpack build --directory "${FNOS_DIR}/crossdesk-desktop" )
    mkdir -p "$DIST_DIR"
    mv "${BUILD_DIR}/crossdesk-desktop.fpk" "${DIST_DIR}/crossdesk-desktop-${ver}-${ARCH}.fpk"
    log "产物：${DIST_DIR}/crossdesk-desktop-${ver}-${ARCH}.fpk（$(du -h --apparent-size "${DIST_DIR}/crossdesk-desktop-${ver}-${ARCH}.fpk" | cut -f1)）"
    # 只保留每个架构最新 2 个版本
    ls -t "${DIST_DIR}"/crossdesk-desktop-*-"${ARCH}".fpk 2>/dev/null | tail -n +3 | while read -r old; do log "清理旧版本：$old"; rm -f "$old"; done
    ;;
```

在 `build.sh` 里实际加这段之前，先读一遍它现有的 `server` 分支（变量名、fnpack 的调用方式），照着那里的写法改。上面用到的 `FNOS_DIR`、`BUILD_DIR`、`DIST_DIR`、`log` 都来自 `lib/common.sh`。

- [ ] **步骤 3：构建**

运行：`bash fnos/scripts/build.sh desktop amd64`
预期：
- 离线测试打印 `PASS`；
- 冒烟测试打印 `PASS`；
- 最后打印 `产物：…/crossdesk-desktop-1.7.8-cob.1-amd64.fpk（约 300M）`。

- [ ] **步骤 4：提交**

```bash
git add fnos/scripts/assemble-desktop.sh fnos/scripts/build.sh fnos/.gitignore fnos/crossdesk-desktop/manifest
git commit -m "[fnos] desktop: assembly and build entry"
```

### 任务 9：NAS 实测（x86_64）

前置：本会话里已经得到用户允许和 NAS 密码。没有就先问，不要连。

- [ ] **步骤 1：上传并安装**

```bash
scp -P 9933 fnos/dist/fnos/crossdesk-desktop-1.7.8-cob.1-amd64.fpk admin@10.4.0.10:/tmp/
# NAS 上（root）：首次安装可以用命令行
appcenter-cli install-fpk /tmp/crossdesk-desktop-1.7.8-cob.1-amd64.fpk
```

升级**只能**由用户在应用中心手动安装。`install-local` 会卸载后装失败，数据被删，见 `fnos/README.md`。

- [ ] **步骤 2：逐项检查（在 NAS 上）**

```bash
V=/usr/local/apps/@appdata/crossdesk-desktop
sudo tail -20 $V/logs/app.log                       # 解压运行环境、proxy/desktop 已启动
sudo sed 's/\x1b\[[0-9;]*[a-zA-Z]//g' $V/logs/console.log | tail -8   # 状态: 在线、设备 ID、连接密码
sudo ls $V/run; sudo cat $V/run/desktop.state       # running
ls -l /var/apps/crossdesk-desktop/target/app.sock    # srw-rw----
ss -Hltnup | grep -E '52888|5289|5290'              # 记录局域网直连实际监听的端口，回填 .sc
SOCK=/var/apps/crossdesk-desktop/target/app.sock; U=http://x/app/crossdesk-desktop
sudo curl -s --unix-socket $SOCK -H 'X-Trim-Isadmin: true' $U/status/api/info
sudo curl -s --unix-socket $SOCK $U/status/api/info  # 非管理员：没有 password
```

预期：
- `app.log` 里有“运行环境 … 解压完成”；
- `console.log` 里有 `状态: 在线` 和设备 ID；
- 管理员请求的 info 里 `console.password` 是 6 位，非管理员请求里为空。

- [ ] **步骤 3：控制通道**

```bash
sudo curl -s --unix-socket $SOCK -H 'X-Trim-Isadmin: true' -H 'Content-Type: application/json' -d '{"password":"Ab12cd"}' $U/status/api/password
sleep 3; sudo curl -s --unix-socket $SOCK -H 'X-Trim-Isadmin: true' $U/status/api/info   # password 变成 Ab12cd
sudo curl -s --unix-socket $SOCK -H 'X-Trim-Isadmin: true' -H 'Content-Type: application/json' -d '{"CDD_SERVER":"custom","CDD_HOST":"nas.virson.cn","CDD_PORT":"9099"}' $U/status/api/settings
sleep 25; sudo sed 's/\x1b\[[0-9;]*[a-zA-Z]//g' $V/logs/console.log | tail -8   # 自建服务器上线
```

- [ ] **步骤 4：用户实测（让用户操作，记录结果）**
  1. 电脑或手机上的 CrossDesk 用设备 ID 和密码连 NAS 桌面：画面、键鼠、中文显示、fcitx5 中文输入。
  2. Web 控制端（服务端 fpk 的 `../web/`）连 NAS 桌面。
  3. 应用设置 → 文件夹授权，添加一个文件夹，重启后在桌面的 `/mnt/<名字>` 里能看到；共享文件夹 `CrossDesk` 出现在 `~/NAS`。
  4. 状态页改分辨率，重启后生效。
  5. 应用中心升级到 cob.2：设备 ID、设置都保留。
  6. 卸载：默认保留数据；重装后设备 ID 不变。

- [ ] **步骤 5：把实测结果记进 `.superpowers/sdd/progress.md`；局域网直连端口有出入时修正 `.sc` 并提交**

### 任务 10：arm64 包（GitHub Actions 原生 arm64 机器）

本机和 NAS 都没有 qemu-user/binfmt，生成不了 arm64 rootfs（mmdebstrap 要运行 aarch64 的安装脚本）。用 GitHub 的 `ubuntu-24.04-arm` 原生机器构建。

**开始前必须先问用户：**
- 是否同意把 `fnos` 分支推到自己的 fork `github_2008`（mawanglin/crossdesk）；
- 是否同意在那里跑 Actions。

绝不推到 upstream。

**文件：**
- 创建：`.github/workflows/fnos-desktop-arm64.yml`

- [ ] **步骤 1：工作流**

```yaml
name: fnos desktop arm64
on:
  workflow_dispatch:
jobs:
  build:
    runs-on: ubuntu-24.04-arm
    steps:
      - uses: actions/checkout@v4
        with:
          submodules: false
      - name: 工具
        run: |
          sudo apt-get update
          sudo apt-get install -y mmdebstrap debian-archive-keyring golang-go patchelf
          curl -fsSL -o /tmp/fnpack https://static2.fnnas.com/fnpack/fnpack-1.2.3-linux-arm64
          sudo install -m 0755 /tmp/fnpack /usr/local/bin/fnpack
      - name: 构建
        run: |
          mkdir -p fnos/.build
          bash fnos/scripts/build-desktop-rootfs.sh arm64
          bash fnos/scripts/build-proxy.sh
          bash fnos/scripts/assemble-desktop.sh arm64
          cd fnos/.build && fnpack build --directory ../crossdesk-desktop
          ver=$(sed -n 's/^version *= *//p' ../crossdesk-desktop/manifest)
          mv crossdesk-desktop.fpk crossdesk-desktop-${ver}-arm64.fpk
      - uses: actions/upload-artifact@v4
        with:
          name: crossdesk-desktop-arm64
          path: fnos/.build/crossdesk-desktop-*-arm64.fpk
```

fnpack 的 arm64 下载地址要先在飞牛开发者文档（https://developer.fnnas.com/docs/cli/fnpack/）核实。地址不对就改成从文档给出的地址下载。`build-proxy.sh` 需要 Go 1.27，Ubuntu 自带的版本不够时，改用 `actions/setup-go@v5`（`go-version: '1.27.x'`）。

- [ ] **步骤 2：提交、在得到同意后推送并手动触发；下载产物，核对 sha256，放进 `fnos/dist/fnos/`**

```bash
git add .github/workflows/fnos-desktop-arm64.yml
git commit -m "[fnos] CI: build crossdesk-desktop arm64 fpk on native arm64 runner"
```

---

## 自检

- **规格覆盖：**
  - §6.1 rootfs、bwrap、home、共享网络、resolv/localtime、非 root：任务 1、6。
  - 分辨率：任务 4、6、7。
  - 局域网直连端口：任务 5 声明，任务 9 核实。
  - NAS 文件：任务 5、6，改为飞牛文件夹授权。
  - stop 先优雅退出：任务 6。
  - §6.2 服务器选择：任务 4、6、7，去掉了“本机自动读取”，见差异表。
  - 自签根证书：任务 4、6、7。
  - §6.3 状态页：任务 4、7。局域网直连的显示不做，见差异表。
  - §6.4 软件编码：官方 DEB 默认就是软件编码，无需处理。
  - §7 安装、升级、卸载：任务 5、6。
  - §8 错误处理：监管循环、failed 状态、状态页显示离线。
  - §9 测试：任务 2、3、4、6、9。
  - arm64：任务 10。
- **占位符：** 无“待定”。任务 10 的 fnpack 下载地址需要先核实，已写明核实位置和替代办法。
- **命名一致：**
  - `ParseConsole`/`ConsoleStatus`（任务 3）在任务 4 使用；
  - `ShellCtl.Names`（任务 4）在 `main.go` 使用；
  - `console_send`（common.sh）在 cmd/main 和测试里使用；
  - `CDD_*` 键在 Go、Shell、前端三处一致；
  - FIFO 路径都是 `${RUN_DIR}/console.in`。
