#!/bin/bash
# 发布到一台跑 Docker + Caddy 的服务器。
#
#   cp deploy/deploy.env.example deploy/deploy.env   # 首次：填服务器、部署目录、域名
#   deploy/release.sh 1.1.0
#
# 本机：交叉编译后端、构建网页并预压缩；模型和字体只传有变化的。
# 服务器：打镜像 → 备份数据 → 换版本 → 等健康 → 没有站点块就加进 Caddyfile 并重载。
set -euo pipefail
cd "$(dirname "$0")/.."
version=${1:?用法：deploy/release.sh <版本号，如 1.1.0>}
[ -f deploy/deploy.env ] || { echo "缺少 deploy/deploy.env：先复制 deploy/deploy.env.example 并填好" >&2; exit 1; }
. deploy/deploy.env
: "${HOST:?}" "${REMOTE_DIR:?}" "${DOMAIN:?}" "${CADDYFILE:?}"
command -v brotli >/dev/null || { echo "缺少 brotli" >&2; exit 1; }
model=$(python3 -c 'import json; print(json.load(open("app/assets/model/model.json"))["version"])')
stage=app/build/release; rm -rf "$stage"; mkdir -p "$stage/ctx"
FLUTTER=${FLUTTER:-fvm flutter}

echo "== 本机：后端（linux/amd64）和网页"
(cd server && CGO_ENABLED=0 GOOS=linux GOARCH=amd64 GOAMD64=v2 go build -trimpath -ldflags="-s -w -X main.version=$version" -o "../$stage/ctx/heart" .)
(cd app && $FLUTTER build web --release --no-web-resources-cdn >/dev/null)
python3 tools/fetch_fallback_fonts.py
cp -R app/build/web "$stage/ctx/web"
find "$stage/ctx/web" -name '*.symbols' -delete
if find "$stage/ctx/web" -name '*.onnx' | grep -q .; then echo "模型被打进了网页" >&2; exit 1; fi
find "$stage/ctx/web" -type f -size +1k \( -name '*.wasm' -o -name '*.js' -o -name '*.mjs' -o -name '*.json' -o -name '*.otf' -o -name '*.html' \) -exec brotli -q 11 -f {} \;
cp deploy/Dockerfile "$stage/ctx/"
tar -C "$stage/ctx" -czf "$stage/image.tar.gz" .
cp deploy/compose.yml deploy/remote.sh "$stage/"
sed "s/__DOMAIN__/$DOMAIN/" deploy/Caddyfile.snippet > "$stage/Caddyfile.snippet"
mkdir -p "$stage/model"; cp app/assets/model/{intake.onnx,vocab.json,model.json} "$stage/model/"
ls -lh "$stage/image.tar.gz" | awk '{print "镜像包", $5}'

echo "== 上传"
# 整个过程复用一条连接：这台服务器在大文件传完后，新建的连接常被断开
ctl=$(mktemp -u /tmp/heart-XXXXXX)
ssh -o ControlMaster=yes -o ControlPath="$ctl" -o ControlPersist=900 -o ServerAliveInterval=5 -o ConnectTimeout=20 -fN "$HOST"
trap 'ssh -o ControlPath="$ctl" -O exit "$HOST" >/dev/null 2>&1 || true' EXIT
remote=(ssh -o ControlPath="$ctl" "$HOST")
"${remote[@]}" "mkdir -p $REMOTE_DIR/{incoming,data,models/$model,fonts,backups}"
send() { for i in 1 2 3; do rsync -az --partial -e "ssh -o ControlPath=$ctl" "$@" && return; sleep 3; done; echo "上传失败" >&2; exit 1; }
send "$stage/model/" "$HOST:$REMOTE_DIR/models/$model/"
send --ignore-existing app/build/fallback-fonts/ "$HOST:$REMOTE_DIR/fonts/"
send "$stage"/{image.tar.gz,compose.yml,remote.sh,Caddyfile.snippet} "$HOST:$REMOTE_DIR/incoming/"
"${remote[@]}" "bash $REMOTE_DIR/incoming/remote.sh '$version' '$model' '$DOMAIN' '$CADDYFILE'"
