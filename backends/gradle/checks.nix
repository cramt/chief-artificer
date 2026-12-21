{ pkgs }: let
  backend = import ./. { inherit pkgs; };
  hello = backend.mkProject {
    pname = "hello-java";
    src = ./tests/hello-java;
    tasks = [ "installDist" "shadowJar" ];
    installPhase = ''
      mkdir -p $out
      cp -r build/install/hello-java/. $out/
      cp build/libs/hello-java-all.jar $out/
    '';
  };
in {
  # Offline build from the project's verification-metadata.xml, then run both
  # outputs: the start script (plain classpath) and the shadow jar.
  hello-java = pkgs.runCommand "hello-java-check" { nativeBuildInputs = [ hello.gradle.jdk ]; } ''
    want="Hello from chief-artificer"
    [ "$(JAVA_HOME=${hello.gradle.jdk} ${hello}/bin/hello-java)" = "$want" ]
    [ "$(java -jar ${hello}/hello-java-all.jar)" = "$want" ]
    touch $out
  '';
  parser-rejects-missing-hash = pkgs.runCommand "parser-rejects-missing-hash" {
    nativeBuildInputs = [ pkgs.python3 ];
  } ''
    if err=$(python3 ${./parser.py} ${./tests/missing-sha256.xml} 2>&1); then
      echo "FAIL: parsed a component without sha256"; exit 1
    fi
    grep -q "com.example:nohash:1.0 nohash-1.0.jar" <<<"$err" || { echo "FAIL: $err"; exit 1; }
    touch $out
  '';
}
