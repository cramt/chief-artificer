{ pkgs }: let
  backend = import ./. { inherit pkgs; };
  hello = backend.mkApp {
    pname = "hello-android";
    src = ./tests/hello-android;
    sdk = {
      acceptAndroidSdkLicense = true;
      platforms = [ "35" ];
      buildTools = [ "35.0.0" ];
    };
  };
in {
  # Offline APK build, then read the APK back with the SDK's own aapt2.
  hello-android = pkgs.runCommand "hello-android-check" {} ''
    badging=$(${hello.sdk.aapt2} dump badging ${hello}/app-debug.apk)
    grep -q "package: name='dev.artificer.hello'" <<<"$badging"
    grep -q "launchable-activity: name='dev.artificer.hello.MainActivity'" <<<"$badging"
    touch $out
  '';
}
