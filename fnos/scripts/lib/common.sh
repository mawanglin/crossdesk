#!/bin/bash
# 构建脚本共用的函数。只被 source，不直接执行。
# 只被构建脚本 source，有意影响调用方的 shell 选项。
set -euo pipefail

FNOS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
REPO_DIR="$(cd "${FNOS_DIR}/.." && pwd)"
BUILD_DIR="${FNOS_DIR}/.build"
# shellcheck disable=SC2034  # 供后续构建脚本使用
DIST_DIR="${FNOS_DIR}/dist/fnos"
# chroot 必须放在 overlay 上：放在 /config（ZFS）上时 dpkg 装包会报 EXDEV（2026-12-01 实测）。
# /var/tmp 是易失的，容器重置后由 build-env.sh 重新生成。
CHROOT_DIR="${CROSSDESK_FNOS_CHROOT:-/var/tmp/crossdesk-fnos/bookworm-amd64}"
# chroot 里的 /root（xmake 本体和它的包缓存）放在持久目录，重建 chroot 不用重下依赖。
CHROOT_HOME="${HOME}/.cache/crossdesk-fnos/home"
CHROOT_SRC="/src"   # 仓库在 chroot 里的挂载点

log()  { printf '==> %s\n' "$*"; }
die()  { printf '错误：%s\n' "$*" >&2; exit 1; }

# 持久工具不在默认 PATH 里（/usr 易失，见 README）
for d in "${HOME}/.local/go/bin" "${HOME}/.local/bin"; do
  [ -d "$d" ] && case ":${PATH}:" in *":$d:"*) ;; *) PATH="$d:${PATH}" ;; esac
done
export PATH

need() { command -v "$1" >/dev/null 2>&1 || die "缺少命令 $1。$2"; }

# deb 架构名 → fpk 目录名 / GNU 三元组
fpk_arch()  { case "$1" in amd64) echo x86_64 ;; arm64) echo aarch64 ;; *) die "未知架构 $1" ;; esac; }
gnu_triple(){ case "$1" in amd64) echo x86_64-linux-gnu ;; arm64) echo aarch64-linux-gnu ;; *) die "未知架构 $1" ;; esac; }

# 在构建环境里以普通用户身份执行命令（bwrap 用户命名空间，映射成 uid 0）。
# 本机容器没有 CAP_SYS_ADMIN，不能 mount，所以不用 chroot + bind mount。
# 根文件系统只读；仓库只读绑到 /src，.build 读写绑到 /build，CHROOT_HOME 读写绑到 /root。
# 用户命名空间里只映射了一个 uid，tar 解包时不能 chown，所以设 TAR_OPTIONS=--no-same-owner（xmake 解依赖包要用）。
chroot_run() {
  [ -x "${CHROOT_DIR}/bin/bash" ] || die "构建环境不存在：${CHROOT_DIR}，先运行 fnos/scripts/build-env.sh"
  need bwrap "sudo apt-get install -y bubblewrap"
  mkdir -p "${BUILD_DIR}" "${CHROOT_HOME}"
  env -i PATH=/usr/bin:/bin bwrap --unshare-user --uid 0 --gid 0 \
    --ro-bind "${CHROOT_DIR}" / \
    --ro-bind "${REPO_DIR}" "${CHROOT_SRC}" \
    --bind "${BUILD_DIR}" /build \
    --bind "${CHROOT_HOME}" /root \
    --ro-bind /etc/resolv.conf /etc/resolv.conf \
    --proc /proc --dev /dev --tmpfs /tmp --share-net --die-with-parent \
    --setenv HOME /root --setenv PATH /root/.local/bin:/usr/local/bin:/usr/bin:/bin \
    --setenv LANG C.UTF-8 --setenv XMAKE_ROOT y --setenv TAR_OPTIONS --no-same-owner \
    /bin/bash -c "$*"
}

# 在构建环境里以 root 身份执行（只用于 apt 装包；没有 /proc 挂载）。
chroot_root() {
  sudo cp --remove-destination /etc/resolv.conf "${CHROOT_DIR}/etc/resolv.conf"
  sudo chroot "${CHROOT_DIR}" /usr/bin/env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin \
    DEBIAN_FRONTEND=noninteractive LANG=C.UTF-8 /bin/bash -c "$*"
}

# 兼容旧调用：bwrap 不留挂载，不需要卸载。
chroot_umount() { :; }

# 收集依赖库到 libdir；主程序的 RPATH 由调用方设置。
# 每个拷入的库自己设 RUNPATH=$ORIGIN（RUNPATH 不传递给传递依赖，库之间要靠自己的 $ORIGIN 互找）。
# 用法：bundle_libs <elf> <libdir> <arch>   （在宿主机上执行，读 chroot 里的库）
# glibc 自带的库（以及 fnOS 系统自带的 libcrypt）不收集。
GLIBC_LIBS_RE='^(ld-linux.*|libc\.so.*|libm\.so.*|libpthread\.so.*|libdl\.so.*|librt\.so.*|libresolv\.so.*|libutil\.so.*|libnsl\.so.*|libanl\.so.*|libmvec\.so.*|libBrokenLocale\.so.*|libthread_db\.so.*|libnss_.*|libcrypt\.so.*)$'
bundle_libs() {
  need patchelf "sudo apt-get install -y patchelf"
  local elf="$1" libdir="$2" arch="$3" triple dyn lib cand path d
  [ -f "$elf" ] || die "bundle_libs：找不到 ELF 文件 ${elf}"
  triple="$(gnu_triple "$arch")"
  dyn="$(readelf -d "$elf")" || die "readelf 读取 ${elf} 失败"
  mkdir -p "$libdir"
  while IFS= read -r lib; do
    [ -n "$lib" ] || continue
    [[ "$lib" =~ $GLIBC_LIBS_RE ]] && continue
    [ -e "${libdir}/${lib}" ] && continue
    path=""
    for d in "usr/lib/${triple}" "lib/${triple}" "usr/local/lib/${triple}" "usr/local/lib" "usr/${triple}/lib" "usr/lib" "lib"; do
      cand="${CHROOT_DIR}/${d}/${lib}"
      [ -e "$cand" ] && { path="$cand"; break; }
    done
    [ -n "$path" ] || die "$(basename "$elf") 依赖的 ${lib} 在 chroot 里找不到"
    cp -L "$path" "${libdir}/${lib}"
    chmod 0644 "${libdir}/${lib}"
    # shellcheck disable=SC2016  # $ORIGIN 要原样传给 patchelf
    patchelf --set-rpath '$ORIGIN' "${libdir}/${lib}"
    bundle_libs "${libdir}/${lib}" "$libdir" "$arch"   # 递归处理库自己的依赖
  done < <(printf '%s\n' "$dyn" | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p')
}
