#!/bin/bash
# shellcheck disable=SC2016  # 单引号里的 $ 和反引号是要原样传递的字面内容
# 用法：build.sh server [--skip-native] | build.sh linux-server | build.sh desktop [amd64|arm64]
#   server：飞牛 fpk，同时打通用 Linux 包（dist/linux 下的 tar.gz / deb / rpm，amd64 + arm64）
#   linux-server：只重打通用 Linux 包（复用 crossdesk-server/app 里已组装好的内容）
#   --skip-native：跳过 C/C++ 编译，复用 .build/out 里已有的 crossdesk_server 和 turnserver（只改了脚本或前端时用）
# shellcheck source=lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
build_server() {
  PKG="${FNOS_DIR}/crossdesk-server"
  VERSION="$(sed -n 's/^version=//p' "${PKG}/manifest")"
  TARGET="${DIST_DIR}/crossdesk-server-${VERSION}.fpk"
  [ -e "$TARGET" ] && die "已存在 ${TARGET}，请先在 manifest 里提升版本号"

  if [ "${1:-}" != --skip-native ]; then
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
  # fnpack 1.2.3 会漏掉包根目录中 config/resource 引用的端口声明。
  python3 - "${FNOS_DIR}/crossdesk-server.fpk" "${PKG}/crossdesk-server.sc" "${TARGET}.part" <<'PY'
import sys
import tarfile

source, ports, target = sys.argv[1:]
with tarfile.open(source, "r|gz") as fpk, tarfile.open(target, "w:gz") as output:
    for member in fpk:
        if member.name.removeprefix("./") == "crossdesk-server.sc":
            continue
        data = fpk.extractfile(member) if member.isfile() else None
        output.addfile(member, data)
    entry = output.gettarinfo(ports, arcname="crossdesk-server.sc")
    entry.uid = entry.gid = 0
    entry.uname = entry.gname = "root"
    entry.mode = 0o644
    with open(ports, "rb") as data:
        output.addfile(entry, data)
PY
  mv "${TARGET}.part" "$TARGET"
  rm -f "${FNOS_DIR}/crossdesk-server.fpk"
  log "产物：${TARGET}（$(du -h --apparent-size "$TARGET" | cut -f1)）"

  # 只保留最新 2 个版本
  # shellcheck disable=SC2012  # 文件名只含版本号，ls -t 按时间排序足够
  mapfile -t old < <(ls -1t "${DIST_DIR}"/crossdesk-server-*.fpk | tail -n +3)
  if [ "${#old[@]}" -gt 0 ]; then
    log "清理旧版本：${old[*]}"
    rm -f "${old[@]}"
  fi

  bash "${FNOS_DIR}/scripts/pack-linux-server.sh"
}

build_desktop() {
  local arch="${1:-amd64}" pkg="${FNOS_DIR}/crossdesk-desktop" version target
  version="$(sed -n 's/^version *= *//p' "${pkg}/manifest")"
  target="${DIST_DIR}/crossdesk-desktop-${version}-${arch}.fpk"
  [ -e "$target" ] && die "已存在 ${target}，请先在 manifest 里提升版本号"
  bash "${FNOS_DIR}/scripts/build-proxy.sh"
  bash "${FNOS_DIR}/scripts/tests/desktop-cmd-test.sh"
  bash "${FNOS_DIR}/scripts/build-desktop-rootfs.sh" "$arch"
  if [ "$arch" = amd64 ]; then
    bash "${FNOS_DIR}/scripts/tests/desktop-rootfs-smoke.sh" "/var/tmp/crossdesk-fnos/desktop-amd64/rootfs"
  fi
  bash "${FNOS_DIR}/scripts/assemble-desktop.sh" "$arch"
  log "fnpack 打包"
  rm -f "${FNOS_DIR}/crossdesk-desktop.fpk"
  ( cd "${FNOS_DIR}" && fnpack build --directory crossdesk-desktop )
  [ -f "${FNOS_DIR}/crossdesk-desktop.fpk" ] || die "没找到 fnpack 的输出 ${FNOS_DIR}/crossdesk-desktop.fpk"
  mkdir -p "$DIST_DIR"
  mv "${FNOS_DIR}/crossdesk-desktop.fpk" "$target"
  log "产物：${target}（$(du -h --apparent-size "$target" | cut -f1)）"
  # 每个架构只保留最新 2 个版本
  local old
  # shellcheck disable=SC2012
  mapfile -t old < <(ls -1t "${DIST_DIR}"/crossdesk-desktop-*-"${arch}".fpk | tail -n +3)
  if [ "${#old[@]}" -gt 0 ]; then
    log "清理旧版本：${old[*]}"
    rm -f "${old[@]}"
  fi
}

need fnpack "fnpack 应在 ~/.local/bin"
case "${1:-}" in
  server)
    need patchelf "sudo apt-get install -y patchelf"
    build_server "${2:-}" ;;
  linux-server) bash "${FNOS_DIR}/scripts/pack-linux-server.sh" ;;
  desktop) build_desktop "${2:-amd64}" ;;
  *) die "用法：build.sh server [--skip-native] | build.sh linux-server | build.sh desktop [amd64|arm64]" ;;
esac
