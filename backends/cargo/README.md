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

A root member with a library and binaries is two units. The library is
built like any other library, against its dependencies' `rmeta`, so it
overlaps their codegen. The binaries link it, so only their link waits for
every rlib. The library's source leaves out the binaries' entry files, so
editing `main.rs` rebuilds only the binaries. The binaries' unit takes the
library's build-script output through the fork's `libFrom` instead of
running the script again.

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

The results once published here, from callisto at `29875c2`, were invalid.
callisto's daemon hands builds to its build pool, and the client's
`--builders ''` doesn't reach it over `ssh-ng://`, so 976 of those builds ran
on saturn. run.sh now evaluates on the machine it runs on and builds on the
host through `ssh <host> nix build --builders ''`, with one job and one
core per thread there. It fails any run in which a build went to another
machine.

Results from callisto, 2026-12-26: 8 jobs × 8 cores, 3 interleaved rounds,
before the root split (179f991). `shim, lean` is the fork's `lean` builder
(triskaidekaphile a1f4b45) for the 328 of 399 derivations whose crate has no
build.rs.

| Variant | Cold, wall s (mean) | Spread | CPU s | Rebuild after editing `src/main.rs` |
|---|---|---|---|---|
| `cargo` | 225.0 | 224.2–226.3 | 1,433 | 225.0 |
| `shim` | 315.9 | 311.4–321.6 | 2,042 | 79.6 |
| `shim, lean` | 294.1 | 291.4–295.8 | 1,901 | 79.6 |

- **A rebuild after editing the member's code is 2.8× faster than cargo
  in one derivation.** Only the member's crate rebuilds.
- **A cold build is 31% slower than cargo with lean, 40% without.**
  Lean takes 22 s and 141 CPU-seconds (7%) off, all of it stdenv's setup.
  The rest is analysing each split crate twice and the scheduling below.

Then with the root split and `libFrom` (2581be0), and the native backend,
on callisto running nixconf 07a59b4a's daemon (the pipelined-outputs patch).
A variant `@tk` is built by triskaidekaphile (ffc82f0's parent) on callisto
against its own daemon; the rest by `nix build`. 3 interleaved rounds; the
first round's `cargo` ran while something else loaded callisto (3,872
CPU-seconds against 1,429) and is left out.

| Variant | Cold, wall s (mean) | Spread | CPU s | Rebuild after editing `src/main.rs` |
|---|---|---|---|---|
| `cargo` | 223.2 | 222.8–223.6 (2 runs) | 1,429 | 220.9 |
| `shim` | 290.7 | 288.7–294.3 | 1,906 | 85.0 |
| `shim@tk` | 317.2 | 314.6–319.5 | 2,089 | 81.9 |
| `native@tk` | 262.9 | 262.0–264.1 | 1,672 | 82.2 |
| `native` | 253.0 | 251.8–255.1 | 1,519 | 84.9 |

- **Native is 13% behind cargo cold, and uses 6% more CPU.** One derivation
  per crate (218, against the shim's 399), each publishing its rmeta
  mid-build, so nothing is analysed twice.
- **The rebuild after an edit:** these numbers are wrong; see the next
  table. The edited tree made the library rebuild too.
- **triskaidekaphile is behind `nix build` here.** It first asks the caches
  about every missing path: 21–25 s on callisto for a salted graph that no
  cache holds, all of it before the first build. Its build phase alone
  (240 s in a traced run) is ahead of `nix build`'s 253 s. Asking 192 paths
  at once instead of 64 (triskaidekaphile ffc82f0) brings planning from
  luna down from 18.1 s to 13.1 s.
- **A machine-wide jobserver doesn't help.** Built with
  `CARGO_MAKEFLAGS=--jobserver-auth=fifo:` on a FIFO with 8 tokens given
  to every build as a sandbox path: 251.7 s (2 runs) against 253.4 s
  without (3 runs). The chain crates aren't slowed by thread
  oversubscription: in the traced run they ran 3.6–8.6× slower than alone
  (tokio 40.9 s against 11.3 s), but tokio had 1.2 cores' worth of CPU in
  that time. The machine was busy, and a jobserver caps threads; it doesn't
  give the critical chain priority.
- **Where the remaining 30 s go,** from cargo's `--timings` on the same
  build on callisto (214.6 s inside cargo):
  - The chain reaches the root's library 11 s later (157 s against
    146 s). The lag is there from the first links: quote takes 5 s, against
    0.9 s in cargo, because each crate pays its own derivation's start and
    a build script compiles inside its crate's derivation, after its
    dependencies. Cargo compiles build scripts early, off the chain.
  - The root's library takes 70 s, against 58.6 s. The root's build script
    (4.7 s to compile in cargo, at 99–104 s) runs at the start of the
    library unit here, on the critical path.
  - The bins unit's link takes 12.8 s, against 9.7 s.
