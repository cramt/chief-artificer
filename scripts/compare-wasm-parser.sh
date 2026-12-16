#!/usr/bin/env bash
# Diff lib/parser.py against the wasm parser on one lockfile.
# usage: compare-wasm-parser.sh <wasm> <pnpm-lock.yaml> [pnpm-workspace.yaml]
set -euo pipefail
wasm=$(realpath "$1"); lock=$(realpath "$2"); ws=${3:+$(realpath "$3")}
here=$(dirname "$(realpath "$0")")
out=$(mktemp -d)
python3 "$here/../lib/parser.py" "$lock" ${ws:+"$ws"} 2>/dev/null | jq -S . > "$out/python.json"
ws_expr=${ws:+"builtins.readFile (/. + \"$ws\")"}
start=$(date +%s.%N)
nix eval --impure --raw --extra-experimental-features wasm-builtin --expr "
  builtins.toJSON (builtins.wasm { path = /. + \"$wasm\"; function = \"parseLockfile\"; } {
    lockfile = builtins.readFile (/. + \"$lock\");
    workspaceYaml = ${ws_expr:-null};
  })" | jq -S . > "$out/wasm.json"
end=$(date +%s.%N)
echo "wasm eval: $(echo "$end - $start" | bc)s"
if diff -q "$out/python.json" "$out/wasm.json" >/dev/null; then
  echo "identical ($(jq '.snapshots | length' "$out/wasm.json") snapshots)"
else
  diff <(jq -c 'paths(scalars) as $p | [$p, getpath($p)]' "$out/python.json") \
       <(jq -c 'paths(scalars) as $p | [$p, getpath($p)]' "$out/wasm.json") | head -40
  echo "outputs in $out"; exit 1
fi
