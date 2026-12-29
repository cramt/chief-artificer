# chief-artificer: gradle backend

Builds a Gradle project offline in the Nix sandbox. The lockfile is Gradle's
own [dependency verification metadata](https://docs.gradle.org/current/userguide/dependency_verification.html),
`gradle/verification-metadata.xml`, which records a sha256 for every artifact
the build resolved: libraries, POMs and `.module` files, plugin markers, and
the plugins themselves. Nothing else needs to be committed.

## Usage

```nix
artificer.gradle.mkProject {
  pname = "my-app";
  src = ./.;
  tasks = [ "installDist" ];          # default: [ "build" ]
  installPhase = ''
    cp -r build/install/my-app $out
  '';
}
```

Any other attribute goes to `stdenv.mkDerivation` as is.

| Argument | Default | |
|---|---|---|
| `src` | required | project root |
| `tasks` | `[ "build" ]` | Gradle tasks to run |
| `gradleFlags` | `[]` | extra flags before the tasks |
| `verificationMetadata` | `src + "/gradle/verification-metadata.xml"` | the lockfile |
| `gradle` | from `gradle/wrapper/gradle-wrapper.properties` | a Gradle derivation |
| `jdk` | 21 for Gradle ≥ 8.5, else 17 | JDK Gradle runs on |
| `repositories` | Maven Central, Google, Gradle Plugin Portal, JitPack | tried in order per artifact, first one with the locked hash wins |
| `gradleEnv` | `{}` | env vars for both the build and the lock script |
| `javaToolchains` | JDK 17 and 21 | JDKs for `jvmToolchain(n)`; auto-download is off |
| `localArtifacts` | `_: false` | artifact → bool: served by an in-tree `file:` repository, so not fetched |

`passthru` carries `gradle`, `repo` (the offline Maven repo), `artifacts`,
`offlineGradle`, and `lock`.

## Locking

The lock step runs the same tasks online in a throwaway Gradle home, with
`--write-verification-metadata sha256`, so Gradle writes the file itself:

```bash
nix run .#my-app.lock     # from the project root
```

Rerun it whenever dependencies change. It needs the same tasks as the build,
because Gradle only records what those tasks resolved.

## How it works

1. `parser.py` (IFD) reads the metadata into `{ group, name, version, file, sha256 }`.
2. Each artifact is one fixed-output fetch. The metadata doesn't say which
   repository served a file, so every fetch tries `repositories` in order and
   keeps the first copy with the locked sha256. Repositories can serve
   different bytes under one path (Maven Central's Kotlin compose plugin
   marker 2.1.20 isn't the Plugin Portal's), so the first answer isn't
   enough.
3. The fetches are symlinked into Maven layout as one offline repo.
4. `offline.init.gradle` rewrites the URL of every Maven repository the build
   declares (settings, plugin management, buildscript, projects, included
   builds) to that repo, and runs Gradle with `--offline`. `file:`
   repositories stay as declared: they're part of the source (Expo ships
   precompiled modules that way). The lockfile doesn't say which artifacts
   they serve, so `localArtifacts` names them. Gradle still
   applies its own dependency verification against the same file.

Three Gradle details matter here:

- Online, Gradle downloads a `.pom` only to find the "published with Gradle
  metadata" marker, then verifies just the `.module`. That `.pom` never reaches
  the lockfile, so the offline repos ask for `.module` first and fall back to
  `.pom`.
- Module metadata can publish a file under a `url` other than its `name`
  (okio 2.9.0's `okio-jvm-2.9.0.jar` is `okio-2.9.0.jar`). The lockfile
  records the name, so the `.module` files, which are locked too, are read for
  those renames and the file is fetched from, and placed at, its real path.
- Online, Gradle downloads a missing `jvmToolchain(n)` JDK from foojay, which
  the lockfile never records. Both the build and the lock step get Nix JDKs
  (`javaToolchains`) with auto-download and auto-detect off.
- An empty `pluginManagement { repositories {} }` means "the Plugin Portal
  implicitly". The init script declares it so it can be redirected.

### Gradle versions

`data/gradle-versions.json` maps each Gradle release to its `-bin.zip`
sha256. Packaging (native-platform patchelf, `JAVA_HOME`) is nixpkgs'
`gradle-packages.mkGradle`. Refresh with:

```bash
node backends/gradle/scripts/update-versions.mjs
```

### `mkOfflineGradle`

`mkOfflineGradle { gradle, repo }` is a `gradle` on PATH that only uses the
offline repo. Put it in any derivation's `nativeBuildInputs` to run Gradle
there. The android backend builds on it.

## Limitations

- **Dynamic versions** (`1.+`, `latest.release`) and snapshots need
  `maven-metadata.xml`, which the lockfile doesn't record. Pin exact versions.
- **Ivy repositories** are rejected.
- **Private repositories** need credentials, and `fetchurl` passes none.
- Builds are monolithic per project. There is no per-module caching yet.
