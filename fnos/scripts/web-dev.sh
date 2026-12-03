#!/bin/bash
# Web 控制端补丁的开发流程：init 建开发副本，test 跑上游的 node 测试，export 导出补丁
set -euo pipefail
FNOS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SRC="${FNOS_DIR}/upstream/crossdesk-web-client"
DEV="${FNOS_DIR}/.build/web-dev"
PATCHES="${FNOS_DIR}/patches/crossdesk-web-client"
case "${1:-}" in
  init)
    rm -rf "$DEV"; mkdir -p "$DEV"
    (cd "$SRC" && git archive HEAD) | tar -x -C "$DEV"
    cd "$DEV" && git init -q && git add -A && git tag base "$(git write-tree)"
    for p in "$PATCHES"/*.patch; do [ -e "$p" ] && git apply "$p"; done; echo "开发副本：$DEV" ;;
  test)
    cd "$DEV" && node --test tests/ ;;
  export)
    mkdir -p "$PATCHES"; cd "$DEV" && git add -A && git diff --cached base -- . ':!tests' > "$PATCHES/0001-access-token.patch"
    echo "已导出 $PATCHES/0001-access-token.patch（$(wc -l < "$PATCHES/0001-access-token.patch") 行）" ;;
  *) echo "用法：$0 init|test|export" >&2; exit 2 ;;
esac
