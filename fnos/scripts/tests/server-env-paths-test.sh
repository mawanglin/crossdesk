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
