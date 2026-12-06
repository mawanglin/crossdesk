#!/bin/bash
# 创建或更新 Debian 12 构建环境（glibc 2.36，与 fnOS 一致），装好 amd64 原生和 arm64 交叉编译所需的包，
# 并在持久的 CHROOT_HOME 里安装 xmake。可重复执行。
#
# 本机环境的几个坑（2026-12-01 实测）：
#   - 容器没有 CAP_SYS_ADMIN，不能 mount；装包用 sudo chroot（不挂 /proc 也能用），编译用 bwrap（见 common.sh）。
#   - chroot 放在 /config（ZFS）上时 dpkg 报 EXDEV，所以放在 overlay 上的 /var/tmp（易失，丢了就重建）。
#   - mmdebstrap minbase 不带 keyring，sources 里 signed-by 指向的文件要从宿主机拷进去。
#   - libevent-dev 不能 amd64/arm64 共存，arm64 只装运行库，头文件在 build-coturn.sh 里另行处理。
# shellcheck source=lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

if [ ! -x "${CHROOT_DIR}/bin/bash" ]; then
  command -v mmdebstrap >/dev/null || { log "安装 mmdebstrap（装在易失的 /usr，容器重置后需重装）"; sudo apt-get install -y mmdebstrap debian-archive-keyring; }
  log "创建构建环境：${CHROOT_DIR}"
  sudo mkdir -p "$(dirname "${CHROOT_DIR}")"
  sudo mmdebstrap --variant=minbase --include=build-essential bookworm "${CHROOT_DIR}" http://deb.debian.org/debian
fi

if [ ! -e "${CHROOT_DIR}/usr/share/keyrings/debian-archive-keyring.pgp" ]; then
  [ -e /usr/share/keyrings/debian-archive-keyring.pgp ] || sudo apt-get install -y debian-archive-keyring
  sudo mkdir -p "${CHROOT_DIR}/usr/share/keyrings"
  sudo cp /usr/share/keyrings/debian-archive-keyring.pgp /usr/share/keyrings/debian-archive-keyring.gpg "${CHROOT_DIR}/usr/share/keyrings/"
fi

# chroot_run 把根只读绑进 bwrap，挂载点必须事先存在，否则报 "Can't mkdir /src: Read-only file system"。
sudo mkdir -p "${CHROOT_DIR}${CHROOT_SRC}" "${CHROOT_DIR}/build"

log "安装构建依赖（amd64 + arm64 交叉）"
chroot_root '
set -e
dpkg --print-foreign-architectures | grep -qx arm64 || dpkg --add-architecture arm64
apt-get update -q
apt-get install -y -q --no-install-recommends \
  ca-certificates curl git unzip xz-utils pkg-config cmake ninja-build file patchelf \
  autoconf automake libtool perl python3 \
  libssl-dev libevent-dev libsqlite3-dev \
  crossbuild-essential-arm64 libssl-dev:arm64 libsqlite3-dev:arm64 \
  libevent-2.1-7:arm64 libevent-core-2.1-7:arm64 libevent-extra-2.1-7:arm64 \
  libevent-openssl-2.1-7:arm64 libevent-pthreads-2.1-7:arm64
apt-get clean
'

log "安装 xmake（装在持久目录 ${CHROOT_HOME}）"
chroot_run '
set -e
if ! command -v xmake >/dev/null; then
  curl -fsSL https://xmake.io/shget.text -o /tmp/xmake-get.sh
  bash /tmp/xmake-get.sh v3.0.5
fi
xmake --version | head -1
ldd --version | head -1
aarch64-linux-gnu-gcc --version | head -1
'
log "构建环境就绪"
