//! `builtins.wasm` entry point for pnpm2nix: the install plan of a pnpm
//! workspace, computed by pnpm's own crates.
//!
//! Nix reads every file and passes the text in, and does every fetch and
//! build. This module turns lockfile, workspace config and manifests into
//! the plan: what to fetch, which snapshots the platform installs, how the
//! virtual store is named, what each importer reaches and hoists.

mod config;
mod fetch;
mod freshness;
mod importers;
mod installability;
mod patches;

use config::WorkspaceConfig;
use fetch::Fetch;
use installability::Target;
use nix_wasm_rust::{
    Type,
    Value,
    panic as nix_panic,
};
use pnpm_build_policy::AllowBuildPolicy;
use pnpm_lockfile::{
    Lockfile,
    PackageKey,
    PkgName,
    SnapshotDepRef,
};
use pnpm_strongly_connected_components::StronglyConnectedComponents;
use std::{
    collections::{
        BTreeMap,
        BTreeSet,
        HashMap,
        HashSet,
    },
    path::Path,
};

/// Accepts an attrset; every attribute but `lockfile` is optional.
///
/// - `lockfile`: text of `pnpm-lock.yaml`
/// - `workspaceYaml`: text of `pnpm-workspace.yaml`, or null
/// - `readManifest`: importer id → text of its `package.json`, or null
///   when there is none. When given, the lockfile must satisfy every
///   manifest, as `pnpm install --frozen-lockfile` requires. A function so
///   Nix reads exactly the manifests of the importers the lockfile has.
/// - `target`: `{ os, cpu, libc, nodeVersion }` in npm's spelling. When
///   given, optional dependencies it cannot install are skipped.
/// - `includeDev`: whether importers keep their devDependencies (default true)
#[unsafe(no_mangle)]
pub extern "C" fn plan(arg: Value) -> Value {
    let text = required_string(arg, "lockfile");
    let workspace_yaml = optional(arg, "workspaceYaml").map(|value| value.get_string());
    let read_manifest = optional(arg, "readManifest");
    let target = optional(arg, "target").map(|target| Target {
        os: required_string(target, "os"),
        cpu: required_string(target, "cpu"),
        libc: required_string(target, "libc"),
        node_version: required_string(target, "nodeVersion"),
    });
    let include_dev = optional(arg, "includeDev").is_none_or(|value| value.get_bool());

    let lockfile = Lockfile::parse(&text, Path::new("pnpm-lock.yaml"))
        .unwrap_or_else(|error| fail(&format!("pnpm2nix: {error}")))
        .unwrap_or_else(|| fail("pnpm2nix: pnpm-lock.yaml has no workspace document"));
    let config = WorkspaceConfig::parse(workspace_yaml.as_deref()).unwrap_or_else(|error| fail(&format!("pnpm2nix: {error}")));

    if let Some(read_manifest) = read_manifest {
        let manifests: BTreeMap<String, String> = lockfile
            .importers
            .keys()
            .filter_map(|id| {
                let text = read_manifest.call(&[Value::make_string(id)]);
                (!matches!(text.get_type(), Type::Null)).then(|| (id.clone(), text.get_string()))
            })
            .collect();
        freshness::check(&lockfile, &config, &manifests).unwrap_or_else(|error| fail(&format!("pnpm2nix: {error}")));
    }
    let skipped = match &target {
        Some(target) => installability::skipped(&lockfile, target, config.engine_strict)
            .unwrap_or_else(|error| fail(&format!("pnpm2nix: {error}"))),
        None => HashSet::new(),
    };
    let max_length = config.virtual_store_dir_max_length();
    let build_policy =
        AllowBuildPolicy::from_approvals(&config.decided_allow_builds(), config.dangerously_allow_all_builds)
            .unwrap_or_else(|error| fail(&format!("pnpm2nix: pnpm-workspace.yaml allowBuilds: {error}")));

    let packages = packages(&lockfile);
    let snapshots = snapshots(&lockfile, &skipped, max_length, &build_policy);
    let importers = importers::plan(
        &lockfile,
        &importers::Options {
            skipped: &skipped,
            include_dev,
            hoist_pattern: config.hoist_pattern(),
            public_hoist_pattern: config.public_hoist_pattern(),
            virtual_store_dir_max_length: max_length,
        },
    );
    reject_unfetchable(&packages, &snapshots, importers.values().flat_map(importers::Importer::closure));
    let cycles = cycles(&snapshots);
    let patched = patches::resolve(
        &lockfile,
        &text,
        &config.patched_dependencies,
        packages.iter().map(|(key, package)| (key.as_str(), package.name.as_str(), package.version.as_str())),
    );
    let workspace_packages: Vec<String> =
        snapshots.iter().filter(|(_, snapshot)| snapshot.workspace).map(|(key, _)| key.clone()).collect();
    let mut skipped: Vec<String> = skipped.iter().map(ToString::to_string).collect();
    skipped.sort();

    Value::make_attrset(&[
        ("lockfileVersion", Value::make_string(&lockfile.lockfile_version.to_string())),
        (
            "packages",
            Value::make_attrset_from_iter(
                packages.iter().filter_map(|(key, package)| Some((key.as_str(), package.to_nix()?))),
            ),
        ),
        ("snapshots", Value::make_attrset_from_iter(snapshots.iter().map(|(key, snapshot)| (key.as_str(), snapshot.to_nix())))),
        ("importers", Value::make_attrset_from_iter(importers.iter().map(|(id, importer)| (id.as_str(), importer.to_nix())))),
        ("workspacePackages", string_list(&workspace_packages)),
        ("patchedDependencies", Value::make_attrset_from_iter(patched.iter().map(|(key, patch)| (key.as_str(), patch.to_nix())))),
        ("cycles", Value::make_list(&cycles.iter().map(|members| string_list(members)).collect::<Vec<_>>())),
        ("skipped", string_list(&skipped)),
    ])
}

