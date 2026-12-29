# Artifacts → one fetch each → an offline Maven repository.
#
# The lockfile records hashes but not which repository served each file, so
# every artifact tries `repositories` in order and keeps the first copy whose
# sha256 is the locked one. Not fetchurl, which keeps the first copy that
# answers at all: repositories can serve different bytes under one path.
# Maven Central's Kotlin compose plugin marker 2.1.20 is not the Plugin
# Portal's, and Gradle locked the Portal's.
#
# It also records a Gradle-module file under its logical `name`, which can
# differ from the `url` it's published at (okio 2.9.0's `okio-jvm-2.9.0.jar`
# lives at `okio-2.9.0.jar`). The .module files are themselves locked, so
# they're fetched first and read (IFD) for those renames; each renamed file is
# fetched from, and placed at, its real path, which is where offline Gradle
# asks for it.
{
  lib,
  stdenvNoCC,
  curl,
  cacert,
  runCommand,
  writeText,
  python3,
}: let
  defaultRepositories = [
    "https://repo.maven.apache.org/maven2"
    "https://dl.google.com/dl/android/maven2"
    "https://plugins.gradle.org/m2"
    # Last: it builds a GitHub tag on the first request for it. Libraries
    # published nowhere else (com.github.Dimezis:BlurView) come from here.
    "https://jitpack.io"
  ];

  # Same name, flat hash and so the same store path as the fetchurl this
  # replaced, so artifacts already in a store or cache stay valid.
  fetchPath = repositories: path: sha256:
    stdenvNoCC.mkDerivation {
      name = lib.strings.sanitizeDerivationName (baseNameOf path);
      urls = map (r: "${r}/${path}") repositories;
      nativeBuildInputs = [ curl ];
      SSL_CERT_FILE = "${cacert}/etc/ssl/certs/ca-bundle.crt";
      outputHashMode = "flat";
      outputHashAlgo = "sha256";
      outputHash = sha256;
      impureEnvVars = lib.fetchers.proxyImpureEnvVars;
      preferLocalBuild = true;
      allowSubstitutes = true;
      builder = ./fetch-artifact.sh;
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
