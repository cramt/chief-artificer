# React Native Android apps: the pnpm backend lays out node_modules, the
# android backend runs Gradle offline, and this splits the build so a commit
# that only touches the app's JavaScript costs a Metro run instead of a
# native build.
#
#  - `native`: Gradle's assembleRelease with RN's bundle task (and
#    expo-updates' resources task) turned off, from `nativeSrc`: the app's
#    closure minus what only Metro reads (isJsOnly) and tests. A filtered
#    builtins.path is addressed by its content, so a JS-only commit gives the
#    same path and native stays cached.
#  - `bundle`: what those two tasks would have produced (Metro, hermesc,
#    expo-updates' manifest), run without Gradle.
#  - the app: native's APK with the bundle's assets added, realigned and
#    re-signed. Seconds.
#
# The bundle's images are Android resources, which only Gradle links, so they
# reach native as `bundleRes`, a fixed-output copy (bundleResHash): same
# images, same path, no native rebuild. A fixed-output path whose hash went
# stale is reused silently, so the app derivation diffs it against the
# bundle's and fails (printing the right hash) rather than ship old images.
#
# The Gradle lockfile records which nativeSrc it was taken at, in a comment.
# `lock` skips the half-hour online build while that still matches, and
# native refuses to build against a lockfile taken at another nativeSrc.
{ pkgs }: let
  inherit (pkgs) lib;
  pnpmBackend = import ../pnpm { inherit pkgs; };
  android = import ../android { inherit pkgs; };
  gradleBackend = import ../gradle { inherit pkgs; };

  under = dir: rel: dir == "." || rel == dir || lib.hasPrefix "${dir}/" rel;
  inApp = appPath: rel: if appPath == "." then rel else "${appPath}/${rel}";

  lockMarker = "chief-artificer/react-native: locked at native source ";

  # What the RN and Expo templates keep only Metro reads: the app's src/ and
  # app/ (expo-router), and the root component. Everything else in the
  # app (config, config plugins, native modules, assets) the native build
  # may read.
  defaultIsJsOnly = appPath: rel:
    builtins.any (d: under (inApp appPath d) rel) [ "src" "app" ]
    || builtins.elem rel (map (inApp appPath) [ "App.tsx" "App.ts" "App.jsx" "App.js" ]);

  isTest = rel:
    builtins.match "(.*/)?__tests__(/.*)?" rel != null
    || builtins.match ".*\\.(test|spec)\\.(ts|tsx|js|jsx|mjs|cjs)" rel != null;

  mkAndroidApp = {
    pname,
    version,
    # Workspace root (the dir with pnpm-lock.yaml).
    src,
    # The React Native app inside it.
    appPath ? ".",
    nodejs,
    # Defaults to the workspace's packageManager.
    pnpm ? null,
    # Extra pnpm.mkWorkspace arguments (rootSrc, prepareWorkspacePackages...).
    workspace ? {},
    # Root-relative paths outside the app's workspace closure that both
    # builds read (shared assets, a native lib's headers).
    include ? [],
    # Root-relative paths only the bundle reads (Metro config inputs). The
    # native build never sees them, so they can't trigger it.
    bundleInclude ? [],
    # Root-relative path -> bool: read only by Metro, so left out of
    # nativeSrc. A file the native build needs and this drops fails that
    # build outright.
    isJsOnly ? defaultIsJsOnly appPath,
    # Set for every step: prebuild, Gradle, Metro.
    env ? {},
    # null for a bare React Native app (android/ in the source), or
    # { template = <expo-template-bare-minimum tarball>; } to run
    # `expo prebuild` (once, from nativeSrc).
    expo ? null,
    # android.mkSdk's arguments.
    sdk,
    # android.mkGradleEnv's arguments (flags, env, jdk, gradle,
    # localArtifacts...). Gradle defaults to the one android/'s wrapper names
    # (the Expo template's, for Expo).
    gradle ? {},
    # Gradle's lockfile; written by `lock`. Defaults to android/'s own for a
    # bare app.
    verificationMetadata ? null,
    # Fixed-output hash of the bundle's Android resources; the app
    # derivation prints the right one when this is stale.
    bundleResHash,
    architectures ? [ "arm64-v8a" ],
    # Defaults to android/app/debug.keystore, as the templates' release
    # builds sign with.
    signing ? {},
    passthru ? {},
    meta ? {},
  }: let
    androidPath = inApp appPath "android";

    verificationMetadata' =
      if verificationMetadata != null then verificationMetadata
      else if expo == null then src + "/${androidPath}/gradle/verification-metadata.xml"
      else throw "chief-artificer/react-native: ${pname} runs expo prebuild, so its Gradle lockfile has no home in the source; pass verificationMetadata.";

    expoEnv = lib.optionalAttrs (expo != null) {
      # The sandbox has no network, and nothing here should prompt.
      EXPO_OFFLINE = "1";
      EXPO_NO_GIT_STATUS = "1";
      CI = "1";
    };
    env' = expoEnv // env;

    ws = pnpmBackend.mkWorkspace ({
        workspace = src;
        inherit nodejs;
        appSrc = _: bundleSrc;
        apps = [
          {
            name = pname;
            inherit version;
            path = appPath;
            # Gradle builds RN's plugin and every native library inside
            # node_modules, and Metro indexes it: both need it real.
            materializeNodeModules = true;
            buildEnv = env';
          }
        ];
      }
      // lib.optionalAttrs (pnpm != null) { inherit pnpm; }
      // workspace);
    app = ws.apps.${pname};

    closureSrc = extra: ws.srcFor { path = appPath; include = include ++ extra; };
    bundleSrc = closureSrc bundleInclude;

    nativeSrc = let
      closure = closureSrc [];
      lockfileRel = "${androidPath}/gradle/verification-metadata.xml";
    in
      builtins.path {
        path = closure;
        name = "${pname}-native-src";
        filter = path: type: let
          rel = lib.removePrefix "${toString closure}/" (toString path);
        in
          type == "directory"
          || baseNameOf rel == "package.json"
          || !(isJsOnly rel || isTest rel || rel == lockfileRel);
      };

    # android/ for Gradle: expo prebuild's output, or the source's own.
    prebuilt =
      if expo == null
      then nativeSrc + "/${androidPath}"
      else
        app.overrideAttrs {
          pname = "${pname}-prebuilt";
          version = "0";
          src = nativeSrc;
          buildPhase = ''
            runHook preBuild
            cd ${appPath}
            node_modules/.bin/expo prebuild --clean --platform android --no-install --template ${expo.template}
            runHook postBuild
          '';
          installPhase = "cp -r android $out";
        };

    # The template's wrapper, read without running a prebuild at eval time.
    expoTemplateAndroid = pkgs.runCommand "expo-template-gradle-wrapper" {} ''
      tar -xzf ${expo.template} package/android/gradle/wrapper/gradle-wrapper.properties
      mv package/android $out
    '';

    sdk' = android.mkSdk sdk;
    ndkEnv = lib.optionalAttrs ((sdk.ndk or []) != []) {
      # CMake projects of native modules look for it here as well as through
      # AGP's ndkVersion.
      ANDROID_NDK_ROOT = "${sdk'.root}/ndk/${builtins.head sdk.ndk}";
    };

    gradleEnv = android.mkGradleEnv (
      lib.optionalAttrs (expo != null) {
        gradle = gradleBackend.gradleFromWrapper {
          src = expoTemplateAndroid;
          jdk = gradle.jdk or null;
        };
        # Expo ships its modules precompiled, as a local-maven-repo inside
        # each expo-* package: Gradle reads those from node_modules, no
        # remote has them.
        localArtifacts = a: a.group == "host.exp.exponent" || lib.hasPrefix "expo.modules." a.group;
      }
      // gradle
      // {
        src = prebuilt;
        inherit sdk;
        verificationMetadata = verificationMetadata';
        tasks = [ "app:assembleRelease" ];
        flags = [ "-PreactNativeArchitectures=${lib.concatStringsSep "," architectures}" ] ++ (gradle.flags or []);
        env = env' // ndkEnv // (gradle.env or {});
        # Autolinking, codegen and the Expo settings plugin all run node.
        lockInputs = [ nodejs ] ++ (gradle.lockInputs or []);
      });

    # Puts android/ in place, writable, with the tasks `bundle` replaces
    # turned off. Disabled rather than excluded with -x: their outputs are
    # registered as generated source dirs, and AGP fails querying a task
    # that's not in the graph, where a skipped one leaves its dir empty.
    # Leaves the shell in android/.
    nativeSetupLines = ''
      ${if expo != null
        then "cp -r --no-preserve=mode ${prebuilt} ${androidPath}"
        else "chmod -R u+w ${androidPath}"}
      cat >> ${androidPath}/app/build.gradle <<'EOF'

      tasks.configureEach {
        if (it.name in ["createBundleReleaseJsAndAssets", "createReleaseUpdatesResources"]) it.enabled = false
      }
      EOF
      cd ${androidPath}
    '';

    # `lock` writes the marker right under the XML declaration; only the head
    # is matched, since a regex over a megabyte lockfile overflows Nix's stack.
    lockedAt = let
      m = builtins.match "[^\n]*\n<!-- ${lockMarker}([^ ]*) -->.*"
        (builtins.substring 0 512 (builtins.readFile verificationMetadata'));
    in
      if builtins.pathExists verificationMetadata' && m != null then builtins.head m else null;

    bundleRes = pkgs.runCommand "${pname}-bundle-res" {
      outputHashMode = "recursive";
      outputHashAlgo = "sha256";
      outputHash = bundleResHash;
    } "cp -r ${bundle}/res $out";

    native = app.overrideAttrs (old: {
      pname = "${pname}-native";
      version = "0";
      src = nativeSrc;
      nativeBuildInputs = old.nativeBuildInputs ++ [ gradleEnv.offlineGradle ];
      buildPhase = ''
        runHook preBuild
        if [[ ${lib.escapeShellArg (toString lockedAt)} != ${lib.escapeShellArg (baseNameOf nativeSrc)} ]]; then
          # Names nothing by store path: the lockfile's would be the whole
          # source's for a bare app, and move native on every edit.
          echo "error: the Gradle lockfile (verificationMetadata) was taken at native source '${toString lockedAt}', it's now ${baseNameOf nativeSrc}; run ${pname}'s lock" >&2
          exit 1
        fi
        ${nativeSetupLines}
        cp -r --no-preserve=mode ${bundleRes}/. app/src/main/res/
        gradle app:assembleRelease
        runHook postBuild
      '';
      installPhase = "cp app/build/outputs/apk/release/app-release.apk $out";
    });

    # RN's BundleHermesCTask and expo-updates' CreateUpdatesResourcesTask
    # with the arguments the templates' react {} blocks give them. A
    # build.gradle that sets any of those knobs would change these commands,
    # so that's an error until it's mirrored here.
    bundle = app.overrideAttrs {
      pname = "${pname}-bundle";
      buildPhase = ''
        runHook preBuild
        ${lib.optionalString (expo != null) "cp -r --no-preserve=mode ${prebuilt} ${androidPath}"}
        cd ${appPath}
        if grep -nE '^\s*(hermesFlags|extraPackagerArgs|bundleAssetName|bundleConfig|nodeExecutableAndArgs|debuggableVariants|entryFile|cliFile|bundleCommand|enableBundleCompression)\s*=' android/app/build.gradle |
          grep -vE 'resolveAppEntry|android.enableBundleCompression|@expo/cli|export:embed'; then
          echo "error: android/app/build.gradle sets a bundling knob above; chief-artificer/react-native doesn't mirror it" >&2
          exit 1
        fi

        ${if expo != null then ''
          entry=$(node -e "require('expo/scripts/resolveAppEntry')" "$PWD" android absolute)
          cli=$(node --print "require.resolve('@expo/cli', { paths: [require.resolve('expo/package.json')] })")
          command=export:embed
        '' else ''
          entry=index.js
          [ -e index.android.js ] && entry=index.android.js
          # Not in react-native's exports map; RN's Gradle plugin finds it
          # in the package dir too.
          cli=$(dirname "$(node --print "require.resolve('react-native/package.json')")")/cli.js
          command=bundle
        ''}
        hermesc=$(dirname "$(node --print "require.resolve('hermes-compiler/package.json', { paths: [require.resolve('react-native/package.json')] })")")/hermesc/linux64-bin/hermesc

        mkdir -p build/assets build/res build/maps
        node "$cli" "$command" --platform android --dev false --reset-cache \
          --entry-file "$entry" \
          --bundle-output build/assets/index.android.bundle \
          --assets-dest build/res \
          --sourcemap-output build/maps/index.android.bundle.packager.map \
          --minify false --verbose
        "$hermesc" -w -emit-binary -max-diagnostic-width=80 \
          -out build/index.android.bundle.hbc build/assets/index.android.bundle -O -output-source-map
        mv build/index.android.bundle.hbc build/assets/index.android.bundle

        if updates=$(node -e "console.log(require('path').dirname(require.resolve('expo-updates/package.json')))" 2>/dev/null); then
          node "$updates/utils/build/createUpdatesResources.js" android "$PWD" "$PWD/build/assets" all "$entry" production
        fi
        runHook postBuild
      '';
      installPhase = ''
        mkdir -p $out
        cp -r build/assets build/res $out/
      '';
    };

    # Re-records the lockfile: the release build, online, in a writable copy
    # of what native builds in. Usage: <pname>-lock <lockfile> [--force].
    lockTree = app.overrideAttrs {
      pname = "${pname}-lock-tree";
      version = "0";
      src = nativeSrc;
      buildPhase = ''
        runHook preBuild
        ${nativeSetupLines}
        runHook postBuild
      '';
      installPhase = ''
        cd "$NIX_BUILD_TOP/$sourceRoot"
        cp -a . $out
      '';
    };
    lock = pkgs.writeShellApplication {
      name = "${pname}-lock";
      runtimeInputs = [ pkgs.gnused ];
      text = ''
        dest=''${1:?usage: ${pname}-lock <verification-metadata.xml> [--force]}
        marker=${lib.escapeShellArg "<!-- ${lockMarker}${baseNameOf nativeSrc} -->"}
        if [[ ''${2:-} != --force ]] && [ -e "$dest" ] && grep -qF "$marker" "$dest"; then
          echo "$dest was taken at this native source already (${baseNameOf nativeSrc}); --force to redo it"
          exit 0
        fi
        dest=$(realpath "$dest")
        work=$(mktemp -d)
        trap 'chmod -R u+w "$work"; rm -rf "$work"' EXIT
        cp -a ${lockTree}/. "$work"
        chmod -R u+w "$work"
        cd "$work/${androidPath}"
        ${gradleEnv.lock}/bin/gradle-lock
        sed -i "1a $marker" gradle/verification-metadata.xml
        cp gradle/verification-metadata.xml "$dest"
        echo "wrote $dest"
      '';
    };

    buildTools = "${sdk'.root}/build-tools/${builtins.head sdk.buildTools}";
    keystore = signing.keystore or "${prebuilt}/app/debug.keystore";

    # Printed, and checked, by the app derivation.
    bundleResHashOf = pkgs.runCommand "${pname}-bundle-res-hash" {
      nativeBuildInputs = [ pkgs.nix ];
    } "nix-hash --type sha256 --sri ${bundle}/res > $out";
  in
    pkgs.stdenv.mkDerivation {
      inherit pname version;
      dontUnpack = true;
      nativeBuildInputs = [ pkgs.zip pkgs.jdk17_headless ];

      buildPhase = ''
        runHook preBuild
        if ! diff -r ${bundle}/res ${bundleRes} >&2; then
          echo "error: bundleResHash is stale; it's now $(cat ${bundleResHashOf})" >&2
          exit 1
        fi

        cp ${native} unsigned.apk
        chmod u+w unsigned.apk
        cp -r --no-preserve=mode ${bundle}/assets assets
        find assets -exec touch -d @315532800 {} +
        # RN keeps the bundle stored (enableBundleCompression defaults off)
        # so Hermes can map it in place; the rest deflates as AGP would.
        zip -X -0 unsigned.apk assets/*.bundle
        zip -X -r unsigned.apk assets -x 'assets/*.bundle'

        # Page-aligns the uncompressed .so files (16 KiB pages) as AGP does.
        ${buildTools}/zipalign -P 16 -f 4 unsigned.apk aligned.apk
        ${buildTools}/apksigner sign \
          --ks ${keystore} --ks-key-alias ${signing.alias or "androiddebugkey"} \
          --ks-pass pass:${signing.storePassword or "android"} --key-pass pass:${signing.keyPassword or "android"} \
          --out signed.apk aligned.apk
        ${buildTools}/apksigner verify signed.apk
        runHook postBuild
      '';

      installPhase = "cp signed.apk $out";
      dontFixup = true;

      passthru = {
        inherit native bundle bundleRes prebuilt nativeSrc bundleSrc gradleEnv lock lockTree;
        workspace = ws;
        sdk = sdk';
        bundleResHash = bundleResHashOf;
      } // passthru;

      inherit meta;
    };
in {
  inherit mkAndroidApp defaultIsJsOnly;
}
