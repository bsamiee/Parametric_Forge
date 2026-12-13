// --- [IMPORTS] -------------------------------------------------------------------------

use std::collections::BTreeMap;
use std::ffi::OsStr;
use std::fs::{self, OpenOptions};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::MetadataExt;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::Duration;

use serde::{Deserialize, Serialize};

use crate::{Error, GIT, NIX, Runtime, command, digest, locked, output, parent, write_atomic};

// --- [CONSTANTS] -----------------------------------------------------------------------

// A failed refresh with unchanged sources runs again after this, as its cause can lie outside them
const RETRY: Duration = Duration::from_mins(5);

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug, Clone, PartialEq, Eq, Deserialize, Serialize)]
pub(crate) struct Scope {
    prefix: PathBuf,
    excluded: Vec<PathBuf>,
}

// Routes stay valid while every file stamped before their evaluation is unchanged
#[derive(Debug, Clone, PartialEq, Eq, Deserialize, Serialize)]
pub(crate) struct Route<W = Watch> {
    pub(crate) attr: String,
    pub(crate) drv: PathBuf,
    pub(crate) scope: Option<Scope>,
    pub(crate) watches: Vec<W>,
}

// Modification and change times with device and inode, so a replaced file never matches
#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize, Serialize)]
struct Stamp(i64, i64, i64, i64, u64, u64);

#[derive(Debug, Clone, PartialEq, Eq, Deserialize, Serialize)]
pub(crate) struct Watch {
    pub(crate) path: PathBuf,
    stamp: Option<Stamp>,
    // Git rewrites its index without changing which files enter the flake
    tracked: Option<String>,
}

// A stale route keeps serving while one detached refresh evaluates its successor
#[derive(Debug)]
pub(crate) struct Resolved {
    pub(crate) route: Route,
    pub(crate) current: bool,
}

// Last refresh's error, which keeps every command from evaluating the same broken sources again
#[derive(Debug, Deserialize, Serialize)]
pub(crate) struct Failure {
    pub(crate) error: String,
    pub(crate) watches: Vec<Watch>,
}

// --- [OPERATIONS] ----------------------------------------------------------------------

fn git(root: &Path, env: &BTreeMap<String, String>, args: &[&str]) -> Option<Vec<u8>> {
    output(command(GIT, root, env).args(args)).ok()
}

fn tracked(root: &Path, env: &BTreeMap<String, String>) -> Option<Vec<u8>> {
    git(root, env, &["ls-files", "-z", "--cached"])
}

// Flake evaluation reads its lock, tracked Nix sources, and toolchain files, all listed in the index
pub(crate) fn sources(root: &Path, env: &BTreeMap<String, String>) -> Vec<Watch> {
    let files = tracked(root, env).unwrap_or_default();
    let index = git(
        root,
        env,
        &["rev-parse", "--path-format=absolute", "--git-path", "index"],
    )
    .filter(|_| !files.is_empty())
    .map(|path| Watch {
        tracked: Some(digest(&[&files])),
        ..Watch::new(PathBuf::from(OsStr::from_bytes(path.trim_ascii_end())))
    });
    ["flake.nix", "flake.lock"]
        .into_iter()
        .map(|name| root.join(name))
        .chain(
            files
                .split(|byte| *byte == 0)
                .filter(|path| path.ends_with(b".nix") || path.ends_with(b"toolchain.toml"))
                .map(|path| root.join(OsStr::from_bytes(path))),
        )
        .map(Watch::new)
        .chain(index)
        .collect()
}

impl Stamp {
    fn of(path: &Path) -> Option<Self> {
        fs::metadata(path).ok().map(|meta| {
            Self(
                meta.mtime(),
                meta.mtime_nsec(),
                meta.ctime(),
                meta.ctime_nsec(),
                meta.dev(),
                meta.ino(),
            )
        })
    }
}

impl Scope {
    pub(crate) fn contains(&self, relative: &Path) -> bool {
        relative.starts_with(&self.prefix)
            && !self
                .excluded
                .iter()
                .any(|prefix| relative.starts_with(prefix))
    }
}

impl Watch {
    pub(crate) fn new(path: PathBuf) -> Self {
        Self {
            stamp: Stamp::of(&path),
            path,
            tracked: None,
        }
    }

    pub(crate) fn current(&self) -> bool {
        Stamp::of(&self.path) == self.stamp
    }

