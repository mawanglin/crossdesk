#!/bin/bash
# 生成被控端 rootfs 并打成 fnos/.build/desktop-<arch>/rootfs.tgz + rootfs.id。
# 用法：build-desktop-rootfs.sh <amd64|arm64>
# - 客户端 DEB 用本分支 CI 编出的 xfce 版（带访问令牌和 reregister），固定版本和 sha256；
#   CI 产物不在上游 Release 上，先从 Actions 下载放进 fnos/dist/clients/<版本>*/ 或 fnos/.build/debs/。
# - DEB 依赖里没写、但 Slint 运行时 dlopen 的库（libxkbcommon-x11、mesa）显式装上。
# - rootfs 放在 /var/tmp（overlay），ZFS 上 dpkg 会报 EXDEV。
# - dpkg 用 force-unsafe-io：rootfs 是一次性生成再打包的，不需要逐个文件 fsync；底层是 ZFS 时 fsync 极慢，
#   NAS 上用 qemu 生成 arm64 rootfs 时 dpkg 两小时只装了一小部分（2026-12-06 实测）。
# - arm64 需要能运行 aarch64 程序的环境（原生 arm64 机器，或有 qemu binfmt 的机器）；本机没有，见任务 10。
# shellcheck source=lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
set -euo pipefail
ARCH="${1:?用法：build-desktop-rootfs.sh <amd64|arm64>}"
CD_VER="v1.7.8-3-20261203"   # CI run 47137538292（提交 e18a6b37）
case "$ARCH" in
  amd64) DEB_SHA=bb08a659eee44651db914ab8b52feafdc95236800a8359ddbd7578e1fac03c8c ;;
  arm64) DEB_SHA=e374f382549d80e36c245df25c977586a4367a008f2fb5eb1d81dbf2e7018226 ;;
  *) die "不支持的架构：$ARCH" ;;
esac
DEB="crossdesk-virtual-desktop-xfce-linux-${ARCH}-${CD_VER}.deb"
WORK="${DESKTOP_WORK:-/var/tmp/crossdesk-fnos/desktop-${ARCH}}"
ROOTFS="${WORK}/rootfs"
OUT="${BUILD_DIR}/desktop-${ARCH}"
mkdir -p "${BUILD_DIR}/debs" "$OUT"

if [ ! -f "${BUILD_DIR}/debs/${DEB}" ]; then
  src="$(ls -1 "${FNOS_DIR}"/dist/clients/*/"${DEB}" 2>/dev/null | head -n 1 || true)"
  [ -n "$src" ] || die "找不到 ${DEB}：从 GitHub Actions 下载该 CI 产物，放进 fnos/dist/clients/${CD_VER}*/ 或 ${BUILD_DIR}/debs/"
  cp "$src" "${BUILD_DIR}/debs/${DEB}"
fi
echo "${DEB_SHA}  ${BUILD_DIR}/debs/${DEB}" | sha256sum -c - >/dev/null || die "${DEB} 校验失败"

PACKAGES="ca-certificates,tzdata,locales,bubblewrap,bsdutils,procps,dbus,dbus-x11,xauth,xvfb,xfce4,xfce4-terminal,x11-xserver-utils"
PACKAGES="${PACKAGES},fonts-noto-cjk,fcitx5,fcitx5-chinese-addons,libxkbcommon-x11-0,libxkbcommon0,libgl1-mesa-dri,libegl-mesa0,libglx-mesa0"

# .built 里记着装进去的 DEB 的 sha256；换了 DEB 就重建 rootfs，不复用旧客户端。
if [ "$(cat "${ROOTFS}/.built" 2>/dev/null)" != "$DEB_SHA" ]; then
  log "生成 rootfs（${ARCH}）：${ROOTFS}"
  sudo rm -rf "$ROOTFS"; sudo mkdir -p "$WORK"
  sudo cp "${BUILD_DIR}/debs/${DEB}" "${WORK}/crossdesk.deb"
  sudo mmdebstrap --mode=root --variant=apt --arch="$ARCH" \
    --aptopt='APT::Install-Recommends "false"' \
    --include="$PACKAGES" \
    --keyring=/usr/share/keyrings/debian-archive-keyring.gpg \
    --dpkgopt='force-unsafe-io' \
    --dpkgopt='path-exclude=/usr/share/man/*' --dpkgopt='path-exclude=/usr/share/doc/*' --dpkgopt='path-exclude=/usr/share/info/*' \
    --customize-hook="copy-in ${WORK}/crossdesk.deb /tmp" \
    --customize-hook='chroot "$1" sh -c "DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends /tmp/crossdesk.deb && rm -f /tmp/crossdesk.deb"' \
    --customize-hook='chroot "$1" sh -c "printf \"zh_CN.UTF-8 UTF-8\nen_US.UTF-8 UTF-8\n\" > /etc/locale.gen && locale-gen"' \
    bookworm "$ROOTFS" \
    "deb http://deb.debian.org/debian bookworm main" \
    "deb http://deb.debian.org/debian bookworm-updates main" \
    "deb http://deb.debian.org/debian-security bookworm-security main"
  echo "$DEB_SHA" | sudo tee "${ROOTFS}/.built" >/dev/null
fi

log "整理 rootfs"
sudo bash -e -o pipefail -c "
  cd '${ROOTFS}'
  mkdir -p home/cddesk mnt opt/fnos
  for f in resolv.conf hosts timezone localtime passwd group machine-id; do rm -f etc/\$f; touch etc/\$f; done
  rm -rf dev && mkdir dev
  find . -xdev \\( -type b -o -type c -o -type p -o -type s \\) -delete
  rm -rf var/cache/* var/lib/apt/lists/* var/log/*
  find usr/share/locale -mindepth 1 -maxdepth 1 ! -name 'zh_CN' ! -name 'zh_TW' ! -name 'en*' ! -name 'locale.alias' -exec rm -rf {} +
  find . -xdev -perm /6000 -type f -exec chmod ug-s {} +
  rm -f .built.tmp
"
sudo python3 "${FNOS_DIR}/scripts/tools/fix_links.py" "$ROOTFS"
[ -x "${ROOTFS}/usr/bin/bwrap" ] || die "rootfs 里没有 bwrap"
[ -x "${ROOTFS}/usr/lib/crossdesk/crossdesk-bin" ] || die "rootfs 里没有 crossdesk"

log "打包 rootfs.tgz"
sudo tar --numeric-owner --exclude=./.built -C "$ROOTFS" -czf "${OUT}/rootfs.tgz.part" .
sudo chown "$(id -u):$(id -g)" "${OUT}/rootfs.tgz.part"
mv "${OUT}/rootfs.tgz.part" "${OUT}/rootfs.tgz"
echo "cd-${ARCH}-$(date -u +%Y%m%d%H%M%S)" > "${OUT}/rootfs.id"
log "完成：${OUT}/rootfs.tgz（$(du -h --apparent-size "${OUT}/rootfs.tgz" | cut -f1)），id $(cat "${OUT}/rootfs.id")"
