# shellcheck shell=bash
# The first of $urls whose content is the locked sha256 ($outputHash), as $out.
# A copy that differs moves on to the next repository; Nix rejects the build
# if none matches.
source "$stdenv/setup"

# The lockfile's sha256 values are hex, as Gradle writes them.
want=$outputHash
for url in $urls; do
  echo "trying $url"
  if curl -fsSL --retry 3 --connect-timeout 20 -o "$out" "$url"; then
    got=$(sha256sum "$out" | cut -d' ' -f1)
    [ "$got" = "$want" ] && exit 0
    echo "  sha256 $got, not the locked $want"
  fi
  rm -f "$out"
done
echo "no repository serves $(basename "$out") with sha256 $want" >&2
exit 1
