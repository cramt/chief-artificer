# Cargo.lock (v3/v4) -> packages keyed by id, each with its locked
# dependencies still as references. Nothing here reads a manifest.
{ lib }:
lockfilePath:
let
  lock = builtins.fromTOML (builtins.readFile lockfilePath);
  version = lock.version or 2;

  # v1 keeps checksums in [metadata]; nothing current writes it
  checkedVersion =
    if version < 2 || lock ? metadata then
      throw "cargo backend: ${toString lockfilePath} is Cargo.lock v1; run `cargo update -w` with a current cargo to rewrite it"
    else
      version;

  idOf = p: "${p.name} ${p.version} ${p.source or "path"}";

  # registry+URL, sparse+URL, git+URL?query#rev, or none (a path package)
  parseSource =
    s:
    if s == null then
      { type = "path"; }
    else if lib.hasPrefix "registry+" s then
      { type = "registry"; url = lib.removePrefix "registry+" s; }
    else if lib.hasPrefix "sparse+" s then
      { type = "registry"; url = lib.removePrefix "sparse+" s; }
    else if lib.hasPrefix "git+" s then
      let
        m = builtins.match "git\\+([^?#]*)(\\?([^#]*))?#(.*)" s;
        query = lib.elemAt m 2;
        params = lib.listToAttrs (
          map (
            kv:
            let
              p = lib.splitString "=" kv;
            in
            lib.nameValuePair (lib.head p) (lib.concatStringsSep "=" (lib.tail p))
          ) (if query == null then [ ] else lib.splitString "&" query)
        );
      in
      if m == null then
        throw "cargo backend: can't parse git source ${s}"
      else
        {
          type = "git";
          url = lib.elemAt m 0;
          rev = lib.elemAt m 3;
          inherit params;
        }
    else
      throw "cargo backend: unknown source kind ${s}";

  packages = lib.listToAttrs (
    map (p: {
      name = idOf p;
      value = {
        id = idOf p;
        inherit (p) name version;
        sourceString = p.source or null;
        source = parseSource (p.source or null);
        checksum = p.checksum or null;
        depRefs = p.dependencies or [ ];
      };
    }) (lock.package or [ ])
  );

  byName = lib.groupBy (p: p.name) (builtins.attrValues packages);

  # "name", "name version" or "name version (source)" -> id; the lockfile
  # only spells out as much as it needs to be unambiguous
  resolveRef =
    ref:
    let
      m = builtins.match "([^ ]+)( ([^ ]+))?( \\((.*)\\))?" ref;
      name = lib.elemAt m 0;
      ver = lib.elemAt m 2;
      src = lib.elemAt m 4;
      candidates = builtins.filter (
        p: (ver == null || p.version == ver) && (src == null || p.sourceString == src)
      ) (byName.${name} or [ ]);
    in
    if lib.length candidates == 1 then
      (lib.head candidates).id
    else
      throw "cargo backend: lockfile reference \"${ref}\" matches ${toString (lib.length candidates)} packages";
in
assert checkedVersion >= 2;
{
  packages = lib.mapAttrs (_: p: p // { deps = map resolveRef p.depRefs; }) packages;
  inherit idOf;
}
