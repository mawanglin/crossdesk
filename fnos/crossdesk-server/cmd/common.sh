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
# 通用 Linux 版把配置放在 /etc/crossdesk-server（由 crossdesk-server-ctl 设置 CD_SETTINGS_FILE）
SETTINGS="${CD_SETTINGS_FILE:-${VAR}/settings.env}"
# fnos：经飞牛网关访问配置页；linux：通用 Linux 版，没有网关，Web 控制端直接监听 CD_WEB_PORT
CD_PLATFORM="${CD_PLATFORM:-fnos}"
CERT_DIR="${VAR}/certs"
DATA_DIR="${VAR}/data"
LOG_DIR="${VAR}/logs"
RUN_DIR="${VAR}/run"
LOG_FILE="${LOG_DIR}/app.log"
APP_SOCK="${APP}/app.sock"
# 飞牛证书目录（冒号分隔）。布局：<目录>/<证书名>/<时间戳>/{fullchain.crt,private.key,...}，
# 文件属主 root:www-data、权限 0660；cdsvc 通过 config/privilege 的 join-groups 加入 www-data 组来读取。
FNOS_CERT_DIRS="${FNOS_CERT_DIRS:-/usr/trim/var/trim_connect/ssls}"

# 通用 Linux 版自带 glibc（lib/<架构>/glibc，含 ld.so 和 min-version）。系统 glibc 比 min-version 旧
# （如 Ubuntu 22.04、RHEL 9）时用自带的 ld.so 启动原生程序；系统够新就直接运行，避免和系统 NSS 模块混用。
# fpk 没有这个目录，直接执行。用法："${NATIVE[@]}" "${BIN}/程序" 参数...
NATIVE=()
if [ -f "${APP}/lib/${FA}/glibc/ld.so" ]; then
  _need="$(cat "${APP}/lib/${FA}/glibc/min-version" 2>/dev/null)"
  _have="$(getconf GNU_LIBC_VERSION 2>/dev/null | awk '{print $2}')"
  if [ -z "$_need" ] || [ -z "$_have" ] || [ "$(printf '%s\n%s\n' "$_have" "$_need" | sort -V | head -1)" != "$_need" ]; then
    NATIVE=("${APP}/lib/${FA}/glibc/ld.so" --library-path "${APP}/lib/${FA}/glibc:${APP}/lib/${FA}")
  fi
  unset _need _have
fi

log_msg() { echo "$(date '+%F %T') $*" >> "$LOG_FILE" 2>/dev/null; }

