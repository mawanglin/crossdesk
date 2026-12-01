#!/bin/bash
# shellcheck disable=SC2034  # 变量由 source 本文件的脚本使用
# crossdesk-server fpk 公共变量和函数（main 和各回调都 source 它）
set -u
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:${PATH}"

case "$(uname -m)" in
  x86_64)  FA=x86_64 ;;
  aarch64) FA=aarch64 ;;
  *) echo "不支持的架构：$(uname -m)" > "${TRIM_TEMP_LOGFILE:-/dev/stderr}"; exit 1 ;;
esac

CMD_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CTL_CMD="${CMD_DIR}/main"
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
  return 0
}

# 取本机局域网 IPv4：用 metric 最小的默认路由的 src（或其网卡地址）。
# 不用 ip route get 1.1.1.1：装了代理/VPN（如 198.18.0.0/15 的虚拟网卡）时会选到虚拟网卡。
default_internal_ip() {
  command -v ip >/dev/null 2>&1 || return 0
  local best dev src
  best="$(ip -4 route show default 2>/dev/null | awk '{m=0;d="";s="";for(i=1;i<NF;i++){if($i=="metric")m=$(i+1);if($i=="dev")d=$(i+1);if($i=="src")s=$(i+1)}print m, d, s}' | sort -n | head -1)"
  dev="$(echo "$best" | awk '{print $2}')"; src="$(echo "$best" | awk '{print $3}')"
  if [ -z "$src" ] && [ -n "$dev" ]; then
    src="$(ip -4 -o addr show dev "$dev" 2>/dev/null | awk '{sub(/\/.*/,"",$4); print $4; exit}')"
  fi
  echo "$src"
  return 0
}

# 证书准备。selfsigned：证书缺失，或者公网地址/对内 IP 变了，就重新签发服务器证书（根证书复用）。
# fnos：从飞牛证书目录复制（任务 13 实现），失败时回退到自签。
# 签发失败只记日志；随后 check_ready 发现证书缺失，就只起配置页。
prepare_certs() {
  [ -n "$CD_PUBLIC_HOST" ] || return 0
  if [ "$CD_CERT_SOURCE" = fnos ]; then
    copy_fnos_cert && return 0
    log_msg "读取飞牛证书失败，回退到自签证书"
  fi
  local stamp="${CERT_DIR}/.selfsigned-for" want="${CD_PUBLIC_HOST} ${CD_INTERNAL_IP}"
  if [ -s "${CERT_DIR}/api.crossdesk.cn.key" ] && [ -s "${CERT_DIR}/api.crossdesk.cn_bundle.crt" ] \
     && [ "$(cat "$stamp" 2>/dev/null)" = "$want" ]; then
    return 0
  fi
  log_msg "为 ${want} 签发自签证书"
  # shellcheck disable=SC2086  # CD_INTERNAL_IP 为空时不传
  if "${GEN_CERT_CMD:-${CMD_DIR}/gen_cert.sh}" "$CERT_DIR" "$CD_PUBLIC_HOST" ${CD_INTERNAL_IP} >> "$LOG_FILE" 2>&1; then
    echo "$want" > "$stamp"
  else
    log_msg "自签证书签发失败"
  fi
}

copy_fnos_cert() { return 1; }   # 任务 13 在 NAS 上核实证书目录后实现
