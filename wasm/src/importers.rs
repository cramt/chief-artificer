//! Per-importer plans: what each workspace project links, reaches and
//! hoists.
//!
//! pnpm hoists once per install, across the whole workspace. pnpm2nix
//! gives every importer its own node_modules, pruned to its closure, so
//! that bumping a dependency only rebuilds the importers that reach it.
//! Hoisting workspace-wide would put every importer's dependencies in
//! every other importer's hoist directory and undo that. So each importer
//! is planned the way pnpm plans a filtered install of just that project
//! (`pnpm --filter <project> install`, `pnpm deploy`): the lockfile is
//! narrowed with pnpm's `filter_by_importers`, then hoisted with pnpm's
//! hoist pass.

use crate::{
    fail,
    string_list,
    string_map,
};
use nix_wasm_rust::Value;
use pnpm_hoist::{
    HoistInputs,
    HoistKind,
    build_direct_deps_by_importer,
    build_hoist_graph_with_max_length,
    get_hoisted_dependencies,
};
use pnpm_lockfile::{
    FilterByImportersOptions,
    ImporterDepVersion,
    IncludedDependencies,
    Lockfile,
    PackageKey,
    PkgName,
    ResolvedDependencyMap,
};
use pnpm_matcher::create_matcher;
use pnpm_package_manifest::DependencyGroup;
use std::collections::{
    BTreeMap,
    HashSet,
};

pub struct Options<'a> {
    pub skipped: &'a HashSet<PackageKey>,
    pub include_dev: bool,
    pub hoist_pattern: Vec<String>,
    pub public_hoist_pattern: Vec<String>,
    pub virtual_store_dir_max_length: usize,
}

pub struct Importer {
    deps: BTreeMap<String, String>,
    dev_deps: BTreeMap<String, String>,
    optional_deps: BTreeMap<String, String>,
    /// Every snapshot this importer reaches, sorted.
    closure: Vec<String>,
    /// Alias → snapshot key, for `node_modules/.pnpm/node_modules`.
    hoisted_private: BTreeMap<String, String>,
    /// Alias → snapshot key, for the importer's own `node_modules`.
    hoisted_public: BTreeMap<String, String>,
}

impl Importer {
    pub fn closure(&self) -> &Vec<String> {
        &self.closure
    }

    pub fn to_nix(&self) -> Value {
        Value::make_attrset(&[
            ("deps", string_map(&self.deps)),
            ("devDeps", string_map(&self.dev_deps)),
            ("optionalDeps", string_map(&self.optional_deps)),
            ("closure", string_list(&self.closure)),
            (
                "hoisted",
                Value::make_attrset(&[
                    ("private", string_map(&self.hoisted_private)),
                    ("public", string_map(&self.hoisted_public)),
                ]),
            ),
        ])
    }
}

pub fn plan(lockfile: &Lockfile, options: &Options<'_>) -> BTreeMap<String, Importer> {
    let include = IncludedDependencies {
        dependencies: true,
        dev_dependencies: options.include_dev,
        optional_dependencies: true,
    };
    let mut groups = vec![DependencyGroup::Prod, DependencyGroup::Optional];
    if options.include_dev {
        groups.push(DependencyGroup::Dev);
    }
    lockfile
        .importers
        .iter()
        .map(|(id, project)| {
            let filtered = lockfile
                .filter_by_importers(
                    vec![id.clone()],
                    &FilterByImportersOptions {
                        include,
                        skipped: options.skipped.clone(),
                        fail_on_missing_dependencies: false,
                        peer_edges: Default::default(),
                    },
                )
                .unwrap_or_else(|error| fail(&format!("pnpm2nix: {error}")));
            let (hoisted_private, hoisted_public) = hoist(&filtered, id, &groups, options);
            let group = |deps: &Option<ResolvedDependencyMap>| -> BTreeMap<String, String> {
                deps.iter()
                    .flatten()
                    .map(|(name, spec)| (name.to_string(), importer_dep_key(name, &spec.version)))
                    .collect()
            };
            let mut closure: Vec<String> =
                filtered.snapshots.iter().flatten().map(|(key, _)| key.to_string()).collect();
            closure.sort();
            let importer = Importer {
                deps: group(&project.dependencies),
                dev_deps: group(&project.dev_dependencies),
                optional_deps: group(&project.optional_dependencies),
                closure,
                hoisted_private,
                hoisted_public,
            };
            (id.clone(), importer)
        })
        .collect()
}

fn hoist(
    filtered: &Lockfile,
    importer_id: &str,
    groups: &[DependencyGroup],
    options: &Options<'_>,
) -> (BTreeMap<String, String>, BTreeMap<String, String>) {
    let (Some(snapshots), Some(packages)) = (&filtered.snapshots, &filtered.packages) else {
        return Default::default();
    };
    let graph = build_hoist_graph_with_max_length(snapshots, packages, options.virtual_store_dir_max_length);
    let direct = build_direct_deps_by_importer(
        filtered.importers.iter().filter(|(id, _)| id.as_str() == importer_id),
        groups.iter().copied(),
    );
    let inputs = HoistInputs {
        graph: &graph,
        direct_deps_by_importer: &direct,
        skipped: options.skipped,
        private_pattern: create_matcher(&options.hoist_pattern),
        public_pattern: create_matcher(&options.public_hoist_pattern),
        // The importer's node_modules holds .pnpm, so the virtual store
        // reaches its root dependencies by walking up.
        hoist_root_dependencies: false,
        hoisted_workspace_packages: None,
    };
    let mut private = BTreeMap::new();
    let mut public = BTreeMap::new();
    let Some(result) = get_hoisted_dependencies(&inputs) else { return (private, public) };
    // `hoisted_dependencies` holds what was placed; the by-node map also
    // records candidates the pass passed over (skipped or missing nodes).
    for (key, aliases) in result.hoisted_dependencies {
        for (alias, kind) in aliases {
            let target = match kind {
                HoistKind::Private => &mut private,
                HoistKind::Public => &mut public,
            };
            target.insert(alias, key.clone());
        }
    }
    (private, public)
}

fn importer_dep_key(name: &PkgName, version: &ImporterDepVersion) -> String {
    match version {
        ImporterDepVersion::Alias(key) => key.to_string(),
        other => format!("{name}@{other}"),
    }
}
