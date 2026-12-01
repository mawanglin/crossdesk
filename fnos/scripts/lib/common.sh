#!/bin/bash
# 构建脚本共用的函数。只被 source，不直接执行。
set -euo pipefail

FNOS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
REPO_DIR="$(cd "${FNOS_DIR}/.." && pwd)"
BUILD_DIR="${FNOS_DIR}/.build"
DIST_DIR="${FNOS_DIR}/dist/fnos"
CHROOT_DIR="${CROSSDESK_FNOS_CHROOT:-${HOME}/.cache/crossdesk-fnos/bookworm-amd64}"
CHROOT_SRC="/src"   # 仓库在 chroot 里的挂载点

log()  { printf '==> %s\n' "$*"; }
die()  { printf '错误：%s\n' "$*" >&2; exit 1; }

# 持久工具不在默认 PATH 里（/usr 易失，见 README）
for d in "${HOME}/.local/go/bin" "${HOME}/.local/bin"; do
  [ -d "$d" ] && case ":${PATH}:" in *":$d:"*) ;; *) PATH="$d:${PATH}" ;; esac
done
export PATH

need() { command -v "$1" >/dev/null 2>&1 || die "缺少命令 $1。$2"; }

# deb 架构名 → fpk 目录名 / GNU 三元组 / Go 架构
fpk_arch()  { case "$1" in amd64) echo x86_64 ;; arm64) echo aarch64 ;; *) die "未知架构 $1" ;; esac; }
gnu_triple(){ case "$1" in amd64) echo x86_64-linux-gnu ;; arm64) echo aarch64-linux-gnu ;; esac; }

# 在 chroot 里执行命令。仓库以只读方式绑到 /src，.build 以读写方式绑到 /build。
chroot_run() {
  [ -x "${CHROOT_DIR}/bin/bash" ] || die "chroot 不存在：${CHROOT_DIR}，先运行 fnos/scripts/build-env.sh"
  mkdir -p "${BUILD_DIR}"
  sudo mkdir -p "${CHROOT_DIR}${CHROOT_SRC}" "${CHROOT_DIR}/build"
  local m
  for m in proc sys dev; do
    mountpoint -q "${CHROOT_DIR}/$m" || sudo mount --rbind "/$m" "${CHROOT_DIR}/$m"
  done
  mountpoint -q "${CHROOT_DIR}${CHROOT_SRC}" || { sudo mount --bind "${REPO_DIR}" "${CHROOT_DIR}${CHROOT_SRC}"; sudo mount -o remount,bind,ro "${CHROOT_DIR}${CHROOT_SRC}"; }
  mountpoint -q "${CHROOT_DIR}/build" || sudo mount --bind "${BUILD_DIR}" "${CHROOT_DIR}/build"
  sudo cp /etc/resolv.conf "${CHROOT_DIR}/etc/resolv.conf"
  sudo chroot "${CHROOT_DIR}" /usr/bin/env -i HOME=/root PATH=/root/.local/bin:/usr/local/bin:/usr/bin:/bin \
    LANG=C.UTF-8 XMAKE_ROOT=y /bin/bash -lc "$*"
}

chroot_umount() {
  local m
  for m in build "${CHROOT_SRC#/}" dev sys proc; do
    mountpoint -q "${CHROOT_DIR}/$m" && sudo umount -R "${CHROOT_DIR}/$m" || true
  done
}

# 收集 ELF 的依赖库（不含 glibc 自己的库），拷到 $2，并把 ELF 的 RPATH 设成 $ORIGIN/../../lib/<arch>
# 用法：bundle_libs <elf> <libdir> <arch>   （在宿主机上执行，读 chroot 里的库）
GLIBC_LIBS_RE='^(ld-linux.*|libc\.so.*|libm\.so.*|libpthread\.so.*|libdl\.so.*|librt\.so.*|libresolv\.so.*|libutil\.so.*|libnsl\.so.*|libanl\.so.*)$'
bundle_libs() {
  local elf="$1" libdir="$2" arch="$3" triple lib path
  triple="$(gnu_triple "$arch")"
  mkdir -p "$libdir"
  for lib in $(readelf -d "$elf" | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p'); do
    [[ "$lib" =~ $GLIBC_LIBS_RE ]] && continue
    [ -e "${libdir}/${lib}" ] && continue
    path=""
    for cand in "${CHROOT_DIR}/usr/lib/${triple}/${lib}" "${CHROOT_DIR}/lib/${triple}/${lib}"; do
      [ -e "$cand" ] && { path="$cand"; break; }
    done
    [ -n "$path" ] || die "$(basename "$elf") 依赖的 ${lib} 在 chroot 里找不到"
    cp -L "$path" "${libdir}/${lib}"
    chmod 0644 "${libdir}/${lib}"
    bundle_libs "${libdir}/${lib}" "$libdir" "$arch"   # 递归处理库自己的依赖
  done
}
