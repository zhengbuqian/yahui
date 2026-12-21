#!/bin/bash
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
source "$ROOT/third_party/zerokit.pin"

DEST="$ROOT/apple/build/ZeroKit"

mkdir -p "$DEST"
if [ ! -d "$DEST/.git" ]; then
  git -C "$DEST" init -q
  git -C "$DEST" remote add origin "$ZEROKIT_URL"
fi

if [ "$(git -C "$DEST" rev-parse --verify HEAD 2>/dev/null || true)" != "$ZEROKIT_COMMIT" ]; then
  git -C "$DEST" fetch --depth 1 origin "$ZEROKIT_COMMIT"
fi

git -C "$DEST" checkout -f "$ZEROKIT_COMMIT"
git -C "$DEST" clean -fd
for PATCH in "$ROOT/apple/zerokit/patches"/*.patch; do
  [ -f "$PATCH" ] && git -C "$DEST" apply "$PATCH"
done
