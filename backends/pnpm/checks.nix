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
}
