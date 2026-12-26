# triskaidekaphile (308 crates in Cargo.lock: tonic, prost, ring, a build.rs
# running protoc), pinned at one commit, built five ways:
#
#   cargo         buildRustPackage: one derivation, cargo inside it
#   crate2nix     crate2nix's Cargo.nix + nixpkgs' buildRustCrate (what
#                 triskaidekaphile's own bench calls buildRustCrate)
#   plain         this backend, nixpkgs' buildRustCrate
#   shim          this backend, the pipelined fork's shim
#   shim-splitall the shim with every library split into rmeta + rlib, even
#                 ones whose rmeta nothing reads (the fork before `pipelined
#                 = false`)
#
# `salt` goes into every derivation the variant builds, so a run is cold for
# the builds and warm for fetches and toolchain. `edit` builds editedTree, with a
# comment appended to src/main.rs: the rebuild after touching the member's own code.
{
  variant,
  salt,
  edit ? false,
  # this repo's commit to bench (run.sh passes HEAD), so every build in a run
  # evaluates the same code however the checkout changes meanwhile
  chiefRev,
  # the edited tree, a plain directory as a checkout is (run.sh copies
  # `source` and edits it). A tree a derivation wrote carries its builder's
  # references through cleanSourceWith, so every source filtered from it,
  # the root library's too, got a new store path and rebuilt
  editedTree ? null,
}:
let
  chief = builtins.getFlake "git+file://${toString ../../..}?rev=${chiefRev}";
  pkgs = chief.inputs.nixpkgs.legacyPackages.x86_64-linux;
  inherit (pkgs) lib;

  rev = "27d78d88adf2f98cfd0396fe4820865845e6a5c7";
  pinned = builtins.fetchGit {
    url = "https://github.com/cramt/triskaidekaphile";
    inherit rev;
  };
  tree =
    if !edit then
      pinned
    else if editedTree == null then
      throw "edit needs editedTree"
    else
      editedTree;

  # the fork as of `rev`: no `pipelined = false`
  forkBefore = builtins.getFlake "github:cramt/triskaidekaphile/${rev}";

  # VARIANT-fork: VARIANT with BENCH_FORK, another triskaidekaphile flake,
  # as the fork, to bench a change to it against the locked one in one run
  fork = lib.hasSuffix "-fork" variant;
  ours =
    {
      pipeline,
      triskaidekaphile ?
        let
          f = builtins.getEnv "BENCH_FORK";
        in
        if !fork then
          chief.inputs.triskaidekaphile
        else if f == "" then
          throw "a -fork variant needs BENCH_FORK, a flake reference"
        else
          builtins.getFlake f,
    }:
    ((import "${chief}/backends/cargo" { inherit pkgs triskaidekaphile; }).mkWorkspace {
      workspace = tree;
      inherit pipeline salt;
      crateOverrides.triskaidekaphile = _: { nativeBuildInputs = [ pkgs.buildPackages.protobuf ]; };
    }).packages.triskaidekaphile;

  variants = {
    # not a variant: the tree run.sh copies to edit
    source = "${pinned}";
    cargo =
      (pkgs.rustPlatform.buildRustPackage {
        pname = "triskaidekaphile";
        version = "0.0.0";
        src = tree;
        cargoLock.lockFile = pinned + "/Cargo.lock";
        nativeBuildInputs = [ pkgs.protobuf pkgs.pkg-config ];
        buildInputs = [ pkgs.zstd ];
        # the others don't run tests either
        doCheck = false;
      }).overrideAttrs
        { CHIEF_ARTIFICER_SALT = salt; };
    crate2nix = import (tree + "/nix/crates") {
      inherit pkgs salt;
      variant = "buildRustCrate";
    };
    plain = ours { pipeline = null; };
    shim = ours { pipeline = { backend = "shim"; }; };
    # one derivation per crate that publishes its rmeta mid-build: needs a
    # daemon with the pipelined-outputs patch, and `nix`, that patched Nix for
    # the builders' closure (a store path, BENCH_NATIVE_NIX). Only a scheduler
    # that reads the publish (triskaidekaphile: RUNNER=tk) starts dependents
    # early; `nix build` waits for each whole derivation.
    native = ours {
      pipeline = {
        backend = "native";
        nix =
          let
            p = builtins.getEnv "BENCH_NATIVE_NIX";
          in
          if p == "" then throw "the native variant needs BENCH_NATIVE_NIX, a patched Nix's store path" else builtins.storePath p;
      };
    };
    shim-splitall = ours {
      pipeline = { backend = "shim"; };
      triskaidekaphile = forkBefore;
    };
  };
in
variants.${lib.removeSuffix "-fork" variant} or (throw "variant is one of ${lib.concatStringsSep ", " (builtins.attrNames variants)}")
