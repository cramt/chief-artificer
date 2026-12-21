# One Gradle build as a derivation: mkEnv's offline gradle, `gradle <tasks>`.
{
  lib,
  stdenv,
  mkEnv,
}: {
  pname,
  version ? "0.0.0",
  src,
  tasks ? [ "build" ],
  nativeBuildInputs ? [],
  ...
} @ args: let
  envArgNames = [ "verificationMetadata" "jdk" "gradle" "repositories" "gradleFlags" "gradleEnv" "gradlePreamble" "lockInputs" ];
  gradleEnv = mkEnv ({
    inherit src tasks;
    flags = args.gradleFlags or [];
    env = args.gradleEnv or {};
    preamble = args.gradlePreamble or "";
  } // lib.filterAttrs (n: _: builtins.elem n [ "verificationMetadata" "jdk" "gradle" "repositories" "lockInputs" ]) args);
in
  stdenv.mkDerivation (removeAttrs args (envArgNames ++ [ "tasks" ]) // {
    inherit pname version src;
    nativeBuildInputs = [ gradleEnv.offlineGradle ] ++ nativeBuildInputs;

    buildPhase = args.buildPhase or ''
      runHook preBuild
      gradle ${lib.escapeShellArgs tasks}
      runHook postBuild
    '';

    passthru = (args.passthru or {}) // {
      inherit gradleEnv;
      inherit (gradleEnv) gradle repo artifacts offlineGradle lock;
    };
  })
