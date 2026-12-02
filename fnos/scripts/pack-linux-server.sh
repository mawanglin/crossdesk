#!/bin/bash
# 打包通用 Linux 版 crossdesk-server：tar.gz + deb + rpm。
# 用法：pack-linux-server.sh [amd64|arm64 ...]（默认两者）
# 前提：已经跑过 build.sh server 的组装步骤（crossdesk-server/app 下有两种架构的程序和网页）。
# 版本号与 fpk 相同（manifest 的 version，如 1.7.8-cob.8 → deb/rpm 版本 1.7.8、修订 cob.8）。
# shellcheck source=lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
need nfpm "GOBIN=~/.local/bin go install github.com/goreleaser/nfpm/v2/cmd/nfpm@v2.43.4"

ARCHES=("$@"); [ ${#ARCHES[@]} -gt 0 ] || ARCHES=(amd64 arm64)
PKG="${FNOS_DIR}/crossdesk-server"
LINUX="${FNOS_DIR}/linux"
FULL="$(sed -n 's/^version=//p' "${PKG}/manifest")"
UP_VER="${FULL%%-*}"; REL="${FULL#*-}"
[ "$UP_VER" != "$FULL" ] || die "manifest 版本号应形如 1.7.8-cob.N"
OUT="${FNOS_DIR}/dist/linux"
mkdir -p "$OUT"

# 自带 glibc 的来源：amd64 用构建环境本身的库，arm64 用交叉编译工具链的库（都是 Debian 12 的 glibc 2.36）
glibc_dir() { case "$1" in amd64) echo "${CHROOT_DIR}/lib/x86_64-linux-gnu" ;; arm64) echo "${CHROOT_DIR}/usr/aarch64-linux-gnu/lib" ;; esac; }
ldso_name() { case "$1" in amd64) echo ld-linux-x86-64.so.2 ;; arm64) echo ld-linux-aarch64.so.1 ;; esac; }
GLIBC_MIN=2.36

# 组装安装后的 /opt/crossdesk-server
stage_opt() {
  local a="$1" d="$2" fa gd l
  fa="$(fpk_arch "$a")"; gd="$(glibc_dir "$a")"
  for f in "${PKG}/app/bin/${fa}/crossdesk_server" "${PKG}/app/bin/${fa}/turnserver" "${PKG}/app/bin/${fa}/crossdesk-fnos-proxy" \
           "${PKG}/app/share/web-client/index.html" "${PKG}/app/share/admin-web/index.html"; do
    [ -e "$f" ] || die "缺少 ${f}，请先运行 build.sh server"
  done
  rm -rf "$d"; mkdir -p "${d}/bin" "${d}/lib" "${d}/share" "${d}/cmd" "${d}/licenses"
  cp -a "${PKG}/app/bin/${fa}" "${d}/bin/"
  cp -a "${PKG}/app/lib/${fa}" "${d}/lib/"
  cp -a "${PKG}/app/share/web-client" "${PKG}/app/share/admin-web" "${d}/share/"
  install -m 755 "${PKG}/cmd/common.sh" "${PKG}/cmd/main" "${PKG}/cmd/gen_cert.sh" "${PKG}/cmd/certwatch" "${d}/cmd/"
  install -m 755 "${LINUX}/crossdesk-server-ctl" "${d}/"
  # glibc：ld.so 改成固定名字，min-version 供 common.sh 判断系统 glibc 是否够新
  mkdir -p "${d}/lib/${fa}/glibc"
  [ -e "${gd}/$(ldso_name "$a")" ] || die "找不到 ${gd}/$(ldso_name "$a")"
  cp -L "${gd}/$(ldso_name "$a")" "${d}/lib/${fa}/glibc/ld.so"
  for l in libc.so.6 libm.so.6 libpthread.so.0 libdl.so.2 librt.so.1 libresolv.so.2; do
    cp -L "${gd}/${l}" "${d}/lib/${fa}/glibc/${l}"
  done
  echo "$GLIBC_MIN" > "${d}/lib/${fa}/glibc/min-version"
  cp "${FNOS_DIR}/upstream/crossdesk-server/LICENSE" "${d}/licenses/crossdesk-server-LICENSE"
  cp "${FNOS_DIR}/upstream/crossdesk-web-client/LICENSE" "${d}/licenses/crossdesk-web-client-LICENSE"
  [ -f "${BUILD_DIR}/coturn-src/LICENSE" ] && cp "${BUILD_DIR}/coturn-src/LICENSE" "${d}/licenses/coturn-LICENSE"
  cat > "${d}/licenses/SOURCES.txt" <<EOT
crossdesk-server      https://github.com/kunkundi/crossdesk-server   (cli 分支 $(git -C "${FNOS_DIR}/upstream/crossdesk-server" rev-parse --short HEAD 2>/dev/null))
crossdesk-web-client  https://github.com/kunkundi/crossdesk-web-client
coturn                https://github.com/coturn/coturn
glibc ${GLIBC_MIN}           Debian 12 libc6（LGPL-2.1+），只在系统 glibc 较旧时使用
打包脚本              https://github.com/mawanglin/crossdesk（fnos 分支），维护者 Cob
EOT
  echo "$FULL" > "${d}/VERSION"
  find "$d" -type d -exec chmod 755 {} +
}

