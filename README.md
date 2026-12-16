# pnpm2nix

Pure-Nix builder for pnpm v9 monorepos. Turns `pnpm-lock.yaml` into
per-app Nix derivations without running `pnpm install` at build time.

## Why

`pnpm install` inside a Nix sandbox is fragile — it wants network, a
global store, and lifecycle scripts. This project reconstructs pnpm's
`node_modules/.pnpm` layout directly from the lockfile using only Nix
primitives (`fetchurl`, `runCommand`, hardlinks, symlinks).

### Key properties

- **No pnpm install at build time.** Packages are fetched individually
  via `fetchurl` with integrity hashes from the lockfile, then assembled
  into pnpm's virtual store layout.
- **pnpm plans, Nix builds.** pnpm's own Rust crates, run at eval time
  through `builtins.wasm`, decide what gets installed and how it's laid
  out: native binaries for other platforms (`@esbuild/win32-x64`, musl
  builds on glibc) are skipped exactly as `pnpm install` skips them, and a
  stale lockfile fails evaluation with pnpm's frozen-lockfile error.
- **Per-dependency caching.** Every snapshot is its own derivation
  ("cell"); the shared `.pnpm/` view is a pure-symlink compose layer per
  app, pruned to that app's dependency closure. Bumping a dep rebuilds
  the affected cells and the apps whose closure actually changed —
  nothing else.
- **Closure-scoped builds.** Each build sees only its workspace closure:
  its own importer with all its `workspace:` deps, the runtime deps
  (`dependencies`, `optionalDependencies`, `peerDependencies`; not
  `devDependencies`) of those, and importers nested inside any of them.
  Its source, node_modules setup, hoist farm and prepared-package overlays
  are all scoped to that set, so touching app B or package C never
  invalidates a build that doesn't depend on it.
- **Workspace `prepare` scripts.** Shared packages' `prepare` (a types
  build, codegen) runs once per package and every app builds against the
  prepared tree, as after a local `pnpm install`.

## Quick Start

### Flake input

```nix
{
  inputs = {
    pnpm2nix.url = "github:cramt/pnpm2nix";
    pnpm2nix.inputs.nixpkgs.follows = "nixpkgs";
  };
}
```

### Basic usage

```nix
let
  pnpm2nix = inputs.pnpm2nix.lib.${system};

  workspace = pnpm2nix.mkPnpmWorkspace {
    workspace = ./.;
    apps = [
      { name = "web"; path = "apps/web"; }
      { name = "api"; path = "apps/api"; }
    ];
    packages = [ "packages/ui" "packages/utils" ];
    nodejs = pkgs.nodejs_22;
    # `pnpm` is optional — if omitted, pnpm2nix reads the workspace's
    # package.json "packageManager" field and builds the matching version
    # from npm using a hash from pnpm-versions.json.
  };
in {
  packages.web = workspace.apps.web;
  packages.api = workspace.apps.api;
}
```

## pnpm version handling

pnpm2nix derives the pnpm version from the workspace's `package.json`
`packageManager` field (the same field corepack reads). This keeps Nix
builds, CI, and local development on the exact same pnpm version
without anyone having to bump it in multiple places.

```json
{
  "packageManager": "pnpm@10.5.2"
}
```

Versions are looked up in `pnpm-versions.json` at the root of this repo,
which maps `<version>` → npm tarball SRI integrity hash.

pnpm 12+ is a native Rust binary; its `pnpm` npm tarball is only a wrapper
that downloads the binary on first run, which the sandbox forbids. For
those versions pnpm2nix fetches the prebuilt `@pnpm/exe.<target>` package
instead (the static musl build on linux), with hashes from
`pnpm-exe-versions.json` (`<version>` → `<target>` → integrity).

Both files are populated by:

```bash
node scripts/update-pnpm-versions.mjs
```

The script fetches the npm packuments for pnpm (and the `@pnpm/exe.*`
targets) and writes/updates every
published version's integrity hash. It is idempotent — existing entries
are preserved (npm tarballs are immutable), only newly-published
versions are added. Run it whenever you bump pnpm and the new version
isn't yet in the file (you'll get an actionable error from Nix telling
you to run it).

To override the auto-derived pnpm explicitly — e.g. for a one-off
experiment or to use a pnpm with custom patches — pass `pnpm` to
`mkPnpmWorkspace`, or use the `mkPnpm` helper:

