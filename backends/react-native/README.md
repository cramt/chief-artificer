# react-native

React Native Android apps, bare or Expo, from the app's own lockfiles:
`pnpm-lock.yaml` for node_modules (the [pnpm](../pnpm/README.md) backend) and
Gradle's `verification-metadata.xml` for Maven dependencies (the
[android](../android/README.md) backend). No network in any build.

What this adds on top of those two is the split. A React Native release build
is two very different builds: a native one (Gradle, Kotlin, C++, R8; minutes
to half an hour) and a JS one (Metro and hermesc; a minute or two). Gradle
runs both, so an edit to one `.tsx` file reruns everything. Here they're
separate derivations:

| Part | Built from | Rebuilds when |
|---|---|---|
| `native` | `nativeSrc`: the app's closure minus `isJsOnly` files and tests | native code, config, a native dependency, or the lockfiles change |
| `bundle` | the app's closure plus `bundleInclude` | any JS changes |
| the app | `native` plus `bundle`'s assets, realigned and re-signed | either does (seconds) |

`nativeSrc` is a filtered `builtins.path`, addressed by its content. A
commit that only touches JS gives the same path, so `native` stays cached.
`checks.<system>.react-native-js-edit-skips-native` checks that on the
example.

## Usage

```nix
artificer.react-native.mkAndroidApp {
  pname = "my-app";
  version = "1.0.0";
  src = ./.;                       # the pnpm workspace root
  appPath = "apps/mobile";         # default "."
  nodejs = pkgs.nodejs_22;
  sdk = {
    acceptAndroidSdkLicense = true;
    platforms = [ "36" ];
    buildTools = [ "36.0.0" ];     # the first one also supplies zipalign and apksigner
    ndk = [ "27.1.12297006" ];
    cmake = [ "3.22.1" ];
  };
  bundleResHash = lib.fakeHash;    # build once; the error names the real hash
  # Expo: run `expo prebuild` from this template rather than keep android/.
  # expo.template = fetchurl { url = ".../expo-template-bare-minimum-58.0.40.tgz"; hash = "…"; };
  # verificationMetadata = ./verification-metadata.xml;   # required with expo
}
```

The result is the signed APK. Its passthru carries the parts (`native`,
`bundle`, `nativeSrc`, `prebuilt`, `gradleEnv`, `workspace`), `lock`, and
`bundleResHash`, a derivation whose output is the hash `bundleResHash`
should be.

| Argument | Default | |
|---|---|---|
| `isJsOnly` | the app's `src/`, `app/` and `App.*` | root-relative path → bool: files only Metro reads. A file Gradle or prebuild needs and this drops fails the native build outright. |
| `include` | `[]` | root-relative paths outside the app's workspace closure that both builds read |
| `bundleInclude` | `[]` | paths only the bundle reads (Metro config inputs) |
| `env` | `{}` | set for prebuild, Gradle and Metro |
| `gradle` | `{}` | `android.mkGradleEnv` arguments: `flags`, `env`, `jdk`, `gradle`, `localArtifacts`… |
| `architectures` | `[ "arm64-v8a" ]` | `reactNativeArchitectures` |
| `signing` | `android/app/debug.keystore` | `{ keystore, alias, storePassword, keyPassword }`. The keystore and passwords go into the store, so this is for public debug keys only. |
| `workspace` | `{}` | extra `pnpm.mkWorkspace` arguments |

For Expo apps, Gradle defaults to the version the template's wrapper names,
and Expo's precompiled modules (served from node_modules) are left out of the
offline Maven repo.

## Locking

`passthru.lock` runs the release build online in what `native` builds in and
has Gradle write the lockfile:

```bash
$(nix build --no-link --print-out-paths .#my-app.lock)/bin/my-app-lock android/gradle/verification-metadata.xml
```

The lockfile records the `nativeSrc` it was taken at, in a comment under the
XML declaration. `lock` does nothing while that still matches (`--force`
redoes it), and `native` refuses to build against a lockfile taken at another
`nativeSrc`. After a JS-only change there's nothing to re-lock.

## The bundle's images

Metro copies images into Android resources, which only Gradle links, so they
have to reach `native`. They go through `bundleRes`, a fixed-output copy
pinned by `bundleResHash`. The same images give the same path, so `native`
doesn't rebuild. A fixed-output path whose hash went stale would be reused
silently, so the app derivation diffs it against the bundle's and fails,
naming the new hash, rather than ship old images. Adding or changing an image
needs a `bundleResHash` bump and rebuilds `native`.

## What the bundle step mirrors

`bundle` runs what React Native's `createBundleReleaseJsAndAssets` and
expo-updates' `createReleaseUpdatesResources` would: the CLI's `bundle` (or
`expo export:embed`), hermesc with `-O -output-source-map`, and
expo-updates' `createUpdatesResources.js` when the app has expo-updates. If
`android/app/build.gradle` sets one of the `react {}` knobs that change those
commands (`hermesFlags`, `extraPackagerArgs`, `entryFile`…), the build fails
rather than produce a different bundle than Gradle would have.

## Limitations

- Release builds only, one APK (no ABI splits, no AAB).
- Source maps aren't kept.
- With pnpm's isolated layout, RN's tooling looks for
  `@react-native/gradle-plugin`, `@react-native/codegen` and
  `hermes-compiler` at the app root. The bare template needs them added as
  devDependencies (`hermes-compiler` at the version `react-native` pins).
