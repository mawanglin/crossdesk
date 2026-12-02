#!/bin/bash
# 编译 crossdesk_server。用法：build-server-bin.sh <amd64|arm64>
# 输出：fnos/.build/out/<fpk_arch>/bin/crossdesk_server 和 .../lib/*.so
# shellcheck source=lib/common.sh
# shellcheck source-path=SCRIPTDIR
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
ARCH="${1:?用法：build-server-bin.sh <amd64|arm64>}"
FA="$(fpk_arch "$ARCH")"
SRC="${BUILD_DIR}/srv-src-${ARCH}"
OUT="${BUILD_DIR}/out/${FA}"

log "准备 crossdesk-server 源码副本并打补丁（${ARCH}）"
mkdir -p "$BUILD_DIR"
rm -rf "$SRC" && cp -a "${FNOS_DIR}/upstream/crossdesk-server" "$SRC"
# 子模块里的 .git 是文件，也可能是目录
find "$SRC" -name .git -prune -exec rm -rf {} +
for p in "${FNOS_DIR}"/patches/crossdesk-server/*.patch; do
  patch -d "$SRC" -p1 --forward --batch < "$p" || die "补丁打不上：$(basename "$p")（上游可能已改动，需要更新补丁）"
done

if [ "$ARCH" = amd64 ]; then
  XF="-m release -y"
else
  # --ar/--arflags：xmake 的 openssl3 包交叉编译时把 ARFLAGS 置空，gcc-ar 会报 "two different operation options"
  XF="-m release -y -p linux -a arm64 --cross=aarch64-linux-gnu- --toolchain=cross --ar=aarch64-linux-gnu-ar --arflags=-cr"
fi
chroot_run "cd /build/$(basename "$SRC") && xmake f ${XF} && xmake build -y crossdesk_server"

BIN="$(find "$SRC/build" -type f -name crossdesk_server -path '*release*' | head -1)"
[ -n "$BIN" ] || die "没找到编译产物"
rm -f "$OUT/bin/crossdesk_server"   # out/<arch> 与 turnserver、proxy 共用，只删自己的产物
mkdir -p "$OUT/bin" "$OUT/lib"
install -m 0755 "$BIN" "$OUT/bin/crossdesk_server"
bundle_libs "$OUT/bin/crossdesk_server" "$OUT/lib" "$ARCH"
# shellcheck disable=SC2016  # $ORIGIN 要原样传给 patchelf
patchelf --set-rpath '$ORIGIN/../../lib/'"$FA" "$OUT/bin/crossdesk_server"
file "$OUT/bin/crossdesk_server"
log "crossdesk_server（${FA}）完成；附带的库：$(find "$OUT/lib" -type f -printf '%f ')"
