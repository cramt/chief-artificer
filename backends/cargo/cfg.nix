# [target.<spec>] tables: is <spec> active on a platform? A spec is a target
# triple or cfg(...), evaluated against rustc's own `--print cfg` for that
# triple (data/rustc-cfg.json, scripts/update-rustc-cfg.sh), never against
# values reconstructed from nixpkgs' platform attrs.
{ lib }:
let
  table = lib.importJSON ./data/rustc-cfg.json;

  # `key="value"` lines -> { key = [ values ]; }, bare names -> { name = true; }
  cfgOf =
    triple:
    let
      lines =
        table.${triple}
          or (throw "cargo backend: no rustc cfg for ${triple}; add it to backends/cargo/scripts/update-rustc-cfg.sh and rerun it");
      parse =
        l:
        let
          m = builtins.match ''([a-z_0-9]+)="(.*)"'' l;
        in
        if m == null then
          { name = l; value = true; }
        else
          { name = lib.elemAt m 0; value = lib.elemAt m 1; };
      parsed = map parse lines;
    in
    {
      flags = lib.listToAttrs (builtins.filter (p: p.value == true) parsed);
      values = lib.mapAttrs (_: ps: map (p: p.value) ps) (
        lib.groupBy (p: p.name) (builtins.filter (p: p.value != true) parsed)
      );
    };

  tokenize =
    s:
    builtins.filter (t: t != "") (
      map (t: if builtins.isList t then lib.head t else lib.trim t) (
        builtins.split ''([A-Za-z_][A-Za-z0-9_]*|"[^"]*"|[(),=])'' s
      )
    );

  # Recursive descent over the token list: each returns { value; rest; }
  parsePred =
    toks:
    let
      t = lib.head toks;
      rest = lib.tail toks;
    in
    if t == "all" || t == "any" then
      let
        r = parseList (expect "(" rest);
      in
      { value = { op = t; args = r.value; }; inherit (r) rest; }
    else if t == "not" then
      let
        r = parsePred (expect "(" rest);
      in
      { value = { op = "not"; arg = r.value; }; rest = expect ")" r.rest; }
    else if rest != [ ] && lib.head rest == "=" then
      {
        value = {
          op = "eq";
          key = t;
          val = lib.removeSuffix ''"'' (lib.removePrefix ''"'' (lib.elemAt rest 1));
        };
        rest = lib.drop 2 rest;
      }
    else
      { value = { op = "flag"; name = t; }; inherit rest; };

  parseList =
    toks:
    if lib.head toks == ")" then
      { value = [ ]; rest = lib.tail toks; }
    else
      let
        first = parsePred toks;
        after = if lib.head first.rest == "," then lib.tail first.rest else first.rest;
        more = parseList after;
      in
      { value = [ first.value ] ++ more.value; inherit (more) rest; };

  expect =
    tok: toks:
    if toks != [ ] && lib.head toks == tok then lib.tail toks else throw "cargo backend: bad cfg expression, expected ${tok}";

  evalPred =
    c: p:
    if p.op == "all" then
      lib.all (evalPred c) p.args
    else if p.op == "any" then
      lib.any (evalPred c) p.args
    else if p.op == "not" then
      !(evalPred c p.arg)
    else if p.op == "eq" then
      builtins.elem p.val (c.values.${p.key} or [ ])
    else
      c.flags.${p.name} or false;

  parseSpec =
    spec:
    let
      m = builtins.match "[[:space:]]*cfg[[:space:]]*\\((.*)\\)[[:space:]]*" spec;
      r = parsePred (tokenize (lib.head m));
    in
    if m == null then
      { triple = spec; }
    else if r.rest != [ ] then
      throw "cargo backend: trailing tokens in ${spec}"
    else
      { pred = r.value; };
in
{
  inherit parseSpec;
  # platform: a nixpkgs platform (stdenv.hostPlatform and friends)
  # spec: null (no [target] table) or the table's key
  isActive =
    platform:
    let
      triple = platform.rust.rustcTarget;
      c = cfgOf triple;
    in
    spec:
    if spec == null then
      true
    else
      let
        p = parseSpec spec;
      in
      if p ? triple then p.triple == triple else evalPred c p.pred;
}