pub(crate) fn fail(message: &str) -> ! {
    nix_panic(message)
}

fn optional(arg: Value, name: &str) -> Option<Value> {
    arg.get_attr(name).filter(|value| !matches!(value.get_type(), Type::Null))
}

fn required_string(arg: Value, name: &str) -> String {
    arg.get_attr(name).unwrap_or_else(|| fail(&format!("pnpm2nix plan: missing `{name}`"))).get_string()
}

struct Package {
    name: String,
    version: String,
    /// `None` when Nix cannot pin it; only an error if something reaches it.
    fetch: Option<Fetch>,
    has_bin: bool,
}

impl Package {
    fn to_nix(&self) -> Option<Value> {
        Some(Value::make_attrset(&[
            ("name", Value::make_string(&self.name)),
            ("version", Value::make_string(&self.version)),
            ("fetch", self.fetch.as_ref()?.to_nix()),
            ("hasBin", Value::make_bool(self.has_bin)),
        ]))
    }
}

fn packages(lockfile: &Lockfile) -> BTreeMap<String, Package> {
    let Some(packages) = &lockfile.packages else { return BTreeMap::new() };
    packages
        .iter()
        .map(|(key, meta)| {
            let name = key.name.to_string();
            let version = key.suffix.version().to_string();
            let package = Package {
                fetch: Fetch::of(&key.name, &version, &meta.resolution),
                name: name.clone(),
                version: version.clone(),
                has_bin: meta.has_bin.unwrap_or(false),
            };
            (format!("{name}@{version}"), package)
        })
        .collect()
}

struct Snapshot {
    name: String,
    version: String,
    /// The `packages` key to install, absent for a workspace package.
    package: Option<String>,
    workspace: bool,
    /// The directory under `node_modules/.pnpm/`, named as pnpm names it.
    dir_name: String,
    deps: BTreeMap<String, String>,
    optional: bool,
    /// Whether pnpm's build policy lets this snapshot run its lifecycle
    /// scripts. Whether it has any is only known once it is fetched.
    allow_build: bool,
}

impl Snapshot {
    fn to_nix(&self) -> Value {
        Value::make_attrset(&[
            ("name", Value::make_string(&self.name)),
            ("version", Value::make_string(&self.version)),
            ("package", self.package.as_deref().map_or_else(Value::make_null, Value::make_string)),
            ("workspace", Value::make_bool(self.workspace)),
            ("dirName", Value::make_string(&self.dir_name)),
            ("deps", string_map(&self.deps)),
            ("optional", Value::make_bool(self.optional)),
            ("allowBuild", Value::make_bool(self.allow_build)),
        ])
    }
}

