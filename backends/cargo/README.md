# cargo backend

Builds a Cargo workspace from `Cargo.lock`, one derivation per crate, with
the same units, features and edges `cargo build -p <member>` would use. By
default each library is pipelined: crates that depend on it start compiling
once its `.rmeta` exists, the way cargo pipelines inside one build.

```nix
(artificer.cargo.mkWorkspace {
  workspace = ./.;
}).packages.my-app      # bin/my-app
```

## What goes in

- **`Cargo.lock` is the only pin.** You don't need `cargoHash`,
  `outputHashes` for git dependencies, a generated `Cargo.nix` or
  `crate-hashes.json`.
  - Registry crates are fetched with the checksum the lockfile records.
  - Git dependencies are fetched at the locked rev.
- **One import from derivation, keyed on the lockfile.** Every registry
  `.crate` goes into one derivation that reads the manifests out
  (`extract.py`). Its inputs are the fetches, and those come from
  `Cargo.lock` alone, so it is cached until the lockfile changes.
  - Git packages and your own workspace manifests are read at eval time.
  - Editing a member's `Cargo.toml` re-evaluates. It never rebuilds the
    import.
- **Feature resolution happens in Nix** (`resolve.nix`): resolver 1 and 2,
  `dep:`, `x/y`, weak `x?/y`, the implicit features of optional deps, and
  host vs. target unification.
- **`[target.'cfg(...)']` tables** are evaluated against rustc's own
  `--print cfg` output for the target (`data/rustc-cfg.json`, from
  `scripts/update-rustc-cfg.sh`). These are rustc's values, not ones
  rebuilt from nixpkgs' platform attrs.

## What comes out

- **`packages.<member>`:** the member's crate with its binaries.
- **Per-crate caching.** Bumping one crate rebuilds that crate and its
  dependents, nothing else.
- **Per-member scope.** Each member resolves on its own, like
  `cargo build -p`:
  - One member's features never change another member's dependencies.
  - Each path package's source is its own directory. Editing one member
    doesn't touch another's derivations.
- **Cargo's profiles, not buildRustCrate's defaults.**
  - Release builds use 16 codegen units.
  - Build scripts, proc-macros and their dependencies get
    `build-override` (opt-level 0, 256 codegen units).
  - `[profile.*]`, `package.<name>` overrides, `inherits`, `panic`, `lto`
    (on the binaries) and `embed-bitcode=no` follow cargo.
- **Only what cargo would build.**
  - A dependency's binaries are never built.
  - Neither are build-dependencies of a package with no build script.
  - Inactive platforms and features nobody turned on are left out too.

## Pipelining

`pipeline` picks how crates get built. It changes every `.drv` hash and
evaluation can't see which daemon will build, so the backend never detects
it. You pick it:

| `pipeline` | Builder | Needs |
|---|---|---|
| `{ backend = "shim"; }` (default) | Each library is an `rmeta` derivation and an `rlib` derivation. Dependents build against the `rmeta` (analysis runs twice per crate). | Any Nix |
| `{ backend = "native"; nix = patchedNix; }` | One derivation per crate, which publishes its `rmeta` mid-build. | A daemon with builder-rpc-v0 and input-addressed `submit-output` |
| `null` | nixpkgs' `buildRustCrate` | Any Nix |

The pipelined builders are triskaidekaphile's `nix/pipeline`, a fork of
`buildRustCrate`.

A library is split into `rmeta` and `rlib` only if another library compiles
against it. A library that only binaries, proc-macros or build scripts use is
linked by all of them. So it is built in one stage (`pipelined = false`),
which saves the shim a second analysis in front of its rlib. It still
compiles against its own dependencies' `rmeta`. In triskaidekaphile's graph,
16 libraries are built this way, besides the proc-macros.

## Benchmark

`bench/run.sh <host> <rounds>` builds triskaidekaphile (pinned) five ways on
one machine's store:

