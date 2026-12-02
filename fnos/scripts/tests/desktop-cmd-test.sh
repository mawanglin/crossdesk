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
# shellcheck source=/dev/null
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
