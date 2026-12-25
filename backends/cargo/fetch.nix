# One fetch per locked package, keyed only by what Cargo.lock records:
# registry crates by their checksum (a fixed-output fetchurl), git packages
# by their locked rev (builtins.fetchGit, at eval time, so their manifests
# can be read without building anything).
{ lib, fetchurl }:
{
  # registry index URL -> download URL template, cargo's `dl` from the
  # registry's config.json ({crate} and {version} are substituted)
  registries ? { },
}:
let
  cratesIo = "https://static.crates.io/crates/{crate}/{crate}-{version}.crate";
  dlTemplates = {
    "https://github.com/rust-lang/crates.io-index" = cratesIo;
    "https://index.crates.io/" = cratesIo;
  }
  // registries;

  fillTemplate =
    tpl: p:
    let
      lower = lib.toLower p.name;
      prefix =
        if lib.stringLength lower <= 2 then
          toString (lib.stringLength lower)
        else if lib.stringLength lower == 3 then
          "3/${lib.substring 0 1 lower}"
        else
          "${lib.substring 0 2 lower}/${lib.substring 2 2 lower}";
      t =
        if lib.any (k: lib.hasInfix k tpl) [ "{crate}" "{version}" "{prefix}" "{lowerprefix}" "{sha256-checksum}" ] then
          tpl
        else
          "${tpl}/{crate}/{version}/download";
    in
    lib.replaceStrings
      [ "{crate}" "{version}" "{prefix}" "{lowerprefix}" "{sha256-checksum}" ]
      [ p.name p.version prefix prefix p.checksum ]
      t;
in
{
  # The .crate tarball of a registry package
  registryCrate =
    p:
    let
      tpl =
        dlTemplates.${p.source.url}
          or (throw "cargo backend: ${p.name} ${p.version} comes from registry ${p.source.url}; pass its download template in `registries`");
    in
    if p.checksum == null then
      throw "cargo backend: ${p.name} ${p.version} has no checksum in Cargo.lock, so it can't be fetched reproducibly"
    else
      fetchurl {
        # buildRustCrate unpacks by extension
        name = "${p.name}-${p.version}.tar.gz";
        url = fillTemplate tpl p;
        sha256 = p.checksum;
      };

  # The checkout of a git package's repository (the package is somewhere in it)
  gitCheckout =
    p:
    builtins.fetchGit {
      inherit (p.source) url rev;
      allRefs = true;
      # cargo checks out submodules of git dependencies
      submodules = true;
    };
}
