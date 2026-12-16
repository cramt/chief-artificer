{
  description = "pnpm2nix-cramt — pure-Nix pnpm-lock.yaml v9 to per-package node_modules";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    flake-utils.url = "github:numtide/flake-utils";
    rust-overlay = {
      url = "github:oxalica/rust-overlay";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { self, nixpkgs, flake-utils, rust-overlay }:
    flake-utils.lib.eachDefaultSystem (system: let
      pkgs = nixpkgs.legacyPackages.${system};
      lib = import ./lib { inherit pkgs; };

      # pnpm's crates track its rust-toolchain.toml; nixpkgs' rustc lags it.
      rust = (rust-overlay.lib.mkRustBin {} pkgs).stable."1.100.1".minimal.override {
        targets = [ "wasm32-unknown-unknown" ];
      };
      rustPlatform = pkgs.makeRustPlatform { cargo = rust; rustc = rust; };

      p2n-wasm = rustPlatform.buildRustPackage {
        pname = "p2n-wasm";
        version = "0.1.0";
        src = ./wasm;
        cargoLock = {
          lockFile = ./wasm/Cargo.lock;
          # Git deps (the pnpm fork, nix-wasm-rust) are pinned by rev in Cargo.lock.
          allowBuiltinFetchGit = true;
        };
        nativeBuildInputs = [ pkgs.llvmPackages.clang-unwrapped pkgs.llvmPackages.bintools-unwrapped pkgs.binaryen ];
        # tree-sitter-yaml's C grammar has no libc on wasm32-unknown-unknown;
        # tree-sitter-language ships the headers for exactly that case.
        # buildRustPackage's hook passes `--target <host>`, which would
        # override wasm/.cargo/config.toml and build a native library.
        buildPhase = ''
          runHook preBuild
          export CC_wasm32_unknown_unknown=clang AR_wasm32_unknown_unknown=llvm-ar
          export CFLAGS_wasm32_unknown_unknown="-I$(echo "$NIX_BUILD_TOP"/cargo-vendor-dir/tree-sitter-language-*/wasm/include)"
          cargo build --release --offline --target wasm32-unknown-unknown
          runHook postBuild
        '';
        doCheck = false;
        auditable = false;
        installPhase = ''
          mkdir -p $out
          wasm-opt -Oz --enable-bulk-memory --enable-nontrapping-float-to-int \
            -o $out/p2n.wasm target/wasm32-unknown-unknown/release/p2n_wasm.wasm
        '';
      };
      # tests/wasm/<case>/: a lockfile (+ optional pnpm-workspace.yaml and
      # extra.nix) and the plan pnpm2nix must produce for it. The plan is
      # computed at eval time by builtins.wasm, so the comparison happens
      # while the check is evaluated; the derivation only reports it.
      goldenChecks = let
        dir = ./tests/wasm;
        cases = builtins.attrNames (pkgs.lib.filterAttrs (_: t: t == "directory") (builtins.readDir dir));
        check = name: let
          case = dir + "/${name}";
          opt = f: if builtins.pathExists (case + "/${f}") then case + "/${f}" else null;
          extra = if opt "extra.nix" == null then {} else import (case + "/extra.nix");
          actual = builtins.toFile "actual.json" (builtins.toJSON (lib.lockfile (case + "/pnpm-lock.yaml") (opt "pnpm-workspace.yaml") extra));
        in pkgs.runCommand "golden-${name}" { nativeBuildInputs = [ pkgs.jq ]; } ''
          if ! diff -u <(jq -S . ${case + "/expected.json"}) <(jq -S . ${actual}); then
            echo "tests/wasm/${name}: plan differs from expected.json"
            echo "accept with: jq -S . ${actual} > tests/wasm/${name}/expected.json"
            exit 1
          fi
          touch $out
        '';
      in pkgs.lib.genAttrs (map (n: "golden-${n}") cases) (n: check (pkgs.lib.removePrefix "golden-" n));
    in {
      lib = lib;

      checks = {
        split-irreversible-deletes = pkgs.runCommand "split-irreversible-deletes" {} ''
          bash ${./tests/split-irreversible-deletes/run.sh} \
            ${./lib/split-irreversible-deletes.awk} ${./tests/split-irreversible-deletes}
          touch $out
        '';
      } // goldenChecks // {
        # lib/p2n.wasm is committed (building it at eval time would be IFD),
        # so it must stay byte-identical to a fresh build of wasm/.
        p2n-wasm-up-to-date = pkgs.runCommand "p2n-wasm-up-to-date" {} ''
          cmp ${p2n-wasm}/p2n.wasm ${./lib/p2n.wasm} || {
            echo "lib/p2n.wasm is stale: nix build .#p2n-wasm && cp result/p2n.wasm lib/"
            exit 1
          }
          touch $out
        '';
      };

      packages = {
        inherit p2n-wasm;
      };

      devShells.default = pkgs.mkShell {
        packages = [ rust pkgs.llvmPackages.clang-unwrapped pkgs.llvmPackages.bintools-unwrapped pkgs.binaryen pkgs.jq ];
      };
    }) // {
      # Overlay form for downstream flakes that prefer the nixpkgs convention.
      overlays.default = final: prev: {
        pnpm2nix-cramt = import ./lib { pkgs = final; };
      };
    };
}
