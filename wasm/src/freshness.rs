//! pnpm's `--frozen-lockfile` check: every importer's `package.json` must
//! still be what the lockfile was resolved from.

use crate::config::WorkspaceConfig;
use pnpm_lockfile::{
    Lockfile,
    satisfies_package_manifest,
};
use pnpm_package_manifest::PackageManifest;
use pnpm_versions_overrider::VersionsOverrider;
use std::{
    collections::{
        BTreeMap,
        HashSet,
    },
    path::{
        Path,
        PathBuf,
    },
};

/// `manifests` maps importer ids to the text of their `package.json`.
pub fn check(lockfile: &Lockfile, config: &WorkspaceConfig, manifests: &BTreeMap<String, String>) -> Result<(), String> {
    let catalogs = config.catalogs()?;
    let overrider = match config.overrides.as_ref().filter(|overrides| !overrides.is_empty()) {
        None => None,
        Some(overrides) => {
            let parsed = pnpm_config_parse_overrides::parse_overrides_iter(overrides.iter(), &catalogs)
                .map_err(|error| format!("pnpm-workspace.yaml overrides: {error}"))?;
            // Relative `link:`/`file:` override targets anchor at the
            // workspace root, which importer paths are relative to.
            Some(VersionsOverrider::new(&parsed, Path::new(".")).with_catalogs(&catalogs))
        }
    };
    let auto_install_peers = lockfile.settings.as_ref().is_none_or(|settings| settings.auto_install_peers);

    for (importer_id, text) in manifests {
        let outdated = |reason: String| {
            format!(
                "Cannot install with \"frozen-lockfile\" because pnpm-lock.yaml is not up to date with {importer_id}/package.json: {reason}\n\
                 Run `pnpm install` and commit the lockfile."
            )
        };
        let importer = lockfile
            .importers
            .get(importer_id)
            .ok_or_else(|| outdated("the lockfile has no entry for this project".into()))?;
        let value = pnpm_package_manifest::parse_manifest(text)
            .map_err(|error| format!("{importer_id}/package.json: {error}"))?;
        let project_dir = PathBuf::from(importer_id);
        let mut manifest = PackageManifest::from_value(project_dir.join("package.json"), value);
        if let Some(overrider) = &overrider {
            overrider.apply(&mut manifest, Some(&project_dir));
        }
        let ignored = ignored_optional_names(&manifest, &config.ignored_optional_dependencies);
        satisfies_package_manifest(importer, &manifest, auto_install_peers, &|name| ignored.contains(name))
            .map_err(|reason| outdated(reason.to_string()))?;
    }
    Ok(())
}

/// `ignoredOptionalDependencies` drops names the manifest lists as optional,
/// as pnpm does before comparing.
fn ignored_optional_names(manifest: &PackageManifest, patterns: &[String]) -> HashSet<String> {
    if patterns.is_empty() {
        return HashSet::new();
    }
    let matcher = pnpm_matcher::create_matcher(patterns);
    manifest
        .value()
        .get("optionalDependencies")
        .and_then(|deps| deps.as_object())
        .into_iter()
        .flat_map(|deps| deps.keys())
        .filter(|name| matcher.matches(name))
        .cloned()
        .collect()
}
