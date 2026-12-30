#!/usr/bin/env bash
set -euo pipefail

TINYASR_REPO="https://github.com/dkaraush/tinyasr.git"
TINYASR_COMMIT="c2e03f26442ab2e4b9e14c3919a85eede2f86d84"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC_DIR="$ROOT_DIR/Vendor/tinyasr-src"
LIB_DIR="$ROOT_DIR/Vendor/TinyASR/lib"
HEADER_DIR="$ROOT_DIR/Sources/CTinyASR/include"

if [[ -d "$SRC_DIR/.git" ]]; then
  current_head="$(git -C "$SRC_DIR" rev-parse HEAD 2>/dev/null || true)"
  if [[ "$current_head" != "$TINYASR_COMMIT" ]]; then
    git -C "$SRC_DIR" fetch --depth 1 origin "$TINYASR_COMMIT" \
      || git -C "$SRC_DIR" fetch origin "$TINYASR_COMMIT"
    git -C "$SRC_DIR" checkout --detach "$TINYASR_COMMIT"
  fi
else
  rm -rf "$SRC_DIR"
  mkdir -p "$SRC_DIR"
  git -C "$SRC_DIR" init
  git -C "$SRC_DIR" remote add origin "$TINYASR_REPO"
  git -C "$SRC_DIR" fetch --depth 1 origin "$TINYASR_COMMIT" \
    || git -C "$SRC_DIR" fetch origin "$TINYASR_COMMIT"
  git -C "$SRC_DIR" checkout --detach "$TINYASR_COMMIT"
fi

actual_head="$(git -C "$SRC_DIR" rev-parse HEAD)"
if [[ "$actual_head" != "$TINYASR_COMMIT" ]]; then
  echo "error: expected tinyasr commit $TINYASR_COMMIT, got $actual_head" >&2
  exit 1
fi

(
  cd "$SRC_DIR"
  cargo build --release --features c-api
)

mkdir -p "$LIB_DIR" "$HEADER_DIR"
cp "$SRC_DIR/target/release/libtinyasr.a" "$LIB_DIR/libtinyasr.a"
cp "$SRC_DIR/include/tinyasr.h" "$HEADER_DIR/tinyasr.h"

echo "Built libtinyasr.a ($actual_head):"
echo "  Library: $LIB_DIR/libtinyasr.a"
echo "  Header:  $HEADER_DIR/tinyasr.h"