    fn refreshed(&self, root: &Path, env: &BTreeMap<String, String>) -> Option<Self> {
        let now = Stamp::of(&self.path);
        (now == self.stamp
            || self.tracked.as_ref().is_some_and(|hash| {
                tracked(root, env).is_some_and(|files| digest(&[&files]) == *hash)
            }))
        .then(|| Self {
            stamp: now,
            ..self.clone()
        })
    }
}

impl Route {
    fn covers(&self, relative: &Path) -> bool {
        self.scope
            .as_ref()
            .is_none_or(|scope| scope.contains(relative))
    }

    // Shells read stamps alone, so only a detached refresh ever runs git
    fn current(&self) -> bool {
        self.drv.is_file() && self.watches.iter().all(Watch::current)
    }

    fn restamped(&self, root: &Path, env: &BTreeMap<String, String>) -> Option<Self> {
        self.drv.is_file().then_some(())?;
        self.watches
            .iter()
            .map(|watch| watch.refreshed(root, env))
            .collect::<Option<Vec<_>>>()
            .map(|watches| Self {
                watches,
                ..self.clone()
            })
    }
}

fn evaluate(
    runtime: &Runtime,
    root: &Path,
    relative: &Path,
    choice: Option<&str>,
    prior: Option<&Route>,
) -> Result<Route, Error> {
    // Stamps taken before evaluation leave an edit made during it stale for the next refresh
    let watches = sources(root, &runtime.env);
    let declared = prior
        .into_iter()
        .flat_map(|route| &route.watches)
        .map(|watch| (watch.path.clone(), Stamp::of(&watch.path)))
        .collect::<BTreeMap<_, _>>();
    let args = serde_json::to_string(&serde_json::json!({
        "relative": relative,
        "system": runtime.system,
        "choice": choice,
    }))?;
    let literal = serde_json::to_string(&args)?.replace("${", "\\${");
    let apply = format!(
        r#"outputs: let
          inherit (builtins.fromJSON {literal}) relative system choice;
          index = outputs.lib.devEnvRoutes or {{ }};
          rows = builtins.concatLists (builtins.attrValues
            (builtins.mapAttrs (attr: map (prefix: {{ inherit attr prefix; }})) (index.routes or {{ }})));
          covers = prefix: path: prefix == "." || prefix == path ||
            builtins.substring 0 (builtins.stringLength prefix + 1) path == prefix + "/";
          ranked = builtins.sort (a: b: a.prefix != "." && (b.prefix == "." ||
            builtins.stringLength a.prefix > builtins.stringLength b.prefix))
            (builtins.filter (row: covers row.prefix relative) rows);
          selected = if ranked == [ ] then {{ attr = "default"; prefix = "."; }} else builtins.head ranked;
          attr = if choice == null then selected.attr else choice;
          shell = outputs.devShells.${{system}}.${{attr}};
        in {{
          inherit attr;
          drv = shell.drvPath;
          watches = index.route_watches or [ ] ++ shell.watchFiles or [ ];
          scope = if choice != null then null else {{
            prefix = if selected.prefix == "." then "" else selected.prefix;
            excluded = map (row: row.prefix) (builtins.filter (row: row.attr != attr &&
              row.prefix != selected.prefix && covers selected.prefix row.prefix) rows);
          }};
        }}"#
    );
    let found: Route<PathBuf> =
        serde_json::from_slice(&output(command(NIX, root, &runtime.env).args([
            "eval",
            "--json",
            "--no-update-lock-file",
            "--option",
            "allow-import-from-derivation",
            "false",
            "--apply",
            &apply,
            ".#.",
        ]))?)?;
    Ok(Route {
        watches: watches
            .into_iter()
            .chain(
                found
                    .watches
                    .into_iter()
                    .map(|path| root.join(path))
                    .map(|path| Watch {
                        stamp: declared
                            .get(&path)
                            .copied()
                            .unwrap_or_else(|| Stamp::of(&path)),
                        path,
                        tracked: None,
                    }),
            )
            .collect(),
        attr: found.attr,
        drv: found.drv,
        scope: found.scope,
    })
}

pub(crate) fn file(runtime: &Runtime, root: &Path, choice: Option<&str>) -> PathBuf {
    runtime.cache.join("routes").join(digest(&[
        root.as_os_str().as_bytes(),
        runtime.system.as_bytes(),
        choice.unwrap_or_default().as_bytes(),
    ]))
}

// A running refresh holds this guard, so stale shells start no second one
pub(crate) fn guard(runtime: &Runtime, root: &Path, choice: Option<&str>) -> PathBuf {
    file(runtime, root, choice).with_extension("refresh")
}

