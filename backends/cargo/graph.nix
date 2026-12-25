# Every locked package as a node: its targets (cargo's discovery rules), its
# feature table with the implicit features of optional dependencies, and its
# dependency declarations each joined to the locked package it means.
{ lib }:
{
  locked,
  manifests,
}:
let
  semver = import ./semver.nix { inherit lib; };
  normalizeName = lib.replaceStrings [ "-" ] [ "_" ];
  isTable = builtins.isAttrs;

  declarations =
    manifest:
    let
      fromTable =
        target: t:
        lib.concatLists (
          lib.mapAttrsToList (
            section: kind:
            lib.mapAttrsToList (key: v: { inherit key kind target; spec = if isTable v then v else { version = v; }; }) (
              t.${section} or { }
            )
          ) {
            dependencies = "normal";
            build-dependencies = "build";
            build_dependencies = "build";
            dev-dependencies = "dev";
            dev_dependencies = "dev";
          }
        );
    in
    fromTable null manifest ++ lib.concatLists (lib.mapAttrsToList fromTable (manifest.target or { }));

  node =
    id: p:
    let
      info = manifests.info.${id};
      m = info.manifest;
      pkgTable = m.package or { };
      lockedDeps = map (d: locked.packages.${d}) p.deps;
      isMember = info.isMember or false;

      joinDecl =
        d:
        let
          pkgName = d.spec.package or d.key;
          want =
            if d.spec ? path then
              "path"
            else if d.spec ? git then
              "git"
            else
              "registry";
          byName = builtins.filter (l: l.name == pkgName) lockedDeps;
          bySource = let s = builtins.filter (l: l.source.type == want) byName; in if s == [ ] then byName else s;
          byReq = builtins.filter (l: semver.matches (d.spec.version or "*") l.version) bySource;
          candidates = if lib.length bySource <= 1 then bySource else byReq;
        in
        {
          inherit (d) key kind target;
          renamed = d.spec ? package;
          optional = d.spec.optional or false;
          defaultFeatures = d.spec.default-features or d.spec.default_features or true;
          features = d.spec.features or [ ];
          pkgId =
            if lib.length candidates == 1 then
              (lib.head candidates).id
            else if candidates == [ ] then
              # cargo only locks the optional dependencies something enables
              # (and never a dependency's dev-dependencies), so a missing one
              # is only an error if the resolution reaches it
              null
            else
              throw "cargo backend: ${p.name} ${p.version}: ${d.key} matches ${toString (lib.length candidates)} locked packages";
        };

      deps = map joinDecl (
        builtins.filter (d: d.kind != "dev" || isMember) (declarations m)
      );

      explicitFeatures = m.features or { };
      # `dep:x` anywhere means x gets no implicit feature
      depColonNames = lib.concatMap (
        f: let r = builtins.match "dep:(.*)" f; in lib.optional (r != null) (lib.head r)
      ) (lib.concatLists (builtins.attrValues explicitFeatures));
      implicitFeatures = lib.listToAttrs (
        map (d: lib.nameValuePair d.key [ "dep:${d.key}" ]) (
          builtins.filter (
            d: d.optional && !(builtins.elem d.key depColonNames) && !(explicitFeatures ? ${d.key})
          ) deps
        )
      );

      libTable = m.lib or { };
      procMacro = libTable.proc-macro or libTable.proc_macro or false;
      libPath = libTable.path or (if info.hasLibRs then "src/lib.rs" else null);
      edition = pkgTable.edition or "2015";

      # cargo's binary discovery; only workspace members' binaries get built
      bins =
        let
          auto =
            (lib.optional (info.hasMainRs or false) { name = p.name; path = "src/main.rs"; }) ++ (info.binFiles or [ ]);
          explicit = m.bin or [ ];
          autobins = pkgTable.autobins or (edition != "2015" || explicit == [ ]);
          inferPath =
            b:
            let
              found = lib.findFirst (a: a.name == b.name) null auto;
            in
            b.path or (
              if found != null then
                found.path
              else
                throw "cargo backend: ${p.name}: can't find the source of binary ${b.name}"
            );
          explicitNamed = map (b: b.name) explicit;
        in
        map (b: {
          inherit (b) name;
          path = inferPath b;
          requiredFeatures = b.required-features or b.required_features or [ ];
        }) explicit
        ++ lib.optionals autobins (
          map (b: b // { requiredFeatures = [ ]; }) (builtins.filter (a: !(builtins.elem a.name explicitNamed)) auto)
        );

      build =
        let
          b = pkgTable.build or null;
        in
        if builtins.isString b then
          b
        else if b == false then
          null
        else if info.hasBuildRs then
          "build.rs"
        else
          null;
    in
    {
      inherit id isMember info deps procMacro libPath edition bins build;
      inherit (p) name version source;
      links = pkgTable.links or null;
      authors = pkgTable.authors or [ ];
      description = pkgTable.description or null;
      hasLib = libPath != null;
      libName = normalizeName (libTable.name or p.name);
      crateType = if procMacro then [ "proc-macro" ] else libTable.crate-type or libTable.crate_type or [ "lib" ];
      featureTable = explicitFeatures // implicitFeatures;
    };
in
lib.mapAttrs node locked.packages
