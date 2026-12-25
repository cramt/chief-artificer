# Every backend is a directory here with two files:
#   default.nix  { pkgs, ... } -> the backend's public API (lib.${system}.<name>)
#   checks.nix   { pkgs, ... } -> attrset of check derivations (checks.${system}.<name>-<check>)
# Both may also name other flake inputs as arguments (flake.nix passes them).
# Adding an ecosystem means adding a directory and one line below.
{
  android = ./android;
  cargo = ./cargo;
  gradle = ./gradle;
  pnpm = ./pnpm;
  react-native = ./react-native;
}
