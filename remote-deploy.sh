#!/usr/bin/env bash
# Runs on the droplet as root, fed over ssh by update.sh.
# Inputs: NEW_VERSION (vX.Y.Z), NEW_IMAGE (ghcr.io/inevolin/bab-demo@sha256:...), OLD_VERSION (text)
# Blue/green: start the new image on 127.0.0.1:3111, health check it, point nginx at it,
# move it to the normal name and port 3110, point nginx back. The old container is kept
# stopped as bab-demo-prev, and the old image stays on disk, for rollback.
set -uo pipefail

DIR=/opt/bab-demo
COMPOSE=$DIR/compose.yml
SNIPPET=/etc/nginx/snippets/bab-demo-proxy.conf
STATE=$DIR/deployed.json
STAMP=$(date -u +%Y%m%dT%H%M%SZ)
NEW_PORT=3111

log() { echo "$*" >&2; }
jstr() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }

OLD_IMAGE=$(docker inspect bab-demo --format '{{.Config.Image}}' 2>/dev/null || true)
OLD_IMAGE_ID=$(docker inspect bab-demo --format '{{.Image}}' 2>/dev/null || true)

summary() { # ok action health rolledBack
  printf '{"ok":%s,"action":"%s","oldVersion":"%s","newVersion":"%s","image":"%s","digest":"%s","health":"%s","rolledBack":%s}\n' \
    "$1" "$2" "$(jstr "$OLD_VERSION")" "$NEW_VERSION" "$NEW_IMAGE" "${NEW_IMAGE##*@}" "$3" "$4"
}

nginx_port() { # point the bab demo proxy at a local port, with backup, test and reload
  local port=$1
  cp -a "$SNIPPET" "/root/nginx-backups/bab-demo-proxy.conf.$STAMP.$port"
  sed -i -E "s#proxy_pass http://127\\.0\\.0\\.1:[0-9]+;#proxy_pass http://127.0.0.1:$port;#" "$SNIPPET"
  grep -q "proxy_pass http://127.0.0.1:$port;" "$SNIPPET" || return 1
  if ! nginx -t >/dev/null 2>&1; then
    log "nginx -t failed, restoring snippet"
    cp -a "/root/nginx-backups/bab-demo-proxy.conf.$STAMP.$port" "$SNIPPET"
    nginx -t >/dev/null 2>&1
    return 1
  fi
  systemctl reload nginx
}

wait_ok() { # port expected-version
  local port=$1 want=$2 i
  for i in $(seq 1 60); do
    if curl -sf "http://127.0.0.1:$port/readyz" 2>/dev/null | grep -q '"ok":true'; then break; fi
    sleep 2
  done
  curl -sf "http://127.0.0.1:$port/readyz" 2>/dev/null | grep -q '"ok":true' || { log "port $port not ready"; return 1; }
  local v
  v=$(curl -sf "http://127.0.0.1:$port/demo-version.json" 2>/dev/null | sed -n 's/.*"babVersion":"\([^"]*\)".*/\1/p')
  [ "$v" = "$want" ] || { log "port $port serves version '$v', expected $want"; return 1; }
  curl -sf "http://127.0.0.1:$port/" | grep -q '<title>Big Agentic Brain: live read-only demo</title>' || { log "port $port home page wrong"; return 1; }
  curl -sf -G --data-urlencode 'q=test fails at midnight' "http://127.0.0.1:$port/api/learnings" | grep -q 'Checkout e2e test fails only between 23:00 and 01:00 UTC' || { log "port $port sample brain missing"; return 1; }
  return 0
}

run_new_on() { # name port
  docker rm -f "$1" >/dev/null 2>&1 || true
  docker run -d --name "$1" --restart unless-stopped -p "127.0.0.1:$2:3000" \
    -e BAB_DEMO=1 -e BAB_SEED_DEMO=1 -e BAB_PUBLIC_ORIGIN=https://bab.nevolin.be -e BAB_CLIENT_IP_HEADER=x-real-ip \
    -e NODE_OPTIONS="--require /app/collapse-slashes.cjs --max-old-space-size=256" \
    --read-only --tmpfs /data:size=64m,mode=1777 --tmpfs /app/.next/cache:size=32m,mode=1777 \
    --memory 448m --memory-reservation 320m --memory-swap 448m --cpus 0.5 --pids-limit 200 \
    --cap-drop ALL --security-opt no-new-privileges:true \
    --log-driver json-file --log-opt max-size=10m --log-opt max-file=2 \
    --label be.nevolin.bab-demo.version="$NEW_VERSION" \
    "$NEW_IMAGE" >/dev/null
}

write_compose() { # image
  cp -a "$COMPOSE" "$DIR/compose.yml.bak-$STAMP"
  local img=$1
  python3 - "$COMPOSE" "$img" "$NEW_VERSION" <<'PY'
import re, sys
path, img, ver = sys.argv[1:4]
s = open(path).read()
s2 = re.sub(r"^(\s*image:\s*)\S+.*$", lambda m: m.group(1) + img + "  # tag " + ver + "-demo", s, count=1, flags=re.M)
open(path, "w").write(s2)
PY
}

write_state() { # version image previousVersion previousImage
  printf '{"version":"%s","image":"%s","digest":"%s","previousVersion":"%s","previousImage":"%s","deployedAt":"%s"}\n' \
    "$1" "$2" "${2##*@}" "$(jstr "$3")" "$4" "$(date -u +%FT%TZ)" > "$STATE"
}

