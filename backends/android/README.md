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

Use the [react-native](../react-native/README.md) backend, which builds on
`mkGradleEnv` and keeps JS edits from rebuilding the native app.
`mkGradleEnv` is the piece to use directly for any other build whose Gradle
has to run inside another derivation: it gives that derivation an offline
`gradle` with the SDK baked in (`offlineGradle`) and a `lock` script.

## Limitations

- **The debug keystore is generated per build**, so debug APK signatures
  differ between builds. Sign release builds with your own key.
- **SDK versions are declared twice**, once in `build.gradle` and once in
  `sdk`. AGP's error names the missing component when they disagree.
