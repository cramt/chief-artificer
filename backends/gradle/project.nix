# One Gradle build as a derivation: wrapper-pinned Gradle, artifacts from the
# project's verification-metadata.xml, `gradle --offline <tasks>`.
{
  lib,
  stdenv,
  gradleLib,
  repoLib,
  lockfile,
  mkOfflineGradle,
  mkLockScript,
}: {
  pname,
  version ? "0.0.0",
  src,
  verificationMetadata ? src + "/gradle/verification-metadata.xml",
  jdk ? null,
  gradle ? gradleLib.gradleFromWrapper { inherit src jdk; },
  repositories ? repoLib.defaultRepositories,
  tasks ? [ "build" ],
  gradleFlags ? [],
  # Env the lock script runs with (an SDK path, say); the build gets the same
  # through `env`/the derivation itself.
  lockEnv ? {},
  nativeBuildInputs ? [],
  ...
} @ args: let
  artifacts =
    if builtins.pathExists verificationMetadata
    then lockfile verificationMetadata
    else
      throw ''
        chief-artificer/gradle: ${toString verificationMetadata} not found.
        Generate it from the project root with the lock script:
          nix run .#<this package>.lock
      '';
  repo = repoLib.mkRepo { inherit artifacts repositories; };
  offlineGradle = mkOfflineGradle { inherit gradle repo; };
  lock = mkLockScript {
    inherit gradle tasks gradleFlags;
    runtimeEnv = lockEnv;
  };
in
  stdenv.mkDerivation (removeAttrs args [
    "verificationMetadata" "jdk" "gradle" "repositories" "tasks" "gradleFlags" "lockEnv"
  ] // {
    inherit pname version src;
    nativeBuildInputs = [ offlineGradle ] ++ nativeBuildInputs;

    buildPhase = args.buildPhase or ''
      runHook preBuild
      gradle ${lib.escapeShellArgs (gradleFlags ++ tasks)}
      runHook postBuild
    '';

    passthru = (args.passthru or {}) // {
      inherit gradle repo artifacts offlineGradle lock;
    };
  })