- **Build scripts as derivations of their own don't help here.** The fork
  tried compiling and running each build script in a derivation that waits
  only for its build dependencies, as cargo's units do (32 more
  derivations). Cold, 3 rounds: native 251.4 s before and 252.8 s with it,
  the shim 290.8 s, native@tk 262.8 s and 265.6 s. The root's build unit
  still finished just after tonic-prost: callisto is CPU-bound, so starting
  work earlier doesn't finish it earlier. It isn't kept (the fork's
  docs/research/pipelined-derivations.md).

Then with the edit fixed. The edited tree used to be a `runCommand`'s
output, and a source filtered from it with `cleanSourceWith` carries that
builder's references: the root library's source got a new store path with
the same contents, and the library rebuilt on every edit. run.sh now edits a
plain copy on disk, as a checkout is. Same callisto, 3 interleaved rounds:

| Variant | Cold, wall s (mean) | Spread | CPU s | Rebuild after editing `src/main.rs` |
|---|---|---|---|---|
| `shim` | 294.5 | 294.3–294.8 | 1,918 | 17.0 |
| `native` | 253.6 | 252.5–255.5 | 1,523 | 16.8 |
| `native@tk` | 261.0 | 259.5–262.2 | 1,674 | 14.8 |

- **An edit to the member's binary rebuilds in 15–17 s, against 221 s for
  cargo in one derivation**, which rebuilds everything: 13–15× faster. Only
  the bins unit rebuilds, 45 CPU-seconds.

`bench/run.sh` takes a variant as `VARIANT@tk` to build it with
triskaidekaphile on the host (`TK`, its store path there).
`native` needs `BENCH_NATIVE_NIX`, the patched Nix's store path. A variant
`VARIANT-fork` builds VARIANT with `BENCH_FORK`, another revision of the
fork as a flake reference, so the two compare in one run.

### Where a cold build's time goes

One cold build of each variant on callisto (8 jobs × 8 cores, no
offloading: every build's machine field in the internal-json log is
callisto's own), with the derivation graph from `nix derivation show`:

| | wall |
|---|---|
| `cargo` | 234 s |
| `shim`, `nix build` | 317 s |
| `shim`, built by triskaidekaphile | 309 s |
| `plain` | 451 s |

- **Under `nix build`, the critical chain queued.** pin-project-lite's rmeta
  stage, the head of the chain through tokio, h2, hyper and tonic, was
  ready at 36 s and started at 162 s: Nix starts ready builds in no
  particular order. triskaidekaphile, which ranks the critical path first,
  started it at 0.1 s and had the chain's rmeta done by 90 s.
- **Then the build is bound by its total work.** About 2,000 CPU-seconds
  on 8 threads, plus the root crate, which waited for every rlib and then
  ran alone for 79 s. Hence building a root's library and binaries as two
  units (Pipelining, above).
- **The shim analyses each split crate twice.** The rmeta stage is 23% of
  all build time (382 of 1,663 build-seconds), all repeated in the rlib
  stage. The native backend does it once.
- **Each derivation costs about 1 s of stdenv setup and fixup.** That's
  about 410 build-seconds over 399 derivations, 25%, which cargo doesn't
  pay.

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
