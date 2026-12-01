#!/bin/bash
# 编译 coturn 的 turnserver。用法：build-coturn.sh <amd64|arm64>
# 输出：fnos/.build/out/<fpk_arch>/bin/turnserver 和 .../lib/*.so*
# 两个架构共用 fnos/.build/coturn-src 一份源码，构建目录分开（b-amd64、b-arm64）。
# shellcheck source=lib/common.sh
# shellcheck source-path=SCRIPTDIR
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
ARCH="${1:?用法：build-coturn.sh <amd64|arm64>}"
FA="$(fpk_arch "$ARCH")"
COTURN_TAG="${COTURN_TAG:-4.19.2}"
SRC="${BUILD_DIR}/coturn-src"
OUT="${BUILD_DIR}/out/${FA}"

mkdir -p "$BUILD_DIR"
if [ ! -d "$SRC/.git" ]; then
  log "下载 coturn ${COTURN_TAG}"
  git clone -q --depth 1 -b "$COTURN_TAG" https://github.com/coturn/coturn.git "$SRC" 2>&1 | grep -v -i -E '^(note|you are in|changes|if you|do so|\s*$|or undo|turn off|\s+git switch|warning: refs)' || true
  [ -d "$SRC/.git" ] || die "coturn 源码下载失败"
fi

# libmicrohttpd 只服务 Prometheus 的 /metrics，不需要；但 cmake 把它当必需依赖（只给 fuzz 构建开了例外）。
# 给 fuzz 的例外分支加一个 TURN_NO_PROMETHEUS 开关（幂等），源码副本是本地 clone，不是子模块。
if ! grep -q 'elseif(FUZZER OR TURN_NO_PROMETHEUS)' "$SRC/src/apps/relay/CMakeLists.txt"; then
  sed -i 's/^elseif(FUZZER)$/elseif(FUZZER OR TURN_NO_PROMETHEUS)/' "$SRC/src/apps/relay/CMakeLists.txt"
  grep -q 'elseif(FUZZER OR TURN_NO_PROMETHEUS)' "$SRC/src/apps/relay/CMakeLists.txt" || die "coturn 的 CMakeLists 结构变了，补丁没打上"
fi

CM="-DTURN_NO_PROMETHEUS=ON"
PRE=""
if [ "$ARCH" = arm64 ]; then
  # 构建环境里 libevent-dev 不能双架构共存，arm64 只装了运行库。
  # 这里单独下载 libevent-dev:arm64，解到 /build/sysroot-arm64，只借它的头文件、.pc 和 .so 符号链接。
  SYSROOT="${BUILD_DIR}/sysroot-arm64"
  if [ ! -e "${SYSROOT}/usr/include/event2/event.h" ]; then
    log "准备 arm64 的 libevent 头文件（sysroot-arm64）"
    rm -rf "$SYSROOT" && mkdir -p "$SYSROOT"
    chroot_root "cd /tmp && rm -f libevent-dev_*_arm64.deb && apt-get download libevent-dev:arm64"
    DEB="$(find "${CHROOT_DIR}/tmp" -maxdepth 1 -name 'libevent-dev_*_arm64.deb' | head -1)"
    [ -n "$DEB" ] || die "没下载到 libevent-dev:arm64"
    dpkg-deb -x "$DEB" "$SYSROOT"
    sudo rm -f "$DEB"
    # .so 符号链接是相对的，指向运行库包的文件，在 sysroot 里是悬空的；改成指向构建环境里已装的 arm64 运行库。
    find "${SYSROOT}/usr/lib/aarch64-linux-gnu" -maxdepth 1 -type l | while IFS= read -r l; do
      ln -sfn "/usr/lib/aarch64-linux-gnu/$(readlink "$l")" "$l"
    done
    # .pc 文件的 prefix 改指 sysroot
    sed -i 's#^prefix=/usr#prefix=/build/sysroot-arm64/usr#' "${SYSROOT}"/usr/lib/aarch64-linux-gnu/pkgconfig/*.pc
  fi
  PRE="export PKG_CONFIG_LIBDIR=/build/sysroot-arm64/usr/lib/aarch64-linux-gnu/pkgconfig:/usr/lib/aarch64-linux-gnu/pkgconfig:/usr/share/pkgconfig;"
  CM="$CM -DCMAKE_SYSTEM_NAME=Linux -DCMAKE_SYSTEM_PROCESSOR=aarch64 -DCMAKE_C_COMPILER=aarch64-linux-gnu-gcc -DCMAKE_CXX_COMPILER=aarch64-linux-gnu-g++ -DCMAKE_LIBRARY_ARCHITECTURE=aarch64-linux-gnu"
  CM="$CM -DCMAKE_PREFIX_PATH=/build/sysroot-arm64/usr -DLibevent_ROOT=/build/sysroot-arm64/usr"
fi

BD="b-${ARCH}"
log "编译 turnserver（${ARCH}）"
chroot_run "set -e; ${PRE} cd /build/coturn-src && rm -rf ${BD} && cmake -S . -B ${BD} -G Ninja -DCMAKE_BUILD_TYPE=Release ${CM} \
  -DCMAKE_DISABLE_FIND_PACKAGE_PostgreSQL=ON -DCMAKE_DISABLE_FIND_PACKAGE_MySQL=ON -DCMAKE_DISABLE_FIND_PACKAGE_hiredis=ON \
  -DCMAKE_DISABLE_FIND_PACKAGE_MongoDB=ON -DCMAKE_DISABLE_FIND_PACKAGE_Prometheus=ON && cmake --build ${BD} --target turnserver"

BIN="$(find "${SRC}/${BD}" -type f -name turnserver -perm -u+x | head -1)"
[ -n "$BIN" ] || die "没找到编译产物"
rm -f "$OUT/bin/turnserver"   # out/<arch> 与 crossdesk_server、proxy 共用，只删自己的产物
mkdir -p "$OUT/bin" "$OUT/lib"
install -m 0755 "$BIN" "$OUT/bin/turnserver"
bundle_libs "$OUT/bin/turnserver" "$OUT/lib" "$ARCH"
# shellcheck disable=SC2016  # $ORIGIN 要原样传给 patchelf
patchelf --set-rpath '$ORIGIN/../../lib/'"$FA" "$OUT/bin/turnserver"
file "$OUT/bin/turnserver"
log "turnserver（${FA}）完成"
