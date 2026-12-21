# Android apps: the gradle backend plus an SDK. Everything Gradle-side
# (lockfile, offline repo, wrapper-pinned Gradle) is the gradle backend's.
{ pkgs }: let
  gradle = import ../gradle { inherit pkgs; };
  mkSdk = import ./sdk.nix { inherit pkgs; };

  # What both the build and the lock step need to point AGP at the SDK.
  sdkSetup = sdk: {
    env = {
      ANDROID_HOME = sdk.root;
      ANDROID_SDK_ROOT = sdk.root;
    };
    # AGP fetches aapt2 from Google's Maven as a generic-linux binary that
    # runs neither on NixOS nor in the sandbox; the SDK's copy is patched.
    flags = [ "-Pandroid.aapt2FromMavenOverride=${sdk.aapt2}" ];
    # AGP keeps user state (debug keystore, analytics) here; the default is
    # under $HOME, which the sandbox doesn't have.
    preamble = ''export ANDROID_USER_HOME="''${ANDROID_USER_HOME:-''${TMPDIR:-/tmp}/android-user}"'';
  };

  # gradle.mkEnv with the SDK wired in, for builds whose Gradle runs inside
  # another derivation (a React Native app's pnpm build).
  mkGradleEnv = {
    # Passed to mkSdk: { acceptAndroidSdkLicense, platforms, buildTools, ndk?, cmake? }
    sdk,
    flags ? [],
    env ? {},
    ...
  } @ args: let
    sdk' = mkSdk sdk;
    setup = sdkSetup sdk';
  in
    gradle.mkEnv (removeAttrs args [ "sdk" ] // {
      flags = setup.flags ++ flags;
      env = setup.env // env;
      preamble = setup.preamble + "\n" + (args.preamble or "");
    })
    // { sdk = sdk'; };

  mkApp = {
    sdk,
    tasks ? [ "assembleDebug" ],
    ...
  } @ args: let
    sdk' = mkSdk sdk;
    setup = sdkSetup sdk';
  in
    gradle.mkProject (removeAttrs args [ "sdk" ] // {
      inherit tasks;
      gradleFlags = setup.flags ++ (args.gradleFlags or []);
      gradleEnv = setup.env // (args.gradleEnv or {});
      gradlePreamble = setup.preamble + "\n" + (args.gradlePreamble or "");

      installPhase = args.installPhase or ''
        runHook preInstall
        mkdir -p $out
        find . -path '*/build/outputs/*' \( -name '*.apk' -o -name '*.aab' \) \
          -exec cp -t $out {} +
        [ -n "$(ls $out)" ] || { echo "chief-artificer/android: no .apk/.aab produced" >&2; exit 1; }
        runHook postInstall
      '';

      passthru = (args.passthru or {}) // { sdk = sdk'; };
    });
in {
  inherit mkApp mkGradleEnv mkSdk sdkSetup;
}
