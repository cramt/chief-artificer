# Each locked package's manifest, its dependency declarations normalized,
# and where its sources are.
#
#   registry  every .crate tarball goes into one derivation that reads the
#             manifests out (extract.py), imported from that derivation.
#             Its only inputs are the fetches, which come from Cargo.lock
#             alone, so the import is cached until the lockfile changes.
#   git       the checkout is fetched at eval time, manifests read directly
#   path      the workspace's own packages, read directly from the tree, so
#             editing a Cargo.toml re-evaluates but never builds anything
{
  lib,
  runCommand,
  python3,
  writeText,
}:
{
  workspace,
  locked,
  fetcher,
}:
let
  rootManifest = builtins.fromTOML (builtins.readFile (workspace + "/Cargo.toml"));

  registryPkgs = lib.filterAttrs (_: p: p.source.type == "registry") locked.packages;
  gitPkgs = lib.filterAttrs (_: p: p.source.type == "git") locked.packages;
  pathPkgs = lib.filterAttrs (_: p: p.source.type == "path") locked.packages;

  crates = lib.mapAttrs (_: fetcher.registryCrate) registryPkgs;

  extracted = runCommand "cargo-registry-manifests" { nativeBuildInputs = [ python3 ]; } ''
    python3 ${./extract.py} ${
      writeText "cargo-registry-crates.json" (
        builtins.toJSON (
          lib.mapAttrsToList (id: p: {
            inherit id;
            crate = crates.${id};
            dir = "${p.name}-${p.version}";
          }) registryPkgs
        )
      )
    } $out
  '';
  registryInfo = if registryPkgs == { } then { } else lib.importJSON extracted;

  # --- manifests read from a tree (path and git packages) ---

  isTable = builtins.isAttrs;

  # A `field.workspace = true` (or `field = { workspace = true }`) in a
  # member resolved against the workspace root's [workspace] table, and
  # relative dependency paths made absolute.
  normalize =
    {
      manifest,
      dir,
      wsManifest ? null,
      wsDir ? null,
    }:
    let
      ws = if wsManifest == null then { } else wsManifest.workspace or { };
      inherit' =
        what: name: v:
        if isTable v && v.workspace or false then
          ws.package.${name}
            or (throw "cargo backend: ${toString dir}/Cargo.toml inherits ${what} ${name} from a workspace that doesn't set it")
        else
          v;
      absPath = base: d: if isTable d && d ? path then d // { path = base + "/${d.path}"; } else d;
      dep =
        key: v:
        if isTable v && v.workspace or false then
          let
            base0 =
              ws.dependencies.${key}
                or (throw "cargo backend: ${toString dir}/Cargo.toml inherits dependency ${key}, which [workspace.dependencies] lacks");
            base = absPath wsDir (if isTable base0 then base0 else { version = base0; });
            df = base.default-features or base.default_features or true;
          in
          base
          // {
            features = (base.features or [ ]) ++ (v.features or [ ]);
            optional = v.optional or false;
            default-features = df || (v.default-features or v.default_features or false);
          }
        else
          absPath dir v;
      deps = section: lib.mapAttrs dep section;
      depSections =
        t:
        t
        // lib.genAttrs (builtins.filter (s: t ? ${s}) [
          "dependencies"
          "dev-dependencies"
          "dev_dependencies"
          "build-dependencies"
          "build_dependencies"
        ]) (s: deps t.${s});
    in
    depSections manifest
    // lib.optionalAttrs (manifest ? package) {
      package = lib.mapAttrs (inherit' "package field") manifest.package;
    }
    // lib.optionalAttrs (manifest ? target) {
      target = lib.mapAttrs (_: depSections) manifest.target;
    };

  readToml = p: builtins.fromTOML (builtins.readFile p);
  hasManifest = d: builtins.pathExists (d + "/Cargo.toml");

  treeInfo =
    {
      dir,
      wsManifest,
      wsDir,
    }:
    let
      binDir = dir + "/src/bin";
      binEntries = if builtins.pathExists binDir then builtins.readDir binDir else { };
    in
    {
      manifest = normalize {
        manifest = readToml (dir + "/Cargo.toml");
        inherit dir wsManifest wsDir;
      };
      inherit dir;
      hasLibRs = builtins.pathExists (dir + "/src/lib.rs");
      hasBuildRs = builtins.pathExists (dir + "/build.rs");
      hasMainRs = builtins.pathExists (dir + "/src/main.rs");
      # src/bin/<name>.rs and src/bin/<name>/main.rs, cargo's discovered binaries
      binFiles = lib.concatLists (
        lib.mapAttrsToList (
          n: t:
          if t == "regular" && lib.hasSuffix ".rs" n then
            [ { name = lib.removeSuffix ".rs" n; path = "src/bin/${n}"; } ]
          else if t == "directory" && builtins.pathExists (binDir + "/${n}/main.rs") then
            [ { name = n; path = "src/bin/${n}/main.rs"; } ]
          else
            [ ]
        ) binEntries
      );
    };

  # `crates/*`-style member globs: `*` within a path segment, nothing fancier
  expandGlob =
    root: pattern:
    lib.foldl' (
      dirs: seg:
      lib.concatMap (
        d:
        if lib.hasInfix "*" seg then
          let
            re = lib.replaceStrings [ "." "*" "?" ] [ "\\." ".*" "." ] seg;
          in
          map (n: d + "/${n}") (
            builtins.attrNames (
              lib.filterAttrs (n: t: t == "directory" && builtins.match re n != null) (builtins.readDir d)
            )
          )
        else
          [ (d + "/${seg}") ]
      ) dirs
    ) [ root ] (builtins.filter (s: s != "" && s != ".") (lib.splitString "/" pattern));

  # --- path packages: members, then whatever path dependencies reach ---

  rootWs = rootManifest.workspace or null;
  excluded = map (e: toString (workspace + "/${e}")) (rootWs.exclude or [ ]);
  memberDirs = builtins.filter (d: hasManifest d && !(builtins.elem (toString d) excluded)) (
    lib.optional (rootManifest ? package) workspace
    ++ lib.concatMap (expandGlob workspace) (if rootWs == null then [ ] else rootWs.members or [ ])
  );

  infoAt =
    dir:
    treeInfo {
      inherit dir;
      wsManifest = if rootWs == null then null else rootManifest;
      wsDir = workspace;
    };

  pathDepDirs =
    info:
    let
      m = info.manifest;
      sections = t: lib.concatMap (s: builtins.attrValues (t.${s} or { })) [ "dependencies" "build-dependencies" "build_dependencies" "dev-dependencies" "dev_dependencies" ];
      all = sections m ++ lib.concatMap sections (builtins.attrValues (m.target or { }));
    in
    lib.concatMap (d: lib.optional (isTable d && d ? path) d.path) all;

  pathClosure = builtins.genericClosure {
    startSet = map (d: { key = toString d; dir = d; }) memberDirs;
    operator = item: map (d: { key = toString d; dir = d; }) (pathDepDirs (infoAt item.dir));
  };
  pathInfos = map (item: infoAt item.dir) pathClosure;
  memberKeys = map toString memberDirs;

  pathInfoFor =
    p:
    let
      found = builtins.filter (
        i: i.manifest.package.name == p.name && i.manifest.package.version or "0.0.0" == p.version
      ) pathInfos;
    in
    if found == [ ] then
      throw "cargo backend: Cargo.lock has path package ${p.name} ${p.version}, but no workspace member or path dependency is it"
    else
      lib.head found // { isMember = builtins.elem (toString (lib.head found).dir) memberKeys; };

  # --- git packages: find the package by name anywhere in its checkout ---

  manifestsIn =
    dir:
    let
      entries = builtins.readDir dir;
      here = lib.optional (entries ? "Cargo.toml") dir;
      subdirs = lib.filterAttrs (n: t: t == "directory" && n != "target" && !(lib.hasPrefix "." n)) entries;
    in
    here ++ lib.concatMap (n: manifestsIn (dir + "/${n}")) (builtins.attrNames subdirs);

  gitIndex = lib.mapAttrs (
    _: checkouts:
    let
      checkout = fetcher.gitCheckout (lib.head checkouts);
      dirs = manifestsIn checkout;
      tomls = map (d: { inherit d; m = readToml (d + "/Cargo.toml"); }) dirs;
    in
    {
      inherit checkout;
      packages = builtins.filter (t: t.m ? package) tomls;
      # nearest enclosing workspace root, for inherited fields
      wsFor =
        d:
        let
          roots = builtins.filter (t: t.m ? workspace && lib.hasPrefix (toString t.d) (toString d)) tomls;
          best = lib.foldl' (
            a: t: if a == null || lib.stringLength (toString t.d) > lib.stringLength (toString a.d) then t else a
          ) null roots;
        in
        best;
    }
  ) (lib.groupBy (p: "${p.source.url}#${p.source.rev}") (builtins.attrValues gitPkgs));

  gitInfoFor =
    p:
    let
      idx = gitIndex."${p.source.url}#${p.source.rev}";
      found = builtins.filter (t: t.m.package.name == p.name) idx.packages;
      t =
        if found == [ ] then
          throw "cargo backend: no package ${p.name} in ${p.source.url} at ${p.source.rev}"
        else
          lib.head found;
      ws = idx.wsFor t.d;
      rel = lib.removePrefix "/" (lib.removePrefix (toString idx.checkout) (toString t.d));
    in
    treeInfo {
      dir = t.d;
      wsManifest = if ws == null then null else ws.m;
      wsDir = if ws == null then null else ws.d;
    }
    // {
      inherit (idx) checkout;
      subdir = if rel == "" then "." else rel;
    };
in
{
  inherit rootManifest extracted;
  memberIds = builtins.filter (id: (pathInfoFor pathPkgs.${id}).isMember) (builtins.attrNames pathPkgs);
  info = lib.mapAttrs (
    id: p:
    if p.source.type == "registry" then
      registryInfo.${id} // { crate = crates.${id}; }
    else if p.source.type == "git" then
      gitInfoFor p
    else
      pathInfoFor p
  ) locked.packages;
}
