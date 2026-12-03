#!/bin/bash
# shellcheck disable=SC2016  # 单引号里的 $ 是要写进假程序的字面内容
# cmd/main 的离线测试：假进程代替真程序。
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
PKG="$(cd "$HERE/../../crossdesk-server" && pwd)"
T="$(mktemp -d)"
cleanup() {
  bash "$PKG/cmd/main" stop >/dev/null 2>&1
  if [ -f "$T/pids" ]; then
    while read -r _ p; do kill -KILL "$p" 2>/dev/null; done < "$T/pids"
  fi
  rm -rf "$T"
}
trap cleanup EXIT
export TRIM_APPDEST="$T/app" TRIM_PKGVAR="$T/var" TRIM_TEMP_LOGFILE="$T/err.txt"
MAIN="$PKG/cmd/main"
FA="$(uname -m)"
V="$TRIM_PKGVAR"
mkdir -p "$TRIM_APPDEST/bin/$FA" "$TRIM_APPDEST/share" "$V/certs"
# 假程序：记录名字和 pid（exec 后 pid 不变），并捕获测试所需的环境和参数
for b in crossdesk_server crossdesk-fnos-proxy turnserver; do
  {
    echo '#!/bin/sh'
    [ "$b" = turnserver ] && echo '[ "${FAKE_CRASH:-0}" = 1 ] && exit 3'
    case "$b" in
      crossdesk_server)
        printf 'env > "%s/server.env"\n' "$T" ;;
      turnserver)
        printf 'printf "%%s\\n" "$@" > "%s/turnserver.args"\n' "$T" ;;
    esac
    echo "echo \"$b \$\$\" >> \"$T/pids\""
    echo 'exec sleep 1000'
  } > "$TRIM_APPDEST/bin/$FA/$b"
