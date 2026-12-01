#!/bin/bash
# shellcheck disable=SC2016  # 单引号里的 $ 和反引号是要原样传递的字面内容
# 把 .build/out 里的程序和前端资源装配进 fnos/crossdesk-server/app/
# shellcheck source=lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
PKG="${FNOS_DIR}/crossdesk-server"
APPD="${PKG}/app"
rm -rf "${APPD:?}/bin" "${APPD:?}/lib" "${APPD:?}/share"
for fa in x86_64 aarch64; do
  for b in crossdesk_server turnserver crossdesk-fnos-proxy; do
    [ -x "${BUILD_DIR}/out/${fa}/bin/${b}" ] || die "缺少 ${fa}/${b}，先运行对应的构建脚本"
  done
  install -d "${APPD}/bin/${fa}" "${APPD}/lib/${fa}"
  for b in crossdesk_server turnserver crossdesk-fnos-proxy; do
    install -m 0755 "${BUILD_DIR}/out/${fa}/bin/${b}" "${APPD}/bin/${fa}/${b}"
  done
  cp -a "${BUILD_DIR}/out/${fa}/lib/." "${APPD}/lib/${fa}/"
done
install -d "${APPD}/share"

# 管理后台前端：绝对路径改成相对路径，让它能在飞牛网关前缀 /app/crossdesk-server 下工作
# （页面地址是 <前缀>/admin/，assets/ → <前缀>/admin/assets/，../api/admin/ → <前缀>/api/admin/）
cp -a "${FNOS_DIR}/upstream/crossdesk-server/src/admin/web" "${APPD}/share/admin-web"
sed -i 's#"/admin/assets/#"assets/#g' "${APPD}/share/admin-web/index.html"
sed -i -e "s#'/admin/assets/#'assets/#g" -e "s#'/api/admin/#'../api/admin/#g" -e 's#`/api/admin/#`../api/admin/#g' \
  "${APPD}/share/admin-web/admin.js"
if grep -nE "[\"'\`]/(admin|api/admin)/" "${APPD}/share/admin-web/"*.html "${APPD}/share/admin-web/"*.js; then
  die "管理后台前端里还有绝对路径（见上），需要补充替换规则"
fi

# Web 控制端：在 control.js 之前插入 config.js（上游支持预设 window.CROSSDESK_CONFIG）
cp -a "${FNOS_DIR}/upstream/crossdesk-web-client" "${APPD}/share/web-client"
rm -rf "${APPD}/share/web-client/.git" "${APPD}/share/web-client/tests" "${APPD}/share/web-client/docs" \
  "${APPD}/share/web-client/scripts" "${APPD}/share/web-client/CNAME"
sed -i 's#\(<script src="control.js\)#<script src="config.js"></script>\n    \1#' "${APPD}/share/web-client/index.html"
[ "$(grep -c 'src="config.js"' "${APPD}/share/web-client/index.html")" = 1 ] || die "没能在 index.html 里插入 config.js"

cp -a "${FNOS_DIR}/frontend/server-config" "${APPD}/share/server-config"
chmod 0755 "${PKG}"/cmd/*
log "装配完成：$(du -sh --apparent-size "${APPD}" | cut -f1)"
