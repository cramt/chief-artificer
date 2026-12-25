# Just enough semver to pick between two locked versions of one crate that a
# package depends on (Cargo.lock names a version only when there are several,
# and the manifest's requirement says which one each declaration means).
{ lib }:
let
  parseVersion =
    v:
    let
      m = builtins.match "([0-9]+)(\\.([0-9]+))?(\\.([0-9]+))?(-([^+]*))?(\\+.*)?" v;
      num = i: if lib.elemAt m i == null then null else lib.toInt (lib.elemAt m i);
    in
    if m == null then
      throw "cargo backend: can't parse version ${v}"
    else
      {
        major = num 0;
        minor = num 2;
        patch = num 4;
        pre = lib.elemAt m 6;
      };

  cmpNum = a: b: if a < b then -1 else if a > b then 1 else 0;
  # full version vs full version, prerelease below its release
  compare =
    a: b:
    let
      c = lib.findFirst (x: x != 0) 0 [
        (cmpNum a.major b.major)
        (cmpNum a.minor b.minor)
        (cmpNum a.patch b.patch)
      ];
    in
    if c != 0 then
      c
    else if a.pre == b.pre then
      0
    else if a.pre == null then
      1
    else if b.pre == null then
      -1
    else if a.pre < b.pre then
      -1
    else
      1;

  fill = r: {
    major = r.major;
    minor = if r.minor == null then 0 else r.minor;
    patch = if r.patch == null then 0 else r.patch;
    inherit (r) pre;
  };
  # the lowest version above everything the partial version `r` covers when
  # its first `level` fields are fixed
  bump =
    level: r:
    if level == 1 then
      { major = r.major + 1; minor = 0; patch = 0; pre = null; }
    else if level == 2 then
      { major = r.major; minor = r.minor + 1; patch = 0; pre = null; }
    else
      { major = r.major; minor = r.minor; patch = r.patch + 1; pre = null; };

  # caret: leftmost non-zero field (among those given) stays fixed
  caretLevel =
    r:
    if r.major != 0 || r.minor == null then
      1
    else if r.minor != 0 || r.patch == null then
      2
    else
      3;
  givenLevel =
    r:
    if r.minor == null then
      1
    else if r.patch == null then
      2
    else
      3;

  matchesOne =
    v: comp:
    let
      m = builtins.match "[[:space:]]*(\\^|~|=|>=|<=|>|<)?[[:space:]]*([0-9][^[:space:]]*|\\*)[[:space:]]*" comp;
      op = if lib.elemAt m 0 == null then "^" else lib.elemAt m 0;
      raw = lib.replaceStrings [ ".*" ".x" ".X" ] [ "" "" "" ] (lib.elemAt m 1);
      r = parseVersion raw;
      lo = fill r;
      inRange = hi: compare v lo >= 0 && compare v hi < 0;
    in
    if m == null then
      throw "cargo backend: can't parse version requirement ${comp}"
    else if raw == "*" then
      v.pre == null
    else if op == "^" then
      inRange (bump (caretLevel r) r)
    else if op == "~" then
      inRange (bump (if r.minor == null then 1 else 2) r)
    else if op == "=" then
      inRange (bump (givenLevel r) r)
    else if op == ">=" then
      compare v lo >= 0
    else if op == ">" then
      compare v (if givenLevel r == 3 then lo else bump (givenLevel r) r) > 0
      || (givenLevel r < 3 && compare v (bump (givenLevel r) r) == 0)
    else if op == "<" then
      compare v lo < 0
    else
      compare v (bump (givenLevel r) r) < 0;
in
{
  # does version string `v` satisfy requirement string `req`?
  matches =
    req: v:
    let
      pv = parseVersion v;
    in
    lib.all (matchesOne pv) (lib.splitString "," req);
}
