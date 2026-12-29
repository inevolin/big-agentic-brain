#!/usr/bin/env bash
# Update the BAB demo at https://bab.nevolin.be to an upstream BAB release.
#
# Usage:
#   ./update.sh              # newest upstream release
#   ./update.sh v2.52.2      # a specific upstream release tag
#   ./update.sh --force      # rebuild and redeploy even if that version is live
#   ./update.sh --rollback   # go back to the previous image kept on the droplet
#
# Prints one JSON summary line on stdout. Progress goes to stderr.
# Non-interactive. Safe to run again: if the version is already live it does nothing.
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
UPSTREAM_REPO=enhesa/big-agentic-brain
FORK_REPO=inevolin/big-agentic-brain
DEPLOY_BRANCH=demo/deploy
WORKFLOW=bab-demo-image.yml
IMAGE_REPO=ghcr.io/inevolin/bab-demo
# The droplet address lives in host.env next to this script (box only) or in BAB_DEMO_HOST.
if [ -f "$HERE/host.env" ]; then . "$HERE/host.env"; fi
HOST=${BAB_DEMO_HOST:-}
[ -n "$HOST" ] || { echo "set BAB_DEMO_HOST or create host.env" >&2; exit 1; }
SITE=https://bab.nevolin.be
OLD_DEMO_IMAGE=ghcr.io/inevolin/bab-demo@sha256:c3726d16a6f417da2bc03c00d12d657428e4c979259a489cb536b63de9cb01dc
SSH=(ssh -o BatchMode=yes -o ConnectTimeout=20 "root@$HOST")

log() { printf '%s %s\n' "$(date '+%H:%M:%S')" "$*" >&2; }
die() { log "ERROR: $*"; printf '{"ok":false,"error":"%s"}\n' "$*"; exit 1; }

FORCE=0
ROLLBACK=0
WANT=""
for a in "$@"; do
  case "$a" in
    --force) FORCE=1 ;;
    --rollback) ROLLBACK=1 ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
    v*) WANT=$a ;;
    *) die "unknown argument: $a" ;;
  esac
done

live_version() {
  local body
  body=$(curl -sf --max-time 20 "$SITE/demo-version.json" 2>/dev/null || true)
  printf '%s' "$body" | sed -n 's/.*"babVersion":"\([^"]*\)".*/\1/p'
}

remote_state() {
  "${SSH[@]}" 'cat /opt/bab-demo/deployed.json 2>/dev/null || true'
}

json_field() { printf '%s' "$1" | sed -n "s/.*\"$2\":\"\([^\"]*\)\".*/\1/p"; }

# ---------------------------------------------------------------- rollback
if [ "$ROLLBACK" = 1 ]; then
  log "rolling back to the previous image on the droplet"
  OUT=$("${SSH[@]}" 'bash -s' < "$HERE/remote-rollback.sh") || { printf '%s\n' "$OUT"; die "rollback failed"; }
  printf '%s\n' "$OUT" | tail -1
  exit 0
fi

# ---------------------------------------------------------------- version
if [ -z "$WANT" ]; then
  WANT=$(gh release view --repo "$UPSTREAM_REPO" --json tagName --jq .tagName) || die "cannot read newest upstream release"
fi
printf '%s' "$WANT" | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+$' || die "bad version: $WANT"
git ls-remote --exit-code --tags "https://github.com/$UPSTREAM_REPO.git" "refs/tags/$WANT" >/dev/null 2>&1 || die "upstream has no tag $WANT"
TAG="$WANT-demo"

OLD_VERSION=$(live_version || true)
STATE=$(remote_state || true)
OLD_IMAGE=$(json_field "$STATE" image || true)
if [ -z "$OLD_IMAGE" ]; then
  OLD_IMAGE=$("${SSH[@]}" "docker inspect bab-demo --format '{{.Config.Image}}'" 2>/dev/null || true)
fi
if [ -z "$OLD_VERSION" ]; then
  OLD_VERSION=$(json_field "$STATE" version || true)
fi
if [ -z "$OLD_VERSION" ]; then
  if [ "$OLD_IMAGE" = "$OLD_DEMO_IMAGE" ]; then OLD_VERSION="demo-ca2a8b3 (BAB 2.49.0)"; else OLD_VERSION="unknown"; fi
fi
log "live: $OLD_VERSION ($OLD_IMAGE); target: $WANT"

if [ "$FORCE" = 0 ] && [ "$OLD_VERSION" = "$WANT" ]; then
  CODE=$(curl -s -o /dev/null -w '%{http_code}' --max-time 20 "$SITE/" || true)
  READY=$(curl -sf --max-time 20 "$SITE/readyz" || true)
  if [ "$CODE" = 200 ] && printf '%s' "$READY" | grep -q '"ok":true'; then
    DIGEST=$(json_field "$STATE" digest || true)
    log "already live and healthy, nothing to do"
    printf '{"ok":true,"action":"noop","oldVersion":"%s","newVersion":"%s","image":"%s","digest":"%s","health":"ok"}\n' \
      "$OLD_VERSION" "$WANT" "$IMAGE_REPO:$TAG" "$DIGEST"
    exit 0
  fi
  log "version matches but the site is not healthy (HTTP $CODE); redeploying"
fi

