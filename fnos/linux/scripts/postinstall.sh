#!/bin/sh
# deb: configure <旧版本> | rpm: $1 = 1 安装 / 2 升级 | install.sh
set -e
U=crossdesk
ETC="${CD_ETC:-/etc/crossdesk-server}"
VAR="${CD_VAR:-/var/lib/crossdesk-server}"
SERVICE=crossdesk-server.service
MARKER="${VAR}/.restart-after-upgrade"

if ! id "$U" >/dev/null 2>&1; then
  NOLOGIN=/usr/sbin/nologin; [ -x "$NOLOGIN" ] || NOLOGIN=/sbin/nologin
  useradd --system --user-group --home-dir "$VAR" --no-create-home --shell "$NOLOGIN" --comment "CrossDesk Server" "$U"
fi
install -d -m 700 -o "$U" -g "$U" "$ETC" "$VAR"
chown -R "$U:$U" "$ETC" "$VAR"

if [ -d /run/systemd/system ]; then
  systemctl daemon-reload >/dev/null 2>&1 || true
  if [ -f "$MARKER" ]; then
    rm -f "$MARKER"   # preinstall 为备份停掉了服务，升级完重新启动
    systemctl start "$SERVICE" || echo "crossdesk-server：服务启动失败，请查看 journalctl -u $SERVICE" >&2
  else
    systemctl try-restart "$SERVICE" >/dev/null 2>&1 || true
  fi
fi

if [ ! -f "$ETC/settings.env" ]; then
  cat <<'MSG'

CrossDesk Server 已安装。下一步：
  sudo crossdesk-server-ctl init --public-host <你的域名或公网IP>
  sudo systemctl enable --now crossdesk-server

MSG
fi
exit 0
