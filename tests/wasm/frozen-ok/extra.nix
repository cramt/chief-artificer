# Every importer's package.json matches what the lockfile was resolved
# from, so the frozen-lockfile check passes.
{
  readManifest = id: let
    file = ./. + "/${id}/package.json";
  in
    if builtins.pathExists file
    then builtins.readFile file
    else null;
}
