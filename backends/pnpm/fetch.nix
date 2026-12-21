{
  lib,
  fetchurl,
}: parsed: workspaceSrc: let
  # `file:` deps are tarballs inside the workspace (pnpm records the path
  # relative to the lockfile's dir, plus its integrity). Read from the
  # workspace source, which is already a store path, through the same
  # fixed-output fetch: the integrity check still applies, and the result is
  # cached by hash like any registry tarball.
  urlFor = spec:
    if lib.hasPrefix "file:" spec.url
    then "file://${workspaceSrc}/${lib.removePrefix "file:" spec.url}"
    else spec.url;

  fetchOne = _: spec: fetchurl {
    # sanitize: git/URL deps carry their tarball URL in the version slot.
    name = lib.strings.sanitizeDerivationName "${baseNameOf spec.name}-${spec.version}.tgz";
    url = urlFor spec;
    hash = spec.integrity;
  };
in
  # Injected directories come from the workspace itself; extract copies them.
  lib.mapAttrs fetchOne (lib.filterAttrs (_: spec: !(spec ? directory)) parsed.packages)
