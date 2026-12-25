{ pkgs, triskaidekaphile }:
let
  inherit (pkgs) lib;
  backend = import ./. { inherit pkgs triskaidekaphile; };
  cfg = import ./cfg.nix { inherit lib; };
  semver = import ./semver.nix { inherit lib; };

  # tests/workspace: a proc-macro on the host, a build script, a renamed
  # dependency, a weak `serde?/std`, [target] tables for both unix and
  # windows, and memchr as a normal and a build dependency with different
  # features (so two units of it under resolver 2), and unicode-ident built
  # for the host and the target with the same features but other profiles
  workspace = pipeline: backend.mkWorkspace {
    workspace = ./tests/workspace;
    inherit pipeline;
  };
  expected = ''{"to":"nix"} 3 3 true true true'';
  runs = name: app: pkgs.runCommand name { } ''
    out_=$(${app}/bin/app)
    [ "$out_" = ${lib.escapeShellArg expected} ] || { echo "got: $out_"; exit 1; }
    touch $out
  '';

  linux = pkgs.lib.systems.elaborate "x86_64-linux";
  windows = pkgs.lib.systems.elaborate "x86_64-w64-mingw32";
  cases = {
    "cfg(unix) on linux" = cfg.isActive linux "cfg(unix)";
    "cfg(windows) not on linux" = !(cfg.isActive linux "cfg(windows)");
    "cfg(windows) on windows" = cfg.isActive windows "cfg(windows)";
    "nested any/all/not" = cfg.isActive linux ''cfg(all(any(target_os = "linux", target_os = "macos"), not(target_env = "msvc")))'';
    "multi-valued key" = cfg.isActive linux ''cfg(target_has_atomic = "64")'';
    "triple spec" = cfg.isActive linux "x86_64-unknown-linux-gnu" && !(cfg.isActive linux "aarch64-unknown-linux-gnu");
    "caret" = semver.matches "0.2" "0.2.17" && !(semver.matches "0.2" "0.3.0");
    "caret 0.0.x" = !(semver.matches "0.0.3" "0.0.4");
    "tilde" = semver.matches "~1.2" "1.2.9" && !(semver.matches "~1.2" "1.3.0");
    "range" = semver.matches ">=1.0, <2" "1.5.0" && !(semver.matches ">=1.0, <2" "2.0.0");
    "exact partial" = semver.matches "=1.2" "1.2.7";
  };
  failed = builtins.attrNames (lib.filterAttrs (_: ok: !ok) cases);
in
{
  # our units, features and edges are cargo's own, per member
  workspace-unit-graph = (workspace null).unitGraphCheck;
  workspace-shim = runs "workspace-shim" (workspace { backend = "shim"; }).packages.app;
  workspace-plain = runs "workspace-plain" (workspace null).packages.app;
  cfg-semver = pkgs.runCommand "cfg-semver" { } (
    if failed == [ ] then "touch $out" else "echo 'failed: ${lib.concatStringsSep ", " failed}'; exit 1"
  );
}
