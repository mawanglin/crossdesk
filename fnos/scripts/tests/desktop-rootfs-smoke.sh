#!/bin/bash
# 在 bwrap 里起无头 Xfce + CrossDesk，60 秒内必须拿到设备 ID（需要能连官方服务器）。
# 用法：desktop-rootfs-smoke.sh [rootfs 目录]（默认 /var/tmp/crossdesk-fnos/desktop-amd64/rootfs）
set -u
R="${1:-/var/tmp/crossdesk-fnos/desktop-amd64/rootfs}"
T="$(mktemp -d)"; trap 'kill "$feeder" 2>/dev/null; rm -rf "$T"' EXIT
mkdir -p "$T/home"; mkfifo "$T/in"
printf 'root:x:0:0:root:/root:/bin/sh\ncddesk:x:%s:%s::/home/cddesk:/bin/bash\n' "$(id -u)" "$(id -g)" > "$T/passwd"
printf 'root:x:0:\ncddesk:x:%s:\n' "$(id -g)" > "$T/group"
( sleep 40; echo status; sleep 3; echo quit; sleep 30 ) > "$T/in" & feeder=$!
timeout 70 env -i PATH=/usr/bin:/bin bwrap --unshare-user --ro-bind "$R" / --bind "$T/home" /home/cddesk \
  --ro-bind "$T/passwd" /etc/passwd --ro-bind "$T/group" /etc/group --proc /proc --dev /dev --tmpfs /tmp --tmpfs /run \
  --ro-bind /etc/resolv.conf /etc/resolv.conf --share-net --die-with-parent \
  --setenv HOME /home/cddesk --setenv USER cddesk --setenv LANG zh_CN.UTF-8 \
  script -qfec "crossdesk --headless-size 1280x720 --headless-session startxfce4" /dev/null < "$T/in" > "$T/out" 2>&1
rc=$?
out="$(sed 's/\x1b\[[0-9;]*[a-zA-Z]//g; s/\r//g' "$T/out")"
echo "$out" | tail -12
[ "$rc" = 0 ] || { echo "FAIL: 退出码 $rc"; exit 1; }
echo "$out" | grep -Eq '^设备 ID: [0-9]+' || { echo "FAIL: 没拿到设备 ID"; exit 1; }
echo "$out" | grep -Eq '^连接密码: [A-Za-z0-9]{6}$' || { echo "FAIL: 没拿到密码"; exit 1; }
echo PASS
