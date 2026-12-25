#!/usr/bin/env bash
# Regenerates data/rustc-cfg.json: `rustc --print cfg` for each target a
# [target.'cfg(...)'] table can be evaluated against. Run from anywhere:
#   nix shell nixpkgs#rustc nixpkgs#jq -c backends/cargo/scripts/update-rustc-cfg.sh
set -euo pipefail
cd "$(dirname "$0")/.."
targets=(
  x86_64-unknown-linux-gnu aarch64-unknown-linux-gnu
  x86_64-unknown-linux-musl aarch64-unknown-linux-musl
  x86_64-apple-darwin aarch64-apple-darwin
  x86_64-pc-windows-gnu
  wasm32-unknown-unknown wasm32-wasip1
)
for t in "${targets[@]}"; do
  # --print cfg works for any built-in target, std installed or not. No -C
  # flags, as cargo asks: so debug_assertions is set, the same as for cargo
  rustc --print cfg --target "$t" |
    jq -R -s --arg t "$t" '{($t): (split("\n") | map(select(. != "")))}'
done | jq -s 'add' >data/rustc-cfg.json
echo "wrote data/rustc-cfg.json ($(rustc --version))"
