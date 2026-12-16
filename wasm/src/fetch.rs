//! How Nix fetches a locked package, from pnpm's typed resolution.

use nix_wasm_rust::Value;
use pnpm_lockfile::{
    LockfileResolution,
    PkgName,
};

const REGISTRY: &str = "https://registry.npmjs.org";

pub enum Fetch {
    /// Content-addressed by the lockfile's integrity: `fetchurl`.
    Tarball { url: String, integrity: String },
    /// Pinned by commit: `builtins.fetchGit`. `path` is the sub-directory
    /// holding the package, for monorepo git dependencies.
    Git { url: String, rev: String, path: Option<String> },
}

impl Fetch {
    /// `None` for what Nix cannot pin: a tarball URL with neither an
    /// integrity nor a git host's commit, or a local directory.
    pub fn of(name: &PkgName, version: &str, resolution: &LockfileResolution) -> Option<Self> {
        match resolution {
            LockfileResolution::Registry(registry) => {
                let (_, bare) = name.as_parts();
                Some(Self::Tarball {
                    url: format!("{REGISTRY}/{name}/-/{bare}-{version}.tgz"),
                    integrity: registry.integrity.to_string(),
                })
            }
            LockfileResolution::Tarball(tarball) => match &tarball.integrity {
                Some(integrity) => Some(Self::Tarball { url: tarball.tarball.clone(), integrity: integrity.to_string() }),
                None => git_host_archive(&tarball.tarball),
            },
            LockfileResolution::Git(git) => {
                Some(Self::Git { url: git.repo.clone(), rev: git.commit.clone(), path: git.path.clone() })
            }
            _ => None,
        }
    }

    pub fn to_nix(&self) -> Value {
        match self {
            Self::Tarball { url, integrity } => Value::make_attrset(&[
                ("type", Value::make_string("tarball")),
                ("url", Value::make_string(url)),
                ("integrity", Value::make_string(integrity)),
            ]),
            Self::Git { url, rev, path } => Value::make_attrset(&[
                ("type", Value::make_string("git")),
                ("url", Value::make_string(url)),
                ("rev", Value::make_string(rev)),
                ("path", path.as_deref().map_or_else(Value::make_null, Value::make_string)),
            ]),
        }
    }
}

/// pnpm records a dependency on a GitHub/GitLab/Bitbucket repo as the
/// host's archive URL for one commit, without an integrity. The commit
/// pins it, so it is fetched as that commit of the repo.
fn git_host_archive(url: &str) -> Option<Fetch> {
    let git = |host: &str, owner: &str, repo: &str, rev: &str| {
        let is_commit = rev.len() == 40 && rev.bytes().all(|byte| byte.is_ascii_hexdigit());
        is_commit.then(|| Fetch::Git { url: format!("https://{host}/{owner}/{repo}"), rev: rev.to_string(), path: None })
    };
    let rest = url.strip_prefix("https://")?;
    let parts: Vec<&str> = rest.split('/').collect();
    match parts.as_slice() {
        // codeload.github.com/<owner>/<repo>/tar.gz/<commit>
        ["codeload.github.com", owner, repo, "tar.gz", rev] => git("github.com", owner, repo, rev),
        // gitlab.com/<owner>/<repo>/-/archive/<commit>/<repo>-<commit>.tar.gz
        ["gitlab.com", owner, repo, "-", "archive", rev, _] => git("gitlab.com", owner, repo, rev),
        // bitbucket.org/<owner>/<repo>/get/<commit>.tar.gz
        ["bitbucket.org", owner, repo, "get", file] => git("bitbucket.org", owner, repo, file.strip_suffix(".tar.gz")?),
        _ => None,
    }
}
