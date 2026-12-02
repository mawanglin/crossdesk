#!/bin/sh
# 卸载 tar.gz 包安装的版本。加 --purge 同时删除配置和数据。
set -e
[ "$(id -u)" = 0 ] || { echo "请使用 root 运行" >&2; exit 1; }
if [ -d /run/systemd/system ]; then
  systemctl disable --now crossdesk-server.service >/dev/null 2>&1 || true
elif [ -x /opt/crossdesk-server/crossdesk-server-ctl ]; then
  /opt/crossdesk-server/crossdesk-server-ctl stop >/dev/null 2>&1 || true
fi
rm -f /etc/systemd/system/crossdesk-server.service /usr/local/bin/crossdesk-server-ctl
rm -rf /opt/crossdesk-server
if [ "${1:-}" = --purge ]; then
  rm -rf /etc/crossdesk-server /var/lib/crossdesk-server
  userdel crossdesk >/dev/null 2>&1 || true
  echo "已卸载并删除全部配置和数据"
else
  echo "已卸载，配置和数据保留在 /etc/crossdesk-server 和 /var/lib/crossdesk-server（--purge 可删除）"
fi
if [ -d /run/systemd/system ]; then systemctl daemon-reload || true; fi
