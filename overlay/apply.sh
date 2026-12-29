#!/usr/bin/env bash
# Apply the demo overlay to an upstream BAB source tree.
# Usage: apply.sh <overlay dir> <version, e.g. v2.52.2> <source dir>
#
# Upstream already ships demo mode (BAB_DEMO), the sample brain (BAB_SEED_DEMO,
# content/demo-seed.json) and the demo title, description and Open Graph tags.
# The only demo-only addition is a small version file, so the live site can say
# which BAB release it runs.
set -euo pipefail
OVERLAY=$1
VERSION=$2
SRC=$3
if ! printf '%s' "$VERSION" | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+$'; then
  echo "apply.sh: bad version '$VERSION'" >&2
  exit 1
fi
mkdir -p "$SRC/public"
printf '{"babVersion":"%s","demo":true}\n' "$VERSION" > "$SRC/public/demo-version.json"
# Copy any extra static overlay files, if some are added later.
if [ -d "$OVERLAY/public" ]; then
  cp -R "$OVERLAY/public/." "$SRC/public/"
fi
echo "overlay applied: $VERSION"
