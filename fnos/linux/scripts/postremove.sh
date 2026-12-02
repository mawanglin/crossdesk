#!/bin/sh
# deb purge 时删除配置、数据和用户；普通卸载保留数据
if [ "$1" = purge ]; then
  rm -rf /etc/crossdesk-server /var/lib/crossdesk-server
  userdel crossdesk >/dev/null 2>&1 || true
fi
if [ -d /run/systemd/system ]; then
  systemctl daemon-reload >/dev/null 2>&1 || true
fi
exit 0
