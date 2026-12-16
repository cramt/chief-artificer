# The farm layer: per-snapshot "cell" derivations + thin compose layers.
#
# Previous design: one monolithic derivation copying every package into a
# shared `.pnpm/` tree. Any lockfile change rebuilt the whole thing (~GBs of
# writes on non-CoW filesystems). This design splits the farm so a dep change
# only rebuilds the affected snapshot chain:
#
#   cell    — one derivation per snapshot (or per dependency cycle, see below).
#             Layout: $out/<encoded-key>/node_modules/<pkg> with the package
#             files copied from the extract layer, plus dep symlinks.
#   compose — a derivation of nothing but symlinks:
#             .pnpm/<encoded-key> → <cell>/<encoded-key>, plus the hoisted
#             .pnpm/node_modules/ layer. Rebuilds on every lockfile change,
#             but builds in about a second.
#
# Why absolute symlinks between cells work (and relative ones wouldn't):
# Node resolves modules by realpath()ing a file, then walking *up* looking for
# node_modules/. A file in cell A realpaths to
# /nix/store/…-cell-A/<enc>/node_modules/<pkg>/…; the walk-up finds cell A's
# own node_modules/ directory, whose dep symlinks point (absolutely) at other
# cells' store paths. Following one lands in the dep's cell, where the same
# invariant holds recursively. Relative links across cells would instead
# resolve against /nix/store/ and dangle — that constraint is what previously
# forced a monolithic farm.
#
# Cycles: npm allows circular dependencies (browserslist ↔
# update-browserslist-db), and Nix derivations can't reference each other
# cyclically. The parser emits the non-trivial SCCs of the snapshot graph
# (`parsed.cycles`); all members of a cycle share one cell and link to each
# other *relatively* (they're physically co-located, so relative links
# resolve). The SCC condensation is a DAG, so absolute inter-cell references
# always terminate. Real lockfiles have a handful of 2–6 member cycles.
#
# The hoist fallback: pnpm's default hoistPattern ['*'] gives every package
# a last-resort lookup at .pnpm/node_modules/ for deps it uses but never
# declared (nitro-opentelemetry requiring nitropack/kit, TypeScript's
# ancestor-walking @types resolution). In the monolithic farm that worked
# via physical co-location; a cell can't reach its consumer's compose layer
# by walk-up. Instead each cell root carries a *dangling* symlink
#   $out/node_modules → /build/.p2n-hoist
# Node's walk-up from /nix/store/…-cell/<enc>/node_modules/<pkg>/… consults
# the cell root's node_modules/ right after the snapshot's own deps; inside
# an app build sandbox, workspace.nix points /build/.p2n-hoist at that app's
# compose hoist dir. The link contains no store path, so cells stay
# byte-identical across lockfile changes — no rebuild cascade through the
# fallback — and each app resolves hoisted names against its own closure,
# which is pnpm's global-hoist semantics scoped per importer. Outside a
# sandbox the link dangles, which simply means "no hoist", the same as
# running pnpm with hoist disabled.
#
# Caching behavior: bumping a dep rebuilds its fetch + extract + cell, plus
# the cells of its reverse-dependency ancestors (their symlink targets
# changed) and the compose layer. Each cell rebuild copies one package.
# Unaffected cells are cached forever.
#
# Everything arriving here is already planned by pnpm (lib/lockfile.nix):
# snapshots the platform skips are gone, `dirName` is pnpm's own virtual
# store directory name, and each importer carries its closure and its
# hoisted aliases.
{
  lib,
  runCommand,
  runCommandCC,
  callPackage,
  jq,
  nodejs,
  python3,
}:
parsed:
extracted:
let
  inherit (lib) filterAttrs concatStringsSep mapAttrsToList optionalString hasPrefix;
  populateBinForPkg = callPackage ./bin-links.nix {};

  # Dependency build scripts, for snapshots pnpm's build policy allows
  # (`allowBuilds` in pnpm-workspace.yaml, decided in lib/lockfile.nix).
  # Whether the package has any is only known now that it's fetched, the
  # same as for pnpm. Runs what pnpm runs for a dependency: preinstall,
  # install, postinstall, or `node-gyp rebuild` for a binding.gyp without
  # an install script. A failing script fails the cell unless the
  # dependency is optional, where pnpm only warns.
  #
  # Scripts run in the sandbox, so any that downloads (a prebuilt binary,
  # a browser) fails here; deny those in allowBuilds, as pnpm users do for
  # puppeteer.
  buildLines = snap: pkgDir: ''
    chmod -R u+w "${pkgDir}"
    (
      cd "${pkgDir}"
      export HOME="$TMPDIR" INIT_CWD="$PWD" npm_config_nodedir="${nodejs}"
      export npm_package_name='${snap.name}' npm_package_version='${snap.version}'
      export PATH="$PWD/node_modules/.bin:$TMPDIR/p2n-gyp:$PATH"
      mkdir -p "$TMPDIR/p2n-gyp"
      ln -sf "${nodejs}/lib/node_modules/npm/node_modules/node-gyp/bin/node-gyp.js" "$TMPDIR/p2n-gyp/node-gyp"
      script() { ${jq}/bin/jq -r --arg e "$1" '.scripts[$e] // empty' package.json; }
      install_script=$(script install)
      if [ -z "$install_script" ] && [ -z "$(script preinstall)" ] && [ -f binding.gyp ]; then
        install_script="node-gyp rebuild"
      fi
      for event in preinstall install postinstall; do
        if [ "$event" = install ]; then body=$install_script; else body=$(script "$event"); fi
        [ -n "$body" ] || continue
        echo "pnpm2nix: ${snap.name}@${snap.version} $event: $body"
        export npm_lifecycle_event="$event"
        if ! sh -c "$body"; then
          ${if snap.optional
            then ''echo "pnpm2nix: optional ${snap.name} failed its $event script, as pnpm would warn"''
            else ''echo "pnpm2nix: ${snap.name}@${snap.version} failed its $event script" >&2; exit 1''}
        fi
      done
    )
  '';

  nonWorkspaceSnapshots =
    filterAttrs (_: snap: !(snap.workspace or false)) parsed.snapshots;

  # Cycle members share a cell whose id is the first (sorted) member key;
  # every other snapshot is a singleton cell keyed by its own snapshot key.
  cycleCellOf = builtins.listToAttrs (lib.flatten (map (members: let
    id = builtins.head members;
  in map (k: { name = k; value = id; }) members) (parsed.cycles or [])));

  cellIdOf = key: cycleCellOf.${key} or key;

  # cellId → [member snapshot keys], post platform filtering.
  cellMembers = lib.groupBy cellIdOf (builtins.attrNames nonWorkspaceSnapshots);

  # Recursive: dep link targets reference sibling cells. Terminates because
  # the SCC condensation is a DAG.
  cells = builtins.mapAttrs mkCell cellMembers;

  mkCell = cellId: memberKeys: let
    firstSnap = nonWorkspaceSnapshots.${builtins.head memberKeys};
    isCycle = builtins.length memberKeys > 1;
    cellName = lib.strings.sanitizeDerivationName
      ("pnpm-cell-${firstSnap.name}-${firstSnap.version}"
        + optionalString isCycle "-cycle${toString (builtins.length memberKeys)}");

    builds = builtins.any (k: nonWorkspaceSnapshots.${k}.allowBuild or false) memberKeys;

    memberBlock = key: let
      snap = nonWorkspaceSnapshots.${key};
      enc = snap.dirName;
      drv = extracted.${snap.package}
        or (throw "pnpm2nix: snapshot references unknown package '${snap.package}' (missing integrity?)");

      # Only link deps that resolve to another non-workspace snapshot.
      # Workspace deps are wired up by the importer layer.
      resolvedDeps =
        filterAttrs (_: depKey: nonWorkspaceSnapshots ? ${depKey}) snap.deps;

      depLinks = concatStringsSep "\n" (mapAttrsToList (depName: depKey: let
        # For aliases the dep name differs from the target's package name.
        targetName = nonWorkspaceSnapshots.${depKey}.name;
        encDep = nonWorkspaceSnapshots.${depKey}.dirName;
        # Scoped dep symlinks sit one directory deeper, so they need an
        # extra `..` to escape back to the cell root.
        relPrefix = if hasPrefix "@" depName then "../../../" else "../../";
        target =
          if cellIdOf depKey == cellId
          then "${relPrefix}${encDep}/node_modules/${targetName}"
          else "${cells.${cellIdOf depKey}}/${encDep}/node_modules/${targetName}";
      in ''
        mkdir -p "$out/${enc}/node_modules/$(dirname '${depName}')"
        ln -s "${target}" "$out/${enc}/node_modules/${depName}"
      '') resolvedDeps);
      pkgDir = "$out/${enc}/node_modules/${snap.name}";
      # pnpm puts the bins of a package's dependencies on PATH for its
      # scripts, from <pkg>/node_modules/.bin.
      depBinLines = concatStringsSep "\n" (mapAttrsToList (depName: _: ''
        populate_bin_for_pkg "$out/${enc}/node_modules/${depName}" "${pkgDir}/node_modules/.bin"
      '') resolvedDeps);
    in ''
      mkdir -p "$out/${enc}/node_modules/$(dirname '${snap.name}')"
      cp --reflink=auto -a "${drv}" "$out/${enc}/node_modules/${snap.name}"
      ${depLinks}
    '' + optionalString (snap.allowBuild or false) ''
      ${populateBinForPkg}
      ${depBinLines}
      ${buildLines snap pkgDir}
    '';
  in
    # Only cells that build get a toolchain (a C compiler for node-gyp,
    # node, python), so every other cell's derivation stays unchanged.
    (if builds then runCommandCC else runCommand) cellName ({
      passthru = { snapshotKeys = memberKeys; };
    } // lib.optionalAttrs builds {
      nativeBuildInputs = [ nodejs python3 ];
    }) (concatStringsSep "\n" (map memberBlock memberKeys) + ''

      # Hoist fallback (see header comment). Deliberately dangling: resolves
      # only inside an app build sandbox that materializes /build/.p2n-hoist.
      ln -s /build/.p2n-hoist "$out/node_modules"
    '');

  # A compose layer: `.pnpm/<dir>` symlinks into cells + the hoisted
  # `.pnpm/node_modules/` layer, `hoisted` mapping alias → snapshot key as
  # pnpm's hoist pass chose them (needed by TypeScript's ancestor-walking
  # @types resolution and other undeclared-dependency lookups).
  mkCompose = { name ? "pnpm-farm", snapshotKeys, hoisted }: let
    keys = builtins.filter (k: nonWorkspaceSnapshots ? ${k}) snapshotKeys;
    dirOf = key: nonWorkspaceSnapshots.${key}.dirName;

    snapLines = concatStringsSep "\n" (map (key: ''
      ln -s "${cells.${cellIdOf key}}/${dirOf key}" "$out/.pnpm/${dirOf key}"
    '') keys);

    # Hoist links are ABSOLUTE store paths, not pnpm-style relative siblings
    # (../../<dir>/node_modules/<pkg>). The hoist dir is reached through each
    # cell's dangling `node_modules → /build/.p2n-hoist` fallback, so a
    # relative target's meaning depends on which path the consumer resolved
    # the link through: Node fully realpath()s every hop and lands here, but
    # readlink-and-join resolvers (@vercel/nft tracing nitro externals) join
    # `../../` against the *consuming cell's* root and fabricate
    # <consumer-cell>/<dir>/… paths that don't exist. Absolute targets are
    # unambiguous for both, and add no closure: every hoisted cell is already
    # referenced by snapLines above.
    hoistLines = concatStringsSep "\n" (mapAttrsToList (alias: snapKey: ''
      mkdir -p "$out/.pnpm/node_modules/$(dirname '${alias}')"
      ln -s "${cells.${cellIdOf snapKey}}/${dirOf snapKey}/node_modules/${nonWorkspaceSnapshots.${snapKey}.name}" \
            "$out/.pnpm/node_modules/${alias}"
    '') (filterAttrs (_: k: nonWorkspaceSnapshots ? ${k}) hoisted));
  in
    runCommand name {
      passthru = {
        snapshotCount = builtins.length keys;
        hoistedCount = builtins.length (builtins.attrNames hoisted);
      };
    } ''
      mkdir -p "$out/.pnpm/node_modules"
      ${snapLines}
      ${hoistLines}
    '';

  importerPlan = id: parsed.importers.${id}
    or (throw "pnpm2nix: no importer '${id}' in the lockfile");

  # The compose for a set of importers: the union of their closures, and of
  # their hoisted aliases with the earlier importer winning a conflict.
  # pnpm would hoist the set in one pass; per-importer plans keep every
  # importer's compose independent of the others, so this only differs when
  # two importers hoist one alias to different versions.
  composeFor = name: importerIds: mkCompose {
    inherit name;
    # Deduplicated through an attrset: lib.unique is quadratic, and an app's
    # importers' closures add up to thousands of keys.
    snapshotKeys = builtins.attrNames (builtins.listToAttrs (map (key: {
      name = key;
      value = null;
    }) (lib.concatMap (id: (importerPlan id).closure) importerIds)));
    hoisted = builtins.foldl' (acc: id: (importerPlan id).hoisted.private // acc) {} importerIds;
  };

  # Full compose over every snapshot, exposed as `pnpmStore`, hoisting what
  # the workspace root does. Importers use their own pruned composes, so an
  # app only rebuilds when its own dependency closure changes.
  compose = mkCompose {
    name = "pnpm-farm";
    snapshotKeys = builtins.attrNames nonWorkspaceSnapshots;
    hoisted = (parsed.importers."." or {hoisted.private = {};}).hoisted.private;
  };
in {
  inherit cells cellIdOf mkCompose compose composeFor;
  passthru = {
    cellCount = builtins.length (builtins.attrNames cellMembers);
    cycleCount = builtins.length (parsed.cycles or []);
    snapshotCount = builtins.length (builtins.attrNames nonWorkspaceSnapshots);
  };
}
