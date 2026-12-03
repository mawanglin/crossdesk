#!/bin/bash
# 通用 Linux 包冒烟测试（真实程序）：在指定 rootfs 里用 dpkg 安装 deb → init → 以服务用户前台运行 →
# 检查信令/TURN/Web 控制端、自签证书、管理后台登录 → set 改配置 → 重装（升级备份）→ remove / purge。
# 用法：linux-server-smoke.sh <rootfs> <deb、rpm 或 tar.gz>
#   deb 用 dpkg 装（依赖需事先装进 rootfs），rpm 用 dnf 装（自动拉依赖，需要联网）
#   rootfs 用 glibc 比 2.36 旧的发行版（如 Debian 11）时，同时验证自带 glibc。
# 本机容器不能直接 mount，借 unshare 映射完整 uid 段，再 rbind /proc 和 /dev（需要 sudo）。
set -euo pipefail
R="${1:?rootfs}"; PKGF="${2:?deb 或 rpm}"
case "$PKGF" in *.deb) KIND=deb ;; *.rpm) KIND=rpm ;; *.tar.gz) KIND=tgz ;; *) echo "只支持 .deb / .rpm / .tar.gz" >&2; exit 1 ;; esac
[ -x "${R}/bin/sh" ] || { echo "rootfs 不存在：${R}" >&2; exit 1; }
sudo cp "$PKGF" "${R}/tmp/pkg.${KIND}"
sudo tee "${R}/tmp/smoke.sh" > /dev/null <<'EOS'
#!/bin/bash
set -u
cleanup_procs() {
  if [ -n "${HOLD:-}" ]; then kill "$HOLD" 2>/dev/null; wait "$HOLD" 2>/dev/null; fi
  if [ -n "${RUNPID:-}" ] && kill -0 "$RUNPID" 2>/dev/null; then kill -TERM "$RUNPID"; wait "$RUNPID" 2>/dev/null; fi
  for _ in 1 2 3; do pkill -KILL -u crossdesk 2>/dev/null || break; sleep 1; done
}
fail() { echo "FAIL: $*"; tail -n 30 /var/lib/crossdesk-server/logs/*.log 2>/dev/null; cleanup_procs; exit 1; }
listening() { ss -Hln"$2" 2>/dev/null | awk '{print $4}' | grep -Eq "[:.]$1\$"; }
wait_listen() { for _ in $(seq 1 30); do listening "$1" "$2" && return 0; sleep 1; done; return 1; }
glibc="$(getconf GNU_LIBC_VERSION | awk '{print $2}')"
echo "rootfs glibc ${glibc}"

KIND=__KIND__
# 清掉上次（失败的）测试留下的安装
pkill -KILL -u crossdesk 2>/dev/null
command -v dpkg > /dev/null && dpkg -P crossdesk-server > /dev/null 2>&1
command -v rpm > /dev/null && rpm -e crossdesk-server > /dev/null 2>&1
rm -rf /opt/crossdesk-server /etc/crossdesk-server /var/lib/crossdesk-server /etc/systemd/system/crossdesk-server.service /usr/local/bin/crossdesk-server-ctl
userdel crossdesk > /dev/null 2>&1
echo "== 1. 安装（${KIND}）"
if [ "$KIND" = deb ]; then
  dpkg -i /tmp/pkg.deb > /tmp/install.log 2>&1 || { cat /tmp/install.log; fail "dpkg -i 失败"; }
elif [ "$KIND" = rpm ]; then
  dnf -y install /tmp/pkg.rpm > /tmp/install.log 2>&1 || { tail -20 /tmp/install.log; fail "dnf install 失败"; }
else
  rm -rf /tmp/tgz && mkdir /tmp/tgz && tar -C /tmp/tgz -xzf /tmp/pkg.tgz || fail "解压失败"
  /tmp/tgz/crossdesk-server_*/install.sh > /tmp/install.log 2>&1 || { cat /tmp/install.log; fail "install.sh 失败"; }
fi
id crossdesk > /dev/null || fail "应创建 crossdesk 用户"
[ "$(stat -c %U /etc/crossdesk-server)" = crossdesk ] || fail "/etc/crossdesk-server 属主不对"
command -v crossdesk-server-ctl > /dev/null || fail "crossdesk-server-ctl 不在 PATH"

echo "== 2. init（非交互）"
crossdesk-server-ctl init --public-host 127.0.0.1 --internal-ip 127.0.0.1 --signal-port 19099 \
  --web-port 19098 --min-port 40000 --max-port 40100 --admin-user admin --admin-pass Test.1234 < /dev/null > /tmp/init.log 2>&1 \
  || { cat /tmp/init.log; fail "init 失败"; }
grep -q "服务器地址 127.0.0.1   端口 19099" /tmp/init.log || { cat /tmp/init.log; fail "init 应输出客户端地址"; }
[ "$(stat -c '%U %a' /etc/crossdesk-server/settings.env)" = "crossdesk 600" ] || fail "settings.env 应为 crossdesk 600"
grep -q '^CD_TURN_PORT=3490$' /etc/crossdesk-server/settings.env || fail "默认 TURN 端口应为 3490"
grep -q '^COTURN_AUTH_SECRET=[0-9a-f]\{64\}$' /etc/crossdesk-server/settings.env || fail "应生成 TURN 密钥"
crossdesk-server-ctl set signal_port=70000 < /dev/null > /dev/null 2>&1 && fail "非法端口应被拒绝"
grep -q '^CD_SIGNAL_PORT=19099$' /etc/crossdesk-server/settings.env || fail "拒绝后配置不应改变"

echo "== 3. 以 crossdesk 用户前台运行"
runuser -u crossdesk -- crossdesk-server-ctl run > /tmp/run.log 2>&1 &
RUNPID=$!
wait_listen 19099 t || fail "信令端口 19099 没有监听"
wait_listen 3490 u || fail "TURN 端口 3490/udp 没有监听"
wait_listen 3490 t || fail "TURN 端口 3490/tcp 没有监听"
wait_listen 19098 t || fail "Web 控制端端口 19098 没有监听"
need_ldso="$(printf '%s\n2.36\n' "$glibc" | sort -V | head -1)"
if [ "$need_ldso" != 2.36 ]; then
  ps -u crossdesk -o args= | grep -q '/glibc/ld.so .*crossdesk_server' || fail "glibc ${glibc} 较旧，crossdesk_server 应经自带 ld.so 运行"
  ps -u crossdesk -o args= | grep -q '/glibc/ld.so .*turnserver' || fail "turnserver 应经自带 ld.so 运行"
  echo "   已经自带 glibc 运行"
fi

echo "== 4. 证书、管理后台、Web 控制端"
crossdesk-server-ctl ca > /tmp/ca.crt || fail "ctl ca 失败"
openssl x509 -in /tmp/ca.crt -noout -subject | grep -q "CrossDesk" || fail "ca 输出不是根证书"
curl -sf --cacert /tmp/ca.crt https://127.0.0.1:19099/admin -o /dev/null || fail "用根证书校验 https://127.0.0.1:19099/admin 失败"
resp="$(curl -s -i --cacert /tmp/ca.crt -H 'Content-Type: application/json' -d '{"username":"admin","password":"Test.1234"}' https://127.0.0.1:19099/api/admin/login)"
echo "$resp" | head -1 | grep -q " 200" || { echo "$resp" | head -5; fail "管理后台登录应返回 200"; }
echo "$resp" | grep -qi '^set-cookie: cd_admin_session=' || fail "登录应下发会话 cookie"
js="$(curl -sf --cacert /tmp/ca.crt https://127.0.0.1:19098/config.js)" || fail "Web 控制端 config.js 取不到"
echo "$js" | grep -q 'wss://127.0.0.1:19099' || fail "config.js 应指向 wss://127.0.0.1:19099：$js"
echo "$js" | grep -Fq 'stun:127.0.0.1:3490' || fail "config.js 应使用默认 TURN 端口 3490"
curl -sf --cacert /tmp/ca.crt https://127.0.0.1:19098/ | grep -qi '<html' || fail "Web 控制端首页取不到"
grep -Fq 'id="access-token"' /opt/crossdesk-server/share/web-client/index.html || fail "安装的 Web 控制端缺少访问令牌输入框"
code="$(curl -s -o /dev/null -w '%{http_code}' --cacert /tmp/ca.crt https://127.0.0.1:19098/assets/)"
[ "$code" = 404 ] || fail "Web 控制端不应列目录（$code）"
crossdesk-server-ctl status > /tmp/status.log 2>&1 || { cat /tmp/status.log; fail "status 应返回 0"; }

echo "== 4b. Web 控制端登录密码：未登录 401，账号错 401，账号对 200"
crossdesk-server-ctl set web_user=viewer web_pass=Web.Pass1 < /dev/null > /tmp/set0.log 2>&1 || { cat /tmp/set0.log; fail "设置 Web 登录密码失败"; }
wait_listen 19098 t || fail "设置登录密码重启后 19098 没有监听"
web_code() { curl -s -o /dev/null -w '%{http_code}' --cacert /tmp/ca.crt "$@"; }
for _ in $(seq 1 10); do [ "$(web_code https://127.0.0.1:19098/)" != 000 ] && break; sleep 1; done
[ "$(web_code https://127.0.0.1:19098/)" = 401 ] || fail "未登录访问首页应 401"
[ "$(web_code https://127.0.0.1:19098/config.js)" = 401 ] || fail "未登录访问 config.js 应 401"
[ "$(web_code -u viewer:wrong https://127.0.0.1:19098/)" = 401 ] || fail "密码错误应 401"
[ "$(web_code -u viewer:Web.Pass1 https://127.0.0.1:19098/)" = 200 ] || fail "账号正确应 200"
curl -sf --cacert /tmp/ca.crt -u viewer:Web.Pass1 https://127.0.0.1:19098/config.js | grep -q 'wss://127.0.0.1:19099' || fail "登录后 config.js 内容不对"
crossdesk-server-ctl info 2>/dev/null | grep -q "需要登录，用户名 viewer" || fail "info 应显示 Web 控制端需要登录"
crossdesk-server-ctl set web_user=viewer < /dev/null > /dev/null 2>&1 && grep -q '^CD_WEB_PASS=$' /etc/crossdesk-server/settings.env && fail "不应只剩用户名"
crossdesk-server-ctl set web_user= web_pass= < /dev/null > /dev/null 2>&1 || fail "清空 Web 登录密码失败"

echo "== 4c. 访问令牌"
wait_listen 19099 t || fail "重启后信令端口没有监听"
ws_code() {  # 参数为含 ? 的查询串。握手成功后由 --max-time 结束连接。
  curl -sk --http1.1 -o /dev/null -w '%{http_code}' --max-time 3 \
    -H 'Connection: Upgrade' -H 'Upgrade: websocket' -H 'Sec-WebSocket-Version: 13' \
    -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' "https://127.0.0.1:19099/$1" || true
}
token_output="$(crossdesk-server-ctl token add smoke)" || fail "创建访问令牌失败"
TOK="$(printf '%s\n' "$token_output" | grep -o '^cdt_[A-Za-z0-9_-]\{43\}$')"
unset token_output
[ -n "$TOK" ] || fail "没拿到令牌"
[ "$(ws_code "")" = 401 ] || fail "不带令牌应返回 401"
[ "$(ws_code "?token=cdt_bad")" = 401 ] || fail "无效令牌应返回 401"
[ "$(ws_code "?token=${TOK}")" = 101 ] || fail "有效令牌应返回 101"
crossdesk-server-ctl token list | grep -q smoke || fail "令牌列表缺少 smoke"
# 吊销后，已建立的连接应在 5 秒内断开。
curl -sk --http1.1 -o /dev/null --max-time 30 -H 'Connection: Upgrade' -H 'Upgrade: websocket' \
  -H 'Sec-WebSocket-Version: 13' -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' \
  "https://127.0.0.1:19099/?token=${TOK}" &
HOLD=$!
sleep 2
kill -0 "$HOLD" 2>/dev/null || fail "吊销前连接已断开"
crossdesk-server-ctl token revoke smoke > /dev/null || fail "吊销令牌失败"
for _ in 1 2 3 4 5; do kill -0 "$HOLD" 2>/dev/null || break; sleep 1; done
kill -0 "$HOLD" 2>/dev/null && fail "吊销后连接没有断开"
wait "$HOLD" 2>/dev/null
unset HOLD
[ "$(ws_code "?token=${TOK}")" = 401 ] || fail "吊销后应返回 401"
crossdesk-server-ctl token restore smoke > /dev/null || fail "恢复令牌失败"
[ "$(ws_code "?token=${TOK}")" = 101 ] || fail "恢复后应返回 101"
grep -qF "$TOK" /var/lib/crossdesk-server/logs/*.log && fail "日志里出现了完整令牌"
grep -q '^CD_INTERNAL_KEY=[0-9a-f]\{64\}$' /etc/crossdesk-server/settings.env || fail "缺少内部密钥"
# 通过本机第一个非回环 IPv4 地址验证内部密钥只对回环来源有效。
EXT_IP="$(hostname -I 2>/dev/null | awk '{for (i = 1; i <= NF; i++) if ($i ~ /^[0-9.]+$/ && $i !~ /^127\./) { print $i; exit }}')"
if [ -n "$EXT_IP" ]; then
  KEY="$(sed -n 's/^CD_INTERNAL_KEY=//p' /etc/crossdesk-server/settings.env)"
  code="$(curl -sk --max-time 3 -o /dev/null -w '%{http_code}' -H "X-CrossDesk-Internal-Key: ${KEY}" "https://${EXT_IP}:19099/api/admin/tokens")"
  [ "$code" = 401 ] || fail "非回环来源带内部密钥应返回 401，实际为 ${code}"
fi

echo "== 5. set 关闭 Web 控制端：自动重启后 19098 不再监听，其余照常"
crossdesk-server-ctl set web_port=0 < /dev/null > /tmp/set.log 2>&1 || { cat /tmp/set.log; fail "set 失败"; }
grep -q "服务已重启" /tmp/set.log || { cat /tmp/set.log; fail "set 后应重启服务"; }
sleep 3
listening 19098 t && fail "web_port=0 后 19098 不应监听"
wait_listen 19099 t || fail "重启后信令端口没有监听"
kill -0 "$RUNPID" 2>/dev/null || fail "restart 后前台 run 进程不应退出"

crossdesk-server-ctl set allow_tokenless=on < /dev/null > /tmp/set-tokenless.log 2>&1 || { cat /tmp/set-tokenless.log; fail "开启无令牌连接失败"; }
grep -q "服务已重启" /tmp/set-tokenless.log || { cat /tmp/set-tokenless.log; fail "set 后应重启服务"; }
sleep 3
wait_listen 19099 t || fail "重启后信令端口没有监听"
[ "$(ws_code "")" = 101 ] || fail "开关打开后不带令牌应返回 101"
[ "$(ws_code "?token=cdt_bad")" = 401 ] || fail "开关打开后无效令牌仍应返回 401"
crossdesk-server-ctl info | grep -q '允许不带令牌' || fail "info 缺少警告"
crossdesk-server-ctl set allow_tokenless=off turn_total_mbps=50 < /dev/null > /tmp/set-tokenless.log 2>&1 || { cat /tmp/set-tokenless.log; fail "关闭无令牌连接并设置总带宽失败"; }
grep -q "服务已重启" /tmp/set-tokenless.log || { cat /tmp/set-tokenless.log; fail "set 后应重启服务"; }
sleep 3
wait_listen 19099 t || fail "重启后信令端口没有监听"
wait_listen 3490 u || fail "重启后 TURN 端口没有监听"
ps -u crossdesk -o args= | grep -E '(^|/)turnserver ' | grep -q -- '--bps-capacity=6250000' || fail "turnserver 没带总带宽限制"

echo "== 6. SIGTERM：前台 run 停掉全部进程后以 0 退出"
# 信号发给 cmd/main run 本身（systemd 也是这样）；RUNPID 是外层的 runuser，它自己收到信号会以 143 退出
MAINPID="$(pgrep -P "$RUNPID" -u crossdesk -f 'cmd/main run')"
[ -n "$MAINPID" ] || fail "找不到 cmd/main run 进程"
kill -TERM "$MAINPID" || fail "无法向 cmd/main run 发送 SIGTERM"
wait "$RUNPID"; rc=$?
[ "$rc" = 0 ] || fail "run 应以 0 退出，实际 $rc"
sleep 1
pgrep -u crossdesk > /dev/null && { ps -u crossdesk -o pid,args; fail "停止后还有 crossdesk 进程"; }

echo "== 7. 重装同一版本（走升级流程）：自动备份"
if [ "$KIND" = deb ]; then
  dpkg -i /tmp/pkg.deb > /tmp/install2.log 2>&1 || { cat /tmp/install2.log; fail "重装失败"; }
elif [ "$KIND" = rpm ]; then
  rpm -Uvh --replacepkgs /tmp/pkg.rpm > /tmp/install2.log 2>&1 || { cat /tmp/install2.log; fail "重装失败"; }
else
  /tmp/tgz/crossdesk-server_*/install.sh > /tmp/install2.log 2>&1 || { cat /tmp/install2.log; fail "重装失败"; }
fi
bk="$(ls -1t /var/lib/crossdesk-server/backup/*-pkg-upgrade.tar.gz 2>/dev/null | head -1)"
[ -n "$bk" ] || fail "升级前应生成备份"
tar -tzf "$bk" | grep -q 'etc/crossdesk-server/settings.env' || fail "备份里应有 settings.env"
tar -tzf "$bk" | grep -q 'var/lib/crossdesk-server/certs/api.crossdesk.cn_root.key' || fail "备份里应有根证书私钥"
grep -q '^CD_PUBLIC_HOST=127.0.0.1$' /etc/crossdesk-server/settings.env || fail "升级后配置应保留"

echo "== 8. 卸载保留数据；deb 的 purge / tar.gz 的 --purge 全部删除"
if [ "$KIND" = deb ]; then
  dpkg -r crossdesk-server > /dev/null 2>&1 || fail "dpkg -r 失败"
elif [ "$KIND" = rpm ]; then
  rpm -e crossdesk-server > /dev/null 2>&1 || fail "rpm -e 失败"
else
  /tmp/tgz/crossdesk-server_*/uninstall.sh > /dev/null 2>&1 || fail "uninstall.sh 失败"
fi
[ -f /etc/crossdesk-server/settings.env ] || fail "卸载后配置应保留"
[ ! -e /opt/crossdesk-server ] || fail "卸载后程序目录应删除"
[ ! -e /usr/lib/systemd/system/crossdesk-server.service ] && [ ! -e /etc/systemd/system/crossdesk-server.service ] || fail "卸载后服务文件应删除"
[ -L /usr/bin/crossdesk-server-ctl ] || [ -L /usr/local/bin/crossdesk-server-ctl ] && fail "卸载后 crossdesk-server-ctl 应删除"
if [ "$KIND" != rpm ]; then
  if [ "$KIND" = deb ]; then
    dpkg -P crossdesk-server > /dev/null 2>&1 || fail "dpkg -P 失败"
  else
    /tmp/tgz/crossdesk-server_*/uninstall.sh --purge > /dev/null 2>&1 || fail "uninstall.sh --purge 失败"
  fi
  [ ! -e /etc/crossdesk-server ] && [ ! -e /var/lib/crossdesk-server ] || fail "purge 后应删除配置和数据"
  id crossdesk > /dev/null 2>&1 && fail "purge 后应删除 crossdesk 用户"
else
  rm -rf /etc/crossdesk-server /var/lib/crossdesk-server; userdel crossdesk
fi
echo PASS
EOS
sudo sed -i "s/^KIND=__KIND__$/KIND=${KIND}/" "${R}/tmp/smoke.sh"
sudo chmod +x "${R}/tmp/smoke.sh"
rc=0
sudo unshare --user --map-users=0:0:65536 --map-groups=0:0:65536 --mount --fork \
  sh -c "mount --rbind /proc '${R}/proc' && mount --rbind /dev '${R}/dev' && chroot '${R}' /tmp/smoke.sh" || rc=$?
sudo rm -f "${R}/tmp/pkg.${KIND}" "${R}/tmp/smoke.sh"
exit "$rc"
