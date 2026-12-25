# Cargo's feature resolution, for one root package at a time (what
# `cargo build -p <root>` resolves, so one member's features never leak
# into another's build).
#
# The state is a closure over facts, each a builtins.genericClosure item:
#   node     package P is built in kind K
#   feat     feature F of (P, K) is on
#   dep      optional dependency D of (P, K) is on
#   depfeat  feature F is asked of whatever D of (P, K) resolves to
#   weak     D?/F: F is asked of D only if D is on some other way
# K is "target" or "host" (build scripts, proc-macros and what they use)
# under resolver 2, and "all" under resolver 1, which unifies the two.
# Weak features are the one join the closure can't express, so they're
# resolved in rounds: close, turn the weak facts whose dependency came on
# into depfeat facts, close again, until nothing new turns up.
{ lib }:
{
  graph,
  resolver,
  # kind -> nixpkgs platform the [target] tables of a (P, kind) are
  # evaluated for
  platformOf,
  isActive,
}:
let
  v2 = resolver != "1";

  key = item: lib.concatStringsSep "\t" (
    [ item.t item.id item.kind ] ++ lib.optional (item ? d) item.d ++ lib.optional (item ? f) item.f
  );
  mk = attrs: attrs // { key = key attrs; };

  activeOn = kind: let a = isActive (platformOf kind); in a;
  activeCache = lib.genAttrs [ "target" "host" "all" ] activeOn;

  # The declarations of (P, K) that the resolution follows at all
  followed =
    id: kind:
    builtins.filter (
      e:
      if e.kind == "dev" then
        # resolver 1 unifies a member's dev-dependency features even when
        # nothing builds its tests; 2 never does without tests
        !v2
      else if e.kind == "build" && graph.${id}.build == null then
        # build-dependencies of a package with no build script (build =
        # false, or no build.rs) are never built
        false
      else if v2 then
        activeCache.${kind} e.target
      else
        true
    ) graph.${id}.deps;

  kindOf =
    kind: e:
    if !v2 then
      "all"
    else if e.kind == "build" || graph.${e.pkgId}.procMacro then
      "host"
    else
      kind;

  missing =
    id: e:
    throw "cargo backend: ${graph.${id}.name} ${graph.${id}.version} needs ${e.key}, which Cargo.lock doesn't have; run `cargo update -w` (or `cargo check`) to bring the lockfile up to date";

  depRequest =
    id: kind: e:
    if e.pkgId == null then
      missing id e
    else
      let
        k = kindOf kind e;
      in
      [ (mk { t = "node"; id = e.pkgId; kind = k; }) ]
      ++ map (f: mk { t = "feat"; id = e.pkgId; kind = k; inherit f; }) (
        e.features ++ lib.optional e.defaultFeatures "default"
      );

  named = id: kind: d: builtins.filter (e: e.key == d) (followed id kind);

  expandStr =
    id: kind: s:
    let
      depColon = builtins.match "dep:(.*)" s;
      slash = builtins.match "([^/?]+)(\\?)?/(.+)" s;
      table = graph.${id}.featureTable;
    in
    if depColon != null then
      [ (mk { t = "dep"; inherit id kind; d = lib.head depColon; }) ]
    else if slash != null then
      let
        d = lib.elemAt slash 0;
        weak = lib.elemAt slash 1 != null;
        f = lib.elemAt slash 2;
        isOptional = lib.any (e: e.optional) (named id kind d);
      in
      if weak then
        [ (mk { t = "weak"; inherit id kind d f; }) ]
      else
        [ (mk { t = "depfeat"; inherit id kind d f; }) ]
        ++ lib.optionals isOptional (
          [ (mk { t = "dep"; inherit id kind d; }) ]
          ++ lib.optional (table ? ${d} && table.${d} == [ "dep:${d}" ]) (mk { t = "feat"; inherit id kind; f = d; })
        )
    else
      [ (mk { t = "feat"; inherit id kind; f = s; }) ];

  operator =
    item:
    let
      inherit (item) id kind;
      p = graph.${id};
    in
    if item.t == "node" then
      lib.concatMap (depRequest id kind) (builtins.filter (e: !e.optional) (followed id kind))
    else if item.t == "feat" then
      [ (mk { t = "node"; inherit id kind; }) ]
      ++ (
        if p.featureTable ? ${item.f} then
          lib.concatMap (expandStr id kind) p.featureTable.${item.f}
        else if item.f == "default" then
          [ ]
        else
          throw "cargo backend: ${p.name} ${p.version} has no feature `${item.f}`"
      )
    else if item.t == "dep" then
      lib.concatMap (depRequest id kind) (builtins.filter (e: e.optional) (named id kind item.d))
    else if item.t == "depfeat" then
      map (
        e:
        if e.pkgId == null then
          missing id e
        else
          mk { t = "feat"; id = e.pkgId; kind = kindOf kind e; inherit (item) f; }
      ) (named id kind item.d)
    else
      # weak: resolved between rounds
      [ ];

  close = startSet: builtins.genericClosure { inherit startSet operator; };

  rounds =
    items:
    let
      byKey = lib.listToAttrs (map (i: lib.nameValuePair i.key true) items);
      isOn =
        i:
        lib.any (e: !e.optional) (named i.id i.kind i.d)
        || byKey ? ${key { t = "dep"; inherit (i) id kind d; }};
      fresh = builtins.filter (n: !(byKey ? ${n.key})) (
        map (i: mk { t = "depfeat"; inherit (i) id kind d f; }) (
          builtins.filter (i: i.t == "weak" && byKey ? ${key { t = "node"; inherit (i) id kind; }} && isOn i) items
        )
      );
    in
    if fresh == [ ] then items else rounds (close (items ++ fresh));

  resolveRoot =
    {
      id,
      features,
    }:
    let
      kind = if v2 then "target" else "all";
      items = rounds (
        close (
          [ (mk { t = "node"; inherit id kind; }) ]
          ++ map (f: mk { t = "feat"; inherit id kind f; }) features
        )
      );
      feats = lib.groupBy (i: "${i.id}\t${i.kind}") (builtins.filter (i: i.t == "feat") items);
      deps = lib.groupBy (i: "${i.id}\t${i.kind}") (builtins.filter (i: i.t == "dep") items);
    in
    {
      # (P, K) -> features on, the ones the package declares, sorted
      features =
        nodeKey:
        let
          p = graph.${lib.head (lib.splitString "\t" nodeKey)};
        in
        lib.sort (a: b: a < b) (
          lib.unique (builtins.filter (f: p.featureTable ? ${f}) (map (i: i.f) (feats.${nodeKey} or [ ])))
        );
      # (P, K) -> optional dependency keys switched on
      enabledOptional = nodeKey: map (i: i.d) (deps.${nodeKey} or [ ]);
      nodes = map (i: { inherit (i) id kind; }) (builtins.filter (i: i.t == "node") items);
    };
in
{
  inherit resolveRoot kindOf;
  featureKind = kind: if v2 then kind else "all";
}
