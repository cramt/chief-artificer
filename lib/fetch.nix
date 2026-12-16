{
  lib,
  fetchurl,
}: parsed: let
  # pnpm's resolution decides how each package is pinned (lib/lockfile.nix):
  # a tarball by its integrity, or a git dependency by its commit.
  fetchOne = _: spec:
    if spec.fetch.type == "tarball"
    then
      fetchurl {
        # A git-hosted package's version is its archive URL.
        name = lib.strings.sanitizeDerivationName "${baseNameOf spec.name}-${spec.version}.tgz";
        inherit (spec.fetch) url;
        hash = spec.fetch.integrity;
      }
    else let
      # The commit pins the content, so this is pure even though it runs at
      # eval time. allRefs: the commit need not be on the default branch.
      repo = builtins.fetchGit {
        inherit (spec.fetch) url rev;
        allRefs = true;
      };
    in
      if spec.fetch.path == null
      then repo
      else "${repo}/${spec.fetch.path}";
in
  lib.mapAttrs fetchOne parsed.packages
