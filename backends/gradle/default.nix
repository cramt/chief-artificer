{ pkgs }: let
  inherit (pkgs) lib;
  gradleLib = pkgs.callPackage ./gradle.nix {};
  repoLib = pkgs.callPackage ./repo.nix {};
  lockfile = pkgs.callPackage ./lockfile.nix {};

  # `gradle` on PATH that only ever talks to the offline repo. Everything a
  # build needs to run Gradle in the sandbox, as one input: drop it into any
  # derivation's nativeBuildInputs (the android backend and an RN app's pnpm
  # build both do).
  mkOfflineGradle = {
    gradle,
    repo,
  }:
    pkgs.writeShellScriptBin "gradle" ''
      export ARTIFICER_MAVEN_REPO=${repo}
      export GRADLE_USER_HOME="''${GRADLE_USER_HOME:-''${TMPDIR:-/tmp}/gradle-home}"
      # native-platform unpacks its .so files here; the default is under $HOME.
      export GRADLE_OPTS="-Dorg.gradle.native.dir=''${TMPDIR:-/tmp}/gradle-native ''${GRADLE_OPTS:-}"
      exec ${gradle}/bin/gradle --offline --no-daemon --console=plain \
        --init-script ${./offline.init.gradle} "$@"
    '';

  # The lock step: run the same tasks online against a throwaway Gradle home
  # and have Gradle write gradle/verification-metadata.xml itself.
  mkLockScript = {
    gradle,
    tasks,
    gradleFlags ? [],
    runtimeEnv ? {},
  }:
    pkgs.writeShellApplication {
      name = "gradle-lock";
      inherit runtimeEnv;
      text = ''
        home=$(mktemp -d)
        trap 'rm -rf "$home"' EXIT
        GRADLE_USER_HOME=$home ${gradle}/bin/gradle --no-daemon --console=plain \
          --no-configuration-cache --rerun-tasks \
          --write-verification-metadata sha256 \
          ${lib.escapeShellArgs (gradleFlags ++ tasks)} "$@"
        echo "wrote gradle/verification-metadata.xml"
      '';
    };

  mkProject = pkgs.callPackage ./project.nix {
    inherit gradleLib repoLib lockfile mkOfflineGradle mkLockScript;
  };
in {
  inherit mkProject mkOfflineGradle mkLockScript lockfile;
  inherit (gradleLib) mkGradle gradleFromWrapper readWrapperVersion;
  inherit (repoLib) mkRepo defaultRepositories;
}
