#!/bin/bash
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
source "$ROOT/third_party/zerokit.pin"

# Everything below runs from the repository root and names the prepared tree by its literal path.
cd "$ROOT"
[ -f third_party/zerokit.pin ] && [ -d apple/zerokit/patches ] || { echo "prepare-zerokit: $ROOT is not the repository root" >&2; exit 1; }

DEST="apple/build/ZeroKit"
# Records what DEST was prepared from: the source, the pinned commit and every patch's contents.
STAMP="apple/build/ZeroKit.prepared"

shopt -s nullglob
WANT="$(
  echo "url $ZEROKIT_URL"
  echo "commit $ZEROKIT_COMMIT"
  for PATCH in "$ROOT/apple/zerokit/patches"/*.patch; do
    echo "patch $(basename "$PATCH") $(git hash-object "$PATCH")"
  done
)"

if [ -f "$DEST/Package.swift" ] && [ -f "$STAMP" ] && [ "$(cat "$STAMP")" = "$WANT" ] \
  && [ "$(git -C "$DEST" rev-parse --verify HEAD 2>/dev/null || true)" = "$ZEROKIT_COMMIT" ]; then
  exit 0
fi

# Prepared in place: checkout, clean and apply replace a tree made from another pin or other patches.
mkdir -p "$DEST"
: > "$STAMP"
if [ ! -d "$DEST/.git" ]; then
  git -C "$DEST" init -q
  git -C "$DEST" remote add origin "$ZEROKIT_URL"
fi
git -C "$DEST" remote set-url origin "$ZEROKIT_URL"

if ! git -C "$DEST" cat-file -e "$ZEROKIT_COMMIT^{commit}" 2>/dev/null; then
  git -C "$DEST" fetch --depth 1 origin "$ZEROKIT_COMMIT"
fi

# The two commands that discard files name the tree literally, and only run on its own repository.
[ -d apple/build/ZeroKit/.git ] || { echo "prepare-zerokit: apple/build/ZeroKit has no repository of its own" >&2; exit 1; }
git -C apple/build/ZeroKit checkout -q -f "$ZEROKIT_COMMIT"
git -C apple/build/ZeroKit clean -fdq
for PATCH in "$ROOT/apple/zerokit/patches"/*.patch; do
  git -C "$DEST" apply "$PATCH"
done
printf '%s\n' "$WANT" > "$STAMP"