done
chmod +x "$TRIM_APPDEST/bin/$FA"/*
touch "$V/certs/api.crossdesk.cn.key" "$V/certs/api.crossdesk.cn_bundle.crt"
echo x > "$V/certs/api.crossdesk.cn.key"
write_settings() {  # write_settings <公网地址>
  printf 'CD_PUBLIC_HOST=%s\nCD_INTERNAL_IP=127.0.0.1\nCD_SIGNAL_PORT=19099\nCD_TURN_PORT=23478\nCOTURN_AUTH_SECRET=a\nCOTURN_STATELESS_NONCE_SECRET=b\n' "$1" > "$V/settings.env"
}
write_settings 127.0.0.1
echo "127.0.0.1 127.0.0.1" > "$V/certs/.selfsigned-for"   # 视为已为当前配置签发过，避免每次 start 重签
# 假签发：用例 3 用它模拟签发失败
printf '#!/bin/sh\nexit 1\n' > "$T/gen-fail"; chmod +x "$T/gen-fail"
# 假 getent：沙箱 DNS 可能对任何域名都返回地址，这里让 .invalid 一律解析失败
printf '#!/bin/sh\ncase "$2" in *.invalid) exit 2 ;; esac\necho "192.0.2.7 STREAM $2"\n' > "$T/getent"
chmod +x "$T/getent"
export GETENT_CMD="$T/getent"

fail() { echo "FAIL: $1"; cat "$V/logs/app.log" 2>/dev/null; exit 1; }
state() { cat "$V/run/$1.state" 2>/dev/null; }
alive_fakes() {  # 假程序 pid 里还活着的个数
  local n=0 p
  [ -f "$T/pids" ] || { echo 0; return; }
  while read -r _ p; do kill -0 "$p" 2>/dev/null && n=$((n + 1)); done < "$T/pids"
  echo "$n"
}
alive_supervisors() {  # run/*.pid 里还活着的个数
  local n=0 f
  for f in "$V"/run/*.pid; do
    [ -f "$f" ] && kill -0 "$(cat "$f")" 2>/dev/null && n=$((n + 1))
  done
  echo "$n"
}
wait_state() {  # wait_state <名字> <前缀> <最多秒数>
  local i
  for ((i = 0; i < $3; i++)); do
    case "$(state "$1")" in "$2"*) return 0 ;; esac
    sleep 1
  done
  return 1
}
no_leftover() {  # stop 后所有假进程必须不存在
  local i
  for i in 1 2 3 4 5; do [ "$(alive_fakes)" = 0 ] && return 0; sleep 1; done
  return 1
}

echo "== 1. 全部配置就绪：三个进程都起来"
bash "$MAIN" start || fail "start 返回非 0"
sleep 1
bash "$MAIN" status || fail "全部运行时 status 应返回 0"
[ "$(state proxy)" = running ] || fail "proxy.state 应为 running"
[ "$(state crossdesk_server)" = running ] || fail "crossdesk_server.state 应为 running"
[ "$(state turnserver)" = running ] || fail "turnserver.state 应为 running"
[ "$(alive_fakes)" = 3 ] || fail "应有 3 个假进程在跑，实际 $(alive_fakes)"
bash "$MAIN" stop || fail "stop 返回非 0"
no_leftover || fail "stop 后还有残留进程"
bash "$MAIN" status && fail "停止后 status 应返回非 0"

echo "== 2. 未设置 CD_PUBLIC_HOST：只起 proxy，status 返回 0"
write_settings ""
: > "$T/pids"
bash "$MAIN" start || fail "start 返回非 0"
sleep 1
[ "$(state proxy)" = running ] || fail "未配置时 proxy 应在运行"
[ "$(grep -c . "$T/pids")" = 1 ] || fail "未配置时只应启动 1 个进程"
grep -q '^crossdesk-fnos-proxy ' "$T/pids" || fail "启动的应是 proxy"
bash "$MAIN" status || fail "未配置时 status 应返回 0"
bash "$MAIN" stop; no_leftover || fail "残留进程（2）"

echo "== 3. 证书缺失且签发失败：只起 proxy"
write_settings 127.0.0.1
rm -f "$V/certs/api.crossdesk.cn_bundle.crt"
: > "$T/pids"
GEN_CERT_CMD="$T/gen-fail" bash "$MAIN" start; sleep 1
[ "$(grep -c . "$T/pids")" = 1 ] || fail "证书缺失时只应启动 1 个进程"
bash "$MAIN" status || fail "证书缺失时 status 应返回 0"
bash "$MAIN" stop; no_leftover || fail "残留进程（3）"
touch "$V/certs/api.crossdesk.cn_bundle.crt"

echo "== 4. 公网地址解析不到：跳过 turnserver，其余正常"
write_settings nonexistent-host.invalid
: > "$T/pids"
bash "$MAIN" start; sleep 1
grep -q '^turnserver ' "$T/pids" && fail "解析失败时不应启动 turnserver"
grep -q '^crossdesk_server ' "$T/pids" || fail "crossdesk_server 应启动"
bash "$MAIN" status || fail "跳过 turnserver 时 status 应返回 0"
bash "$MAIN" stop; no_leftover || fail "残留进程（4）"
write_settings 127.0.0.1

echo "== 5. turnserver 连续崩溃：failed:3，status 非 0"
FAKE_CRASH=1 bash "$MAIN" start
wait_state turnserver failed:3 20 || fail "连续崩溃后应记录 failed:3，实际 $(state turnserver)"
bash "$MAIN" status && fail "有进程失败时 status 应返回非 0"
bash "$MAIN" stop; no_leftover || fail "残留进程（5）"

echo "== 6. 两个并发 restart：每个服务只有一个监管进程"
bash "$MAIN" start; sleep 1
bash "$MAIN" restart & r1=$!
bash "$MAIN" restart & r2=$!
wait "$r1" || fail "第一个 restart 返回非 0"
wait "$r2" || fail "第二个 restart 返回非 0"
sleep 1
[ "$(alive_supervisors)" = 3 ] || fail "应有 3 个监管进程，实际 $(alive_supervisors)"
[ "$(alive_fakes)" = 3 ] || fail "应有 3 个服务进程，实际 $(alive_fakes)"
bash "$MAIN" status || fail "并发 restart 后 status 应返回 0"
bash "$MAIN" stop; no_leftover || fail "残留进程（6）"
[ "$(alive_supervisors)" = 0 ] || fail "stop 后还有监管进程"
echo "== 7. 没有证书：start 时自动签发自签证书（含公网地址和对内 IP）"
rm -f "$V/certs/"api.crossdesk.cn* "$V/certs/.selfsigned-for"
write_settings nas.example.com
bash "$MAIN" start; sleep 1
[ -s "$V/certs/api.crossdesk.cn_bundle.crt" ] || fail "应自动签发证书"
openssl x509 -in "$V/certs/api.crossdesk.cn_bundle.crt" -noout -ext subjectAltName | grep -q 'DNS:nas.example.com, IP Address:127.0.0.1' || fail "证书 SAN 不对"
[ "$(state crossdesk_server)" = running ] || fail "签发后 crossdesk_server 应运行"
root1="$(sha256sum < "$V/certs/api.crossdesk.cn_root.crt")"
write_settings nas2.example.com
bash "$MAIN" restart; sleep 1
openssl x509 -in "$V/certs/api.crossdesk.cn_bundle.crt" -noout -ext subjectAltName | grep -q 'DNS:nas2.example.com' || fail "公网地址变了应重新签发"
[ "$root1" = "$(sha256sum < "$V/certs/api.crossdesk.cn_root.crt")" ] || fail "重新签发时应复用根证书"
bash "$MAIN" stop; no_leftover || fail "残留进程（7）"

echo "== 8. 飞牛证书：取最新时间戳目录的 fullchain+私钥，起 certwatch，续期后自动重启"
F="$T/ssls"
mkcert() {  # mkcert <时间戳目录> <CN>
  mkdir -p "$1"
  openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj "/CN=$2" -keyout "$1/private.key" -out "$1/fullchain.crt" 2>/dev/null
}
mkcert "$F/nas.example.com/100" old.example.com
mkcert "$F/nas.example.com/200" new.example.com
export FNOS_CERT_DIRS="$F" CERTWATCH_INTERVAL=1
printf 'CD_PUBLIC_HOST=nas.example.com\nCD_INTERNAL_IP=127.0.0.1\nCD_SIGNAL_PORT=19099\nCD_TURN_PORT=23478\nCD_CERT_SOURCE=fnos\nCD_FNOS_CERT=nas.example.com\nCOTURN_AUTH_SECRET=a\nCOTURN_STATELESS_NONCE_SECRET=b\n' > "$V/settings.env"
bash "$MAIN" start; sleep 1
openssl x509 -in "$V/certs/api.crossdesk.cn_bundle.crt" -noout -subject | grep -q new.example.com || fail "应使用最新时间戳目录的证书"
[ ! -f "$V/certs/.selfsigned-for" ] || fail "用飞牛证书后应清掉自签记录"
[ "$(state certwatch)" = running ] || fail "certwatch 应运行"
mkcert "$F/nas.example.com/300" renewed.example.com
for i in $(seq 1 15); do
  openssl x509 -in "$V/certs/api.crossdesk.cn_bundle.crt" -noout -subject 2>/dev/null | grep -q renewed.example.com && break
  sleep 1
done
openssl x509 -in "$V/certs/api.crossdesk.cn_bundle.crt" -noout -subject | grep -q renewed.example.com || fail "续期后应自动换成新证书"
sleep 2
[ "$(state crossdesk_server)" = running ] || fail "续期重启后 crossdesk_server 应运行"
bash "$MAIN" stop; no_leftover || fail "残留进程（8）"
[ "$(alive_supervisors)" = 0 ] || fail "stop 后还有监管进程（8）"

echo "== 9. 飞牛证书不存在：回退到自签"
sed -i 's/^CD_FNOS_CERT=.*/CD_FNOS_CERT=missing.example.com/' "$V/settings.env"
bash "$MAIN" start; sleep 1
openssl x509 -in "$V/certs/api.crossdesk.cn_bundle.crt" -noout -ext subjectAltName | grep -q 'DNS:nas.example.com' || fail "应回退为自签证书"
[ "$(state certwatch)" != running ] || fail "未用飞牛证书时不应起 certwatch"
bash "$MAIN" stop; no_leftover || fail "残留进程（9）"

