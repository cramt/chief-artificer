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
# on that same salt. CPU seconds come from the machine's /proc/stat, so they need `ssh
# <host>` to work and the machine to be otherwise idle. Without it they're
# "-".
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
  timeout 10 ssh -o BatchMode=yes "${host%%.*}" "awk '/^cpu /{print \$2+\$3+\$4}' /proc/stat" 2>/dev/null || echo -
}

build() {
  local variant=$1 salt=$2 edit=$3
  nix build --impure --no-link --eval-store auto --store "$store" --builders '' \
    --max-jobs 16 --cores 16 \
    --expr "import $here/tk.nix { variant = \"$variant\"; salt = \"$salt\"; edit = $edit; chiefRev = \"$rev\"; }" \
    >>"$here/results/build-${host%%.*}.log" 2>&1
}

timed() {
  local variant=$1 salt=$2 edit=$3 c0 c1 t0 t1 rc=0
  c0=$(cpu_ticks)
  t0=$EPOCHREALTIME
  build "$variant" "$salt" "$edit" || rc=$?
  t1=$EPOCHREALTIME
  c1=$(cpu_ticks)
  local cpu=-
  if [[ $c0 != - && $c1 != - ]]; then cpu=$(((c1 - c0) / 100)); fi
  printf '%s\t%s\t%s\t%s\t%.1f\t%s\n' "$host" "$variant" "$([[ $edit == true ]] && echo edit || echo cold)" "$rc" \
    "$(awk "BEGIN{print $t1 - $t0}")" "$cpu"
}

mkdir -p "$here/results"
exec > >(tee "$here/results/${host%%.*}.tsv")
echo "warming up: every variant unsalted" >&2
for v in "${variants[@]}"; do build "$v" warmup false; done

printf 'host\tvariant\tkind\trc\twall_s\tcpu_s\n'
n=${#variants[@]}
for ((r = 0; r < rounds; r++)); do
  for ((i = 0; i < n; i++)); do
    v=${variants[(i + r) % n]}
    # one salt per variant: variants share derivations (shim and
    # shim-splitall's split crates are the same ones), and a shared salt
    # would let a later one reuse an earlier one's builds
    salt="bench-$(date +%s)-$r-$v"
    timed "$v" "$salt" false
    timed "$v" "$salt" true
  done
done
