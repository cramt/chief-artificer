{ pkgs }: let
  inherit (pkgs) lib;
  artificer = builtins.mapAttrs (_: dir: import dir { inherit pkgs; }) (import ../.);
  dir = ../../examples/react-native-hello;
  # The example with some of its files left out: an edit, as far as which
  # store paths move is concerned.
  without = files: import dir {
    inherit pkgs artificer;
    src = lib.fileset.toSource {
      root = dir;
      fileset = lib.fileset.difference dir (lib.fileset.unions ([ (dir + "/default.nix") (dir + "/README.md") ] ++ files));
    };
  };
  base = without [];
  jsEdit = without [ (dir + "/App.tsx") ];
  nativeEdit = without [ (dir + "/android/app/src/main/res/values/strings.xml") ];
  expect = name: ok: lib.optional (!ok) name;
  failures =
    expect "an App.tsx edit rebuilt native" (jsEdit.native.outPath == base.native.outPath)
    ++ expect "an App.tsx edit left the bundle as it was" (jsEdit.bundle.outPath != base.bundle.outPath)
    ++ expect "an android/ edit left native as it was" (nativeEdit.native.outPath != base.native.outPath);
in {
  # Evaluation only: compares where the example's parts land, builds nothing
  # of it.
  js-edit-skips-native = pkgs.runCommand "js-edit-skips-native" {} (
    if failures == [] then "touch $out"
    else "echo ${lib.escapeShellArg (lib.concatStringsSep "; " failures)} >&2; exit 1"
  );
}
