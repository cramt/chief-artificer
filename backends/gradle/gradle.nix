# Gradle distribution pinned by the project's own wrapper, the way the pnpm
# backend reads `packageManager`: gradle/wrapper/gradle-wrapper.properties
# names the version, data/gradle-versions.json supplies the hash (refresh via
# scripts/update-versions.mjs). Packaging (native-platform patchelf, JAVA_HOME
# wrapper) is nixpkgs' own mkGradle.
{
  lib,
  gradle-packages,
  jdk17,
  jdk21,
}: let
  versionsFile = ./data/gradle-versions.json;
  versions = builtins.fromJSON (builtins.readFile versionsFile);

  # Gradle 8.5 is the first that runs on 21; older ones get the previous LTS.
  defaultJdkFor = version:
    if lib.versionAtLeast version "8.5"
    then jdk21
    else jdk17;

  mkGradle = {
    version,
    jdk ? defaultJdkFor version,
  }: let
    sha256 =
      versions.${version}
        or (throw ''
        chief-artificer/gradle: Gradle "${version}" is not in data/gradle-versions.json.
        Refresh the version list:
          node backends/gradle/scripts/update-versions.mjs
      '');
  in
    gradle-packages.mkGradle {
      inherit version;
      hash = "sha256:${sha256}";
      defaultJava = jdk;
    };

  # distributionUrl=https\://services.gradle.org/distributions/gradle-8.14.3-bin.zip
  # → "8.14.3". `-all` distributions carry the same Gradle; we always fetch -bin.
  readWrapperVersion = src: let
    file = src + "/gradle/wrapper/gradle-wrapper.properties";
    lines = lib.splitString "\n" (builtins.readFile file);
    urlLine = lib.findFirst (l: lib.hasPrefix "distributionUrl=" l) null lines;
    m =
      if urlLine == null
      then null
      else builtins.match ".*gradle-([0-9][^-]*)-(bin|all)\\.zip.*" urlLine;
  in
    if !builtins.pathExists file
    then throw "chief-artificer/gradle: ${toString file} not found; pass `gradle` explicitly."
    else if m == null
    then throw "chief-artificer/gradle: no distributionUrl with a version in ${toString file}."
    else builtins.head m;

  gradleFromWrapper = {
    src,
    jdk ? null,
  }: let
    version = readWrapperVersion src;
  in
    mkGradle ({inherit version;} // lib.optionalAttrs (jdk != null) {inherit jdk;});
in {
  inherit mkGradle readWrapperVersion gradleFromWrapper versions defaultJdkFor;
}
