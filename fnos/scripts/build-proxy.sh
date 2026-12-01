#!/bin/bash
# 编译 Go 代理（纯 Go、静态，amd64 + arm64），先跑测试。
# shellcheck source=lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
need go "Go 应在 ~/.local/go"
( cd "${FNOS_DIR}/proxy" && go vet ./... && go test ./... -count=1 )
for a in amd64 arm64; do
  fa="$(fpk_arch "$a")"; mkdir -p "${BUILD_DIR}/out/${fa}/bin"
  ( cd "${FNOS_DIR}/proxy" && CGO_ENABLED=0 GOOS=linux GOARCH="$a" go build -trimpath -ldflags '-s -w' \
      -o "${BUILD_DIR}/out/${fa}/bin/crossdesk-fnos-proxy" . )
done
log "proxy 完成"
