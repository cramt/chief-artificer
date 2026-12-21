# chief-artificer: android backend

Android apps on top of the [gradle backend](../gradle/README.md). The lockfile,
offline repo and wrapper-pinned Gradle are the same. This backend adds the SDK
and the two places AGP would otherwise reach outside the sandbox.

## Usage

```nix
artificer.android.mkApp {
  pname = "my-app";
  src = ./.;
  sdk = {
    acceptAndroidSdkLicense = true;   # required, see below
    platforms = [ "35" ];             # compileSdk
    buildTools = [ "35.0.0" ];        # buildToolsVersion; the first one supplies aapt2
    # ndk = [ "27.1.12297006" ];      # ndkVersion, for native code
    # cmake = [ "3.22.1" ];
  };
  # tasks = [ "assembleDebug" ];      # default
}
```

`$out` holds every `.apk`/`.aab` under `*/build/outputs/`. Every other
argument is `gradle.mkProject`'s, so `installPhase`, `tasks`, `gradleFlags` and
`passthru.lock` all work as documented there. `passthru.sdk` is the composed SDK.

Lock with the same tasks the build runs:

```bash
nix run .#my-app.lock
```

## What it adds over gradle.mkProject

- **SDK** from nixpkgs' `androidenv`, exported as `ANDROID_HOME` to both the
  build and the lock step. The SDK is unfree and under Google's license.
  Nothing accepts it for you: without `acceptAndroidSdkLicense = true` the
  build throws. With it, the backend allows unfree for androidenv's packages
  only (matched on their shared `meta.homepage`), not for anything else.
- **aapt2**: AGP downloads aapt2 from Google's Maven as a generic-linux
  binary, which runs neither on NixOS nor in the sandbox. Both the build and
  the lock step pass `-Pandroid.aapt2FromMavenOverride` pointing at the
  build-tools copy, which nixpkgs patches.
- **`ANDROID_USER_HOME`** goes to a writable temp dir, since AGP writes its
  debug keystore and analytics state there.

## React Native

An RN app's Gradle build needs node_modules, so it runs inside the pnpm
backend's app build. `mkGradleEnv` gives that build an offline `gradle`
with the SDK baked in:

```nix
gradleEnv = artificer.android.mkGradleEnv {
  src = ./android;                     # the Gradle root
  sdk = { acceptAndroidSdkLicense = true; platforms = [ "37.0" ]; buildTools = [ "37.0.0" ]; ndk = [ "…" ]; cmake = [ "3.22.1" ]; };
  tasks = [ "assembleRelease" ];
  lockInputs = [ pkgs.nodejs_22 ];     # autolinking and bundling run node
  reactNative.nodeModules = "../node_modules";
};
artificer.pnpm.mkWorkspace {
  workspace = ./.;
  apps = [ { name = "app"; path = "."; script = "build:android";   # cd android && gradle assembleRelease
             distDir = "android/app/build/outputs/apk/release"; } ];
  extraNativeBuildInputs = [ gradleEnv.offlineGradle ];
}
```

`reactNative` covers what pnpm's store-backed node_modules breaks:

- RN's Gradle plugin (an included build) and every autolinked library with an
  `android/` dir are Gradle projects Gradle writes into. They get writable
  copies before Gradle starts.
- Metro only resolves files inside its watch folders, following symlinks
  through its own file map. The backend exports
  `ARTIFICER_METRO_WATCH_FOLDERS`: the compose farm, the hoist farm and every
  cell of the app's closure. The app's `metro.config.js` has to add them:

  ```js
  watchFolders: (process.env.ARTIFICER_METRO_WATCH_FOLDERS ?? '').split('\n').filter(Boolean),
  ```

  Outside Nix it's unset, so nothing changes.

With pnpm's isolated layout, the RN tooling looks for a few packages at the
app root that are only there as direct dependencies. Add
`@react-native/gradle-plugin`, `@react-native/codegen` and `hermes-compiler`
(the version `react-native` pins) as devDependencies.

[examples/react-native-hello](../../examples/react-native-hello) is the CLI
template built this way: `nix build .#example-react-native-hello`.

## Limitations

- **The debug keystore is generated per build**, so debug APK signatures
  differ between builds. Sign release builds with your own key.
- **SDK versions are declared twice**, once in `build.gradle` and once in
  `sdk`. AGP's error names the missing component when they disagree.