load_settings() {
  CD_PUBLIC_HOST=""; CD_INTERNAL_IP=""; CD_SIGNAL_PORT=9099; CD_TURN_PORT=3490
  CD_MIN_PORT=50000; CD_MAX_PORT=60000; CD_CERT_SOURCE=selfsigned; CD_FNOS_CERT=""
  CD_CERT_FILE=""; CD_KEY_FILE=""; CD_WEB_PORT=""; CD_WEB_USER=""; CD_WEB_PASS=""
  CD_ADMIN_USER=""; CD_ADMIN_PASS=""; COTURN_AUTH_SECRET=""; COTURN_STATELESS_NONCE_SECRET=""
  CD_ALLOW_TOKENLESS=0; CD_TURN_SESSION_MBPS=0; CD_TURN_TOTAL_MBPS=0; CD_TURN_DEVICE_QUOTA=10
  CD_TURN_TOTAL_QUOTA=200; CD_MAX_CONNECTIONS=500; CD_CONN_PER_IP_PER_MIN=60; CD_INTERNAL_KEY=""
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

# 通用 Linux 版是否启用 Web 控制端（load_settings 之后调用）
web_enabled() { [ -n "$CD_WEB_PORT" ] && [ "$CD_WEB_PORT" != 0 ]; }

# 写一份默认配置（文件已存在就不动）。install_callback 和 crossdesk-server-ctl init 共用。
write_default_settings() {
  [ -f "$SETTINGS" ] && return 0
  local web=""
  [ "$CD_PLATFORM" = linux ] && web=9098
  ( umask 077
    cat > "$SETTINGS" <<EOT
# 由 crossdesk-server 配置页维护，请勿手动加引号
CD_PUBLIC_HOST=
CD_INTERNAL_IP=$(default_internal_ip)
CD_SIGNAL_PORT=9099
CD_TURN_PORT=3490
CD_MIN_PORT=50000
CD_MAX_PORT=60000
CD_CERT_SOURCE=selfsigned
CD_FNOS_CERT=
CD_CERT_FILE=
CD_KEY_FILE=
CD_WEB_PORT=${web}
CD_WEB_USER=
CD_WEB_PASS=
CD_ADMIN_USER=
CD_ADMIN_PASS=
CD_ALLOW_TOKENLESS=0
CD_TURN_SESSION_MBPS=0
CD_TURN_TOTAL_MBPS=0
CD_TURN_DEVICE_QUOTA=10
CD_TURN_TOTAL_QUOTA=200
CD_MAX_CONNECTIONS=500
CD_CONN_PER_IP_PER_MIN=60
CD_INTERNAL_KEY=$(openssl rand -hex 32)
COTURN_AUTH_SECRET=$(openssl rand -hex 32)
COTURN_STATELESS_NONCE_SECRET=$(openssl rand -hex 32)
EOT
  )
  chmod 600 "$SETTINGS"
}

# 老版本升级上来的配置没有内部密钥：补一个（追加一行，保持 600）。load_settings 之后调用。
ensure_internal_key() {
  [ -n "$CD_INTERNAL_KEY" ] && return 0
  [ -f "$SETTINGS" ] || return 0
  CD_INTERNAL_KEY="$(openssl rand -hex 32)"
  ( umask 077; printf 'CD_INTERNAL_KEY=%s\n' "$CD_INTERNAL_KEY" >> "$SETTINGS" )
  chmod 600 "$SETTINGS"
}

# 证书准备。selfsigned：证书缺失，或者公网地址/对内 IP 变了，就重新签发服务器证书（根证书复用）。
# fnos：从飞牛证书目录复制；file：从 CD_CERT_FILE / CD_KEY_FILE 复制（通用 Linux 版，如 certbot 的证书）。
# 两者失败时都回退到自签。
# 签发失败只记日志；随后 check_ready 发现证书缺失，就只起配置页。
prepare_certs() {
  [ -n "$CD_PUBLIC_HOST" ] || return 0
  if [ "$CD_CERT_SOURCE" = fnos ] || [ "$CD_CERT_SOURCE" = file ]; then
    if copy_ext_cert; then
      rm -f "${CERT_DIR}/.selfsigned-for"   # 以后切回自签时要重新签发
      return 0
    fi
    log_msg "读取证书（${CD_CERT_SOURCE}：${CD_FNOS_CERT}${CD_CERT_FILE}）失败，回退到自签证书"
  fi
  rm -f "${CERT_DIR}/.ext-from" "${CERT_DIR}/.fnos-from"   # 当前不是外部证书：不起 certwatch，切回时重新复制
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

# 找到 CD_FNOS_CERT 最新一次签发的证书，输出“证书路径<TAB>私钥路径”；找不到返回 1
fnos_cert_src() {
  [ -n "$CD_FNOS_CERT" ] || return 1
  case "$CD_FNOS_CERT" in */*|.|..) return 1 ;; esac
  local base d="" latest f crt="" key=""
  local IFS=:
  for base in $FNOS_CERT_DIRS; do
    [ -d "${base}/${CD_FNOS_CERT}" ] && { d="${base}/${CD_FNOS_CERT}"; break; }
  done
  unset IFS
  [ -n "$d" ] || return 1
  # 子目录名是签发时间戳，取最大的
  latest="$(find "$d" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' 2>/dev/null | sort -n | tail -1)"
  [ -n "$latest" ] || return 1
  d="${d}/${latest}"
  for f in fullchain.crt cert.crt "${CD_FNOS_CERT}.crt"; do [ -f "${d}/${f}" ] && { crt="${d}/${f}"; break; }; done
  if [ -z "$crt" ]; then
    for f in "$d"/*.crt; do
      case "${f##*/}" in issuer*|issued*) continue ;; esac
      [ -f "$f" ] && { crt="$f"; break; }
    done
  fi
  [ -f "${d}/private.key" ] && key="${d}/private.key"
  if [ -z "$key" ]; then for f in "$d"/*.key; do [ -f "$f" ] && { key="$f"; break; }; done; fi
  [ -n "$crt" ] && [ -n "$key" ] || return 1
  printf '%s\t%s\n' "$crt" "$key"
}

# 当前证书来源（fnos 或 file）的“证书路径<TAB>私钥路径”；不是外部证书或找不到返回 1
ext_cert_src() {
  case "$CD_CERT_SOURCE" in
    fnos) fnos_cert_src ;;
    file)
      [ -n "$CD_CERT_FILE" ] && [ -n "$CD_KEY_FILE" ] && [ -f "$CD_CERT_FILE" ] && [ -f "$CD_KEY_FILE" ] || return 1
      printf '%s\t%s\n' "$CD_CERT_FILE" "$CD_KEY_FILE" ;;
    *) return 1 ;;
  esac
}

# 把外部证书（飞牛证书或证书文件）复制成 api.crossdesk.cn.key / api.crossdesk.cn_bundle.crt。
# 来源没变（.ext-from 里记的路径和指纹一致）就不动；读不了、私钥和证书不配对都返回 1。
copy_ext_cert() {
  local src crt key sig tmp
  src="$(ext_cert_src)" || return 1
  crt="${src%%$'\t'*}"; key="${src#*$'\t'}"
  sig="$(ext_cert_sig "$crt" "$key")" || return 1
  if [ "$(cat "${CERT_DIR}/.ext-from" 2>/dev/null)" = "$sig" ] \
     && [ -s "${CERT_DIR}/api.crossdesk.cn.key" ] && [ -s "${CERT_DIR}/api.crossdesk.cn_bundle.crt" ]; then
    return 0
  fi
  [ "$(openssl x509 -in "$crt" -noout -pubkey 2>/dev/null)" = "$(openssl pkey -in "$key" -pubout 2>/dev/null)" ] \
    || { log_msg "证书 ${crt} 与私钥不配对"; return 1; }
  tmp="$(mktemp -d "${CERT_DIR}/.tmp.XXXXXX")" || return 1
  if cp "$key" "${tmp}/k" && cp "$crt" "${tmp}/c"; then
    chmod 600 "${tmp}/k"; chmod 644 "${tmp}/c"
    mv -f "${tmp}/k" "${CERT_DIR}/api.crossdesk.cn.key"
    mv -f "${tmp}/c" "${CERT_DIR}/api.crossdesk.cn_bundle.crt"
    rm -rf "$tmp"
    echo "$sig" > "${CERT_DIR}/.ext-from"
    rm -f "${CERT_DIR}/.fnos-from"   # 旧版本的记录文件
    log_msg "已使用证书：${crt}"
    return 0
  fi
  rm -rf "$tmp"
  return 1
}

# 来源签名：证书路径 + 证书和私钥内容的 sha256（读不到私钥就失败）
ext_cert_sig() {
  local h
  h="$(cat "$1" "$2" 2>/dev/null | sha256sum | awk '{print $1}')" || return 1
  [ -r "$2" ] && [ -r "$1" ] || return 1
  echo "$1 $h"
}

# 外部证书来源有变化（续期了，或者换了证书）返回 0
ext_cert_changed() {
  local src sig
  src="$(ext_cert_src)" || return 1
  sig="$(ext_cert_sig "${src%%$'\t'*}" "${src#*$'\t'}")" || return 1
  [ "$(cat "${CERT_DIR}/.ext-from" 2>/dev/null)" != "$sig" ]
}
