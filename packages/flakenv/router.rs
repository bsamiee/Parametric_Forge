// --- [IMPORTS] ---------------------------------------------------------------------------

use std::collections::{BTreeMap, BTreeSet};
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
    #[serde(skip_serializing)]
    snapshot: Option<BTreeMap<PathBuf, Option<String>>>,
    watches: Vec<PathBuf>,
    #[serde(default)]
    pub(crate) inputs: Vec<Watch>,
    pub(crate) context: Option<PathBuf>,
    pub(crate) fingerprint: Option<String>,
}

#[derive(Deserialize)]
struct FlakeMetadata {
    fingerprint: String,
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
    fn available(&self) -> bool {
        self.activation.as_ref().map_or_else(
            || {
                self.drv
                    .as_deref()
                    .is_some_and(|drv| Path::new(drv).is_file())
            },
            |activation| activation.profile.is_dir() || Path::new(&activation.derivation).is_file(),
        )
    }

    fn watches(&self, root: &Path) -> Result<Vec<Watch>, RouterError> {
        self.watches
            .iter()
            .chain(self.activation.iter().flat_map(|a| &a.watches))
            .map(|path| {
                if !path.components().all(|part| {
                    matches!(
                        part,
                        std::path::Component::Normal(_) | std::path::Component::CurDir
                    )
                }) {
                    return Err(RouterError::Watch(path.clone()));
                }
                let watch = Watch::new(root.join(path));
                if let Some(snapshot) = &self.snapshot {
                    let matches = match snapshot.get(path).map(Option::as_deref) {
                        Some(None) => watch.path.try_exists().is_ok_and(|exists| !exists),
                        Some(Some("directory")) => watch.path.is_dir(),
                        Some(Some("symlink")) => watch.path.is_symlink(),
                        Some(Some(hash)) => {
                            fs::read(&watch.path).is_ok_and(|bytes| sha256_hex(&[&bytes]) == hash)
                        }
                        None => false,
                    };
                    if !matches {
                        return Err(RouterError::Changed(root.to_owned()));
                    }
                }
                Ok(watch)
            })
            .collect()
    }
}

#[derive(Debug, Deserialize, Serialize)]
pub(crate) struct Watch {
    pub(crate) path: PathBuf,
    stamp: Option<[i64; 4]>,
    identity: Option<(u64, u64)>,
    #[serde(skip_serializing_if = "Option::is_none")]
    tracked: Option<String>,
}

impl Watch {
    pub(crate) fn new(path: PathBuf) -> Self {
        let (stamp, identity) = Self::metadata(&path).unzip();
        Self {
            path,
            tracked: None,
            stamp,
            identity,
        }
    }

    fn metadata(path: &Path) -> Option<([i64; 4], (u64, u64))> {
        fs::metadata(path).ok().map(|meta| {
            (
                [
                    meta.mtime(),
                    meta.mtime_nsec(),
                    meta.ctime(),
                    meta.ctime_nsec(),
                ],
                (meta.dev(), meta.ino()),
            )
        })
    }

    pub(crate) fn is_current(&self) -> bool {
        self.stamp.zip(self.identity) == Self::metadata(&self.path)
    }

