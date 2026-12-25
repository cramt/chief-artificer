# Cargo profiles -> buildRustCrate arguments. buildRustCrate on its own
# compiles everything at opt-level 3 with one codegen unit; cargo's release
# profile uses 16, and compiles build scripts, proc-macros and their
# dependencies at opt-level 0 with 256, which is most of where a
# from-scratch build's time goes. So the profile decides, as it does for cargo.
{ lib }:
{
  rootManifest,
  name,
  # Whether host units get build-override. Only for builders whose -C
  # metadata covers the compile options: with nixpkgs' buildRustCrate, a crate
  # built for a proc-macro at opt-level 0 and for the target at 3 would get
  # one file name, and the two would shadow each other in target/deps.
  buildOverride ? true,
}:
let
  profiles = rootManifest.profile or { };

  builtin = {
    dev = {
      opt-level = 0;
      debug = true;
      debug-assertions = true;
      overflow-checks = true;
      codegen-units = 256;
      lto = false;
      panic = "unwind";
    };
    release = {
      opt-level = 3;
      debug = false;
      debug-assertions = false;
      overflow-checks = false;
      codegen-units = 16;
      lto = false;
      panic = "unwind";
    };
  };
  builtin.test = builtin.dev;
  builtin.bench = builtin.release;

  buildOverrideDefaults = {
    opt-level = 0;
    codegen-units = 256;
    debug = false;
  };

  # a profile and everything it inherits, the profile's own table last
  chain =
    n:
    let
      t = profiles.${n} or { };
      parent = t.inherits or (if builtin ? ${n} then null else throw "cargo backend: profile ${n} needs `inherits`");
    in
    (if parent == null then [ (builtin.${n} or builtin.dev) ] else chain parent) ++ [ t ];

  isRelease =
    n:
    let
      parent = (profiles.${n} or { }).inherits or null;
    in
    if n == "dev" || n == "test" then false else if parent == null then true else isRelease parent;

  merged = tables: lib.foldl' (a: b: a // b) { } tables;
  base = merged (chain name);

  debugLevel =
    d:
    if d == true || d == 2 || d == "full" then
      "2"
    else if d == false || d == 0 || d == "none" then
      "0"
    else if d == 1 || d == "limited" then
      "1"
    else
      d;
  onOff = b: if b then "on" else "off";
in
{
  release = isRelease name;

  # host: a build script, proc-macro or one of their dependencies
  # root: a workspace member being built for its binaries (where LTO applies)
  forUnit =
    {
      pkgName,
      isMember,
      host,
      procMacro,
      root,
    }:
    let
      packageTables = base.package or { };
      packageOverride = packageTables.${pkgName} or (if isMember then { } else packageTables."*" or { });
      p = merged (
        [ (removeAttrs base [ "package" "build-override" ]) ]
        ++ lib.optionals (host && buildOverride) [
          buildOverrideDefaults
          (base.build-override or { })
        ]
        ++ [ packageOverride ]
      );
      lto = p.lto or false;
    in
    {
      codegenUnits = p.codegen-units;
      extraRustcOpts = [
        "-C opt-level=${toString p.opt-level}"
        "-C debuginfo=${debugLevel p.debug}"
        "-C debug-assertions=${onOff p.debug-assertions}"
        "-C overflow-checks=${onOff p.overflow-checks}"
      ]
      # cargo never builds proc-macros or anything for the host with panic=abort
      ++ lib.optional (p.panic == "abort" && !host && !procMacro) "-C panic=abort"
      ++ (
        if lto == false || lto == "off" then
          # as cargo does: nothing will read the bitcode, so don't write it
          [ "-C embed-bitcode=no" ]
        else
          lib.optional root "-C lto=${if lto == true then "fat" else lto}"
      );
    };
}
