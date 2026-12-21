# GitHub/tarball deps: fetchable when pnpm recorded an integrity hash, a named
# parse-time error when it didn't. Run: bash run.sh <parser.py> <this dir>
set -euo pipefail
parser=$1
dir=$2
key='@quartz-community/types@https://codeload.github.com/quartz-community/types/tar.gz/d342893db8240099cfd9d4499996333f1ca636b4'

out=$(python3 "$parser" "$dir/with-integrity.yaml" 2>/dev/null)
check() {
  got=$(jq -r "$1" <<<"$out")
  [ "$got" = "$2" ] || { echo "FAIL: $1 = $got, want $2"; exit 1; }
}
check ".packages[\"$key\"].url" "${key#*@quartz-community/types@}"
check ".packages[\"$key\"].integrity | startswith(\"sha512-\")" true
# The importer dep resolves to the peer-suffixed snapshot, not an alias.
check '.importers["apps/a"].deps["@quartz-community/types"]' "$key(unified@11.0.5)"
check ".snapshots[\"$key(unified@11.0.5)\"].package" "$key"

if err=$(python3 "$parser" "$dir/without-integrity.yaml" 2>&1 >/dev/null); then
  echo "FAIL: lockfile without integrity parsed"; exit 1
fi
grep -q "has no integrity hash" <<<"$err" || { echo "FAIL: unexpected error: $err"; exit 1; }
echo ok
