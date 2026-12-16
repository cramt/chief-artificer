#!/usr/bin/env bash
# Every .drv in the closure of a flake's packages, evaluated against this
# checkout of pnpm2nix, with the lockfile parsed through wasm or IFD.
# usage: drv-closure.sh <flake-dir> <wasm|ifd> > out.txt
set -euo pipefail
flake=$1 mode=$2
here=$(dirname "$(realpath "$0")")/..
features=()
[ "$mode" = wasm ] && features=(--extra-experimental-features wasm-builtin)
system=$(nix eval --raw --impure --expr builtins.currentSystem)
drvs=$(nix eval "${features[@]}" --json "$flake#packages.$system" \
  --override-input pnpm2nix "path:$here" \
  --apply 'ps: builtins.mapAttrs (_: p: p.drvPath) ps' | jq -r '.[]')
nix-store -qR $drvs | grep '\.drv$' | sort
