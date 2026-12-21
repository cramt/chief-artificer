# Artifacts → one fetchurl each → an offline Maven repository.
#
# The lockfile records hashes but not which repository served each file, so
# every artifact tries `repositories` in order; fetchurl moves to the next URL
# on a 404. The hash pins the content whichever one answers.
{
  lib,
  fetchurl,
  runCommand,
}: let
  defaultRepositories = [
    "https://repo.maven.apache.org/maven2"
    "https://dl.google.com/dl/android/maven2"
    "https://plugins.gradle.org/m2"
  ];

  fetchArtifact = repositories: a:
    fetchurl {
      name = lib.strings.sanitizeDerivationName a.file;
      urls = map (r: "${r}/${a.path}") repositories;
      sha256 = a.sha256;
    };

  mkRepo = {
    artifacts,
    repositories ? defaultRepositories,
  }: let
    fetched = map (a: { inherit (a) path; src = fetchArtifact repositories a; }) artifacts;
  in
    runCommand "gradle-offline-repo" {
      passthru = { inherit fetched; };
    } (''
      mkdir -p $out
    ''
    + lib.concatMapStrings (f: ''
      mkdir -p "$out/${dirOf f.path}"
      ln -s ${f.src} "$out/${f.path}"
    '') fetched);
in {
  inherit defaultRepositories fetchArtifact mkRepo;
}
