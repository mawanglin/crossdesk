#!/bin/bash
# 把 CI 编出的 Linux 客户端 deb 转成 rpm（内容逐字节相同，只换包格式和依赖写法）。
# 用法：pack-client-rpm.sh <客户端目录>
#   处理目录里的 crossdesk-linux-<amd64|arm64>-v*.deb 和 crossdesk-virtual-desktop-xfce-linux-<arch>-v*.deb，
#   在旁边生成同名的 .rpm；目录里有 SHA256SUMS 时按全部安装包重写。collect-clients.sh 收集时会自动调用。
#
# 依赖写法：
# - 动态链接的库（readelf NEEDED）和 deb Depends 里那些运行时 dlopen 的库，都写成 soname 依赖
#   （如 libX11.so.6()(64bit)），Fedora / RHEL 系 / openSUSE 的 dnf、zypper 都能直接解析，不用逐个发行版对包名。
# - glibc 要求 >= 2.31（CI 在 Ubuntu 20.04 上编译），所以 RHEL / Rocky 8（glibc 2.28）装不上，9 及以上可以。
# - XFCE 版的 Xvfb、Xfce、dbus-run-session 用 /usr/bin 下的文件依赖；RHEL 系的 Xfce 在 EPEL 里。
# - package-name 写成 *-rpm：客户端内置更新器只会装 deb（要 apt-get），看到未知包名就只给发布页链接，不会去装 deb。
# shellcheck source=lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
set -euo pipefail

DIR="${1:?用法：pack-client-rpm.sh <客户端目录>}"
[ -d "$DIR" ] || die "目录不存在：$DIR"
DIR="$(cd "$DIR" && pwd)"
need nfpm "GOBIN=~/.local/bin go install github.com/goreleaser/nfpm/v2/cmd/nfpm@v2.43.4"
need dpkg-deb "sudo apt-get install -y dpkg"
need readelf "sudo apt-get install -y binutils"

# deb Depends 里有、但不在 NEEDED 里的库（运行时 dlopen）
DLOPEN_REQUIRES=(
  libxcb-randr.so.0 libxcb-xtest.so.0 libxcb-xinerama.so.0 libxcb-shape.so.0 libxcb-xkb.so.1
  libxcb-xfixes.so.0 libxcb-shm.so.0 libXv.so.1 libasound.so.2 libdrm.so.2
)
FUSE_REQUIRE='(libfuse3.so.3()(64bit) or libfuse.so.2()(64bit))'
RECOMMENDS=(
  'libsndio.so.7()(64bit)' xdg-desktop-portal
  '(xdg-desktop-portal-gtk or xdg-desktop-portal-kde or xdg-desktop-portal-wlr)'
  '(libayatana-appindicator-gtk3 or libappindicator-gtk3)' polkit
)
XFCE_REQUIRES=(/usr/bin/Xvfb /usr/bin/startxfce4 /usr/bin/xfwm4 /usr/bin/xfce4-panel /usr/bin/xfdesktop /usr/bin/dbus-run-session)

yaml_list() { local x; for x in "$@"; do printf '    - "%s"\n' "$x"; done; }

shopt -s nullglob
debs=("$DIR"/crossdesk-linux-amd64-v*.deb "$DIR"/crossdesk-linux-arm64-v*.deb
      "$DIR"/crossdesk-virtual-desktop-xfce-linux-amd64-v*.deb "$DIR"/crossdesk-virtual-desktop-xfce-linux-arm64-v*.deb)
[ "${#debs[@]}" -gt 0 ] || die "${DIR} 里没有 Linux 客户端 deb"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/crossdesk-rpm.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

