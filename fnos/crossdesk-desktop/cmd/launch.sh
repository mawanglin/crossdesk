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
# shellcheck disable=SC2012  # 文件名固定（ld-linux-*.so.*）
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
  host="$CDD_HOST"
  # 官方无界面客户端没有令牌设置，把令牌写进地址（minirtc 会原样带进 wss 地址的 query）
  [ -n "$CDD_TOKEN" ] && host="${CDD_HOST}/?token=${CDD_TOKEN}"
  printf 'settings set server_host %s\nsettings set server_port %s\nsettings set self_hosted on\n' "$host" "$CDD_PORT" >&3
else
  printf 'settings set self_hosted off\n' >&3
fi

# 本机测试环境（容器里）建不了新的 PID 命名空间，设 CDD_TEST_NO_PIDNS=1 跳过
pid_args=(--unshare-pid)
[ -n "${CDD_TEST_NO_PIDNS:-}" ] && pid_args=()

unset LD_PRELOAD LD_LIBRARY_PATH
exec "$LOADER" --library-path "$LIBDIR" "${ROOTFS}/usr/bin/bwrap" \
  --unshare-user --unshare-ipc --unshare-uts "${pid_args[@]}" --new-session --die-with-parent \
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
