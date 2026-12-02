#!/bin/sh
# 通用 Linux 安装（tar.gz 包），需要 root。重复执行即升级。
set -e
cd "$(dirname "$0")"
[ "$(id -u)" = 0 ] || { echo "请使用 root 运行：sudo ./install.sh" >&2; exit 1; }
for c in bash openssl ss ip setsid flock runuser getent tar useradd; do
  command -v "$c" >/dev/null 2>&1 || { echo "缺少依赖命令：$c" >&2; exit 1; }
done

upgrade=0
[ -f /opt/crossdesk-server/crossdesk-server-ctl ] && upgrade=1
[ $upgrade = 1 ] && sh ./pkg/preinstall.sh upgrade

install -d -m 755 /opt
rm -rf /opt/crossdesk-server.new
cp -a opt /opt/crossdesk-server.new
rm -rf /opt/crossdesk-server
mv /opt/crossdesk-server.new /opt/crossdesk-server
if [ -d /etc/systemd/system ]; then
  install -m 644 crossdesk-server.service /etc/systemd/system/crossdesk-server.service
else
  echo "注意：没有 /etc/systemd/system，未安装 systemd 服务，可用 crossdesk-server-ctl start 启动"
fi
ln -sf /opt/crossdesk-server/crossdesk-server-ctl /usr/local/bin/crossdesk-server-ctl

sh ./pkg/postinstall.sh
echo "已安装到 /opt/crossdesk-server"
