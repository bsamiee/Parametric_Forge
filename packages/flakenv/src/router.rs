// --- [IMPORTS] ---------------------------------------------------------------------------

use std::fs;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};
use thiserror::Error;

use crate::cache::Activation;
use crate::hooks::{Env, command_in};
use crate::trust::{
    TrustError, canonical_or_self, sha256_hex, with_file_lock, write_atomic_private,
};

// --- [ERRORS] ----------------------------------------------------------------------------

#[derive(Debug, Error)]
pub(crate) enum RouterError {
    #[error(transparent)]
    Storage(#[from] TrustError),
    #[error("cannot run {program}: {source}")]
    Spawn {
        program: String,
        #[source]
        source: std::io::Error,
    },
    #[error("Nix could not resolve {root}: {stderr}")]
    Nix { root: PathBuf, stderr: String },
    #[error("invalid Nix route in {root}: {source}")]
    Route {
        root: PathBuf,
        #[source]
        source: serde_json::Error,
    },
    #[error("expected a worktree-relative watch path, got {0}")]
    Watch(PathBuf),
    #[error("flake inputs changed during evaluation of {0}")]
    Changed(PathBuf),
}

// --- [MODELS] ----------------------------------------------------------------------------

#[derive(Debug)]
pub(crate) enum RootKind {
    Flake(PathBuf),
    Envrc(PathBuf),
}

#[derive(Debug, Deserialize, Serialize)]
pub(crate) struct Route {
    pub(crate) attr: String,
    pub(crate) drv: Option<String>,
    pub(crate) activation: Option<Activation>,
    pub(crate) scope: Option<Scope>,
    pub(crate) source: Option<PathBuf>,
    watches: Vec<PathBuf>,
    #[serde(skip)]
    pub(crate) fingerprint: Option<String>,
}

#[derive(Deserialize)]
struct FlakeMetadata {
    fingerprint: String,
}

#[derive(Debug, Deserialize, Serialize)]
struct CachedRoutes<P, R> {
    fingerprint: String,
    routes: Vec<(P, R)>,
}

#[derive(Debug, Deserialize, Serialize)]
pub(crate) struct Scope {
    prefix: PathBuf,
    excluded: Vec<PathBuf>,
}

impl Scope {
    pub(crate) fn contains(&self, path: &Path) -> bool {
        path.starts_with(&self.prefix)
            && !self.excluded.iter().any(|prefix| path.starts_with(prefix))
    }
}

impl Route {
    fn derivations_are_available(&self) -> bool {
        self.drv
            .as_deref()
            .is_some_and(|drv| Path::new(drv).is_file())
            && self
                .activation
                .as_ref()
                .is_none_or(|activation| Path::new(&activation.derivation).is_file())
    }

    pub(crate) fn watches(&self, root: &Path) -> Result<Vec<PathBuf>, RouterError> {
        self.watches
            .iter()
            .chain(self.activation.iter().flat_map(|a| &a.watches))
            .map(|path| {
                if path.components().all(|part| {
                    matches!(
                        part,
                        std::path::Component::Normal(_) | std::path::Component::CurDir
                    )
                }) {
                    Ok(root.join(path))
                } else {
                    Err(RouterError::Watch(path.clone()))
                }
            })
            .collect()
    }

    pub(crate) fn snapshot_is_current(&self, root: &Path, watches: &[PathBuf]) -> bool {
        self.source.as_ref().is_none_or(|snapshot| {
            watches.iter().all(|path| {
                let Ok(relative) = path.strip_prefix(root) else {
                    return false;
                };
                let expected = snapshot.join(relative);
                !expected.is_file()
                    || fs::read(expected)
                        .is_ok_and(|snapshot| fs::read(path).is_ok_and(|bytes| bytes == snapshot))
            })
        })
    }
}

#[derive(Debug, Deserialize, Serialize)]
pub(crate) struct Watch {
    path: PathBuf,
    stamp: Option<[i64; 4]>,
    identity: Option<(u64, u64)>,
}

impl Watch {
    pub(crate) fn new(path: PathBuf) -> Self {
        let meta = fs::metadata(&path).ok();
        Self {
            path,
            stamp: meta.as_ref().map(|meta| {
                [
                    meta.mtime(),
                    meta.mtime_nsec(),
                    meta.ctime(),
                    meta.ctime_nsec(),
                ]
            }),
            identity: meta.map(|meta| (meta.dev(), meta.ino())),
        }
    }

