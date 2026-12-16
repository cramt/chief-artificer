#!/usr/bin/env bash
# tests/wasm-errors/<case>/: a plan that must fail, and a line its error
# must contain. A failed builtins.wasm call can't be caught in Nix, so
# these run outside `nix flake check`.
set -euo pipefail
root=$(realpath "$(dirname "$(realpath "$0")")/..")
status=0
for case in "$root"/tests/wasm-errors/*; do
  name=$(basename "$case")
  ws=null; [ -f "$case/pnpm-workspace.yaml" ] && ws="$case/pnpm-workspace.yaml"
  extra="{}"; [ -f "$case/extra.nix" ] && extra="import $case/extra.nix"
  if out=$(nix eval --impure --extra-experimental-features wasm-builtin --expr "
      let pkgs = import (builtins.getFlake \"nixpkgs\") {};
      in ((import $root/lib { inherit pkgs; }).lockfile $case/pnpm-lock.yaml $ws ($extra)).lockfileVersion" 2>&1); then
    echo "FAIL $name: plan succeeded"; status=1
  elif grep -qF "$(cat "$case/expected-error")" <<<"$out"; then
    echo "ok   $name"
  else
    echo "FAIL $name: error lacks '$(cat "$case/expected-error")'"; echo "$out" | tail -5; status=1
  fi
done
exit $status
