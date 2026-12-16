//! Which snapshots this platform skips, decided by pnpm's
//! `package-is-installable` against the platform Nix builds for.

use pnpm_lockfile::{
    Lockfile,
    PackageKey,
};
use pnpm_package_is_installable::{
    InstallabilityOptions,
    InstallabilityVerdict,
    PackageInstallabilityManifest,
    WantedEngine,
    package_is_installable,
};
use std::collections::HashSet;

/// The platform and runtime Nix builds for, in npm's spelling.
pub struct Target {
    pub os: String,
    pub cpu: String,
    pub libc: String,
    pub node_version: String,
}

/// Optional snapshots this target cannot install. pnpm installs an
/// incompatible non-optional package anyway, with a warning, unless
/// `engineStrict` is set; then it is an error.
pub fn skipped(lockfile: &Lockfile, target: &Target, engine_strict: bool) -> Result<HashSet<PackageKey>, String> {
    let (Some(snapshots), Some(packages)) = (&lockfile.snapshots, &lockfile.packages) else {
        return Ok(HashSet::new());
    };
    let options = InstallabilityOptions {
        engine_strict,
        optional: false,
        current_node_version: &target.node_version,
        pnpm_version: None,
        current_os: &target.os,
        current_cpu: &target.cpu,
        current_libc: &target.libc,
        supported_architectures: None,
    };
    let mut skipped = HashSet::new();
    for (key, snapshot) in snapshots {
        let Some(metadata) = packages.get(&key.without_peer()) else { continue };
        let manifest = PackageInstallabilityManifest {
            name: key.name.to_string(),
            engines: metadata.engines.as_ref().map(|engines| WantedEngine {
                node: engines.get("node").cloned(),
                pnpm: engines.get("pnpm").cloned(),
            }),
            cpu: metadata.cpu.clone(),
            os: metadata.os.clone(),
            libc: metadata.libc.as_ref().map(|libc| libc.to_vec()),
        };
        let options = InstallabilityOptions { optional: snapshot.optional, ..options };
        match package_is_installable(&key.to_string(), &manifest, &options) {
            Ok(InstallabilityVerdict::SkipOptional { .. }) => {
                skipped.insert(key.clone());
            }
            Ok(InstallabilityVerdict::Installable | InstallabilityVerdict::ProceedWithWarning { .. }) => {}
            Err(error) => return Err(error.to_string()),
        }
    }
    Ok(skipped)
}
