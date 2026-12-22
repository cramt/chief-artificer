{ pkgs }: let
  python = pkgs.python3.withPackages (ps: [ ps.pyyaml ]);
  backend = import ./. { inherit pkgs; };
  # Smallest real workspace: one app, one registry dep, pnpm from packageManager.
  workspace = backend.mkWorkspace {
    workspace = ./tests/workspace;
    apps = [ { name = "web"; path = "apps/web"; } ];
    nodejs = pkgs.nodejs_22;
  };
  # An app depending on a tarball vendored in the repo and on a local
  # directory (`file:` deps; pnpm injects the directory as a package).
  fileDep = backend.mkWorkspace {
    workspace = ./tests/file-dep;
    apps = [ { name = "web"; path = "apps/web"; } ];
    nodejs = pkgs.nodejs_22;
  };
in {
  file-dep = pkgs.runCommand "file-dep" {} ''
    [ "$(cat ${fileDep.apps.web}/out.txt)" = "HELLO FROM A FILE: TARBALL" ]
    touch $out
  '';
  workspace = pkgs.runCommand "workspace" {} ''
    [ "$(cat ${workspace.apps.web}/out.txt)" = "   ok" ]
    touch $out
  '';
  split-irreversible-deletes = pkgs.runCommand "split-irreversible-deletes" {} ''
    bash ${./tests/split-irreversible-deletes/run.sh} \
      ${./split-irreversible-deletes.awk} ${./tests/split-irreversible-deletes}
    touch $out
  '';
  patched-dependencies = pkgs.runCommand "patched-dependencies" {
    nativeBuildInputs = [ python ];
  } ''
    python3 ${./tests/patched-dependencies/test_resolve.py} ${./parser.py}
    touch $out
  '';
  url-deps = pkgs.runCommand "url-deps" {
    nativeBuildInputs = [ python pkgs.jq ];
  } ''
    bash ${./tests/url-deps/run.sh} ${./parser.py} ${./tests/url-deps}
    touch $out
  '';
  # Names real pnpm (11.27's depPathToFilename) gives these keys. tests/encode
  # holds the script that produced them, to rerun against a newer pnpm.
  encode = let
    inherit (pkgs.callPackage ./encode.nix {}) encodeKey;
    vectors = builtins.fromJSON (builtins.readFile ./tests/encode/vectors.json);
    wrong = builtins.filter (v: encodeKey (builtins.elemAt v 0) != builtins.elemAt v 1) vectors;
  in
    pkgs.runCommand "encode" {} (
      if wrong == [] then "touch $out"
      else "echo ${pkgs.lib.escapeShellArg (builtins.toJSON (map (v: v ++ [ (encodeKey (builtins.elemAt v 0)) ]) wrong))} >&2; exit 1"
    );
}