# ---------------------------------------------------------------- image
manifest_digest() {
  local tok
  tok=$(curl -sf "https://ghcr.io/token?scope=repository:inevolin/bab-demo:pull" | sed -n 's/.*"token":"\([^"]*\)".*/\1/p') || return 1
  curl -sfI -H "Authorization: Bearer $tok" \
    -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.v2+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.manifest.v1+json' \
    "https://ghcr.io/v2/inevolin/bab-demo/manifests/$1" | tr -d '\r' | sed -n 's/^docker-content-digest: //Ip'
}

DIGEST=""
if [ "$FORCE" = 0 ]; then DIGEST=$(manifest_digest "$TAG" || true); fi
if [ -n "$DIGEST" ]; then
  log "image $IMAGE_REPO:$TAG already built: $DIGEST"
else
  log "building $IMAGE_REPO:$TAG with GitHub Actions"
  SRC="$HERE/repo"
  if [ ! -d "$SRC/.git" ]; then
    git clone -q --branch "$DEPLOY_BRANCH" "https://github.com/$FORK_REPO.git" "$SRC" || die "cannot clone $DEPLOY_BRANCH"
  fi
  git -C "$SRC" fetch -q origin "$DEPLOY_BRANCH" && git -C "$SRC" checkout -q "$DEPLOY_BRANCH" && git -C "$SRC" merge -q --ff-only "origin/$DEPLOY_BRANCH" || die "cannot update local $DEPLOY_BRANCH checkout"
  printf '%s\n' "$WANT" > "$SRC/overlay/VERSION"
  date -u +%FT%TZ > "$SRC/overlay/BUILD_ID"
  git -C "$SRC" add overlay/VERSION overlay/BUILD_ID
  if ! git -C "$SRC" diff --cached --quiet; then
    git -C "$SRC" -c user.name=inevolin -c user.email=53948000+inevolin@users.noreply.github.com commit -q -m "demo: build image for $WANT" || die "commit failed"
  fi
  SINCE=$(date -u -d "-2 minutes" +%FT%TZ)
  git -C "$SRC" push -q origin "$DEPLOY_BRANCH" || die "push to $DEPLOY_BRANCH failed"
  RUN=""
  for i in $(seq 1 30); do
    sleep 4
    RUN=$(gh run list --repo "$FORK_REPO" --workflow "$WORKFLOW" --branch "$DEPLOY_BRANCH" --limit 5 --json databaseId,createdAt \
      --jq --arg since "$SINCE" '[.[] | select(.createdAt >= $since)] | sort_by(.createdAt) | last | .databaseId // empty' 2>/dev/null || true)
    [ -n "$RUN" ] && break
  done
  [ -n "$RUN" ] || die "workflow run not found"
  log "workflow run: https://github.com/$FORK_REPO/actions/runs/$RUN"
  gh run watch "$RUN" --repo "$FORK_REPO" --exit-status --interval 15 >/dev/null 2>&1 || die "image build failed: https://github.com/$FORK_REPO/actions/runs/$RUN"
  for i in $(seq 1 10); do DIGEST=$(manifest_digest "$TAG" || true); [ -n "$DIGEST" ] && break; sleep 3; done
  [ -n "$DIGEST" ] || die "pushed image not found on ghcr"
  log "built and pushed $IMAGE_REPO:$TAG $DIGEST"
fi

# ---------------------------------------------------------------- deploy
log "deploying to the droplet"
set +e
OUT=$("${SSH[@]}" "NEW_VERSION='$WANT' NEW_IMAGE='$IMAGE_REPO@$DIGEST' OLD_VERSION='$OLD_VERSION' bash -s" < "$HERE/remote-deploy.sh" 2>&1)
RC=$?
set -e
printf '%s\n' "$OUT" | sed 's/^/  [droplet] /' >&2
SUMMARY=$(printf '%s\n' "$OUT" | grep '^{' | tail -1 || true)
if [ -z "$SUMMARY" ]; then
  SUMMARY=$(printf '{"ok":false,"action":"deploy","oldVersion":"%s","newVersion":"%s","image":"%s","digest":"%s","health":"unknown, no summary from droplet"}' "$OLD_VERSION" "$WANT" "$IMAGE_REPO:$TAG" "$DIGEST")
fi

# ---------------------------------------------------------------- live check from outside
if [ "$RC" = 0 ]; then
  sleep 2
  LV=$(live_version || true)
  CODE=$(curl -s -o /dev/null -w '%{http_code}' --max-time 20 "$SITE/" || true)
  if [ "$LV" = "$WANT" ] && [ "$CODE" = 200 ]; then
    log "live check ok: $SITE serves $LV"
  else
    log "live check FAILED: version '$LV', HTTP $CODE. Rolling back."
    ROUT=$("${SSH[@]}" 'bash -s' < "$HERE/remote-rollback.sh" 2>&1 || true)
    printf '%s\n' "$ROUT" | sed 's/^/  [droplet] /' >&2
    printf '{"ok":false,"action":"deploy","oldVersion":"%s","newVersion":"%s","image":"%s","digest":"%s","health":"failed live check, rolled back"}\n' "$OLD_VERSION" "$WANT" "$IMAGE_REPO:$TAG" "$DIGEST"
    exit 1
  fi
fi
printf '%s\n' "$SUMMARY"
exit "$RC"
