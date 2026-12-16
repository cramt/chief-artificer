//! `builtins.wasm` entry points for pnpm2nix.
//!
//! The lockfile is parsed by pnpm's own `pnpm-lockfile` crate, so pnpm2nix
//! reads it exactly the way pnpm does. Nix keeps doing every fetch; this
//! module only turns lockfile text into the plan `lib/` builds from.

use nix_wasm_rust::{
    Value,
    panic as nix_panic,
};
use pnpm_lockfile::{
    ImporterDepVersion,
    Lockfile,
    LockfileResolution,
    PackageKey,
    PkgName,
    ResolvedDependencyMap,
    SnapshotDepRef,
};
use pnpm_patching_config::{
    PatchInput,
    get_patch_info,
    group_patched_dependencies,
};
use pnpm_strongly_connected_components::StronglyConnectedComponents;
use std::{
    collections::{
        BTreeMap,
        BTreeSet,
        HashMap,
    },
    path::Path,
};

const REGISTRY: &str = "https://registry.npmjs.org";

/// `{ lockfile : string; workspaceYaml : string | null; }`, the file
/// contents, → the parsed lockfile
/// in the shape `lib/lockfile.nix` hands to the rest of the pipeline.
#[unsafe(no_mangle)]
pub extern "C" fn parseLockfile(arg: Value) -> Value {
    let text = arg
        .get_attr("lockfile")
        .unwrap_or_else(|| fail("parseLockfile: missing `lockfile`"))
        .get_string();
    let workspace_yaml = arg
        .get_attr("workspaceYaml")
        .filter(|value| !matches!(value.get_type(), nix_wasm_rust::Type::Null))
        .map(|value| value.get_string());

    let lockfile = Lockfile::parse(&text, Path::new("pnpm-lock.yaml"))
        .unwrap_or_else(|error| fail(&format!("pnpm2nix: {error}")))
        .unwrap_or_else(|| fail("pnpm2nix: pnpm-lock.yaml has no workspace document"));

    let packages = packages(&lockfile);
    let snapshots = snapshots(&lockfile);
    let importers = importers(&lockfile);
    let cycles = cycles(&snapshots);
    let patched = patched_dependencies(&lockfile, &text, workspace_yaml.as_deref(), &packages);
    let workspace_packages: BTreeSet<&str> = snapshots
        .iter()
        .filter(|(_, snapshot)| snapshot.workspace)
        .map(|(key, _)| key.as_str())
        .collect();

    Value::make_attrset(&[
        ("lockfileVersion", Value::make_string(&lockfile.lockfile_version.to_string())),
        (
            "packages",
            Value::make_attrset_from_iter(packages.iter().map(|(key, package)| (key.as_str(), package.to_nix()))),
        ),
        (
            "snapshots",
            Value::make_attrset_from_iter(snapshots.iter().map(|(key, snapshot)| (key.as_str(), snapshot.to_nix()))),
        ),
        (
            "importers",
            Value::make_attrset_from_iter(importers.iter().map(|(path, importer)| (path.as_str(), importer.to_nix()))),
        ),
        (
            "workspacePackages",
            Value::make_list(&workspace_packages.iter().map(|key| Value::make_string(key)).collect::<Vec<_>>()),
        ),
        (
            "patchedDependencies",
            Value::make_attrset_from_iter(patched.iter().map(|(key, patch)| {
                (
                    key.as_str(),
                    Value::make_attrset(&[
                        ("path", Value::make_string(&patch.path)),
                        ("hash", Value::make_string(&patch.hash)),
                    ]),
                )
            })),
        ),
        (
            "cycles",
            Value::make_list(
                &cycles
                    .iter()
                    .map(|members| Value::make_list(&members.iter().map(|key| Value::make_string(key)).collect::<Vec<_>>()))
                    .collect::<Vec<_>>(),
            ),
        ),
    ])
}

fn fail(message: &str) -> ! {
    nix_panic(message)
}

struct Package {
    name: String,
    version: String,
    url: String,
    integrity: String,
    has_bin: bool,
    os: Option<Vec<String>>,
    cpu: Option<Vec<String>>,
}

