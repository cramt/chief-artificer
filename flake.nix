{
  description = "chief-artificer: lockfile-to-Nix builders, one backend per ecosystem";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs = { self, nixpkgs, flake-utils }: let
    backends = import ./backends;

    mkLib = pkgs: builtins.mapAttrs (_: dir: import dir { inherit pkgs; }) backends;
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
        example-react-native-hello = reactNativeHello.apk;
      };
      apps = nixpkgs.lib.optionalAttrs (system == "x86_64-linux") {
        # Run from examples/react-native-hello/android after changing deps.
        example-react-native-hello-lock = {
          type = "app";
          program = "${reactNativeHello.gradleEnv.lock}/bin/gradle-lock";
        };
      };

      checks = builtins.foldl' (acc: name:
        acc // nixpkgs.lib.mapAttrs' (check: drv: {
          name = "${name}-${check}";
          value = drv;
        }) (import (backends.${name} + "/checks.nix") { inherit pkgs; })
      ) {} (builtins.attrNames backends);
    }) // {
      overlays.default = final: prev: {
        chief-artificer = mkLib final;
      };
    };
}