- `cargo`: `buildRustPackage`
- `crate2nix`: crate2nix plus `buildRustCrate`
- `plain`
- `shim`
- `shim-splitall`: the shim without the rule above

Each round is a cold build with a fresh salt, then the rebuild after an edit
to the member's `src/main.rs`. Everything is fetched once before timing
starts, and the variants are interleaved. Results go to `bench/results/`.

Results from callisto at `29875c2`, wall seconds, mean of 3 rounds (one-run
spread in parentheses):

| Variant | Cold build | Rebuild after editing `src/main.rs` |
|---|---|---|
| `cargo` | 190 (108–232) | 127 (67–231) |
| `crate2nix` | 346 (323–365) | 112 (103–121), 2 runs |
| `plain` | 307 (293–330) | 54 (43–62) |
| `shim` | 278 (245–298) | 58 (47–69), 2 runs |
| `shim-splitall` | 292 (251–318) | 63 (55–72), 2 runs |

What these say:

- **A rebuild after editing the member's code is 2–4× faster than cargo
  in one derivation.** Only the member's own crate rebuilds.
- **A cold build is about 45% slower than cargo in one derivation.** It's
  still 20% faster than crate2nix. The gap is the per-derivation cost of
  300-odd crates.
- **The shim beats plain buildRustCrate by about 10% cold.**
- **Leaving unread rmeta out (shim vs shim-splitall) is within the noise.**

There are no CPU-seconds: callisto rejects shell SSH. Three rebuild runs
failed when callisto wouldn't accept the edited source tree, which is built
on the evaluating machine and unsigned.

## Arguments

| Argument | Default | |
|---|---|---|
| `workspace` | | The directory with `Cargo.lock` and the root `Cargo.toml` |
| `features.<member>` | `[]` | Extra features for that member |
| `defaultFeatures.<member>` | `true` | `false` is `--no-default-features` |
| `profile` | `"release"` | Any profile in the root manifest |
| `pipeline` | `{ backend = "shim"; }` | See above |
| `crateOverrides.<crate>` | `{}` | On top of nixpkgs' `defaultCrateOverrides`, e.g. `nativeBuildInputs` for a build script that runs `protoc` |
| `registries.<index url>` | `{}` | Download template for registries other than crates.io |
| `salt` | `null` | Goes into every crate's derivation, for timing cold builds |

## Checking it against cargo

`unitGraphCheck` runs cargo itself, offline, against `vendor`, which holds
the same fetched sources. For each member it gets `cargo build -p <member>
--unit-graph` and fails on any unit, feature, dependency edge or extern name
that differs (`tests/compare-units.py`):

```bash
nix build --impure --expr '((builtins.getFlake "github:cramt/chief-artificer").lib.x86_64-linux.cargo.mkWorkspace { workspace = ./.; }).unitGraphCheck'
```

The `tests/workspace` fixture runs this as a flake check. Results so far:

| Workspace | Crates in `Cargo.lock` | Differences from cargo | Builds and runs |
|---|---|---|---|
| `tests/workspace` | 26 | 0 | yes (shim and plain, flake checks) |
| triskaidekaphile | 308 | 0 (217 units) | yes (shim) |

## Not yet

- **`build-override` with `pipeline = null`.** nixpkgs' `buildRustCrate`
  leaves the compile options out of `-C metadata`. Two builds of one crate
  that differ only in profile would then get the same file name and shadow
  each other in `target/deps`. So with `null`, host units use the target's
  profile. The pipelined builders hash the options in, as cargo does. For
  the same reason, `panic = "abort"` with `pipeline = null` can collide.

- Tests and dev-dependencies (`cargo test`).
- Cross-compilation, beyond the host/target split already in the
  resolver.
- `build = false` on a crate that ships a `build.rs` anyway. buildRustCrate
  runs any `build.rs` it finds.
- Git dependencies that inherit from their own workspace still build. The
  `vendor` copy of them (used only by `unitGraphCheck`) isn't normalized,
  so cargo can't read it.