    pub(crate) fn is_current(&self) -> bool {
        let current = Self::new(self.path.clone());
        current.stamp == self.stamp && current.identity == self.identity
    }
}

// --- [OPERATIONS] ------------------------------------------------------------------------

pub(crate) fn discover_root(cwd: &Path, home: Option<&Path>) -> Option<RootKind> {
    let home = home.map(canonical_or_self);
    cwd.ancestors()
        .take_while(|dir| *dir != Path::new("/") && home.as_deref() != Some(*dir))
        .find_map(|dir| {
            if dir.join(".envrc").is_file() {
                Some(RootKind::Envrc(dir.to_path_buf()))
            } else if dir.join("flake.nix").is_file() && dir.join("flake.lock").is_file() {
                Some(RootKind::Flake(dir.to_path_buf()))
            } else {
                None
            }
        })
}

pub(crate) fn resolve(
    nix: &str,
    root: &Path,
    cwd: &Path,
    system: &str,
    choice: Option<&str>,
    env: &Env,
    cache: &Path,
) -> Result<Route, RouterError> {
    let evaluate = || evaluate(nix, root, cwd, system, choice, env);
    if !Path::new(nix).is_absolute() {
        return evaluate();
    }
    let Some(source) = fingerprint(nix, root, env) else {
        return evaluate();
    };
    let nix_path = canonical_or_self(Path::new(nix));
    let settings: Vec<_> = env
        .iter()
        .filter(|(key, _)| {
            key.starts_with("NIX_")
                || key.starts_with("GIT_")
                || matches!(key.as_str(), "HOME" | "XDG_CONFIG_HOME")
        })
        .collect();
    let Ok(key) = serde_json::to_vec(&(root, system, choice, nix_path, settings)) else {
        return evaluate();
    };
    let cache = cache.join("routes-v1").join(sha256_hex(&[&key]));
    let entry = cache.with_extension("json");
    let relative = cwd.strip_prefix(root).unwrap_or_else(|_| Path::new(""));
    let covers = |previous: &Path, route: &Route| {
        choice.is_some()
            || route
                .scope
                .as_ref()
                .map_or_else(|| previous == relative, |scope| scope.contains(relative))
    };
    let read = || {
        fs::read(&entry)
            .ok()
            .and_then(|bytes| serde_json::from_slice::<CachedRoutes<PathBuf, Route>>(&bytes).ok())
            .filter(|cached| cached.fingerprint == source)
            .map_or_else(Vec::new, |cached| cached.routes)
    };
    let take = |routes: &mut Vec<(PathBuf, Route)>| {
        routes
            .extract_if(.., |(previous, route)| {
                covers(previous, route) && route.derivations_are_available()
            })
            .next()
            .map(|(_, route)| Route {
                fingerprint: Some(source.clone()),
                ..route
            })
    };
    if let Some(route) = take(&mut read()) {
        return Ok(route);
    }
    // Reuse the observed fingerprint when another process evaluated the same snapshot.
    with_file_lock(&cache.with_extension("lock"), || {
        let mut routes = read();
        if let Some(route) = take(&mut routes) {
            return Ok(route);
        }
        let mut route = evaluate()?;
        if fingerprint(nix, root, env).as_ref() != Some(&source) {
            return Err(RouterError::Changed(root.to_path_buf()));
        }
        route.fingerprint = Some(source.clone());
        if route.derivations_are_available() {
            let cached = CachedRoutes {
                fingerprint: source.clone(),
                routes: routes
                    .iter()
                    .filter(|(previous, old)| !covers(previous, old))
                    .map(|(previous, old)| (previous.as_path(), old))
                    .chain(std::iter::once((relative, &route)))
                    .collect(),
            };
            if let Ok(bytes) = serde_json::to_vec(&cached) {
                let _ = write_atomic_private(&entry, &bytes);
            }
        }
        Ok(route)
    })
    .or_else(|error| match error {
        RouterError::Storage(_) => evaluate(),
        other => Err(other),
    })
}

pub(crate) fn fingerprint(nix: &str, root: &Path, env: &Env) -> Option<String> {
    let output = command_in(nix, root, env)
        .args(["flake", "metadata", "--json", "--no-update-lock-file", "."])
        .output()
        .ok()?;
    output.status.success().then_some(())?;
    serde_json::from_slice::<FlakeMetadata>(&output.stdout)
        .ok()
        .map(|metadata| metadata.fingerprint)
}

fn evaluate(
    nix: &str,
    root: &Path,
    cwd: &Path,
    system: &str,
    choice: Option<&str>,
    env: &Env,
) -> Result<Route, RouterError> {
    let rel = cwd
        .strip_prefix(root)
        .unwrap_or_else(|_| Path::new(""))
        .to_string_lossy();
    let nix_string = |json: String| {
        format!(
            "builtins.fromJSON {}",
            serde_json::Value::String(json)
                .to_string()
                .replace("${", "\\${")
        )
    };
    let relative = nix_string(serde_json::Value::String(rel.into_owned()).to_string());
    let system = nix_string(serde_json::Value::String(system.to_owned()).to_string());
    let chosen = nix_string(
        choice
            .map_or(serde_json::Value::Null, Into::into)
            .to_string(),
    );
    let apply = format!(
        r#"outputs: let
          relative = {relative};
          system = {system};
          chosen = {chosen};
          index = outputs.lib.devEnvRoutes or {{}};
          routes = index.routes or {{}};
          entries = builtins.concatMap (attr: map (prefix: {{ inherit attr prefix; }}) routes.${{attr}})
            (builtins.attrNames routes);
          covers = prefix: path: prefix == "." || prefix == path ||
            builtins.substring 0 (builtins.stringLength prefix + 1) path == prefix + "/";
          matching = builtins.filter (row: covers row.prefix relative) entries;
          ranked = builtins.sort (a: b:
            a.prefix != "." && (b.prefix == "." ||
              builtins.stringLength a.prefix > builtins.stringLength b.prefix))
            matching;
          selected = if ranked == [] then {{ attr = "default"; prefix = "."; }} else builtins.head ranked;
          attr = if chosen == null then selected.attr else chosen;
          shell = outputs.devShells.${{system}}.${{attr}} or null;
        in {{
          inherit attr;
          source = index.source or null;
          scope = if chosen != null then null else {{
            prefix = if selected.prefix == "." then "" else selected.prefix;
            excluded = map (row: row.prefix) (builtins.filter
              (row: row.attr != attr && row.prefix != selected.prefix && covers selected.prefix row.prefix)
              entries);
          }};
          watches = index.route_watches or [];
          drv = if shell == null then null else shell.drvPath;
          activation = if shell == null then null else shell.flakenvActivation or null;
        }}"#
    );
    let output = command_in(nix, root, env)
        .args([
            "eval",
            "--json",
            "--no-update-lock-file",
            "--option",
            "allow-import-from-derivation",
            "false",
            "--apply",
            &apply,
            ".#.",
        ])
        .output()
        .map_err(|source| RouterError::Spawn {
            program: nix.to_owned(),
            source,
        })?;
    if !output.status.success() {
        return Err(RouterError::Nix {
            root: root.to_path_buf(),
            stderr: String::from_utf8_lossy(&output.stderr).trim().to_owned(),
        });
    }
    serde_json::from_slice(&output.stdout).map_err(|source| RouterError::Route {
        root: root.to_path_buf(),
        source,
    })
}

pub(crate) fn shell_quote(raw: &str) -> String {
    format!("'{}'", raw.replace('\'', "'\\''"))
}

pub(crate) fn source_watches(root: &Path, git: &str, env: &Env) -> Vec<PathBuf> {
    let mut paths = vec![root.join("flake.nix"), root.join("flake.lock")];
    let dot_git = root.join(".git");
    if !dot_git.is_dir() {
        paths.push(dot_git);
    }
    let tracked = command_in(git, root, env)
        .args([
            "rev-parse",
            "--path-format=absolute",
            "--git-path",
            "HEAD",
            "--git-path",
            "index",
            "--git-path",
            "packed-refs",
            "--git-path",
            "reftable/tables.list",
            "--git-common-dir",
        ])
        .output();
    if let Ok(index) = tracked
        && index.status.success()
    {
        let mut git_paths = index
            .stdout
            .strip_suffix(b"\n")
            .unwrap_or(&index.stdout)
            .split(|&byte| byte == b'\n')
            .map(|path| Path::new(std::ffi::OsStr::from_bytes(path)));
        if let Some(head) = git_paths.next() {
            paths.push(head.to_path_buf());
            let common = git_paths.next_back();
            paths.extend(git_paths.map(Path::to_path_buf));
            if let Some(common) = common
                && let Ok(head) = fs::read(head)
                && let Some(reference) = head.strip_prefix(b"ref: ")
            {
                let reference = reference.strip_suffix(b"\n").unwrap_or(reference);
                paths.push(common.join(std::ffi::OsStr::from_bytes(reference)));
            }
        }
        if let Ok(files) = command_in(git, root, env)
            .args(["ls-files", "-z", "--", "*.nix", "*toolchain.toml"])
            .output()
            && files.status.success()
        {
            paths.extend(
                files
                    .stdout
                    .split(|&byte| byte == 0)
                    .filter(|p| !p.is_empty())
                    .map(|path| root.join(std::ffi::OsStr::from_bytes(path))),
            );
        }
    }
    paths
}
