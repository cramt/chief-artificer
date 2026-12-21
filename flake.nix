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
    in {
      lib = mkLib pkgs;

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
