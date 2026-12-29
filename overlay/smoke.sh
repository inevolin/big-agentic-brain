#!/usr/bin/env bash
# Smoke test a demo image under the same caps as the droplet.
# Usage: smoke.sh <image> <version>
set -euo pipefail
IMAGE=$1
VERSION=$2
PORT=${SMOKE_PORT:-3110}
NAME=bab-demo-smoke
docker rm -f "$NAME" >/dev/null 2>&1 || true
docker run -d --name "$NAME" -p 127.0.0.1:$PORT:3000 \
  -e BAB_DEMO=1 -e BAB_SEED_DEMO=1 -e BAB_PUBLIC_ORIGIN=https://bab.nevolin.be -e BAB_CLIENT_IP_HEADER=x-real-ip \
  -e NODE_OPTIONS="--require /app/collapse-slashes.cjs --max-old-space-size=256" \
  --read-only --tmpfs /data:size=64m,mode=1777 --tmpfs /app/.next/cache:size=32m,mode=1777 \
  --memory 448m --memory-reservation 320m --memory-swap 448m --cpus 0.5 --pids-limit 200 \
  --cap-drop ALL --security-opt no-new-privileges:true "$IMAGE" >/dev/null
fail() { echo "SMOKE FAIL: $*"; docker logs "$NAME" 2>&1 | tail -30; docker rm -f "$NAME" >/dev/null 2>&1 || true; exit 1; }
for i in $(seq 1 60); do curl -sf http://127.0.0.1:$PORT/readyz >/dev/null && break; sleep 2; done
curl -sf http://127.0.0.1:$PORT/readyz >/dev/null || fail "not ready"
got=$(curl -sf http://127.0.0.1:$PORT/demo-version.json | sed -n 's/.*"babVersion":"\([^"]*\)".*/\1/p')
[ "$got" = "$VERSION" ] || fail "version file says '$got', expected '$VERSION'"
curl -sf http://127.0.0.1:$PORT/ -o /tmp/smoke-home.html || fail "home not 200"
grep -q '<title>Big Agentic Brain: live read-only demo</title>' /tmp/smoke-home.html || fail "demo title missing"
grep -q 'property="og:title"' /tmp/smoke-home.html || fail "og tags missing"
grep -q 'name="robots" content="noindex"' /tmp/smoke-home.html && fail "home has noindex"
grep -q 'Read-only demo with sample data' /tmp/smoke-home.html || fail "demo banner missing"
first=$(curl -sf -G --data-urlencode 'q=test fails at midnight' http://127.0.0.1:$PORT/api/learnings | grep -o '"title":"[^"]*"' | head -1)
echo "first search hit: $first"
echo "$first" | grep -q 'Checkout e2e test fails only between 23:00 and 01:00 UTC' || fail "sample brain not seeded as expected"
code=$(curl -s -o /dev/null -w '%{http_code}' -X POST -H 'content-type: application/json' -d '{"title":"x","body":"y"}' http://127.0.0.1:$PORT/api/learnings)
[ "$code" = "403" ] || fail "write was not refused (HTTP $code)"
ctype=$(curl -sN --max-time 3 -D - -o /dev/null http://127.0.0.1:$PORT/api/events 2>/dev/null | tr -d '\r' | sed -n 's/^content-type: //Ip' || true)
echo "events content-type: $ctype"
echo "$ctype" | grep -q 'text/event-stream' || fail "event stream missing"
echo "memory: $(docker stats --no-stream --format '{{.MemUsage}}' "$NAME")"
docker rm -f "$NAME" >/dev/null
echo "SMOKE OK $VERSION"