    // A refresh only changes the index stamp when the same files still enter the flake.
    pub(crate) fn refresh(&mut self, root: &Path, git: &str, env: &Env) -> bool {
        let current = Self::metadata(&self.path);
        if self.stamp.zip(self.identity) == current {
            return true;
        }
        let Some(expected) = &self.tracked else {
            return false;
        };
        if tracked_files(root, git, env).is_none_or(|names| sha256_hex(&[&names]) != *expected) {
            return false;
        }
        (self.stamp, self.identity) = current.unzip();
        true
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

pub(super) fn route_cache(
    runtime: &crate::Runtime,
    root: &Path,
    choice: Option<&str>,
    env: &Env,
) -> Option<PathBuf> {
    let nix = &runtime.nix;
    if !Path::new(nix).is_absolute() {
        return None;
    }
    let settings: Vec<_> = env
        .iter()
        .filter(|(key, _)| {
            key.starts_with("NIX_")
                || key.starts_with("GIT_")
                || matches!(key.as_str(), "HOME" | "XDG_CONFIG_HOME")
        })
        .collect();
    let nix_path = canonical_or_self(Path::new(nix));
    let Ok(key) = serde_json::to_vec(&(
        root,
        &runtime.system,
        choice,
        nix_path,
        &runtime.git,
        &runtime.priority,
        settings,
    )) else {
        return None;
    };
    Some(
        runtime
            .dirs
            .cache_root
            .join("routes-v4")
            .join(sha256_hex(&[&key])),
    )
}

pub(crate) fn resolve(
    runtime: &crate::Runtime,
    root: &Path,
    cwd: &Path,
    choice: Option<&str>,
    env: &Env,
    reload: bool,
) -> Result<Route, RouterError> {
    let nix = &runtime.nix;
    let relative = cwd.strip_prefix(root).unwrap_or(cwd);
    let current = std::cell::OnceCell::new();
    let source = || current.get_or_init(|| fingerprint(nix, root, env));
    let covers = |route: &Route| {
        choice.is_some()
            || route
                .scope
                .as_ref()
                .is_some_and(|scope| scope.contains(relative))
    };
    let cache = route_cache(runtime, root, choice, env);
    let unchanged = |input: &mut Watch| input.refresh(root, &runtime.git, env);
    let resolve = || {
        let mut inputs = source_watches(root, &runtime.git, env);
        let before = source();
        let mut route = evaluate(nix, root, cwd, &runtime.system, choice, env)?;
        inputs.extend(route.watches(root)?);
        let mut seen = BTreeSet::new();
        inputs.retain(|input| seen.insert(input.path.clone()));
        let managed = route.snapshot.is_some()
            && route.activation.is_some()
            && inputs.iter().any(|input| input.tracked.is_some());
        if !managed {
            if &fingerprint(nix, root, env) != before {
                return Err(RouterError::Changed(root.to_owned()));
            }
            route.fingerprint.clone_from(before);
        }
        if !inputs.iter_mut().all(unchanged) {
            return Err(RouterError::Changed(root.to_owned()));
        }
        route.inputs = inputs;
        if managed || route.fingerprint.is_some() {
            route.context.clone_from(&cache);
        }
        Ok(route)
    };
    let Some(ref cache) = cache else {
        return resolve();
    };
    let entry = cache.with_extension("json");
    let read = || {
        fs::read(&entry)
            .ok()
            .and_then(|bytes| serde_json::from_slice::<Vec<Route>>(&bytes).ok())
            .unwrap_or_default()
    };
    let take = |routes: &mut Vec<Route>, refresh: bool| {
        routes
            .extract_if(.., |route| {
                covers(route)
                    && route.context.as_ref() == Some(cache)
                    && route.available()
                    && route
                        .fingerprint
                        .as_ref()
                        .is_none_or(|value| Some(value) == source().as_ref())
                    && (if refresh {
                        route.inputs.iter_mut().all(unchanged)
                    } else {
                        route.inputs.iter().all(Watch::is_current)
                    })
            })
            .next()
    };
    if !reload && let Some(route) = take(&mut read(), false) {
        return Ok(route);
    }
    // Only the first caller evaluates a new route. No caller's environment is persisted.
    with_file_lock(&cache.with_extension("lock"), || {
        let mut routes = read();
        let route = if reload {
            resolve()?
        } else {
            if let Some(route) = take(&mut routes, false) {
                return Ok(route);
            }
            take(&mut routes, true).map_or_else(resolve, Ok)?
        };
        if covers(&route) && route.context.is_some() && route.available() {
            let updated = routes
                .iter()
                .filter(|old| !covers(old))
                .chain([&route])
                .collect::<Vec<_>>();
            if let Ok(bytes) = serde_json::to_vec(&updated) {
                let _ = write_atomic_private(&entry, &bytes);
            }
        }
        Ok(route)
    })
    .or_else(|error| match error {
        RouterError::Storage(_) => resolve(),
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
          activation = if shell == null then null else shell.flakenvActivation or null;
          watches = index.route_watches or [];
          # Returning the store path forces a second read and copy of the entire worktree.
          snapshot = path: let file = index.source + "/" + path; in {{
            name = path;
            value = if !builtins.pathExists file then null else
              let kind = builtins.readFileType file;
              in if kind == "regular" then builtins.hashFile "sha256" file else kind;
          }};
        in {{
          inherit attr activation watches;
          snapshot = if index ? source && activation != null
            then builtins.listToAttrs (map snapshot (watches ++ activation.watches))
            else null;
          scope = if chosen != null then null else {{
            prefix = if selected.prefix == "." then "" else selected.prefix;
            excluded = map (row: row.prefix) (builtins.filter
              (row: row.attr != attr && row.prefix != selected.prefix && covers selected.prefix row.prefix)
              entries);
          }};
          drv = if activation == null && shell != null then shell.drvPath else null;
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

fn tracked_files(root: &Path, git: &str, env: &Env) -> Option<Vec<u8>> {
    let files = command_in(git, root, env)
        .args(["ls-files", "-z", "--cached"])
        .output()
        .ok()?;
    files.status.success().then_some(files.stdout)
}

fn source_watches(root: &Path, git: &str, env: &Env) -> Vec<Watch> {
    let mut index = None;
    let mut paths = vec![root.join("flake.nix"), root.join("flake.lock")];
    let dot_git = root.join(".git");
    if !dot_git.is_dir() {
        paths.push(dot_git.clone());
    }
    if !dot_git.exists()
        || ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE"]
            .iter()
            .any(|key| env.contains_key(*key))
    {
        return paths.into_iter().map(Watch::new).collect();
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
    if let Ok(git_paths) = tracked
        && git_paths.status.success()
    {
        let mut git_paths = git_paths
            .stdout
            .strip_suffix(b"\n")
            .unwrap_or(&git_paths.stdout)
            .split(|&byte| byte == b'\n')
            .map(|path| Path::new(std::ffi::OsStr::from_bytes(path)));
        if let Some(head) = git_paths.next() {
            paths.push(head.to_path_buf());
            index = git_paths.next().map(|path| Watch::new(path.to_owned()));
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
        if let Some(files) = tracked_files(root, git, env) {
            // Git can refresh the index without changing which files enter the flake.
            if let Some(ref mut index) = index
                && index.identity.is_some()
            {
                index.tracked = Some(sha256_hex(&[&files]));
            }
            paths.extend(
                files
                    .split(|&byte| byte == 0)
                    .filter(|path| path.ends_with(b".nix") || path.ends_with(b"toolchain.toml"))
                    .map(|path| root.join(std::ffi::OsStr::from_bytes(path))),
            );
        }
    }
    paths.into_iter().map(Watch::new).chain(index).collect()
}
