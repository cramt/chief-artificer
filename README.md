# chief-artificer

Turns a project's own lockfile into Nix derivations, without running the
ecosystem's package manager at build time. One backend per ecosystem. Every
backend aims for the same things:

- **The lockfile is the input.** No second lockfile, no hand-maintained hash
  list, no `vendorHash`-style blob that has to be bumped on every dependency
  change.
- **Fetch per dependency, content-addressed.** One fixed-output fetch per
  locked artifact, using the hash the lockfile already records. Nothing
  needs network inside a build.
- **Cache per dependency.** Bumping one dependency rebuilds what depends on
  it and nothing else.
- **Scope per build.** In a monorepo, each output sees only its own closure,
  so touching one app doesn't invalidate another.
- **Fail loudly.** A dependency that can't be fetched reproducibly is an
  eval-time error naming it, never a silent drop.

Named after Urza, Chief Artificer.

## Backends

| Backend | Input | Entry point | Docs |
|---|---|---|---|
| `cargo` | `Cargo.lock` v3/v4 | `cargo.mkWorkspace` | [backends/cargo](backends/cargo/README.md) |
| `pnpm` | `pnpm-lock.yaml` v9 (pnpm 9–12) | `pnpm.mkWorkspace` | [backends/pnpm](backends/pnpm/README.md) |
| `gradle` | `gradle/verification-metadata.xml` | `gradle.mkProject` | [backends/gradle](backends/gradle/README.md) |
| `android` | same as gradle, plus an SDK | `android.mkApp` | [backends/android](backends/android/README.md) |
| `react-native` | pnpm's and gradle's, together | `react-native.mkAndroidApp` | [backends/react-native](backends/react-native/README.md) |

## Examples

`examples/react-native-hello` is the React Native CLI template (RN 0.89),
built into a release APK by the react-native backend, offline. An `App.tsx`
edit rebuilds the JS bundle, not the native app:

```bash
nix build .#example-react-native-hello
```

## Usage

```nix
{
  inputs = {
    chief-artificer.url = "github:cramt/chief-artificer";
    chief-artificer.inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs = { chief-artificer, ... }: let
    system = "x86_64-linux";
    artificer = chief-artificer.lib.${system};
  in {
    packages.${system}.web = (artificer.pnpm.mkWorkspace {
      workspace = ./.;
      apps = [ { name = "web"; path = "apps/web"; } ];
    }).apps.web;
  };
}
```

Each backend sits under `lib.${system}.<backend>`. The overlay exposes the
same set as `pkgs.chief-artificer`.

## Layout

```
backends/
  default.nix        registry: backend name -> directory
  <backend>/
    default.nix      { pkgs } -> public API
    checks.nix       { pkgs } -> checks, surfaced as checks.<system>.<backend>-<name>
    README.md        user docs for that ecosystem
```

To add a backend, add a directory with those two files and one line in
`backends/default.nix`. `nix flake check` runs every backend's checks.

## Migrating from pnpm2nix

| pnpm2nix | chief-artificer |
|---|---|
| `inputs.pnpm2nix.url = "github:cramt/pnpm2nix"` | `inputs.chief-artificer.url = "github:cramt/chief-artificer"` |
| `lib.${system}.mkPnpmWorkspace` | `lib.${system}.pnpm.mkWorkspace` |
| `lib.${system}.mkPnpm`, `lockfile`, `fetch`, … | `lib.${system}.pnpm.mkPnpm`, `pnpm.lockfile`, … |
| overlay `pkgs.pnpm2nix-cramt` | overlay `pkgs.chief-artificer.pnpm` |

The arguments and return values of `mkWorkspace` haven't changed.

## License

MIT