/// Every snapshot this platform installs, with its dependencies on skipped
/// ones dropped, as pnpm leaves them unlinked.
fn snapshots(
    lockfile: &Lockfile,
    skipped: &HashSet<PackageKey>,
    max_length: usize,
    build_policy: &AllowBuildPolicy,
) -> BTreeMap<String, Snapshot> {
    let Some(snapshots) = &lockfile.snapshots else { return BTreeMap::new() };
    snapshots
        .iter()
        .filter(|(key, _)| !skipped.contains(*key))
        .map(|(key, entry)| {
            let name = key.name.to_string();
            let version = key.suffix.version().to_string();
            let dir_name = key.to_virtual_store_name(max_length);
            let snapshot = if is_workspace_ref(&version) {
                Snapshot {
                    name,
                    version,
                    package: None,
                    workspace: true,
                    dir_name,
                    deps: BTreeMap::new(),
                    optional: entry.optional,
                    allow_build: false,
                }
            } else {
                let mut deps = BTreeMap::new();
                for group in [&entry.dependencies, &entry.optional_dependencies].into_iter().flatten() {
                    for (alias, dep_ref) in group {
                        if dep_ref.resolve(alias).is_some_and(|dep| skipped.contains(&dep)) {
                            continue;
                        }
                        deps.insert(alias.to_string(), snapshot_dep_key(alias, dep_ref));
                    }
                }
                Snapshot {
                    package: Some(format!("{name}@{version}")),
                    name,
                    version,
                    workspace: false,
                    dir_name,
                    deps,
                    optional: entry.optional,
                    // Undecided (no rule) is not allowed: pnpm 10+ skips it.
                    allow_build: build_policy.check(&key.to_string()) == Some(true),
                }
            };
            (key.to_string(), snapshot)
        })
        .collect()
}

fn snapshot_dep_key(alias: &PkgName, dep_ref: &SnapshotDepRef) -> String {
    match dep_ref.resolve(alias) {
        Some(key) => key.to_string(),
        None => format!("{alias}@{dep_ref}"),
    }
}

fn is_workspace_ref(version: &str) -> bool {
    ["link:", "file:", "workspace:"].iter().any(|prefix| version.starts_with(prefix))
}

/// A snapshot something installs whose package Nix cannot pin (a plain URL
/// without an integrity, a local directory) fails the plan here, rather
/// than as a module-not-found at runtime.
fn reject_unfetchable<'a>(
    packages: &BTreeMap<String, Package>,
    snapshots: &BTreeMap<String, Snapshot>,
    reached: impl Iterator<Item = &'a String>,
) {
    let reached: BTreeSet<&String> = reached.collect();
    let unfetchable: Vec<&str> = reached
        .into_iter()
        .filter_map(|key| snapshots.get(key)?.package.as_deref())
        .filter(|package| packages.get(*package).is_none_or(|package| package.fetch.is_none()))
        .collect();
    if !unfetchable.is_empty() {
        fail(&format!(
            "pnpm2nix: cannot pin {unfetchable:?}: Nix fetches registry and URL tarballs by integrity and git dependencies by commit, and these have neither."
        ));
    }
}

/// Non-trivial strongly connected components of the snapshot graph. Members
/// of one cycle share a cell derivation, since derivations can't reference
/// each other cyclically.
fn cycles(snapshots: &BTreeMap<String, Snapshot>) -> Vec<Vec<String>> {
    let keys: Vec<&str> =
        snapshots.iter().filter(|(_, snapshot)| !snapshot.workspace).map(|(key, _)| key.as_str()).collect();
    let index: HashMap<&str, usize> = keys.iter().enumerate().map(|(i, key)| (*key, i)).collect();
    let adjacency: Vec<Vec<usize>> = keys
        .iter()
        .map(|key| snapshots[*key].deps.values().filter_map(|dep| index.get(dep.as_str()).copied()).collect())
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

pub(crate) fn string_map(map: &BTreeMap<String, String>) -> Value {
    Value::make_attrset_from_iter(map.iter().map(|(key, value)| (key.as_str(), Value::make_string(value))))
}

pub(crate) fn string_list(items: &[String]) -> Value {
    Value::make_list(&items.iter().map(|item| Value::make_string(item)).collect::<Vec<_>>())
}
