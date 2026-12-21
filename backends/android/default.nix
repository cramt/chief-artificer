# Android apps: the gradle backend plus an SDK. Everything Gradle-side
# (lockfile, offline repo, wrapper-pinned Gradle) is the gradle backend's.
{ pkgs }: let
  inherit (pkgs) lib;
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
    # { nodeModules = "../node_modules"; } for a React Native app, relative to
    # the Gradle root. RN's settings include its Gradle plugin as a build, and
    # autolinking makes every native library a subproject at
    # <nodeModules>/<lib>/android; Gradle writes into all of them, and from
    # pnpm's node_modules they're read-only store paths. Which libraries are
    # native is only known once node_modules exists, so it's decided then.
    reactNative ? null,
    ...
  } @ args: let
    sdk' = mkSdk sdk;
    setup = sdkSetup sdk';
    rnPreamble = lib.optionalString (reactNative != null) (let
      nm = lib.escapeShellArg reactNative.nodeModules;
    in ''
      artificerMakeWritable ${nm}/@react-native/gradle-plugin
      for pkg in ${nm}/*/ ${nm}/@*/*/; do
        pkg=''${pkg%/}
        # react-native itself ships prebuilt AARs and isn't a subproject.
        [ "$(basename "$pkg")" = react-native ] && continue
        [ -d "$pkg/android" ] && artificerMakeWritable "$pkg"
      done
      # Metro resolves a module only from inside its watch folders, by real
      # path, and pnpm's node_modules really live in the store: one cell per
      # snapshot, the app's whole closure, reached through .pnpm. The app's
      # metro.config.js adds these to watchFolders.
      if [ -d ${nm}/.pnpm ]; then
        # Metro follows symlinks through its own file map, not realpath, so
        # each hop needs a watched root: the compose farm .pnpm points at,
        # the hoist farm behind every cell's node_modules fallback, and the
        # cells themselves.
        ARTIFICER_METRO_WATCH_FOLDERS=$(
          dirname "$(readlink -f ${nm}/.pnpm)"
          [ -e "$NIX_BUILD_TOP/.p2n-hoist" ] && dirname "$(dirname "$(readlink -f "$NIX_BUILD_TOP/.p2n-hoist")")"
          for e in ${nm}/.pnpm/*; do
            [ "$(basename "$e")" = node_modules ] && continue
            dirname "$(realpath "$e")"
          done | sort -u
        )
        export ARTIFICER_METRO_WATCH_FOLDERS
      fi
    '');
  in
    gradle.mkEnv (removeAttrs args [ "sdk" "reactNative" ] // {
      flags = setup.flags ++ flags;
      env = setup.env // env;
      preamble = setup.preamble + "\n" + rnPreamble + (args.preamble or "");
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
