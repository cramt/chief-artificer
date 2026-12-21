{ pkgs }: let
  inherit (pkgs) lib;
  gradleLib = pkgs.callPackage ./gradle.nix {};
  repoLib = pkgs.callPackage ./repo.nix {};
  lockfile = pkgs.callPackage ./lockfile.nix {};

  exportEnv = env:
    lib.concatStrings (lib.mapAttrsToList (k: v: "export ${k}=${lib.escapeShellArg v}\n") env);

  # `gradle` on PATH that only ever talks to the offline repo, with `flags`
  # and `env` baked in. Everything a build needs to run Gradle in the sandbox,
  # as one input: drop it into any derivation's nativeBuildInputs.
  mkOfflineGradle = {
    gradle,
    repo,
    flags ? [],
    env ? {},
    # Shell run before Gradle, for env that depends on the build ($TMPDIR).
    preamble ? "",
  }:
    pkgs.writeShellScriptBin "gradle" ''
      ${exportEnv env}
      ${preamble}
      export ARTIFICER_MAVEN_REPO=${repo}
      export GRADLE_USER_HOME="''${GRADLE_USER_HOME:-''${TMPDIR:-/tmp}/gradle-home}"
      # native-platform unpacks its .so files here; the default is under $HOME.
      export GRADLE_OPTS="-Dorg.gradle.native.dir=''${TMPDIR:-/tmp}/gradle-native ''${GRADLE_OPTS:-}"
      exec ${gradle}/bin/gradle --offline --no-daemon --console=plain \
        --init-script ${./offline.init.gradle} ${lib.escapeShellArgs flags} "$@"
    '';

  # The lock step: run the same tasks online against a throwaway Gradle home
  # and have Gradle write gradle/verification-metadata.xml itself. Run it
  # from the Gradle root (the dir with settings.gradle).
  mkLockScript = {
    gradle,
    tasks,
    flags ? [],
    env ? {},
    runtimeInputs ? [],
  }:
    pkgs.writeShellApplication {
      name = "gradle-lock";
      runtimeEnv = env;
      inherit runtimeInputs;
      text = ''
        home=$(mktemp -d)
        trap 'rm -rf "$home"' EXIT
        GRADLE_USER_HOME=$home ${gradle}/bin/gradle --no-daemon --console=plain \
          --no-configuration-cache --rerun-tasks \
          --write-verification-metadata sha256 \
          ${lib.escapeShellArgs (flags ++ tasks)} "$@"
        echo "wrote gradle/verification-metadata.xml"
      '';
    };

  # Everything about running one Gradle root offline, without deciding what
  # derivation it runs in: mkProject uses it for a plain Gradle build, and an
  # RN app's pnpm build puts `offlineGradle` on its PATH.
  mkEnv = {
    # Gradle root: holds settings.gradle(.kts), gradle/wrapper, and the lockfile.
    src,
    verificationMetadata ? src + "/gradle/verification-metadata.xml",
    jdk ? null,
    gradle ? gradleLib.gradleFromWrapper { inherit src jdk; },
    repositories ? repoLib.defaultRepositories,
    # Tasks the lock step runs; resolve the same set the build will.
    tasks ? [ "build" ],
    # Baked into both the offline gradle and the lock step.
    flags ? [],
    env ? {},
    preamble ? "",
    # Extra tools the lock step needs on PATH (node, for RN autolinking).
    lockInputs ? [],
    # JDKs Gradle may pick for `jvmToolchain(n)`. Online, Gradle downloads a
    # missing one from foojay, which the lockfile never records, so the lock
    # would pass and the offline build fail. Both get exactly these instead,
    # with auto-download off.
    javaToolchains ? [ pkgs.jdk17 pkgs.jdk21 ],
    # Paths (relative to the Gradle root) that Gradle writes into but that
    # may be read-only store paths at build time: an includeBuild out of
    # node_modules, say. Each is replaced with a writable copy first.
    writableDirs ? [],
  }: let
    # `artificerMakeWritable <dir>` is defined for every preamble, so a
    # backend building on this one (android's React Native support) can use
    # it on paths it only learns at build time.
    materialize = ''
      artificerMakeWritable() {
        if [ -e "$1" ] && [ ! -w "$(realpath "$1")" ]; then
          local tmp
          tmp=$(mktemp -d)
          cp -rL --no-preserve=mode "$1"/. "$tmp"
          rm -rf "$1"
          mv "$tmp" "$1"
        fi
      }
    '' + lib.concatMapStrings (d: "artificerMakeWritable ${lib.escapeShellArg d}\n") writableDirs;
    toolchainFlags = [
      "-Porg.gradle.java.installations.auto-download=false"
      "-Porg.gradle.java.installations.auto-detect=false"
      "-Porg.gradle.java.installations.paths=${lib.concatMapStringsSep "," (j: j.home or "${j}") javaToolchains}"
    ];
    flags' = toolchainFlags ++ flags;
    artifacts =
      if builtins.pathExists verificationMetadata
      then lockfile verificationMetadata
      else
        throw ''
          chief-artificer/gradle: ${toString verificationMetadata} not found.
          Generate it by running this env's `lock` from the Gradle root.
        '';
    repo = repoLib.mkRepo { inherit artifacts repositories; };
  in {
    inherit gradle repo artifacts tasks env;
    flags = flags';
    offlineGradle = mkOfflineGradle {
      inherit gradle repo env;
      flags = flags';
      preamble = materialize + preamble;
    };
    lock = mkLockScript {
      inherit gradle tasks env;
      flags = flags';
      runtimeInputs = lockInputs;
    };
  };

  mkProject = pkgs.callPackage ./project.nix { inherit mkEnv; };
in {
  inherit mkEnv mkProject mkOfflineGradle mkLockScript lockfile;
  inherit (gradleLib) mkGradle gradleFromWrapper readWrapperVersion;
  inherit (repoLib) mkRepo defaultRepositories;
}