impl Package {
    fn to_nix(&self) -> Value {
        Value::make_attrset(&[
            ("name", Value::make_string(&self.name)),
            ("version", Value::make_string(&self.version)),
            ("url", Value::make_string(&self.url)),
            ("integrity", Value::make_string(&self.integrity)),
            ("hasBin", Value::make_bool(self.has_bin)),
            ("os", string_list_or_null(self.os.as_deref())),
            ("cpu", string_list_or_null(self.cpu.as_deref())),
        ])
    }
}

/// One fetchable tarball per `name@version`. Resolutions without an
/// integrity (git, directory) have nothing Nix can fetch content-addressed.
fn packages(lockfile: &Lockfile) -> BTreeMap<String, Package> {
    let Some(packages) = &lockfile.packages else { return BTreeMap::new() };
    packages
        .iter()
        .filter_map(|(key, meta)| {
            let name = key.name.to_string();
            let version = key.suffix.version().to_string();
            let (url, integrity) = match &meta.resolution {
                LockfileResolution::Registry(registry) => {
                    (registry_tarball_url(&key.name, &version), registry.integrity.to_string())
                }
                LockfileResolution::Tarball(tarball) => {
                    (tarball.tarball.clone(), tarball.integrity.as_ref()?.to_string())
                }
                _ => return None,
            };
            let package = Package {
                name: name.clone(),
                version: version.clone(),
                url,
                integrity,
                has_bin: meta.has_bin.unwrap_or(false),
                os: meta.os.clone(),
                cpu: meta.cpu.clone(),
            };
            Some((format!("{name}@{version}"), package))
        })
        .collect()
}

fn registry_tarball_url(name: &PkgName, version: &str) -> String {
    let (_, bare) = name.as_parts();
    format!("{REGISTRY}/{name}/-/{bare}-{version}.tgz")
}

struct Snapshot {
    name: String,
    version: String,
    /// The `packages` key to install, absent for a workspace package.
    package: Option<String>,
    workspace: bool,
    deps: BTreeMap<String, String>,
    optional: bool,
}

impl Snapshot {
    fn to_nix(&self) -> Value {
        Value::make_attrset(&[
            ("name", Value::make_string(&self.name)),
            ("version", Value::make_string(&self.version)),
            ("package", self.package.as_deref().map_or_else(Value::make_null, Value::make_string)),
            ("workspace", Value::make_bool(self.workspace)),
            ("deps", string_map(&self.deps)),
            ("optional", Value::make_bool(self.optional)),
        ])
    }
}

fn snapshots(lockfile: &Lockfile) -> BTreeMap<String, Snapshot> {
    let Some(snapshots) = &lockfile.snapshots else { return BTreeMap::new() };
    snapshots
        .iter()
        .map(|(key, entry)| {
            let name = key.name.to_string();
            let version = key.suffix.version().to_string();
            let snapshot = if is_workspace_ref(&version) {
                Snapshot { name, version, package: None, workspace: true, deps: BTreeMap::new(), optional: entry.optional }
            } else {
                let mut deps = BTreeMap::new();
                for group in [&entry.dependencies, &entry.optional_dependencies].into_iter().flatten() {
                    for (alias, dep_ref) in group {
                        deps.insert(alias.to_string(), snapshot_dep_key(key, alias, dep_ref));
                    }
                }
                Snapshot {
                    package: Some(format!("{name}@{version}")),
                    name,
                    version,
                    workspace: false,
                    deps,
                    optional: entry.optional,
                }
            };
            (key.to_string(), snapshot)
        })
        .collect()
}

fn snapshot_dep_key(owner: &PackageKey, alias: &PkgName, dep_ref: &SnapshotDepRef) -> String {
    reject_unfetchable(&dep_ref.to_string(), || format!("{owner:?} depends on {alias:?}"));
    match dep_ref.resolve(alias) {
        Some(key) => key.to_string(),
        None => format!("{alias}@{dep_ref}"),
    }
}

fn is_workspace_ref(version: &str) -> bool {
    ["link:", "file:", "workspace:"].iter().any(|prefix| version.starts_with(prefix))
}

