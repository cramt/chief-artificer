# React Native hello world, as produced by `@react-native-community/cli init`,
# built into a release APK by two backends: pnpm lays out node_modules from
# pnpm-lock.yaml, and android runs the app's Gradle build inside that,
# offline, from android/gradle/verification-metadata.xml.
{
  pkgs,
  artificer,
}: let
  nodejs = pkgs.nodejs_22;

  gradleEnv = artificer.android.mkGradleEnv {
    src = ./android;
    sdk = {
      acceptAndroidSdkLicense = true;
      # Mirrors android/build.gradle's ext block. 36 is for
      # react-native-safe-area-context, which pins its own build-tools.
      # The first buildTools entry supplies aapt2.
      platforms = [ "37.0" "36" ];
      buildTools = [ "37.0.0" "36.0.0" ];
      ndk = [ "28.2.13676358" ];
      cmake = [ "3.22.1" ];
    };
    tasks = [ "assembleRelease" ];
    # The template builds all four ABIs; phones and the x86_64 emulator are
    # what anyone runs, and each ABI is a full native build.
    flags = [ "-PreactNativeArchitectures=arm64-v8a,x86_64" ];
    # Autolinking and the JS bundle both shell out to node.
    lockInputs = [ nodejs ];
  };

  workspace = artificer.pnpm.mkWorkspace {
    workspace = ./.;
    inherit nodejs;
    apps = [
      {
        name = "react-native-hello";
        path = ".";
        script = "build:android";
        distDir = "android/app/build/outputs/apk/release";
        # Gradle builds RN's plugin and every native library in place, and
        # Metro indexes node_modules: both need it real and inside the build.
        materializeNodeModules = true;
      }
    ];
    extraNativeBuildInputs = [ gradleEnv.offlineGradle ];
  };
in {
  apk = workspace.apps.react-native-hello;
  inherit gradleEnv workspace;
}
