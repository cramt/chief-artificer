# Android apps: the gradle backend plus an SDK. Everything Gradle-side
# (lockfile, offline repo, wrapper-pinned Gradle) is gradle.mkProject's.
{ pkgs }: let
  inherit (pkgs) lib;
  gradle = import ../gradle { inherit pkgs; };
  mkSdk = import ./sdk.nix { inherit pkgs; };

  # What both the build and the lock step need to point AGP at the SDK.
  sdkSetup = sdk: {
    env = { ANDROID_HOME = sdk.root; ANDROID_SDK_ROOT = sdk.root; };
    gradleFlags = [ "-Pandroid.aapt2FromMavenOverride=${sdk.aapt2}" ];
  };

  mkApp = {
    # Passed to mkSdk: { acceptAndroidSdkLicense, platforms, buildTools, ndk?, cmake? }
    sdk,
    tasks ? [ "assembleDebug" ],
    gradleFlags ? [],
    ...
  } @ args: let
    sdk' = mkSdk sdk;
    setup = sdkSetup sdk';
  in
    gradle.mkProject (removeAttrs args [ "sdk" ] // {
      inherit tasks;
      gradleFlags = setup.gradleFlags ++ gradleFlags;
      lockEnv = setup.env // (args.lockEnv or {});
      env = setup.env // (args.env or {});

      preBuild = ''
        # AGP keeps its user state (debug keystore, analytics) here; the
        # default is under $HOME, which the sandbox doesn't have.
        export ANDROID_USER_HOME=$TMPDIR/android-user
      '' + (args.preBuild or "");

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
  inherit mkApp mkSdk sdkSetup;
}
