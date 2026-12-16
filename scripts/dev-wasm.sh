#!/usr/bin/env bash
# Fast iteration: build wasm/ against a local pnpm fork checkout and drop the
# (unoptimized) module into lib/. Commit only what `nix build .#p2n-wasm`
# produces; the p2n-wasm-up-to-date check enforces that.
# usage: dev-wasm.sh [cargo-patch.toml]
set -euo pipefail
TMPDIR=${TMPDIR:-/tmp}
cd "$(dirname "$(realpath "$0")")/../wasm"
extra=(); [ $# -gt 0 ] && extra=(--config "$1")
# A [patch] override rewrites Cargo.lock to the local sources, which the
# flake build can't vendor; keep the committed lockfile as it was.
cp Cargo.lock "$TMPDIR/p2n-Cargo.lock"
trap 'cp "$TMPDIR/p2n-Cargo.lock" Cargo.lock' EXIT
d=$(cargo metadata --format-version 1 2>/dev/null | jq -r '.packages[] | select(.name=="tree-sitter-language") | .manifest_path' | xargs dirname)
CC_wasm32_unknown_unknown=clang AR_wasm32_unknown_unknown=llvm-ar \
CFLAGS_wasm32_unknown_unknown="-I$d/wasm/include" \
  cargo build --release "${extra[@]}"
cp target/wasm32-unknown-unknown/release/p2n_wasm.wasm ../lib/p2n.wasm
