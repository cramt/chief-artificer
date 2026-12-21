# Android SDK from nixpkgs' androidenv, gated on an explicit license opt-in.
#
# The SDK is unfree and ships under Google's license, which only the user can
# accept. nixpkgs reads both decisions from `pkgs.config`; rather than make
# every consumer re-import nixpkgs, `acceptAndroidSdkLicense = true` here
# re-imports it once with exactly those two settings.
{ pkgs }: {
  acceptAndroidSdkLicense ? false,
  platforms,
  buildTools,
  ndk ? [],
  cmake ? [],
}:
if acceptAndroidSdkLicense != true
then
  throw ''
    chief-artificer/android: the Android SDK is unfree and under Google's
    license. Pass `acceptAndroidSdkLicense = true;` to accept it
    (https://developer.android.com/studio/terms).
  ''
else let
  sdkPkgs = import pkgs.path {
    inherit (pkgs.stdenv.hostPlatform) system;
    config = {
      android_sdk.accept_license = true;
      # Every androidenv package carries androidenv's shared meta; nothing
      # else in nixpkgs gets unfree allowed by this.
      allowUnfreePredicate = pkg:
        (pkg.meta.homepage or null) == "https://developer.android.com/tools";
    };
  };
  composed = sdkPkgs.androidenv.composeAndroidPackages {
    platformVersions = platforms;
    buildToolsVersions = buildTools;
    includeNDK = ndk != [];
    ndkVersions = ndk;
    includeCmake = cmake != [];
    cmakeVersions = cmake;
    includeEmulator = false;
    includeSystemImages = false;
    includeSources = false;
  };
  sdk = composed.androidsdk;
  root = "${sdk}/libexec/android-sdk";
in {
  inherit sdk root composed;
  # AGP fetches aapt2 from Maven as a generic-linux binary that can't run on
  # NixOS or in the sandbox; the SDK's build-tools copy is patched for both.
  aapt2 = "${root}/build-tools/${builtins.head buildTools}/aapt2";
}
