#!/bin/sh
# 升级前：停止服务并备份数据库与配置
#   deb: preinst upgrade <旧版本> | rpm: %pre $1>=2 | install.sh: upgrade
# 本脚本来自新包，执行时 /opt/crossdesk-server 下还是旧版本文件，所以必须自包含。
# 备份失败只告警不中止：包管理器中途失败容易留下半安装状态。
ETC="${CD_ETC:-/etc/crossdesk-server}"
VAR="${CD_VAR:-/var/lib/crossdesk-server}"
SERVICE=crossdesk-server.service
MARKER="${VAR}/.restart-after-upgrade"

case "$1" in
  upgrade) ;;
  *[!0-9]*|'') exit 0 ;;
  *) [ "$1" -ge 2 ] || exit 0 ;;
esac
[ -f "${ETC}/settings.env" ] || exit 0

if [ -d /run/systemd/system ] && systemctl is-active --quiet "$SERVICE" 2>/dev/null; then
  systemctl stop "$SERVICE" && touch "$MARKER"
fi

[ -d "${VAR}/data" ] || exit 0
mkdir -p "${VAR}/backup"
out="${VAR}/backup/$(date +%Y%m%d-%H%M%S)-pkg-upgrade.tar.gz"
if err="$(tar -C / -czf "$out" "${ETC#/}/settings.env" "${VAR#/}/data" "${VAR#/}/certs" 2>&1)"; then
  chmod 600 "$out"
  id crossdesk >/dev/null 2>&1 && chown crossdesk:crossdesk "${VAR}/backup" "$out"
  # 保留最近 3 份
  # shellcheck disable=SC2012
  ls -1t "${VAR}/backup"/*.tar.gz 2>/dev/null | tail -n +4 | xargs -r rm -f
  echo "crossdesk-server：升级前备份已保存到 ${out}"
else
  rm -f "$out"
  echo "crossdesk-server：警告：升级前备份失败，继续升级：${err}" >&2
fi
exit 0
