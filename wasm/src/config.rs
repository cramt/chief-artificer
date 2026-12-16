//! The settings a frozen install reads from `pnpm-workspace.yaml`.
//!
//! pnpm's own config crate also reads `.npmrc`, the environment and the
//! network, so the keys are deserialized here; everything that interprets
//! them (override application, pattern matching, hoisting) is pnpm's.

use indexmap::IndexMap;
use pnpm_catalogs_types::Catalogs;
use serde::Deserialize;
use std::collections::BTreeMap;

#[derive(Deserialize, Default)]
#[serde(rename_all = "camelCase", default)]
pub struct WorkspaceConfig {
    catalog: Option<BTreeMap<String, String>>,
    catalogs: Option<Catalogs>,
    /// Written order matters: pnpm applies overrides in it.
    pub overrides: Option<IndexMap<String, String>>,
    pub patched_dependencies: BTreeMap<String, String>,
    hoist: Option<bool>,
    hoist_pattern: Option<Vec<String>>,
    public_hoist_pattern: Option<Vec<String>>,
    shamefully_hoist: Option<bool>,
    pub engine_strict: bool,
    pub ignored_optional_dependencies: Vec<String>,
    virtual_store_dir_max_length: Option<u64>,
    allow_builds: BTreeMap<String, serde_json::Value>,
    pub dangerously_allow_all_builds: bool,
}

impl WorkspaceConfig {
    pub fn parse(yaml: Option<&str>) -> Result<Self, String> {
        match yaml {
            None => Ok(Self::default()),
            Some(yaml) => serde_saphyr::from_str(yaml).map_err(|error| format!("pnpm-workspace.yaml: {error}")),
        }
    }

    /// `catalog:` is the default catalog, and may not also be given as
    /// `catalogs.default`.
    pub fn catalogs(&self) -> Result<Catalogs, String> {
        let mut catalogs = self.catalogs.clone().unwrap_or_default();
        if let Some(default) = &self.catalog {
            if catalogs.contains_key("default") {
                return Err("pnpm-workspace.yaml: the default catalog is defined twice, as `catalog` and `catalogs.default`".into());
            }
            catalogs.insert("default".into(), default.clone());
        }
        Ok(catalogs)
    }

    /// pnpm's defaults: everything hoisted privately (`['*']`), nothing
    /// publicly. `hoist: false` turns private hoisting off;
    /// `shamefullyHoist` hoists everything publicly.
    pub fn hoist_pattern(&self) -> Vec<String> {
        if self.hoist == Some(false) {
            return Vec::new();
        }
        self.hoist_pattern.clone().unwrap_or_else(|| vec!["*".into()])
    }

    pub fn public_hoist_pattern(&self) -> Vec<String> {
        if self.shamefully_hoist == Some(true) {
            return vec!["*".into()];
        }
        self.public_hoist_pattern.clone().unwrap_or_default()
    }

    pub fn virtual_store_dir_max_length(&self) -> usize {
        let length = self.virtual_store_dir_max_length.unwrap_or(pnpm_lockfile::DEFAULT_VIRTUAL_STORE_DIR_MAX_LENGTH);
        usize::try_from(length).unwrap_or(usize::MAX)
    }

    /// `allowBuilds` entries pnpm has a decision for. A non-boolean value is
    /// the placeholder `pnpm approve-builds` writes for an undecided
    /// package, which pnpm reads as no rule.
    pub fn decided_allow_builds(&self) -> std::collections::HashMap<String, bool> {
        self.allow_builds
            .iter()
            .filter_map(|(key, value)| Some((key.clone(), value.as_bool()?)))
            .collect()
    }
}
