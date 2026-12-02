#!/bin/sh
# 卸载（不是升级）时停止并禁用服务。deb: remove | rpm: $1 = 0
case "$1" in
  remove|0)
    if [ -d /run/systemd/system ]; then
      systemctl disable --now crossdesk-server.service >/dev/null 2>&1 || true
    fi ;;
esac
exit 0
