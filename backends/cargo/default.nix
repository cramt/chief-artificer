{
  pkgs,
  # the triskaidekaphile flake, for its pipelined buildRustCrate
  # (nix/pipeline); without it only `pipeline = null` works
  triskaidekaphile ? null,
}:
let
  inherit (pkgs) lib;
  cfg = import ./cfg.nix { inherit lib; };

  mkWorkspace =
    {
      # the directory with Cargo.lock and the root Cargo.toml
      workspace,
      # member name -> features to turn on (default: its default features)
      features ? { },
      # member name -> false to build it without its default features
      defaultFeatures ? { },
      profile ? "release",
      # How each crate is built. Pipelining needs one Nix for the whole
      # package set and changes every .drv hash, so it is chosen here, never
      # detected (evaluation can't see which daemon will build):
      #   { backend = "shim"; }                      works on any Nix: a
      #     library's rmeta and rlib are separate derivations, dependents
      #     start on the rmeta (analysis runs twice per crate)
      #   { backend = "native"; nix = patchedNix; }  one derivation per crate
      #     that publishes its rmeta mid-build; needs a daemon with
      #     builder-rpc-v0 and input-addressed submit-output
      #   null                                       nixpkgs' buildRustCrate
      pipeline ? { backend = "shim"; },
      # crate name -> (attrs -> attrs), on top of nixpkgs' defaultCrateOverrides
      crateOverrides ? { },
      # registry index URL -> download template, for registries besides crates.io
      registries ? { },
      # goes into every crate's derivation, so none is in any cache: for
      # timing a from-scratch build
      salt ? null,
    }:
    let
      pkgs' =
        if pipeline == null then
          pkgs
        else if triskaidekaphile == null then
          throw "cargo backend: pipeline = ${builtins.toJSON pipeline} needs the triskaidekaphile flake; pass `pipeline = null` for plain buildRustCrate"
        else
          pkgs.extend (triskaidekaphile.lib.pipelineOverlay pipeline);
      builderOf = p: if pipeline == null then p.buildRustCrate else p.pipeline.buildRustCrate;
      buildRustCrateForPkgs =
        p: crate:
        ((builderOf p).override { defaultCrateOverrides = p.defaultCrateOverrides // crateOverrides; }) (
          crate // lib.optionalAttrs (salt != null) { CHIEF_ARTIFICER_SALT = salt; }
        );

      locked = import ./lockfile.nix { inherit lib; } (workspace + "/Cargo.lock");
      fetcher = pkgs.callPackage ./fetch.nix { } { inherit registries; };
      manifests = pkgs.callPackage ./manifests.nix { } { inherit workspace locked fetcher; };
      graph = import ./graph.nix { inherit lib; } { inherit locked manifests; };

      rootManifest = manifests.rootManifest;
      resolver =
        toString (
          (rootManifest.workspace or { }).resolver or rootManifest.package.resolver or (
            if lib.versionAtLeast (rootManifest.package.edition or "2015") "2021" then "2" else "1"
          )
        );

      builds = import ./build.nix { inherit lib; } {
        pkgs = pkgs';
        inherit graph manifests resolver buildRustCrateForPkgs;
        pipelining = pipeline != null;
        profile = import ./profile.nix { inherit lib; } {
          inherit rootManifest;
          name = profile;
          # the pipelined builders hash the compile options into -C metadata
          buildOverride = pipeline != null;
        };
        isActive = cfg.isActive;
      };

      members = lib.listToAttrs (
        map (
          id:
          let
            p = graph.${id};
          in
          lib.nameValuePair p.name (
            builds.forRoot {
              inherit id;
              features =
                (features.${p.name} or [ ]) ++ lib.optional (defaultFeatures.${p.name} or true) "default";
            }
          )
        ) manifests.memberIds
      );
      vendor = pkgs.callPackage ./vendor.nix { } { inherit locked manifests; };

      # Runs cargo itself, offline against `vendor`, for each member's
      # --unit-graph and fails if any unit, feature or edge differs from ours
      unitGraphCheck = pkgs.runCommand "cargo-unit-graph-check" {
        nativeBuildInputs = [ pkgs.cargo pkgs.rustc pkgs.python3 ];
        # sources too, not just manifests: cargo discovers targets from files
        src = lib.cleanSourceWith {
          src = workspace;
          filter = path: type: !(type == "directory" && baseNameOf path == "target") && lib.cleanSourceFilter path type;
        };
        # -Z unstable-options on a stable cargo
        __CARGO_TEST_CHANNEL_OVERRIDE_DO_NOT_USE_THIS = "nightly";
      } ''
        cp -r $src ws && chmod -R u+w ws && cd ws
        export CARGO_HOME=$PWD/.cargo-home
        mkdir -p $CARGO_HOME && cp ${vendor}/config.toml $CARGO_HOME/config.toml
        ${lib.concatStrings (
          lib.mapAttrsToList (name: m: ''
            echo "== ${name}"
            cargo build ${lib.optionalString (profile != "dev") "--profile=${profile}"} --offline --locked \
              --target ${pkgs.stdenv.hostPlatform.rust.rustcTarget} -p ${name} \
              ${lib.optionalString (!(defaultFeatures.${name} or true)) "--no-default-features"} \
              ${lib.optionalString (features ? ${name}) "--features ${lib.concatStringsSep "," features.${name}}"} \
              --unit-graph -Z unstable-options >cargo-${name}.json
            python3 ${./tests/compare-units.py} cargo-${name}.json ${pkgs.writeText "units-${name}.json" (builtins.toJSON m.unitGraph)}
          '') members
        )}
        touch $out
      '';
    in
    {
      # member name -> the member's crate, with its binaries
      packages = lib.mapAttrs (_: m: m.root) members;
      # member name -> { units; root; unitGraph }, for inspection
      inherit members graph resolver vendor unitGraphCheck;
      # the import-from-derivation; cached for as long as Cargo.lock is unchanged
      registryManifests = manifests.extracted;
    };
in
{
  inherit mkWorkspace;
}