/// Git and plain-URL dependencies carry no integrity, so Nix cannot fetch
/// them content-addressed. Left alone they would surface much later as a
/// module-not-found at runtime.
fn reject_unfetchable(reference: &str, context: impl FnOnce() -> String) {
    if reference.contains("://") || reference.starts_with("git+") {
        fail(&format!(
            "pnpm2nix: unsupported git/URL dependency: {} via {reference:?}. Only registry tarballs with an integrity hash are supported.",
            context()
        ));
    }
}

struct Importer {
    deps: BTreeMap<String, String>,
    dev_deps: BTreeMap<String, String>,
    optional_deps: BTreeMap<String, String>,
}

impl Importer {
    fn to_nix(&self) -> Value {
        Value::make_attrset(&[
            ("deps", string_map(&self.deps)),
            ("devDeps", string_map(&self.dev_deps)),
            ("optionalDeps", string_map(&self.optional_deps)),
        ])
    }
}

fn importers(lockfile: &Lockfile) -> BTreeMap<String, Importer> {
    lockfile
        .importers
        .iter()
        .map(|(path, project)| {
            let group = |deps: &Option<ResolvedDependencyMap>| -> BTreeMap<String, String> {
                deps.iter()
                    .flatten()
                    .map(|(name, spec)| (name.to_string(), importer_dep_key(path, name, &spec.version)))
                    .collect()
            };
            let importer = Importer {
                deps: group(&project.dependencies),
                dev_deps: group(&project.dev_dependencies),
                optional_deps: group(&project.optional_dependencies),
            };
            (path.clone(), importer)
        })
        .collect()
}

fn importer_dep_key(importer: &str, name: &PkgName, version: &ImporterDepVersion) -> String {
    reject_unfetchable(&version.to_string(), || format!("importer {importer:?}: {:?}", name.to_string()));
    match version {
        ImporterDepVersion::Alias(key) => key.to_string(),
        other => format!("{name}@{other}"),
    }
}

/// Non-trivial strongly connected components of the snapshot graph. Members
/// of one cycle share a cell derivation, since derivations can't reference
/// each other cyclically.
fn cycles(snapshots: &BTreeMap<String, Snapshot>) -> Vec<Vec<String>> {
    let keys: Vec<&str> = snapshots
        .iter()
        .filter(|(_, snapshot)| !snapshot.workspace)
        .map(|(key, _)| key.as_str())
        .collect();
    let index: HashMap<&str, usize> = keys.iter().enumerate().map(|(i, key)| (*key, i)).collect();
    let adjacency: Vec<Vec<usize>> = keys
        .iter()
        .map(|key| {
            snapshots[*key]
                .deps
                .values()
                .filter_map(|dep| index.get(dep.as_str()).copied())
                .collect()
        })
        .collect();
    let components = StronglyConnectedComponents::compute(&adjacency, &vec![false; keys.len()]);
    let mut cycles: Vec<Vec<String>> = components
        .components()
        .iter()
        .filter(|members| members.len() > 1)
        .map(|members| {
            let mut names: Vec<String> = members.iter().map(|&i| keys[i].to_string()).collect();
            names.sort();
            names
        })
        .collect();
    cycles.sort();
    cycles
}

struct Patch {
    path: String,
    hash: String,
}

/// pnpm 10 records `{ hash, path }` per patch in the lockfile. pnpm 11+
/// records only the hash there, and the path in `pnpm-workspace.yaml`.
#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct LockfilePatches {
    #[serde(default)]
    patched_dependencies: BTreeMap<String, LockfilePatchEntry>,
}

#[derive(serde::Deserialize)]
#[serde(untagged)]
enum LockfilePatchEntry {
    WithPath { path: String },
    HashOnly(#[allow(dead_code, reason = "the hash comes from pnpm-lockfile")] String),
}

#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct WorkspacePatches {
    #[serde(default)]
    patched_dependencies: BTreeMap<String, String>,
}

