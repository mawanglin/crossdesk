#!/bin/bash
# Linux 客户端 rpm 冒烟测试：在 RHEL 系 rootfs（如 Rocky 9 Container-Base 解开）里用 dnf 安装，
# 检查依赖都能解析、程序的动态库全部找得到、更新器标记、桌面入口；装 XFCE 版前先装 EPEL。
# 用法：linux-client-rpm-smoke.sh <rootfs> <crossdesk-linux-*.rpm> [crossdesk-virtual-desktop-xfce-linux-*.rpm]
# 需要联网（dnf 拉依赖）；本机容器不能直接 mount，借 unshare 映射完整 uid 段再 rbind /proc 和 /dev（需要 sudo）。
set -euo pipefail
R="${1:?rootfs}"; PLAIN="${2:?crossdesk rpm}"; XFCE="${3:-}"
[ -x "${R}/usr/bin/dnf" ] || { echo "不是 RHEL 系 rootfs：${R}" >&2; exit 1; }
sudo cp /etc/resolv.conf "${R}/etc/resolv.conf"
sudo cp "$PLAIN" "${R}/tmp/plain.rpm"
[ -z "$XFCE" ] || sudo cp "$XFCE" "${R}/tmp/xfce.rpm"
sudo tee "${R}/tmp/client-smoke.sh" > /dev/null <<'EOS'
#!/bin/bash
set -u
fail() { echo "FAIL: $*"; exit 1; }
check_installed() {  # $1 包名
  local name="$1" marker
  rpm -q "$name" > /dev/null || fail "$name 没装上"
  rpm -V "$name" || fail "$name 文件校验不通过"
  marker="$(cat /usr/lib/crossdesk/package-name)"
  [ "$marker" = "${name}-rpm" ] || fail "package-name 是 ${marker}，应为 ${name}-rpm"
  for exe in crossdesk-bin crossdesk_updater; do
    out="$(LD_LIBRARY_PATH=/usr/lib/crossdesk ldd -r "/usr/lib/crossdesk/$exe" 2>&1)" || fail "ldd $exe 失败"
    if echo "$out" | grep -Eq 'not found|undefined symbol'; then echo "$out"; fail "$exe 缺动态库"; fi
  done
  [ -x /usr/bin/crossdesk ] && [ "$(readlink /usr/bin/CrossDesk)" = crossdesk ] || fail "启动脚本或 CrossDesk 链接不对"
  [ -f /usr/share/applications/crossdesk.desktop ] && [ -f /usr/share/icons/hicolor/256x256/apps/crossdesk.png ] ||
    fail "桌面入口或图标缺失"
}
. /etc/os-release; echo "rootfs: ${PRETTY_NAME}，glibc $(getconf GNU_LIBC_VERSION | awk '{print $2}')"
uninstall_all() {  # rpm -e 遇到没装的包会放弃整个事务，只卸载装着的
  local p; for p in crossdesk crossdesk-virtual-desktop-xfce; do rpm -q "$p" > /dev/null 2>&1 && rpm -e "$p"; done; return 0
}
uninstall_all

echo "== 1. dnf 安装 crossdesk（自动解析依赖）"
dnf -y -q install /tmp/plain.rpm > /tmp/install.log 2>&1 || { tail -20 /tmp/install.log; fail "dnf install 失败"; }
check_installed crossdesk
echo "   $(rpm -q crossdesk)，依赖 $(rpm -qR crossdesk | wc -l) 条，全部解析"

echo "== 2. 重装同一版本（走 %post 升级分支）"
rpm -Uvh --replacepkgs /tmp/plain.rpm > /tmp/reinstall.log 2>&1 || { cat /tmp/reinstall.log; fail "重装失败"; }
check_installed crossdesk

if [ -f /tmp/xfce.rpm ]; then
  echo "== 3. 换成 XFCE 版（先装 EPEL，与 crossdesk 冲突，需要先卸载）"
  dnf -y -q install epel-release > /tmp/epel.log 2>&1 || { tail -20 /tmp/epel.log; fail "装 EPEL 失败"; }
  rpm -e crossdesk || fail "卸载 crossdesk 失败"
  dnf -y -q install /tmp/xfce.rpm > /tmp/install-xfce.log 2>&1 || { tail -20 /tmp/install-xfce.log; fail "dnf install XFCE 版失败"; }
  check_installed crossdesk-virtual-desktop-xfce
  for b in Xvfb startxfce4 xfwm4 xfce4-panel xfdesktop dbus-run-session; do
    command -v "$b" > /dev/null || fail "缺 $b"
  done
  rpm -q --whatprovides crossdesk > /dev/null || fail "XFCE 版没有 Provides crossdesk"
  echo "   $(rpm -q crossdesk-virtual-desktop-xfce)，Xvfb / Xfce / dbus-run-session 都已装好"
fi

echo "== 4. 卸载"
uninstall_all
[ ! -e /usr/lib/crossdesk/crossdesk-bin ] || fail "卸载后文件还在"
echo PASS
EOS
sudo chmod +x "${R}/tmp/client-smoke.sh"
rc=0
sudo unshare --user --map-users=0:0:65536 --map-groups=0:0:65536 --mount --fork \
  sh -c "mount --rbind /proc '${R}/proc' && mount --rbind /dev '${R}/dev' && chroot '${R}' /tmp/client-smoke.sh" || rc=$?
sudo rm -f "${R}/tmp/plain.rpm" "${R}/tmp/xfce.rpm" "${R}/tmp/client-smoke.sh"
exit "$rc"
