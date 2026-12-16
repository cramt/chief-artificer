//! `patchedDependencies`, expanded onto concrete `name@version` package
//! keys with pnpm's own matching: an exact version, then a unique
//! satisfying range, then a bare name.

use crate::fail;
use nix_wasm_rust::Value;
use pnpm_lockfile::Lockfile;
use pnpm_patching_config::{
    PatchInput,
    get_patch_info,
    group_patched_dependencies,
};
use std::collections::{
    BTreeMap,
    BTreeSet,
};

pub struct Patch {
    path: String,
    hash: String,
}

impl Patch {
    pub fn to_nix(&self) -> Value {
        Value::make_attrset(&[("path", Value::make_string(&self.path)), ("hash", Value::make_string(&self.hash))])
    }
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

/// `packages` are the `(key, name, version)` of every locked package.
pub fn resolve<'a>(
    lockfile: &Lockfile,
    lockfile_text: &str,
    workspace_paths: &BTreeMap<String, String>,
    packages: impl IntoIterator<Item = (&'a str, &'a str, &'a str)>,
) -> BTreeMap<String, Patch> {
    let Some(hashes) = &lockfile.patched_dependencies else { return BTreeMap::new() };
    let main = pnpm_lockfile::extract_main_document(lockfile_text);
    let mut paths: BTreeMap<String, String> = top_level_section(&main, "patchedDependencies")
        .map(|section| {
            serde_saphyr::from_str::<LockfilePatches>(section)
                .unwrap_or_else(|error| fail(&format!("pnpm2nix: reading pnpm-lock.yaml patchedDependencies: {error}")))
        })
        .map(|patches| patches.patched_dependencies)
        .unwrap_or_default()
        .into_iter()
        .filter_map(|(key, entry)| match entry {
            LockfilePatchEntry::WithPath { path } => Some((key, path)),
            LockfilePatchEntry::HashOnly(_) => None,
        })
        .collect();
    for (key, path) in workspace_paths {
        paths.entry(key.clone()).or_insert_with(|| path.clone());
    }
    let inputs = hashes.iter().filter_map(|(key, hash)| {
        let path = paths.get(key)?;
        Some((key.clone(), PatchInput { hash: hash.clone(), patch_file_path: Some(path.into()) }))
    });
    let groups = group_patched_dependencies(inputs).unwrap_or_else(|error| fail(&format!("pnpm2nix: {error}")));

    let mut used = BTreeSet::new();
    let mut resolved = BTreeMap::new();
    for (key, name, version) in packages {
        let patch = get_patch_info(Some(&groups), name, version).unwrap_or_else(|error| fail(&format!("pnpm2nix: {error}")));
        if let Some(patch) = patch {
            used.insert(patch.key.clone());
            let path = patch.patch_file_path.as_ref().expect("every grouped patch has a path");
            resolved.insert(key.to_string(), Patch { path: path.to_string_lossy().into_owned(), hash: patch.hash.clone() });
        }
    }
    let unused: Vec<&String> = groups
        .values()
        .flat_map(|group| group.exact.values().chain(group.range.iter().map(|item| &item.patch)).chain(group.all.iter()))
        .map(|patch| &patch.key)
        .filter(|key| !used.contains(*key))
        .collect();
    if !unused.is_empty() {
        fail(&format!("pnpm2nix: patchedDependencies match no locked package: {unused:?}"));
    }
    resolved
}
