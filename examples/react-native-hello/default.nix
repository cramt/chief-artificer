# React Native hello world, as produced by `@react-native-community/cli init`,
# built into a release APK by the react-native backend: pnpm lays out
# node_modules from pnpm-lock.yaml, Gradle builds the native app offline from
# android/gradle/verification-metadata.xml, and Metro builds the JS bundle on
# its own, so an App.tsx edit doesn't rebuild the native side.
{
  pkgs,
  artificer,
  # This file and the README aren't the app's. (react-native's checks pass
  # edited copies.)
  src ? pkgs.lib.fileset.toSource {
    root = ./.;
    fileset = pkgs.lib.fileset.difference ./. (pkgs.lib.fileset.unions [ ./default.nix ./README.md ]);
  },
}: let
  inherit (pkgs) lib;
in
  artificer.react-native.mkAndroidApp {
    pname = "react-native-hello";
    version = "0.0.1";
    inherit src;
    nodejs = pkgs.nodejs_22;
    sdk = {
      acceptAndroidSdkLicense = true;
      # Mirrors android/build.gradle's ext block. 36 is for
      # react-native-safe-area-context, which pins its own build-tools.
      # The first buildTools entry supplies aapt2, zipalign and apksigner.
      platforms = [ "37.0" "36" ];
      buildTools = [ "37.0.0" "36.0.0" ];
      ndk = [ "28.2.13676358" ];
      cmake = [ "3.22.1" ];
    };
    # The template builds all four ABIs; phones and the x86_64 emulator are
    # what anyone runs, and each ABI is a full native build.
    architectures = [ "arm64-v8a" "x86_64" ];
    bundleResHash = "sha256-cy0oYflQZEAqJPiNSBCObmdHURQV5kPylfjZYYYWprk=";
  }
