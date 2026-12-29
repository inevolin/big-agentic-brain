#!/usr/bin/env bash
# Runs on the droplet as root, fed over ssh by update.sh --rollback.
# Puts back the previous image recorded in /opt/bab-demo/deployed.json.
# The current container is kept stopped as bab-demo-prev, so rollback can be undone by rolling back again.
set -uo pipefail
DIR=/opt/bab-demo
COMPOSE=$DIR/compose.yml
SNIPPET=/etc/nginx/snippets/bab-demo-proxy.conf
STATE=$DIR/deployed.json
STAMP=$(date -u +%Y%m%dT%H%M%SZ)
log() { echo "$*" >&2; }
summary() {
  printf '{"ok":%s,"action":"rollback","oldVersion":"%s","newVersion":"%s","image":"%s","digest":"%s","health":"%s"}\n' \
    "$1" "$CUR_VERSION" "$PREV_VERSION" "$PREV_IMAGE" "${PREV_IMAGE##*@}" "$2"
}
nginx_port() {
  local port=$1
  cp -a "$SNIPPET" "/root/nginx-backups/bab-demo-proxy.conf.$STAMP.$port"
  sed -i -E "s#proxy_pass http://127\\.0\\.0\\.1:[0-9]+;#proxy_pass http://127.0.0.1:$port;#" "$SNIPPET"
  grep -q "proxy_pass http://127.0.0.1:$port;" "$SNIPPET" || return 1
  if ! nginx -t >/dev/null 2>&1; then
    cp -a "/root/nginx-backups/bab-demo-proxy.conf.$STAMP.$port" "$SNIPPET"
    return 1
  fi
  systemctl reload nginx
}
wait_ready() {
  local port=$1 i
  for i in $(seq 1 60); do curl -sf "http://127.0.0.1:$port/readyz" 2>/dev/null | grep -q '"ok":true' && break; sleep 2; done
  curl -sf "http://127.0.0.1:$port/readyz" 2>/dev/null | grep -q '"ok":true' || return 1
  curl -sf "http://127.0.0.1:$port/" | grep -q '<title>Big Agentic Brain: live read-only demo</title>' || return 1
  curl -sf -G --data-urlencode 'q=test fails at midnight' "http://127.0.0.1:$port/api/learnings" | grep -q 'Checkout e2e test fails only between 23:00 and 01:00 UTC' || return 1
}
run_on() { # name port image version
  docker rm -f "$1" >/dev/null 2>&1 || true
  docker run -d --name "$1" --restart unless-stopped -p "127.0.0.1:$2:3000" \
    -e BAB_DEMO=1 -e BAB_SEED_DEMO=1 -e BAB_PUBLIC_ORIGIN=https://bab.nevolin.be -e BAB_CLIENT_IP_HEADER=x-real-ip \
    -e NODE_OPTIONS="--require /app/collapse-slashes.cjs --max-old-space-size=256" \
    --read-only --tmpfs /data:size=64m,mode=1777 --tmpfs /app/.next/cache:size=32m,mode=1777 \
    --memory 448m --memory-reservation 320m --memory-swap 448m --cpus 0.5 --pids-limit 200 \
    --cap-drop ALL --security-opt no-new-privileges:true \
    --log-driver json-file --log-opt max-size=10m --log-opt max-file=2 \
    --label be.nevolin.bab-demo.version="$4" \
    "$3" >/dev/null
}

[ -f "$STATE" ] || { echo "no $STATE, nothing to roll back to" >&2; exit 2; }
CUR_VERSION=$(sed -n 's/.*"version":"\([^"]*\)".*/\1/p' "$STATE")
CUR_IMAGE=$(sed -n 's/.*"image":"\([^"]*\)".*/\1/p' "$STATE")
PREV_VERSION=$(sed -n 's/.*"previousVersion":"\([^"]*\)".*/\1/p' "$STATE")
PREV_IMAGE=$(sed -n 's/.*"previousImage":"\([^"]*\)".*/\1/p' "$STATE")
[ -n "$PREV_IMAGE" ] || { echo "no previous image recorded" >&2; exit 2; }
exec 9>/run/bab-demo-update.lock
flock -n 9 || { echo "another update is running" >&2; exit 3; }
mkdir -p /root/nginx-backups
docker rm -f bab-demo-next >/dev/null 2>&1 || true
grep -q 'proxy_pass http://127.0.0.1:3110;' "$SNIPPET" || nginx_port 3110

docker pull -q "$PREV_IMAGE" >/dev/null 2>&1 || docker image inspect "$PREV_IMAGE" >/dev/null 2>&1 || { summary false "previous image not available"; exit 1; }
run_on bab-demo-next 3111 "$PREV_IMAGE" "$PREV_VERSION" || { summary false "could not start previous image"; exit 1; }
if ! wait_ready 3111; then
  docker rm -f bab-demo-next >/dev/null 2>&1
  summary false "previous image failed health check, current demo untouched"
  exit 1
fi
nginx_port 3111 || { docker rm -f bab-demo-next >/dev/null 2>&1; summary false "nginx switch failed"; exit 1; }

docker rm -f bab-demo-prev >/dev/null 2>&1 || true
docker stop bab-demo >/dev/null
docker rename bab-demo bab-demo-prev
docker update --restart=no bab-demo-prev >/dev/null

cp -a "$COMPOSE" "$DIR/compose.yml.bak-$STAMP"
python3 - "$COMPOSE" "$PREV_IMAGE" "$PREV_VERSION" <<'PY'
import re, sys
path, img, ver = sys.argv[1:4]
s = open(path).read()
s = re.sub(r"^(\s*image:\s*)\S+.*$", lambda m: m.group(1) + img + "  # " + ver, s, count=1, flags=re.M)
open(path, "w").write(s)
PY
run_on bab-demo 3110 "$PREV_IMAGE" "$PREV_VERSION" || true
if ! wait_ready 3110; then
  log "previous image failed on port 3110; nginx still serves it from 3111"
  summary false "failed on port 3110, still served from standby port 3111"
  exit 1
fi
nginx_port 3110 || { summary false "nginx switch back failed, still served from standby port 3111"; exit 1; }
docker rm -f bab-demo-next >/dev/null 2>&1 || true
PUB=$(curl -s -o /dev/null -w '%{http_code}' https://bab.nevolin.be/ || true)
printf '{"version":"%s","image":"%s","digest":"%s","previousVersion":"%s","previousImage":"%s","deployedAt":"%s"}\n' \
  "$PREV_VERSION" "$PREV_IMAGE" "${PREV_IMAGE##*@}" "$CUR_VERSION" "$CUR_IMAGE" "$(date -u +%FT%TZ)" > "$STATE"
if [ "$PUB" = 200 ]; then summary true ok; else summary false "public HTTP $PUB"; exit 1; fi
