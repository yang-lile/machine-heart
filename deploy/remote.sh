#!/bin/bash
# deploy/release.sh 传到服务器上执行的部分（在 <部署目录>/incoming/ 里）。
set -euo pipefail
version=$1 model=$2 domain=$3 caddyfile=$4 name=machine-heart
cd "$(dirname "$0")/.."
stamp=$(date +%Y%m%d-%H%M%S)

echo "== 1/5 打镜像"
docker build -q -t "$name:$version" - < incoming/image.tar.gz >/dev/null

echo "== 2/5 备份"
if docker ps --format '{{.Names}}' | grep -qx $name; then
  docker exec $name /heart backup /data/backup.tmp
  mv data/backup.tmp "backups/heart-$stamp.db"
  ls -1t backups/heart-*.db | tail -n +15 | xargs -r rm -f
else
  echo "（首次部署，没有旧数据）"
fi

echo "== 3/5 配置"
mv incoming/compose.yml compose.yml
if [ ! -f .env ]; then
  # 公网上先到先得地注册第一个账号不安全，所以一开始就要邀请码
  (umask 077; printf 'HEART_VERSION=\nHEART_MODEL_VERSION=\nHEART_INVITE=%s\n' "$(head -c 9 /dev/urandom | base64 | tr '+/' 'ab')" > .env)
  echo "已生成邀请码，在 $PWD/.env 的 HEART_INVITE"
fi
sed -i "s/^HEART_VERSION=.*/HEART_VERSION=$version/; s/^HEART_MODEL_VERSION=.*/HEART_MODEL_VERSION=$model/" .env
docker compose config -q

echo "== 4/5 启动"
docker compose up -d 2>&1 | tail -1
st=none
for _ in $(seq 1 30); do
  st=$(docker inspect -f '{{.State.Health.Status}}' $name 2>/dev/null || echo none)
  [ "$st" = healthy ] && break
  sleep 2
done
[ "$st" = healthy ] || { echo "没有变成 healthy（$st）" >&2; docker logs --tail 20 $name >&2; exit 1; }
docker logs --tail 1 $name
docker images $name --format '{{.Tag}}' | tail -n +4 | xargs -r -I{} docker rmi "$name:{}" >/dev/null || true

echo "== 5/5 Caddy 和每日备份"
if grep -q "^$domain" "$caddyfile"; then
  echo "站点块已有"
else
  cp "$caddyfile" "$caddyfile.bak-$stamp"
  # 追加而不是替换：Caddyfile 是单文件挂载，换了 inode 容器里看不到
  cat incoming/Caddyfile.snippet >> "$caddyfile"
  if docker exec caddy caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null 2>&1; then
    docker exec caddy caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile 2>/dev/null
    echo "已加入 $domain"
  else
    cat "$caddyfile.bak-$stamp" > "$caddyfile"
    echo "Caddyfile 校验失败，已还原" >&2; exit 1
  fi
fi
line="20 4 * * * cd $PWD && docker exec $name /heart backup /data/backup.tmp >/dev/null && mv data/backup.tmp backups/heart-\$(date +\\%Y\\%m\\%d).db && ls -1t backups/heart-*.db | tail -n +15 | xargs -r rm -f"
if { crontab -l 2>/dev/null || true; } | grep -q "exec $name /heart backup"; then echo "备份任务已有"; else { crontab -l 2>/dev/null || true; echo "$line"; } | crontab -; echo "已加每日备份（4:20）"; fi
rm -rf incoming
echo "发布完成：$version（模型 $model） https://$domain"