for a in "${ARCHES[@]}"; do
  fa="$(fpk_arch "$a")"
  rpm_arch="$([ "$a" = amd64 ] && echo x86_64 || echo aarch64)"
  name="crossdesk-server_${FULL}_linux_${a}"
  work="${BUILD_DIR}/linux-stage/${a}"
  rm -rf "$work"; mkdir -p "$work"

  # ---- tar.gz：opt/ + 安装脚本
  t="${work}/${name}"
  stage_opt "$a" "${t}/opt"
  mkdir -p "${t}/pkg"
  install -m 755 "${LINUX}/scripts/"*.sh "${t}/pkg/"
  install -m 755 "${LINUX}/install.sh" "${LINUX}/uninstall.sh" "${t}/"
  install -m 644 "${LINUX}/crossdesk-server.service" "${t}/"
  install -m 644 "${LINUX}/README.md" "${t}/"
  rm -f "${OUT}/${name}.tar.gz"
  tar -C "$work" --owner=0 --group=0 -czf "${OUT}/${name}.tar.gz" "$name"
  log "输出 ${OUT}/${name}.tar.gz"

  # ---- deb / rpm
  cat > "${work}/nfpm.yaml" <<EOT
name: crossdesk-server
arch: ${a}
platform: linux
version: ${UP_VER}
release: ${REL}
section: net
priority: optional
maintainer: Cob <cob@88.com>
description: |
  CrossDesk self-hosted server: signaling, admin dashboard, coturn
  STUN/TURN relay and web controller. Everything bundled, no Docker.
vendor: Cob
homepage: https://github.com/kunkundi/crossdesk-server
license: LGPL-3.0
contents:
  - src: ${t}/opt/
    dst: /opt/crossdesk-server
    type: tree
  - src: ${LINUX}/crossdesk-server.service
    dst: /usr/lib/systemd/system/crossdesk-server.service
    file_info:
      mode: 0644
  - src: /opt/crossdesk-server/crossdesk-server-ctl
    dst: /usr/bin/crossdesk-server-ctl
    type: symlink
scripts:
  preinstall: ${LINUX}/scripts/preinstall.sh
  postinstall: ${LINUX}/scripts/postinstall.sh
  preremove: ${LINUX}/scripts/preremove.sh
  postremove: ${LINUX}/scripts/postremove.sh
overrides:
  deb:
    depends: [bash, openssl, iproute2, util-linux, coreutils, procps, passwd, tar]
  rpm:
    depends: [bash, openssl, iproute, util-linux, coreutils, procps-ng, shadow-utils, tar]
EOT
  rm -f "${OUT}/crossdesk-server_${FULL}_${a}.deb" "${OUT}/crossdesk-server-${FULL}.${rpm_arch}.rpm"
  for fmt in deb rpm; do
    nfpm package -f "${work}/nfpm.yaml" -p "$fmt" -t "${OUT}/" >/dev/null
  done
  log "输出 deb / rpm（${a}）"
done

# 只保留最新 2 个版本（同一版本的 tar.gz / deb / rpm 算一个版本）
# shellcheck disable=SC2012
mapfile -t vers < <(ls -1t "${OUT}"/crossdesk-server_*_linux_amd64.tar.gz "${OUT}"/crossdesk-server_*_linux_arm64.tar.gz 2>/dev/null \
  | sed -E 's#.*/crossdesk-server_(.*)_linux_(amd64|arm64)\.tar\.gz#\1#' | awk '!seen[$0]++' | tail -n +3)
for v in "${vers[@]}"; do
  old=("${OUT}"/crossdesk-server_"${v}"_* "${OUT}"/crossdesk-server-"${v}".*.rpm)
  log "清理旧版本 ${v}：${old[*]}"
  rm -f "${old[@]}"
done
ls -la "$OUT"