echo "== 10. 证书文件（file）：复制指定证书，起 certwatch，证书文件更新后自动重启"
mkcert "$T/le" file1.example.com
printf 'CD_PUBLIC_HOST=nas.example.com\nCD_INTERNAL_IP=127.0.0.1\nCD_SIGNAL_PORT=19099\nCD_TURN_PORT=23478\nCD_CERT_SOURCE=file\nCD_CERT_FILE=%s\nCD_KEY_FILE=%s\nCOTURN_AUTH_SECRET=a\nCOTURN_STATELESS_NONCE_SECRET=b\n' "$T/le/fullchain.crt" "$T/le/private.key" > "$V/settings.env"
bash "$MAIN" start; sleep 1
openssl x509 -in "$V/certs/api.crossdesk.cn_bundle.crt" -noout -subject | grep -q file1.example.com || fail "应使用 CD_CERT_FILE 的证书"
[ "$(state certwatch)" = running ] || fail "file 模式应起 certwatch"
mkcert "$T/le" file2.example.com
for i in $(seq 1 15); do
  openssl x509 -in "$V/certs/api.crossdesk.cn_bundle.crt" -noout -subject 2>/dev/null | grep -q file2.example.com && break
  sleep 1
done
openssl x509 -in "$V/certs/api.crossdesk.cn_bundle.crt" -noout -subject | grep -q file2.example.com || fail "证书文件更新后应自动换新"
bash "$MAIN" stop; no_leftover || fail "残留进程（10）"
unset CERTWATCH_INTERVAL

