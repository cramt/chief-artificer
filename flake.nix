{
  description = "chief-artificer: lockfile-to-Nix builders, one backend per ecosystem";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    flake-utils.url = "github:numtide/flake-utils";
    # the pipelined buildRustCrate (nix/pipeline) the cargo backend builds with
    triskaidekaphile.url = "github:cramt/triskaidekaphile";
    triskaidekaphile.inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs = { self, nixpkgs, flake-utils, triskaidekaphile }: let
    backends = import ./backends;

    # each backend takes `pkgs` and whichever of the other inputs it names
    callBackend = file: pkgs: let f = import file; in
      f (builtins.intersectAttrs (builtins.functionArgs f) { inherit pkgs triskaidekaphile; });
    mkLib = pkgs: builtins.mapAttrs (_: dir: callBackend dir pkgs) backends;
  in
    flake-utils.lib.eachDefaultSystem (system: let
      pkgs = nixpkgs.legacyPackages.${system};
      lib = mkLib pkgs;
      reactNativeHello = import ./examples/react-native-hello { inherit pkgs; artificer = lib; };
    in {
      inherit lib;

      # Full builds of the examples. Not checks: the RN one compiles native
      # code for two ABIs, too slow for every `nix flake check`.
      packages = nixpkgs.lib.optionalAttrs (system == "x86_64-linux") {
        example-react-native-hello = reactNativeHello;
      };
      apps = nixpkgs.lib.optionalAttrs (system == "x86_64-linux") {
        # Run from the repo root after changing the app's native deps.
        example-react-native-hello-lock = {
          type = "app";
          program = "${pkgs.writeShellScript "example-react-native-hello-lock" ''
            exec ${reactNativeHello.lock}/bin/react-native-hello-lock \
              examples/react-native-hello/android/gradle/verification-metadata.xml "$@"
          ''}";
        };
      };

      checks = builtins.foldl' (acc: name:
        acc // nixpkgs.lib.mapAttrs' (check: drv: {
          name = "${name}-${check}";
          value = drv;
        }) (callBackend (backends.${name} + "/checks.nix") pkgs)
      ) {} (builtins.attrNames backends);
    }) // {
      overlays.default = final: prev: {
        chief-artificer = mkLib final;
      };
    };
}
