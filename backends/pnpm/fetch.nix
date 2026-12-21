{
  lib,
  fetchurl,
}: parsed: let
  fetchOne = _: spec: fetchurl {
    # sanitize: git/URL deps carry their tarball URL in the version slot.
    name = lib.strings.sanitizeDerivationName "${baseNameOf spec.name}-${spec.version}.tgz";
    url = spec.url;
    hash = spec.integrity;
  };
in
  lib.mapAttrs fetchOne parsed.packages
