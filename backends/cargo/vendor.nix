# A `cargo vendor` directory from the same fetches the build uses, and the
# cargo config that points every locked source at it. For running cargo
# itself offline against exactly what Cargo.lock pins (the unit-graph check
# does).
{
  lib,
  runCommand,
  writeText,
}:
{
  locked,
  manifests,
}:
let
  pkgs = builtins.attrValues locked.packages;
  registry = builtins.filter (p: p.source.type == "registry") pkgs;
  git = builtins.filter (p: p.source.type == "git") pkgs;

  gitSources = lib.unique (map (p: p.sourceString) git);
  gitConfig = lib.concatMapStrings (
    s:
    let
      p = lib.findFirst (p: p.sourceString == s) null git;
      ref = lib.concatStrings (lib.mapAttrsToList (k: v: "${k} = \"${v}\"\n") p.source.params);
    in
    ''
      [source."${lib.head (lib.splitString "#" s)}"]
      git = "${p.source.url}"
      ${ref}replace-with = "vendored-sources"
    ''
  ) gitSources;

  registryUrls = lib.unique (map (p: p.source.url) registry);
  registryConfig = lib.concatMapStrings (
    u:
    if u == "https://github.com/rust-lang/crates.io-index" then
      ''
        [source.crates-io]
        replace-with = "vendored-sources"
      ''
    else
      ''
        [source."${u}"]
        registry = "${u}"
        replace-with = "vendored-sources"
      ''
  ) registryUrls;

  config = writeText "cargo-vendor-config.toml" ''
    ${registryConfig}
    ${gitConfig}
    [source.vendored-sources]
    directory = "@vendor@"
  '';
in
runCommand "cargo-vendor" { } ''
  mkdir -p $out/vendor
  ${lib.concatMapStrings (p: ''
    tar -xzf ${manifests.info.${p.id}.crate} -C $out/vendor
    echo '{"files":{},"package":"${p.checksum}"}' >$out/vendor/${p.name}-${p.version}/.cargo-checksum.json
  '') registry}
  ${lib.concatMapStrings (
    p:
    let
      i = manifests.info.${p.id};
    in
    ''
      cp -r ${i.checkout}/${i.subdir} $out/vendor/${p.name}-${p.version}
      chmod -R u+w $out/vendor/${p.name}-${p.version}
      echo '{"files":{},"package":null}' >$out/vendor/${p.name}-${p.version}/.cargo-checksum.json
    ''
  ) git}
  substitute ${config} $out/config.toml --replace-fail @vendor@ $out/vendor
''