echo "== 11. 通用 Linux 版：未配置时什么都不起；配置后 proxy 以 web 模式启动；CD_WEB_PORT=0 时跳过 proxy"
export CD_PLATFORM=linux
write_settings ""
: > "$T/pids"
bash "$MAIN" start; sleep 1
[ "$(grep -c . "$T/pids")" = 0 ] || fail "Linux 版未配置时不应启动任何进程"
bash "$MAIN" status || fail "Linux 版未配置时 status 应返回 0"
bash "$MAIN" stop
write_settings 127.0.0.1; echo "CD_WEB_PORT=19098" >> "$V/settings.env"
echo "127.0.0.1 127.0.0.1" > "$V/certs/.selfsigned-for"
bash "$MAIN" start; sleep 1
[ "$(state proxy)" = running ] || fail "Linux 版配置后 proxy 应运行"
[ "$(alive_fakes)" = 3 ] || fail "应有 3 个进程，实际 $(alive_fakes)"
bash "$MAIN" stop; no_leftover || fail "残留进程（11a）"
sed -i 's/^CD_WEB_PORT=.*/CD_WEB_PORT=0/' "$V/settings.env"
: > "$T/pids"
bash "$MAIN" start; sleep 1
[ "$(state proxy)" = skipped ] || fail "CD_WEB_PORT=0 时 proxy 应为 skipped，实际 $(state proxy)"
grep -q '^crossdesk-fnos-proxy ' "$T/pids" && fail "CD_WEB_PORT=0 时不应启动 proxy"
bash "$MAIN" status || fail "proxy 跳过时 status 应返回 0"
bash "$MAIN" stop; no_leftover || fail "残留进程（11b）"

echo "== 12. 自带 glibc：存在 lib/<架构>/glibc/ld.so 时经它启动原生程序"
mkdir -p "$TRIM_APPDEST/lib/$FA/glibc"
printf '#!/bin/sh\necho "ldso $$ $3" >> "%s/ldso"\nshift 2\nexec "$@"\n' "$T" > "$TRIM_APPDEST/lib/$FA/glibc/ld.so"
chmod +x "$TRIM_APPDEST/lib/$FA/glibc/ld.so"
echo 999.0 > "$TRIM_APPDEST/lib/$FA/glibc/min-version"   # 系统 glibc 比它旧：要经 ld.so
bash "$MAIN" start; sleep 1
grep -q "bin/$FA/crossdesk_server" "$T/ldso" || fail "crossdesk_server 应经 ld.so 启动"
grep -q "bin/$FA/turnserver" "$T/ldso" || fail "turnserver 应经 ld.so 启动"
grep -q "crossdesk-fnos-proxy" "$T/ldso" && fail "Go 代理是静态程序，不应经 ld.so"
bash "$MAIN" stop; no_leftover || fail "残留进程（12）"
echo 2.0 > "$TRIM_APPDEST/lib/$FA/glibc/min-version"     # 系统 glibc 够新：直接运行
: > "$T/ldso"
bash "$MAIN" start; sleep 1
[ -s "$T/ldso" ] && fail "系统 glibc 够新时不应经 ld.so"
[ "$(state crossdesk_server)" = running ] || fail "直接运行时 crossdesk_server 应运行"
bash "$MAIN" stop; no_leftover || fail "残留进程（12b）"
rm -rf "$TRIM_APPDEST/lib"

