# verification-metadata.xml → list of artifacts, via IFD (Nix can't read XML).
{
  runCommand,
  python3,
}: metadata:
builtins.fromJSON (builtins.readFile (runCommand "gradle-lockfile.json" {
    nativeBuildInputs = [ python3 ];
  } ''
    python3 ${./parser.py} ${metadata} > $out
  ''))