for deb in "${debs[@]}"; do
  base="$(basename "$deb" .deb)"
  pkg="$(dpkg-deb -f "$deb" Package)"
  debver="$(dpkg-deb -f "$deb" Version)"       # 如 1.7.8-3-20261203
  debarch="$(dpkg-deb -f "$deb" Architecture)"
  case "$debarch" in amd64) rarch=x86_64 ;; arm64) rarch=aarch64 ;; *) die "不支持的架构 ${debarch}：$deb" ;; esac
  [[ "$debver" =~ ^([0-9]+(\.[0-9]+)+)-(.+)$ ]] || die "无法解析版本 ${debver}：$deb"
  version="${BASH_REMATCH[1]}"; release="${BASH_REMATCH[3]//-/.}"   # rpm 的版本和发行号里不能有 -

  root="${WORK}/${base}"
  rm -rf "$root"; mkdir -p "$root"
  dpkg-deb -R "$deb" "$root"
  rm -rf "${root}/DEBIAN"
  [ -x "${root}/usr/lib/crossdesk/crossdesk-bin" ] || die "${deb} 里没有 crossdesk-bin"
  printf '%s-rpm\n' "$pkg" > "${root}/usr/lib/crossdesk/package-name"

  # 依赖：所有 ELF 的 NEEDED，去掉包里自带的私有库
  mapfile -t needed < <(
    find "$root" -type f -exec sh -c 'head -c4 "$1" | grep -q ELF' _ {} \; -print |
      xargs -r readelf -d 2>/dev/null | sed -n 's/.*Shared library: \[\(.*\)\]/\1/p' | sort -u)
  requires=("glibc >= 2.31")
  for so in "${needed[@]}" "${DLOPEN_REQUIRES[@]}"; do
    [ -e "${root}/usr/lib/crossdesk/${so}" ] && continue
    requires+=("${so}()(64bit)")
  done
  requires+=("$FUSE_REQUIRE")
  if [ "$pkg" = crossdesk-virtual-desktop-xfce ]; then
    requires+=("${XFCE_REQUIRES[@]}")
    description="CrossDesk with Xfce and Xvfb for independent virtual desktops."
    conflicts=(crossdesk); provides=("crossdesk = ${version}-${release}")
  else
    description="A simple cross-platform remote desktop client."
    conflicts=(crossdesk-virtual-desktop-xfce); provides=()
  fi
  mapfile -t requires < <(printf '%s\n' "${requires[@]}" | sort -u)

  # 安装后脚本：和 deb 的 postinst 一样，只在升级时（$1 >= 2）为已有用户迁移开机自启
  cat > "${WORK}/${base}.post" <<'EOF'
#!/bin/sh
[ "${1:-1}" -ge 2 ] 2>/dev/null || exit 0
while IFS=: read -r account _ uid _ _ user_dir _; do
    [ "$uid" -gt 0 ] && [ -n "$user_dir" ] || continue
    [ -f "$user_dir/.cache/CrossDesk/config.ini" ] ||
        [ -f "$user_dir/.config/autostart/CrossDesk.desktop" ] || continue
    /usr/sbin/runuser -u "$account" -- /usr/bin/env -i HOME="$user_dir" PATH=/usr/bin:/bin \
        /usr/bin/crossdesk --autostart-migrate ||
        echo "CrossDesk will retry startup migration on the next launch for $account." >&2
done < /etc/passwd
exit 0
EOF

  {
    cat <<EOT
name: ${pkg}
arch: ${rarch}
platform: linux
version: ${version}
release: ${release}
maintainer: Cob <cob@88.com>
vendor: Cob
homepage: https://github.com/mawanglin/crossdesk
license: GPL-3.0-only
rpm:
  compression: xz
description: ${description}
depends:
$(yaml_list "${requires[@]}")
recommends:
$(yaml_list "${RECOMMENDS[@]}")
conflicts:
$(yaml_list "${conflicts[@]}")
EOT
    if [ "${#provides[@]}" -gt 0 ]; then printf 'provides:\n'; yaml_list "${provides[@]}"; fi
    printf 'scripts:\n  postinstall: %s\n' "${WORK}/${base}.post"
    printf 'contents:\n'
    printf '  - dst: /usr/lib/crossdesk\n    type: dir\n    file_info:\n      mode: 0755\n'
    while IFS= read -r f; do
      rel="${f#"$root"}"
      if [ -L "$f" ]; then
        printf '  - src: "%s"\n    dst: "%s"\n    type: symlink\n' "$(readlink "$f")" "$rel"
      else
        printf '  - src: "%s"\n    dst: "%s"\n    file_info:\n      mode: 0%s\n' "$f" "$rel" "$(stat -c %a "$f")"
      fi
    done < <(find "$root" \( -type f -o -type l \) | sort)
  } > "${WORK}/${base}.yaml"

  out="${DIR}/${base}.rpm"
  rm -f "$out"
  nfpm package -f "${WORK}/${base}.yaml" -p rpm -t "$out" >/dev/null
  log "输出 ${out}"
done

if [ -f "${DIR}/SHA256SUMS" ]; then
  ( cd "$DIR" && find . -maxdepth 1 -type f ! -name SHA256SUMS ! -name '.*' -printf '%f\n' | LC_ALL=C sort |
      xargs -d '\n' sha256sum > SHA256SUMS )
  log "已更新 ${DIR}/SHA256SUMS"
fi
