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
  CDD_SIZE=1920x1080; CDD_SERVER=official; CDD_HOST=""; CDD_PORT=""; CDD_TOKEN=""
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
  # shellcheck disable=SC2016  # $1/$2 由子 bash 展开
  timeout 2 bash -c 'printf "%s\n" "$1" > "$2"' _ "$1" "$FIFO"
}
