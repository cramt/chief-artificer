# A path package's source: its directory, minus build output and minus
# every other path package nested inside it, so editing one member never
# changes another's source (and so never rebuilds it).
{ lib }:
{
  name,
  dir,
  # directories of all path packages
  others,
}:
let
  dirStr = toString dir;
  nested = builtins.filter (o: o != dirStr && lib.hasPrefix (dirStr + "/") o) (map toString others);
in
lib.cleanSourceWith {
  name = "${name}-src";
  src = dir;
  filter =
    path: type:
    let
      base = baseNameOf path;
    in
    !(builtins.elem path nested)
    && !(type == "directory" && (base == "target" || base == ".git"))
    && !(type == "symlink" && lib.hasPrefix "result" base);
}