/// The top-level `patchedDependencies:` block of a YAML document, sliced
/// out so the paths are read without parsing the whole lockfile again.
fn top_level_section<'a>(yaml: &'a str, key: &str) -> Option<&'a str> {
    let header = format!("{key}:");
    let start = yaml
        .match_indices(&header)
        .map(|(at, _)| at)
        .find(|&at| at == 0 || yaml.as_bytes()[at - 1] == b'\n')?;
    let body = &yaml[start..];
    let end = body
        .match_indices('\n')
        .map(|(at, _)| at + 1)
        .find(|&at| body[at..].chars().next().is_some_and(|c| !c.is_whitespace() && c != '#'))
        .unwrap_or(body.len());
    Some(&body[..end])
}

fn parse_yaml<T: serde::de::DeserializeOwned>(yaml: &str, what: &str) -> T {
    serde_saphyr::from_str(yaml).unwrap_or_else(|error| fail(&format!("pnpm2nix: reading {what}: {error}")))
}

/// Expand `patchedDependencies` onto concrete `name@version` package keys
/// with pnpm's own matching (exact version, then a unique satisfying range,
/// then a bare name).
fn patched_dependencies(
    lockfile: &Lockfile,
    lockfile_text: &str,
    workspace_yaml: Option<&str>,
    packages: &BTreeMap<String, Package>,
) -> BTreeMap<String, Patch> {
    let Some(hashes) = &lockfile.patched_dependencies else { return BTreeMap::new() };
    let main = pnpm_lockfile::extract_main_document(lockfile_text);
    let mut paths: BTreeMap<String, String> = top_level_section(&main, "patchedDependencies")
        .map(|section| parse_yaml::<LockfilePatches>(section, "pnpm-lock.yaml patchedDependencies"))
        .map(|patches| patches.patched_dependencies)
        .unwrap_or_default()
        .into_iter()
        .filter_map(|(key, entry)| match entry {
            LockfilePatchEntry::WithPath { path } => Some((key, path)),
            LockfilePatchEntry::HashOnly(_) => None,
        })
        .collect();
    if let Some(workspace_yaml) = workspace_yaml {
        let workspace = parse_yaml::<WorkspacePatches>(workspace_yaml, "pnpm-workspace.yaml");
        for (key, path) in workspace.patched_dependencies {
            paths.entry(key).or_insert(path);
        }
    }
    let inputs = hashes.iter().filter_map(|(key, hash)| {
        let path = paths.get(key)?;
        Some((key.clone(), PatchInput { hash: hash.clone(), patch_file_path: Some(path.into()) }))
    });
    let groups = group_patched_dependencies(inputs).unwrap_or_else(|error| fail(&format!("pnpm2nix: {error}")));

    let mut used = BTreeSet::new();
    let mut resolved = BTreeMap::new();
    for (key, package) in packages {
        let patch = get_patch_info(Some(&groups), &package.name, &package.version)
            .unwrap_or_else(|error| fail(&format!("pnpm2nix: {error}")));
        if let Some(patch) = patch {
            used.insert(patch.key.clone());
            let path = patch.patch_file_path.as_ref().expect("every grouped patch has a path");
            resolved.insert(key.clone(), Patch { path: path.to_string_lossy().into_owned(), hash: patch.hash.clone() });
        }
    }
    let unused: Vec<&String> = groups
        .values()
        .flat_map(|group| {
            group.exact.values().chain(group.range.iter().map(|item| &item.patch)).chain(group.all.iter())
        })
        .map(|patch| &patch.key)
        .filter(|key| !used.contains(*key))
        .collect();
    if !unused.is_empty() {
        fail(&format!("pnpm2nix: patchedDependencies match no locked package: {unused:?}"));
    }
    resolved
}

fn string_map(map: &BTreeMap<String, String>) -> Value {
    Value::make_attrset_from_iter(map.iter().map(|(key, value)| (key.as_str(), Value::make_string(value))))
}

fn string_list_or_null(list: Option<&[String]>) -> Value {
    list.map_or_else(Value::make_null, |items| {
        Value::make_list(&items.iter().map(|item| Value::make_string(item)).collect::<Vec<_>>())
    })
}
