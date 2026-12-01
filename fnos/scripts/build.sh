#!/bin/bash
# shellcheck disable=SC2016  # 单引号里的 $ 和反引号是要原样传递的字面内容
# 用法：build.sh server [--skip-native]
#   --skip-native：跳过 C/C++ 编译，复用 .build/out 里已有的 crossdesk_server 和 turnserver（只改了脚本或前端时用）
# shellcheck source=lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
[ "${1:-}" = server ] || die "用法：build.sh server [--skip-native]"
need fnpack "fnpack 应在 ~/.local/bin"
need patchelf "sudo apt-get install -y patchelf"
PKG="${FNOS_DIR}/crossdesk-server"
VERSION="$(sed -n 's/^version=//p' "${PKG}/manifest")"
TARGET="${DIST_DIR}/crossdesk-server-${VERSION}.fpk"
[ -e "$TARGET" ] && die "已存在 ${TARGET}，请先在 manifest 里提升版本号"

if [ "${2:-}" != --skip-native ]; then
  for a in amd64 arm64; do
    bash "${FNOS_DIR}/scripts/build-server-bin.sh" "$a"
    bash "${FNOS_DIR}/scripts/build-coturn.sh" "$a"
  done
fi
bash "${FNOS_DIR}/scripts/build-proxy.sh"
bash "${FNOS_DIR}/scripts/tests/cmd-main-test.sh"
bash "${FNOS_DIR}/scripts/assemble-server.sh"

log "自检：架构、RUNPATH、依赖"
for fa in x86_64 aarch64; do
  want="$([ "$fa" = x86_64 ] && echo x86-64 || echo aarch64)"
  for b in crossdesk_server turnserver crossdesk-fnos-proxy; do
    file "${PKG}/app/bin/${fa}/${b}" | grep -q "$want" || die "${fa}/${b} 架构不对"
  done
  for b in crossdesk_server turnserver; do
    readelf -d "${PKG}/app/bin/${fa}/${b}" | grep -q 'RUNPATH.*\$ORIGIN/../../lib/'"$fa" || die "${fa}/${b} 的 RUNPATH 不对"
  done
done
# 在 Debian 12 环境里按 fpk 的真实布局检查 x86_64 依赖（不设 LD_LIBRARY_PATH，验证 RUNPATH 生效）
rm -rf "${BUILD_DIR}/selfcheck" && cp -a "${PKG}/app" "${BUILD_DIR}/selfcheck"
nf="$(chroot_run 'for f in /build/selfcheck/bin/x86_64/crossdesk_server /build/selfcheck/bin/x86_64/turnserver; do ldd "$f"; done' | grep -c 'not found' || true)"
[ "$nf" = 0 ] || die "x86_64 程序有 ${nf} 个依赖找不到"
chroot_run '/build/selfcheck/bin/x86_64/turnserver --version' | grep -q . || die "turnserver 在 Debian 12 里跑不起来"
rm -rf "${BUILD_DIR}/selfcheck"

log "fnpack 打包"
rm -f "${FNOS_DIR}/crossdesk-server.fpk"
( cd "${FNOS_DIR}" && fnpack build --directory crossdesk-server )
[ -f "${FNOS_DIR}/crossdesk-server.fpk" ] || die "没找到 fnpack 的输出 ${FNOS_DIR}/crossdesk-server.fpk"
mkdir -p "$DIST_DIR"
mv "${FNOS_DIR}/crossdesk-server.fpk" "$TARGET"
log "产物：${TARGET}（$(du -h --apparent-size "$TARGET" | cut -f1)）"

# 只保留最新 2 个版本
# shellcheck disable=SC2012  # 文件名只含版本号，ls -t 按时间排序足够
mapfile -t old < <(ls -1t "${DIST_DIR}"/crossdesk-server-*.fpk | tail -n +3)
if [ "${#old[@]}" -gt 0 ]; then
  log "清理旧版本：${old[*]}"
  rm -f "${old[@]}"
fi
