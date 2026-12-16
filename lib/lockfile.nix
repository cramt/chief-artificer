{
  lib,
  runCommand,
  python3,
}: lockfile: workspaceYaml: let
  # workspaceYaml is the second positional arg; pass null when calling
  # without a pnpm-workspace.yaml (pre-pnpm-11 or workspaces with no
  # patches).
  #
  # pnpm-workspace.yaml is passed in alongside the lockfile because pnpm 11
  # moved `patchedDependencies` paths there (the lockfile only carries the
  # hash). When unavailable the parser falls back to the legacy in-lockfile
  # format.

  # Determinate Nix's `builtins.wasm` (experimental feature `wasm-builtin`)
  # runs pnpm's own lockfile parser, compiled from wasm/ to ./p2n.wasm, at
  # eval time with no IFD. The module is committed because building it in a
  # derivation would bring the IFD back; the `p2n-wasm-up-to-date` flake
  # check keeps it in sync with the source.
  viaWasm = builtins.wasm {
    path = ./p2n.wasm;
    function = "parseLockfile";
  } {
    # Nix does the reading; the module only ever sees text.
    lockfile = builtins.readFile lockfile;
    workspaceYaml =
      if workspaceYaml == null
      then null
      else builtins.readFile workspaceYaml;
  };

  # Every other evaluator: IFD through the Python parser, which mirrors
  # the wasm output for v9 lockfiles (scripts/compare-wasm-parser.sh).
  pythonWithYaml = python3.withPackages (ps: [ps.pyyaml]);
  workspaceArg =
    if workspaceYaml == null
    then ""
    else " ${workspaceYaml}";
  parsedJson = runCommand "pnpm-lockfile.json" {
    nativeBuildInputs = [pythonWithYaml];
  } ''
    python3 ${./parser.py} ${lockfile}${workspaceArg} > $out
  '';
  viaIfd = builtins.fromJSON (builtins.readFile parsedJson);
in
  if builtins ? wasm
  then viaWasm
  else viaIfd