```nix
let
  pnpm2nix = inputs.pnpm2nix.lib.${system};
in
  pnpm2nix.mkPnpmWorkspace {
    # ...
    pnpm = pnpm2nix.mkPnpm {
      version = "10.5.2";
      hash = "sha512-...";
      nodejs = pkgs.nodejs_22;
    };
  }
```

## API

### `mkPnpmWorkspace`

The main entry point. Takes a workspace config and returns built apps.

```nix
pnpm2nix.mkPnpmWorkspace {
  # Required
  workspace = ./.;                    # Path to monorepo root
  apps = [                           # Apps to build
    {
      name = "my-app";               # Derivation name
      path = "apps/my-app";          # Relative path from workspace root
      # Optional per-app overrides:
      version = "1.0.0";             # Default: "0.0.0"
      script = "build";              # pnpm script to run (default: "build")
      distDir = "dist";              # Output directory (default: "dist")
      buildEnv = {};                 # Extra env vars for this app
      extraNativeBuildInputs = [];   # Extra build inputs for this app
    }
  ];
  nodejs = pkgs.nodejs_22;           # Node.js to use

  # Optional
  pnpm = null;                       # Defaults to the pnpm version pinned by
                                     # `packageManager` in workspace/package.json.
                                     # Pass an explicit derivation to override.
  packages = [];                     # Shared workspace package paths
  pnpmLockYaml = workspace + "/pnpm-lock.yaml";
  buildEnv = {};                     # Env vars for all builds
  extraNativeBuildInputs = [];       # Extra inputs for all builds
  extraNodeModuleSources = [];       # Files to inject (e.g. .npmrc)
  noDevDependencies = false;         # Exclude devDependencies
  prepareWorkspacePackages = true;   # Run shared packages' `prepare` scripts,
                                     # as `pnpm install` does (see below)
  packageSrc = null;                 # path -> src for those prepare builds
                                     # (default: srcFor { inherit path; })
  appSrc = null;                     # appName -> src (default: srcFor of the
                                     # app's path + extraImporters)
  rootSrc = null;                    # root-relative entries every default src
                                     # includes; null = every regular root file
                                     # but the lockfile. An allowlist keeps new
                                     # root dirs out of every build.
  importerSrcExclude = _: [];        # importerPath -> [relative path] dropped
                                     # from that importer in every default src
}
```

**Returns:**

```nix
{
  apps = {
    my-app = <derivation>;   # Built app output
  };
  nodeModules = {
    "." = <derivation>;           # Root node_modules
    "apps/my-app" = <derivation>; # Per-importer node_modules
  };
  prepared = {
    "packages/my-lib" = <derivation>; # Package dir after `prepare`
  };
  # Building blocks for a custom appSrc/packageSrc that trims or overlays the
  # default rather than starting over:
  importersFor = [ "apps/my-app" ] -> [ "apps/my-app" "packages/ui" ... ];
  srcFor = { path, extraImporters ? [], include ? [], exclude ? [] } -> <source>;
  pnpmStore = <derivation>;  # Full compose farm over every snapshot
  pnpm = <derivation>;       # The pnpm used to build this workspace
                             # (handy for `nix run` utility scripts)
  passthru = {
    parsed; fetched; extracted; farmLib; importerNodeModules; farm;
  };
}
```

### Lower-level API

Each pipeline stage is exposed for advanced use or debugging:

```nix
pnpm2nix.lockfile    # path → workspaceYamlPath-or-null → parsed attrset (IFD)
                     # workspaceYamlPath is needed for pnpm 11+ patchedDependencies
                     # paths; pass null when unused.
pnpm2nix.fetch       # parsed → { "pkg@ver" = <tarball>; ... }
pnpm2nix.extract     # parsed → fetched → workspaceSrc → { "pkg@ver" = <extracted>; ... }
                     # workspaceSrc is the monorepo root, needed to resolve
                     # patchedDependencies patch files; pass it even when unused.
pnpm2nix.farm        # parsed → extracted → { cells, compose, composeFor, ... }
pnpm2nix.nodeModules # parsed → farmLib → { mkImporterNodeModules, ... }
```

## Pipeline

```
pnpm-lock.yaml
      |
      v
 [lockfile]     builtins.wasm: pnpm's crates plan the install
      |
      v
  [fetch]       fetchurl by integrity, or fetchGit by commit
      |
      v
 [extract]      Unpack + patchShebangs (+ patches) per package
      |
      v
  [cells]       One derivation per snapshot (dep cycles share a cell);
      |         package files + absolute symlinks to dep cells.
      v
 [compose]      Pure-symlink .pnpm/ views: one per importer, pruned to
      |         its dependency closure. Rebuilds in ~1s.
      v
[nodeModules]   Per-importer symlink layers (tiny, cheap to rebuild)
      |
      v
 [workspace]    Per-app stdenv.mkDerivation (pnpm run build)
```