restore_old() {
  # Bring the old container back as bab-demo on 3110 and nginx back to 3110.
  # If the standby on 3111 is still serving, leave nginx there until the old one is ready.
  log "restoring the previous demo"
  if [ "$(docker inspect bab-demo --format '{{.Config.Image}}' 2>/dev/null)" != "$OLD_IMAGE" ]; then
    docker rm -f bab-demo >/dev/null 2>&1 || true
    if docker inspect bab-demo-prev >/dev/null 2>&1; then
      docker rename bab-demo-prev bab-demo
    fi
  fi
  docker update --restart=unless-stopped bab-demo >/dev/null 2>&1 || true
  docker start bab-demo >/dev/null 2>&1 || true
  if [ -f "$DIR/compose.yml.before-$STAMP" ]; then cp -a "$DIR/compose.yml.before-$STAMP" "$COMPOSE"; fi
  for i in $(seq 1 45); do curl -sf http://127.0.0.1:3110/readyz >/dev/null 2>&1 && break; sleep 2; done
  nginx_port 3110 || true
  docker rm -f bab-demo-next >/dev/null 2>&1 || true
  curl -sf http://127.0.0.1:3110/readyz >/dev/null 2>&1 && log "previous demo is ready again" || log "WARNING: previous demo not ready"
}

[ -n "${NEW_VERSION:-}" ] && [ -n "${NEW_IMAGE:-}" ] || { echo "missing NEW_VERSION or NEW_IMAGE" >&2; exit 2; }
[ -n "$OLD_IMAGE" ] || { echo "no running bab-demo container found" >&2; exit 2; }
mkdir -p /root/nginx-backups
exec 9>/run/bab-demo-update.lock
flock -n 9 || { echo "another update is running" >&2; exit 3; }

# Leftovers from an interrupted run.
docker rm -f bab-demo-next >/dev/null 2>&1 || true
grep -q 'proxy_pass http://127.0.0.1:3110;' "$SNIPPET" || { log "nginx was not on port 3110, putting it back"; nginx_port 3110; }

cp -a "$COMPOSE" "$DIR/compose.yml.before-$STAMP"
PREV_VERSION=$OLD_VERSION
if [ -f "$STATE" ]; then PREV_VERSION=$(sed -n 's/.*"version":"\([^"]*\)".*/\1/p' "$STATE"); fi

log "pulling $NEW_IMAGE"
docker pull -q "$NEW_IMAGE" >/dev/null || { summary false deploy "pull failed" false; exit 1; }

log "starting new image on port $NEW_PORT"
run_new_on bab-demo-next $NEW_PORT || { docker rm -f bab-demo-next >/dev/null 2>&1; summary false deploy "could not start new container" false; exit 1; }
if ! wait_ok $NEW_PORT "$NEW_VERSION"; then
  docker logs bab-demo-next 2>&1 | tail -20 >&2
  docker rm -f bab-demo-next >/dev/null 2>&1
  summary false deploy "new container failed health check, old demo untouched" false
  exit 1
fi
log "new container healthy on $NEW_PORT"

if ! nginx_port $NEW_PORT; then
  docker rm -f bab-demo-next >/dev/null 2>&1
  summary false deploy "nginx switch failed, old demo untouched" false
  exit 1
fi
log "nginx now serves the new container"

# Keep the old container for rollback.
docker rm -f bab-demo-prev >/dev/null 2>&1 || true
docker stop bab-demo >/dev/null
docker rename bab-demo bab-demo-prev
docker update --restart=no bab-demo-prev >/dev/null

# Move the new container to the normal name and port, still serving from 3111 meanwhile.
# bab-demo-next keeps serving on 3111 until bab-demo is healthy on 3110.
write_compose "$NEW_IMAGE"
# Start it directly, not with compose: the stopped bab-demo-prev still carries compose labels.
run_new_on bab-demo 3110 || log "could not start bab-demo on port 3110"
# compose names the container bab-demo and maps 3110.
if ! wait_ok 3110 "$NEW_VERSION"; then
  log "new container failed on port 3110, rolling back"
  restore_old
  summary false deploy "failed health check on port 3110" true
  exit 1
fi
if ! nginx_port 3110; then
  log "could not point nginx back to 3110, rolling back"
  restore_old
  summary false deploy "nginx switch back failed" true
  exit 1
fi
docker rm -f bab-demo-next >/dev/null 2>&1 || true
sleep 2
PUB=$(curl -s -o /dev/null -w '%{http_code}' https://bab.nevolin.be/ || true)
PUBV=$(curl -sf https://bab.nevolin.be/demo-version.json | sed -n 's/.*"babVersion":"\([^"]*\)".*/\1/p' || true)
if [ "$PUB" != 200 ] || [ "$PUBV" != "$NEW_VERSION" ]; then
  log "public check failed: HTTP $PUB version '$PUBV', rolling back"
  restore_old
  summary false deploy "public check failed" true
  exit 1
fi

HEALTH=$(docker inspect bab-demo --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}')
write_state "$NEW_VERSION" "$NEW_IMAGE" "$PREV_VERSION" "$OLD_IMAGE"
rm -f "$DIR/compose.yml.before-$STAMP"
log "deployed $NEW_VERSION; container health: $HEALTH; previous container kept as bab-demo-prev"
summary true deploy "ok" false