echo "== 13. run：前台运行，SIGTERM 后停掉全部进程并以 0 退出；进程彻底失败时以 1 退出"
: > "$T/pids"
bash "$MAIN" run & rp=$!
sleep 2
[ "$(alive_fakes)" = 2 ] || fail "run 后应有 2 个进程（proxy 已跳过），实际 $(alive_fakes)"
kill -TERM "$rp"
wait "$rp"; rc=$?
[ "$rc" = 0 ] || fail "SIGTERM 后 run 应以 0 退出，实际 $rc"
no_leftover || fail "run 退出后还有残留进程"
FAKE_CRASH=1 bash "$MAIN" run & rp=$!
for i in $(seq 1 30); do kill -0 "$rp" 2>/dev/null || break; sleep 1; done
kill -0 "$rp" 2>/dev/null && { kill -TERM "$rp"; fail "进程失败后 run 应自行退出"; }
wait "$rp"; rc=$?
[ "$rc" = 1 ] || fail "进程失败时 run 应以 1 退出，实际 $rc"
no_leftover || fail "run 失败退出后还有残留进程"
unset CD_PLATFORM

echo "== 14. 旧配置启动：补齐内部密钥，传入默认环境变量和中继配额"
write_settings 127.0.0.1
chmod 600 "$V/settings.env"
rm -f "$T/server.env" "$T/turnserver.args"
bash "$MAIN" start || fail "旧配置 start 返回非 0"
sleep 1
[ "$(grep -c '^CD_INTERNAL_KEY=' "$V/settings.env")" = 1 ] || fail "应补写一行内部密钥"
grep -Eq '^CD_INTERNAL_KEY=[0-9a-fA-F]{64}$' "$V/settings.env" || fail "内部密钥应为 64 位十六进制"
[ "$(stat -c %a "$V/settings.env")" = 600 ] || fail "配置文件权限应保持 600"
internal_key="$(sed -n 's/^CD_INTERNAL_KEY=//p' "$V/settings.env")"
for entry in CROSSDESK_ALLOW_TOKENLESS=0 "CROSSDESK_INTERNAL_KEY=$internal_key" \
  CROSSDESK_MAX_CONNECTIONS=500 CROSSDESK_HANDSHAKE_SOURCE_PER_MINUTE=60 COTURN_CREDENTIAL_TTL_SECONDS=600; do
  grep -Fxq -- "$entry" "$T/server.env" || fail "信令服务环境变量 ${entry%%=*} 不符合预期"
done
grep -Fxq -- '--user-quota=10' "$T/turnserver.args" || fail "每份中继凭据默认配额应为 10"
grep -Fxq -- '--total-quota=200' "$T/turnserver.args" || fail "中继默认总配额应为 200"
grep -Eq '^--(max-bps|bps-capacity)(=|$)' "$T/turnserver.args" && fail "默认不应传中继带宽上限"
bash "$MAIN" stop; no_leftover || fail "残留进程（14）"

echo "== 15. 通用 Linux 版：应用中继带宽上限并允许无令牌连接"
export CD_PLATFORM=linux
write_settings 127.0.0.1
cat >> "$V/settings.env" <<'EOT'
CD_TURN_SESSION_MBPS=8
CD_TURN_TOTAL_MBPS=100
CD_TURN_DEVICE_QUOTA=0
CD_ALLOW_TOKENLESS=1
EOT
rm -f "$T/server.env" "$T/turnserver.args"
bash "$MAIN" start || fail "限流配置 start 返回非 0"
sleep 1
grep -Fxq -- '--max-bps=1000000' "$T/turnserver.args" || fail "单会话带宽应为 1000000 字节/秒"
grep -Fxq -- '--bps-capacity=12500000' "$T/turnserver.args" || fail "总带宽应为 12500000 字节/秒"
grep -Eq '^--user-quota(=|$)' "$T/turnserver.args" && fail "每份中继凭据配额为 0 时不应传参"
grep -Fxq 'CROSSDESK_ALLOW_TOKENLESS=1' "$T/server.env" || fail "信令服务应允许无令牌连接"
bash "$MAIN" stop; no_leftover || fail "残留进程（15）"

echo "== 16. 只限总带宽：单会话上限取总带宽（coturn 要求两者同时设置）"
write_settings 127.0.0.1
echo 'CD_TURN_TOTAL_MBPS=50' >> "$V/settings.env"
rm -f "$T/server.env" "$T/turnserver.args"
bash "$MAIN" start || fail "只限总带宽 start 返回非 0"
sleep 1
grep -Fxq -- '--bps-capacity=6250000' "$T/turnserver.args" || fail "总带宽应为 6250000 字节/秒"
grep -Fxq -- '--max-bps=6250000' "$T/turnserver.args" || fail "单会话上限应取总带宽"
bash "$MAIN" stop; no_leftover || fail "残留进程（16）"

echo PASS