## What pnpm decides

pnpm2nix doesn't reimplement pnpm. pnpm's own Rust crates (from the
[`cramt/pnpm`](https://github.com/cramt/pnpm/tree/wasm-pure-lockfile) fork,
see [pnpm/pnpm#19163](https://github.com/orgs/pnpm/discussions/19163)) run at
eval time through `builtins.wasm` and plan the install. Nix only fetches,
builds and lays out the store. pnpm decides:

- **Whether the lockfile is current.** With `frozenLockfile = true` (the
  default), evaluation fails when an importer's `package.json` no longer
  matches the lockfile, with pnpm's own frozen-lockfile message.
  `overrides`, catalogs and `ignoredOptionalDependencies` apply the way they
  do in pnpm.
- **What the platform installs.** Optional dependencies whose `os`, `cpu`,
  `libc` or `engines` don't fit the Nix host platform are skipped, as
  `pnpm install` skips them. A non-optional mismatch is installed anyway,
  as pnpm does, unless `engineStrict` is set.
- **Directory names** under `node_modules/.pnpm/`, including pnpm's hashing
  of long names (`virtualStoreDirMaxLength`).
- **Each importer's closure and hoisting.** An importer's store is what
  pnpm's `filter_by_importers` keeps for it, and its hoisted aliases are what
  pnpm's hoist pass picks for that closure (`hoistPattern`,
  `publicHoistPattern`, `shamefullyHoist`).
- **Patches**, matched by exact version, version range or bare name.
- **Which dependencies may run build scripts** (`allowBuilds`,
  `dangerouslyAllowAllBuilds`).

## Requirements

- **pnpm-lock.yaml v9** (pnpm 9 through 12). Older lockfile versions are
  not supported. pnpm 11+ lockfiles that lead with an env-lockfile document
  (the `packageManagerDependencies` pin) are handled; that document is
  skipped.
- **Nix with flakes** enabled.
- **Determinate Nix with `builtins.wasm`**: the `wasm-builtin`
  experimental feature, e.g.
  `nix.settings.experimental-features = [ "wasm-builtin" ];`. This branch
  treats it as a given; the `main` branch parses lockfiles without it.

## Limitations

- **Dependency build scripts run in the sandbox.** A dependency
  `allowBuilds` approves runs its preinstall/install/postinstall (or
  `node-gyp rebuild`) inside its cell derivation, with no network. Scripts
  that download something (a prebuilt binary, a browser) fail there; deny
  them in `allowBuilds`, the way pnpm users already do for puppeteer.
- **Git dependencies are fetched at eval time** with `builtins.fetchGit`,
  pinned to the commit in the lockfile. pnpm also runs `prepare` for
  git-hosted packages; pnpm2nix doesn't yet. Tarball URLs with neither an
  integrity nor a git host's commit can't be pinned, and fail the plan with
  an error naming them.
- **Hoisting is per importer.** pnpm hoists once for the whole workspace;
  pnpm2nix hoists each importer's own closure, so a bump only rebuilds the
  importers that reach it. An app build that sets up several importers
  hoists their union, which can differ from pnpm when two of them hoist one
  alias to different versions.
- **Reverse-dependency cascade.** Bumping a package rebuilds the cells of
  everything that transitively depends on it. Each cell is one small
  package copy and they build in parallel, but very popular leaves
  (tslib, debug) touch a few hundred cells.
- **Bumping `nodejs` rebuilds the farm.** `patchShebangs` rewrites each
  package's `#!/usr/bin/env node` to the concrete Node store path at the
  extract layer, so every extracted package with a shebang bin references
  `nodejs` — a Node bump invalidates those extracts and cascades through
  every cell, compose, and app. Bumping only the lockfile does not.
- **Hoist fallback needs the sandbox.** Undeclared-dependency resolution
  (pnpm's `.pnpm/node_modules` hoist) is provided via a `/build/.p2n-hoist`
  indirection that assumes the standard Nix sandbox build dir.

## How it Works

See [ARCHITECTURE.md](ARCHITECTURE.md) for a deep dive into the cell/compose
design, the SCC handling for dependency cycles, the hoist fallback,
and the full pipeline internals.

## License

MIT
