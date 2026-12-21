# Artifacts → one fetchurl each → an offline Maven repository.
#
# The lockfile records hashes but not which repository served each file, so
# every artifact tries `repositories` in order; fetchurl moves to the next URL
# on a 404. The hash pins the content whichever one answers.
#
# It also records a Gradle-module file under its logical `name`, which can
# differ from the `url` it's published at (okio 2.9.0's `okio-jvm-2.9.0.jar`
# lives at `okio-2.9.0.jar`). The .module files are themselves locked, so
# they're fetched first and read (IFD) for those renames; each renamed file is
# fetched from, and placed at, its real path, which is where offline Gradle
# asks for it.
{
  lib,
  fetchurl,
  runCommand,
  writeText,
  python3,
}: let
  defaultRepositories = [
    "https://repo.maven.apache.org/maven2"
    "https://dl.google.com/dl/android/maven2"
    "https://plugins.gradle.org/m2"
  ];

  fetchPath = repositories: path: sha256:
    fetchurl {
      name = lib.strings.sanitizeDerivationName (baseNameOf path);
      urls = map (r: "${r}/${path}") repositories;
      inherit sha256;
    };

  fetchArtifact = repositories: a: fetchPath repositories a.path a.sha256;

  # { "<logical path>" = "<published path>"; } for files whose module
  # metadata gives them a url other than their name.
  moduleRenames = repositories: artifacts: let
    modules = lib.filter (a: lib.hasSuffix ".module" a.file) artifacts;
    manifest = writeText "gradle-modules.json" (builtins.toJSON (map (a: {
        dir = dirOf a.path;
        module = fetchArtifact repositories a;
      })
      modules));
  in
    if modules == []
    then {}
    else
      builtins.fromJSON (builtins.readFile (runCommand "gradle-module-renames.json" {
          nativeBuildInputs = [ python3 ];
        } ''
          python3 ${./module-renames.py} ${manifest} > $out
        ''));

  mkRepo = {
    artifacts,
    repositories ? defaultRepositories,
  }: let
    renames = moduleRenames repositories artifacts;
    fetched = map (a: let
        path = renames.${a.path} or a.path;
      in {
        inherit path;
        src = fetchPath repositories path a.sha256;
      })
      artifacts;
  in
    runCommand "gradle-offline-repo" {
      passthru = { inherit fetched renames; };
    } (''
      mkdir -p $out
    ''
    + lib.concatMapStrings (f: ''
      mkdir -p "$out/${dirOf f.path}"
      ln -sfn ${f.src} "$out/${f.path}"
    '') fetched);
in {
  inherit defaultRepositories fetchArtifact mkRepo;
}
