#!/bin/bash
# 组装 crossdesk-desktop/app：代理、状态页、rootfs.tgz、rootfs.id。
# 用法：assemble-desktop.sh <amd64|arm64>
# shellcheck source=lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
set -euo pipefail
ARCH="${1:?用法：assemble-desktop.sh <amd64|arm64>}"
FA="$(fpk_arch "$ARCH")"
PKG="${FNOS_DIR}/crossdesk-desktop"
SRC="${BUILD_DIR}/desktop-${ARCH}"
[ -s "${SRC}/rootfs.tgz" ] && [ -s "${SRC}/rootfs.id" ] || die "先运行 build-desktop-rootfs.sh ${ARCH}"
[ -x "${BUILD_DIR}/out/${FA}/bin/crossdesk-fnos-proxy" ] || die "先运行 build-proxy.sh"
rm -rf "${PKG}/app/bin" "${PKG}/app/share" "${PKG}/app/rootfs.tgz" "${PKG}/app/rootfs.id"
install -d "${PKG}/app/bin/${FA}" "${PKG}/app/share/desktop-status"
install -m 0755 "${BUILD_DIR}/out/${FA}/bin/crossdesk-fnos-proxy" "${PKG}/app/bin/${FA}/"
cp "${FNOS_DIR}/frontend/desktop-status/"*.{html,js} "${PKG}/app/share/desktop-status/"
cp "${FNOS_DIR}/frontend/server-config/style.css" "${PKG}/app/share/desktop-status/"
cp "${SRC}/rootfs.tgz" "${SRC}/rootfs.id" "${PKG}/app/"
case "$ARCH" in amd64) plat=x86 ;; arm64) plat=arm ;; esac
sed -i "s/^platform .*/platform              = ${plat}/" "${PKG}/manifest"
log "组装完成：$(du -sh --apparent-size "${PKG}/app" | cut -f1)"
