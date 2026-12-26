#!/usr/bin/env bash
# Times bench/tk.nix's variants on one machine's store, cold and after an
# edit, in interleaved rounds.
#
#   backends/cargo/bench/run.sh <store host> <rounds> [variant...]
#
# Before timing anything, every variant is built once unsalted, so fetches,
# the toolchain and protobuf are already on the machine and no variant pays
# for them. Each round then runs every variant (the order rotating per
# round) with a fresh salt of its own, cold, followed by its `edit` rebuild
# on that same salt. Builds run through `ssh <host>`, as a user the host's
# daemon trusts, with remote builders off and as many jobs and cores as the
# host has threads. CPU seconds come from the machine's /proc/stat, so the
# machine should be otherwise idle.
# Results: one TSV line per build, on stdout and in results/<host>.tsv.
set -euo pipefail
export LC_ALL=C
host=$1 rounds=$2
shift 2
variants=("${@:-cargo crate2nix plain shim shim-splitall}")
read -r -a variants <<<"${variants[*]}"
here=$(cd "$(dirname "$0")" && pwd)
store="ssh-ng://nix-ssh@$host"
# everything a run builds is evaluated at one commit of this repo
if [[ -n $(git -C "$here" status --porcelain) ]]; then
  echo "commit first: the bench evaluates HEAD, not the working tree" >&2
  exit 1
fi
rev=$(git -C "$here" rev-parse HEAD)
echo "benching chief-artificer $rev" >&2

cpu_ticks() {
  # user + nice + system over all cores, in USER_HZ
  timeout 10 ssh -o BatchMode=yes "$host" "awk '/^cpu /{print \$2+\$3+\$4}' /proc/stat" 2>/dev/null || echo -
}

# Evaluated here, built by the host's own daemon through a shell there: over
# ssh-ng the client's --builders '' doesn't reach the daemon (the proxy drops
# SetOptions), so a host with remote builders configured hands the builds to
# them, and the times are the pool's. callisto's sent them to saturn.
#
# The .drv, evaluated here and copied to the host's store (not timed). What
# evaluation builds (the edited source tree) is built here too, not by this
# machine's remote builders.
prepare() {
  local variant=$1 salt=$2 edit=$3 drv
  drv=$(nix eval --builders '' --impure --raw 2>>"$log" \
    --expr "(import $here/tk.nix { variant = \"$variant\"; salt = \"$salt\"; edit = $edit; editedTree = $edited; chiefRev = \"$rev\"; }).drvPath") &&
    nix copy --derivation --to "$store" "$drv" >>"$log" 2>&1 &&
    echo "$drv"
}

# Fails if any build went to another machine, so a pool's time is never
# reported as the host's. Runner tk (a variant given as VARIANT@tk) builds
# with triskaidekaphile on the host
# (TK, a store path there) against that host's daemon alone, learning costs
# into one history file there across the whole run; otherwise `nix build`.
build() {
  local drv=$1 runner=$2 out cmd
  out=$(mktemp)
  if [[ $runner == tk ]]; then
    cmd="$TK build --store daemon --history /tmp/cargo-bench-tk-history.json --quiet '$drv'"
  else
    cmd="nix build --no-link --builders '' --max-jobs $jobs --cores $jobs '$drv^*'"
  fi
  ssh -o BatchMode=yes "$host" "$cmd" >"$out" 2>&1 || {
    cat "$out" >>"$log"
    rm -f "$out"
    return 1
  }
  cat "$out" >>"$log"
  if grep -q "^building '.*' on '" "$out"; then
    echo "a build was sent to another machine" >>"$log"
    rm -f "$out"
    return 1
  fi
  rm -f "$out"
}

timed() {
  local spec=$1 salt=$2 edit=$3 c0 c1 t0 t1 rc=0 drv variant=${1%@*} runner=nix
  [[ $spec == *@* ]] && runner=${spec#*@}
  drv=$(prepare "$variant" "$salt" "$edit") || drv=
  c0=$(cpu_ticks)
  t0=$EPOCHREALTIME
  if [[ -n $drv ]]; then build "$drv" "$runner" || rc=$?; else rc=1; fi
  t1=$EPOCHREALTIME
  c1=$(cpu_ticks)
  local cpu=-
  if [[ $c0 != - && $c1 != - ]]; then cpu=$(((c1 - c0) / 100)); fi
  printf '%s\t%s\t%s\t%s\t%.1f\t%s\n' "$host" "$spec" "$([[ $edit == true ]] && echo edit || echo cold)" "$rc" \
    "$(awk "BEGIN{print $t1 - $t0}")" "$cpu"
}

log=$here/results/build-${host%%.*}.log
mkdir -p "$here/results"
# the edited tree, on disk like a checkout (tk.nix's editedTree)
edited=$here/results/edited-tree
if [[ -e $edited ]]; then chmod -R u+w "$edited" && rm -rf "$edited"; fi
cp -r "$(nix eval --impure --raw --expr "import $here/tk.nix { variant = \"source\"; salt = \"\"; chiefRev = \"$rev\"; }")" "$edited"
chmod -R u+w "$edited"
echo "// edited for the rebuild bench" >>"$edited/src/main.rs"
jobs=$(ssh -o BatchMode=yes "$host" nproc)
echo "building on $host itself, $jobs jobs x $jobs cores" >&2
mkdir -p "$here/results"
exec > >(tee "$here/results/${host%%.*}.tsv")
echo "warming up: every variant unsalted" >&2
for v in "${variants[@]}"; do
  r=nix; [[ $v == *@* ]] && r=${v#*@}
  drv=$(prepare "${v%@*}" warmup false) && build "$drv" "$r" || { echo "warm-up of $v failed; see $log" >&2; exit 1; }
done

printf 'host\tvariant\tkind\trc\twall_s\tcpu_s\n'
n=${#variants[@]}
for ((r = 0; r < rounds; r++)); do
  for ((i = 0; i < n; i++)); do
    v=${variants[(i + r) % n]}
    # one salt per variant: variants share derivations (shim and
    # shim-splitall's split crates are the same ones), and a shared salt
    # would let a later one reuse an earlier one's builds
    salt="bench-$(date +%s)-$r-${v//@/-}"
    timed "$v" "$salt" false
    timed "$v" "$salt" true
  done
done
