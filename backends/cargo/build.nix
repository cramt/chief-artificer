# One buildRustCrate call per unit (package, host or target, its resolved
# features), for the closure of one root member.
{ lib }:
{
  pkgs,
  graph,
  manifests,
  resolver,
  profile,
  # p -> the buildRustCrate to call for a unit built with package set p
  # (pkgs for the target, pkgs.buildPackages for the host)
  buildRustCrateForPkgs,
  isActive,
  # whether the builder takes `pipelined = false` (the pipelined fork)
  pipelining ? false,
}:
let
  cleanPath = import ./src.nix { inherit lib; };
  pathDirs = lib.concatMap (p: lib.optional (p.source.type == "path") p.info.dir) (builtins.attrValues graph);

  platformOf = kind: if kind == "host" then pkgs.stdenv.buildPlatform else pkgs.stdenv.hostPlatform;
  pkgsOf = kind: if kind == "host" then pkgs.buildPackages else pkgs;
  activeIn = lib.genAttrs [ "target" "host" ] (k: isActive (platformOf k));

  r = import ./resolve.nix { inherit lib; } {
    inherit graph resolver platformOf isActive;
  };

  srcOf =
    p:
    if p.source.type == "registry" then
      { src = p.info.crate; }
    else if p.source.type == "git" then
      {
        src = p.info.checkout;
        workspace_member = p.info.subdir;
      }
    else
      { src = cleanPath { inherit (p) name; inherit (p.info) dir; others = pathDirs; }; };

  forRoot =
    {
      id,
      features,
    }:
    let
      res = r.resolveRoot {
        inherit id;
        features = features;
      };
      fkey = id: kind: "${id}\t${r.featureKind kind}";

      childrenOf =
        id: kind:
        let
          p = graph.${id};
          on = res.enabledOptional (fkey id kind);
        in
        builtins.filter (c: graph.${c.e.pkgId}.hasLib) (
          map (e: {
            e =
              if e.pkgId == null then
                throw "cargo backend: ${p.name} ${p.version} needs ${e.key}, which Cargo.lock doesn't have; run `cargo update -w` to bring the lockfile up to date"
              else
                e;
            kind = if e.kind == "build" || graph.${e.pkgId}.procMacro then "host" else kind;
          }) (
            builtins.filter (
              e:
              e.kind != "dev"
              && (e.kind != "build" || p.build != null)
              && activeIn.${kind} e.target
              && (!e.optional || builtins.elem e.key on)
            ) p.deps
          )
        );

      unitName = id: kind: "${id}\t${kind}";

      reachable = builtins.genericClosure {
        startSet = [ { key = unitName id "target"; inherit id; kind = "target"; } ];
        operator =
          u:
          map (c: {
            key = unitName c.e.pkgId c.kind;
            id = c.e.pkgId;
            inherit (c) kind;
          }) (childrenOf u.id u.kind);
      };

      # Units whose rmeta some compile reads: normal dependencies of a
      # library (not a proc-macro, cdylib or the like, and not the root,
      # which carries its binaries). Everything else that uses a library
      # links it (binaries, proc-macros, build scripts), so for the rest an
      # rmeta stage would only put a second analysis in front of the rlib.
      # Such a library is built in one stage (`pipelined = false`) and still
      # compiles against its own dependencies' metadata.
      rootKey = unitName id "target";
      readsRmeta = u: u.key != rootKey && !graph.${u.id}.procMacro && lib.all (t: t == "lib" || t == "rlib") graph.${u.id}.crateType;
      rmetaRead = lib.listToAttrs (
        lib.concatMap (
          u:
          lib.optionals (readsRmeta u) (
            map (c: lib.nameValuePair (unitName c.e.pkgId c.kind) true) (
              builtins.filter (c: c.e.kind == "normal") (childrenOf u.id u.kind)
            )
          )
        ) reachable
      );

      # With the fork, a root with a library and binaries is built as two
      # units. The library is the one every other member's units already
      # use: it compiles against its dependencies' metadata, so it overlaps
      # their codegen as cargo's does. The binaries link it, so only their
      # link waits for every rlib. On one unit, the library's whole compile
      # (58 s of triskaidekaphile's 79 s) waited for the last dependency's
      # rlib and then ran alone.
      # The binaries' unit takes the library's build-script results through
      # the fork's `libFrom` instead of running the script again (protoc, for
      # triskaidekaphile, on the tail).
      p0 = graph.${id};
      splitRoot = pipelining && p0.hasLib && p0.bins != [ ] && p0.source.type == "path";
      # the library's source without the binaries' entry files, so editing
      # main.rs rebuilds only the binaries, as with cargo
      libSrc =
        p:
        let
          drop = map (b: "${toString p.info.dir}/${b.path}") (builtins.filter (b: (b.path or null) != null) p.bins);
        in
        lib.cleanSourceWith {
          name = "${p.name}-lib-src";
          inherit (srcOf p) src;
          filter = path: _: !(builtins.elem path drop);
        };

      mkUnit =
        {
          id,
          kind,
          root ? false,
        }:
        let
          p = graph.${id};
          rootBins = splitRoot && root;
          src = if splitRoot && !root && unitName id kind == rootKey then { src = libSrc p; } else srcOf p;
          children = childrenOf id kind;
          built = c: units.${unitName c.e.pkgId c.kind};
          normal = builtins.filter (c: c.e.kind == "normal") children;
          build = builtins.filter (c: c.e.kind == "build") children;
          renamed = builtins.filter (c: c.e.renamed) children;
          prof = profile.forUnit {
            pkgName = p.name;
            inherit (p) isMember procMacro;
            host = kind == "host";
            inherit root;
          };
        in
        buildRustCrateForPkgs (pkgsOf kind) (
          {
            crateName = p.name;
            inherit (p) version edition authors;
            libName = p.libName;
            procMacro = p.procMacro;
            type = p.crateType;
            features = res.features (fkey id kind);
            dependencies = map built normal ++ lib.optional rootBins units.${rootKey};
            buildDependencies = if rootBins then [ ] else map built build;
            crateRenames = lib.mapAttrs (_: cs: map (c: { inherit (graph.${c.e.pkgId}) version; rename = c.e.key; }) cs) (
              lib.groupBy (c: graph.${c.e.pkgId}.name) renamed
            );
            # a dependency's binaries are never built, as with cargo
            crateBin = if root then p.bins else [ ];
            inherit (profile) release;
            inherit (prof) codegenUnits extraRustcOpts;
          }
          // src
          // lib.optionalAttrs (p.libPath != null) { inherit (p) libPath; }
          // lib.optionalAttrs (p.build != null && !rootBins) { inherit (p) build; }
          // lib.optionalAttrs rootBins { libFrom = units.${rootKey}; }
          // lib.optionalAttrs (p.links != null) { inherit (p) links; }
          // lib.optionalAttrs (p.description != null) { inherit (p) description; }
          // lib.optionalAttrs (pipelining && !root && !(rmetaRead ? ${unitName id kind})) { pipelined = false; }
          # no build script, so no C compiler or linker: the fork builds it
          # without stdenv
          // lib.optionalAttrs (pipelining && p.build == null && !(p.info.hasBuildRs or true)) { lean = true; }
        );

      units = lib.listToAttrs (map (u: lib.nameValuePair u.key (mkUnit { inherit (u) id kind; })) reachable);
    in
    {
      inherit units;
      # the root again, with its binaries: what `cargo build -p` leaves in target/
      root = mkUnit {
        inherit id;
        kind = "target";
        root = true;
      };
      # every unit with its features and edges, in the terms cargo's
      # --unit-graph uses, for comparing the two (tests/compare-units.py)
      unitGraph = map (
        u:
        let
          p = graph.${u.id};
        in
        {
          inherit (p) name version;
          inherit (u) kind;
          features = res.features (fkey u.id u.kind);
          deps = map (c: {
            inherit (graph.${c.e.pkgId}) name version;
            inherit (c) kind;
            build = c.e.kind == "build";
            extern = if c.e.renamed then lib.replaceStrings [ "-" ] [ "_" ] c.e.key else graph.${c.e.pkgId}.libName;
          }) (childrenOf u.id u.kind);
        }
      ) reachable;
    };
in
{
  inherit forRoot;
}
