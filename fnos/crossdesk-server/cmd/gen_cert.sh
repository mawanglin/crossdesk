#!/bin/bash
# 签发自签证书。用法：gen_cert.sh <输出目录> <主机名或IP>...
# - 根证书（api.crossdesk.cn_root.crt / .key）已存在就复用，客户端只需信任一次。
# - 服务器证书有效期 825 天（iOS 拒绝更长的服务器证书），SAN 包含传入的全部主机名和 IP。
# - 输出文件名与上游一致：api.crossdesk.cn.key、api.crossdesk.cn_bundle.crt（服务器证书 + 根证书）。
set -eu
OUT="${1:?用法：gen_cert.sh <输出目录> <主机名或IP>...}"; shift
[ "$#" -ge 1 ] || { echo "至少需要一个主机名或 IP" >&2; exit 1; }
mkdir -p "$OUT"
umask 077
ROOT_KEY="${OUT}/api.crossdesk.cn_root.key"
ROOT_CRT="${OUT}/api.crossdesk.cn_root.crt"
KEY="${OUT}/api.crossdesk.cn.key"
BUNDLE="${OUT}/api.crossdesk.cn_bundle.crt"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

if [ ! -s "$ROOT_KEY" ] || [ ! -s "$ROOT_CRT" ]; then
  # 用自带的配置文件，不用 -addext：OpenSSL 1.1.1 的 req -x509 会先套用系统配置里的 v3_ca，
  # 再加 -addext，得到重复的 basicConstraints，证书会被判为无效（Debian 11 实测）
  cat > "${TMP}/root.cnf" <<'EOF'
[req]
distinguished_name = dn
x509_extensions = v3
prompt = no
[dn]
O = CrossDesk fnOS
CN = CrossDesk fnOS Root CA
[v3]
basicConstraints = critical,CA:TRUE
keyUsage = critical,keyCertSign,cRLSign
subjectKeyIdentifier = hash
EOF
  openssl req -x509 -config "${TMP}/root.cnf" -newkey rsa:4096 -nodes -sha256 -days 3650 \
    -keyout "$ROOT_KEY" -out "$ROOT_CRT" 2>/dev/null
fi

san=""
for h in "$@"; do
  [ -n "$h" ] || continue
  if [[ "$h" =~ ^[0-9.]+$ ]] || [[ "$h" == *:* ]]; then san="${san:+${san},}IP:${h}"; else san="${san:+${san},}DNS:${h}"; fi
done
cat > "${TMP}/ext.cnf" <<EOF
basicConstraints=CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
subjectAltName=${san}
EOF
openssl req -new -newkey rsa:2048 -nodes -keyout "${TMP}/server.key" -out "${TMP}/server.csr" -subj "/CN=$1" 2>/dev/null
openssl x509 -req -in "${TMP}/server.csr" -CA "$ROOT_CRT" -CAkey "$ROOT_KEY" -CAcreateserial -CAserial "${TMP}/root.srl" \
  -days 825 -sha256 -extfile "${TMP}/ext.cnf" -out "${TMP}/server.crt" 2>/dev/null
cat "${TMP}/server.crt" "$ROOT_CRT" > "${TMP}/bundle.crt"
mv -f "${TMP}/server.key" "$KEY"
mv -f "${TMP}/bundle.crt" "$BUNDLE"
chmod 600 "$KEY" "$ROOT_KEY"
chmod 644 "$BUNDLE" "$ROOT_CRT"
echo "已签发：${san}"
