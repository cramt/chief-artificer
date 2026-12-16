{lib}: lockfile: workspaceYaml: extra: let
  # workspaceYaml is the second positional arg; pass null when calling
  # without a pnpm-workspace.yaml (pre-pnpm-11 or workspaces with no
  # patches). pnpm 11 moved `patchedDependencies` paths there; the lockfile
  # only carries the hash.
  #
  # `extra` carries the rest of what pnpm itself would look at during a
  # frozen install: importer manifests, the target platform, options. See
  # wasm/src/lib.rs for the accepted attributes.
  #
  # pnpm's own Rust crates, compiled from wasm/ to ./p2n.wasm, do the work at
  # eval time through Determinate Nix's `builtins.wasm` (experimental feature
  # `wasm-builtin`). The module is committed because building it in a
  # derivation would mean IFD; the `p2n-wasm-up-to-date` flake check keeps it
  # in sync with the source.
  readOrNull = path:
    if path == null
    then null
    else builtins.readFile path;
in
  if !(builtins ? wasm)
  then
    throw ''
      pnpm2nix (wasm branch) runs pnpm's lockfile logic through builtins.wasm,
      which needs Determinate Nix with the `wasm-builtin` experimental feature:
        nix.settings.experimental-features = [ "wasm-builtin" ];
      The main branch parses the lockfile without it.''
  else
    builtins.wasm {
      path = ./p2n.wasm;
      function = "plan";
    } ({
        # Nix does the reading; the module only ever sees text.
        lockfile = builtins.readFile lockfile;
        workspaceYaml = readOrNull workspaceYaml;
      }
      // extra)
