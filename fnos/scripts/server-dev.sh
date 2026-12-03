#!/bin/bash
# 服务端补丁开发副本。
#   server-dev.sh init        用子模块源码 + 现有补丁（除 0002）建 fnos/.build/srv-dev（git 仓库，基线提交 base），再打上 0002（如有）
#   server-dev.sh export      把 srv-dev 相对 base 的改动导出为 patches/crossdesk-server/0002-access-tokens.patch
#   server-dev.sh test [目标…] 在 Debian 12 构建 chroot 里编译并运行测试目标（默认三个 access 测试）
#   server-dev.sh build       在 chroot 里编译 crossdesk_server（只验证能编过）
# shellcheck source=lib/common.sh
# shellcheck source-path=SCRIPTDIR
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
DEV="${BUILD_DIR}/srv-dev"
PATCH="${FNOS_DIR}/patches/crossdesk-server/0002-access-tokens.patch"
TESTS_DEFAULT=(access_gate_test access_token_store_test token_api_test)

case "${1:-}" in
  init)
    [ -e "$DEV" ] && die "${DEV} 已存在；确认没有未导出的改动后先手动删除"
    mkdir -p "$BUILD_DIR"
    cp -a "${FNOS_DIR}/upstream/crossdesk-server" "$DEV"
    find "$DEV" -name .git -prune -exec rm -rf {} +
    for p in "${FNOS_DIR}"/patches/crossdesk-server/*.patch; do
      [ "$p" = "$PATCH" ] && continue
      patch -d "$DEV" -p1 --forward --batch < "$p" || die "补丁打不上：$(basename "$p")"
    done
    git -C "$DEV" init -q && git -C "$DEV" add -A && git -C "$DEV" -c user.name=Cob -c user.email=Cob@88.com commit -qm base
    git -C "$DEV" tag base
    [ -f "$PATCH" ] && { patch -d "$DEV" -p1 --forward --batch < "$PATCH" || die "0002 打不上"; }
    log "开发副本就绪：${DEV}" ;;
  export)
    [ -d "$DEV/.git" ] || die "先运行 init"
    git -C "$DEV" add -A
    git -C "$DEV" diff --cached --binary base -- . ':(exclude)build' ':(exclude).xmake' > "$PATCH"
    git -C "$DEV" reset -q
    log "已导出 $(basename "$PATCH")（$(wc -l < "$PATCH") 行）" ;;
  test)
    shift; targets=("$@"); [ ${#targets[@]} -eq 0 ] && targets=("${TESTS_DEFAULT[@]}")
    cmd="cd /build/srv-dev && xmake f -m release -y >/dev/null"
    for t in "${targets[@]}"; do cmd+=" && xmake build -y ${t} && xmake run ${t} && echo PASS:${t}"; done
    chroot_run "$cmd" ;;
  build)
    chroot_run "cd /build/srv-dev && xmake f -m release -y >/dev/null && xmake build -y crossdesk_server" ;;
  *) die "用法：server-dev.sh init | export | test [目标…] | build" ;;
esac