pub(crate) fn failure(runtime: &Runtime, root: &Path, choice: Option<&str>) -> Option<Failure> {
    let guard = guard(runtime, root, choice);
    fs::metadata(&guard)
        .and_then(|meta| meta.modified())
        .ok()?
        .elapsed()
        .is_ok_and(|age| age < RETRY)
        .then_some(())?;
    serde_json::from_slice::<Failure>(&fs::read(&guard).ok()?)
        .ok()
        .filter(|failure| failure.watches.iter().all(Watch::current))
}

// Detached from the shell, so the command that found the environment stale or missing never waits on Nix
pub(crate) fn refresh(runtime: &Runtime, root: &Path, cwd: &Path, choice: Option<&str>) {
    let guard = guard(runtime, root, choice);
    let idle = || {
        parent(&guard).is_ok()
            && OpenOptions::new()
                .create(true)
                .truncate(false)
                .write(true)
                .open(&guard)
                .is_ok_and(|lock| lock.try_lock().is_ok())
    };
    _ = (failure(runtime, root, choice).is_none() && idle())
        .then(|| {
            std::env::current_exe().and_then(|exe| {
                Command::new(exe)
                    .arg("refresh")
                    .args(
                        choice
                            .map(|attr| ["--dev-shell", attr])
                            .into_iter()
                            .flatten(),
                    )
                    .current_dir(cwd)
                    .env_clear()
                    .envs(&runtime.env)
                    .stdin(Stdio::null())
                    .stdout(Stdio::null())
                    .stderr(Stdio::null())
                    .process_group(0)
                    .spawn()
            })
        })
        .transpose();
}

fn cached(file: &Path) -> Vec<Route> {
    fs::read(file)
        .ok()
        .and_then(|bytes| serde_json::from_slice::<Vec<Route>>(&bytes).ok())
        .unwrap_or_default()
}

// Shells take a current route by stamps alone and a stale one while a refresh runs, and only a caller that asks to wait evaluates a missing one
pub(crate) fn resolve(
    runtime: &Runtime,
    root: &Path,
    cwd: &Path,
    choice: Option<&str>,
    wait: bool,
) -> Result<Resolved, Error> {
    let relative = cwd.strip_prefix(root).unwrap_or_else(|_| Path::new(""));
    let routes = cached(&file(runtime, root, choice));
    let covering = routes.iter().filter(|route| route.covers(relative));
    match (
        covering.clone().find(|route| route.current()),
        covering.clone().next(),
    ) {
        (Some(route), _) => Ok(Resolved {
            route: route.clone(),
            current: true,
        }),
        (None, Some(route)) => {
            refresh(runtime, root, cwd, choice);
            Ok(Resolved {
                route: route.clone(),
                current: false,
            })
        }
        (None, None) if wait => {
            renew(runtime, root, cwd, choice, false, |_| Ok(())).map(|route| Resolved {
                route,
                current: true,
            })
        }
        (None, None) => Err(pending(runtime, root, cwd, choice)),
    }
}

// Starts the missing environment's build and names its state for the shell that goes on without it
pub(crate) fn pending(runtime: &Runtime, root: &Path, cwd: &Path, choice: Option<&str>) -> Error {
    refresh(runtime, root, cwd, choice);
    failure(runtime, root, choice).map_or_else(
        || Error::Pending(root.to_path_buf()),
        |Failure { error, .. }| Error::Failed {
            root: root.to_path_buf(),
            error,
        },
    )
}

// Only the first caller evaluates, a git index rewrite that keeps the tracked files only restamps, and the route publishes after warm prepares it
pub(crate) fn renew(
    runtime: &Runtime,
    root: &Path,
    cwd: &Path,
    choice: Option<&str>,
    fresh: bool,
    warm: impl FnOnce(&Route) -> Result<(), Error>,
) -> Result<Route, Error> {
    let relative = cwd.strip_prefix(root).unwrap_or_else(|_| Path::new(""));
    let file = file(runtime, root, choice);
    locked(&file.with_extension("lock"), || {
        let routes = cached(&file);
        let prior = routes.iter().find(|route| route.covers(relative));
        let route = match prior
            .filter(|_| !fresh)
            .and_then(|route| route.restamped(root, &runtime.env))
        {
            Some(route) => route,
            None => evaluate(runtime, root, relative, choice, prior)?,
        };
        warm(&route)?;
        write_atomic(
            &file,
            &serde_json::to_vec(
                &routes
                    .iter()
                    .filter(|old| !old.covers(relative))
                    .chain([&route])
                    .collect::<Vec<_>>(),
            )?,
        )
        .map(|()| route)
    })
}
