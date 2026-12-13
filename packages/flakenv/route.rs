// --- [IMPORTS] -------------------------------------------------------------------------

use std::collections::BTreeMap;
use std::ffi::OsStr;
use std::fs;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

use crate::{Error, GIT, NIX, Runtime, command, digest, locked, output, write_atomic};

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug, Clone, PartialEq, Eq, Deserialize, Serialize)]
pub(crate) struct Scope {
    prefix: PathBuf,
    excluded: Vec<PathBuf>,
}

// Routes stay valid while every file stamped before their evaluation is unchanged
#[derive(Debug, Clone, PartialEq, Eq, Deserialize, Serialize)]
pub(crate) struct Route {
    pub(crate) attr: String,
    pub(crate) drv: PathBuf,
    pub(crate) scope: Option<Scope>,
    pub(crate) watches: Vec<Watch>,
}

#[derive(Debug, Deserialize)]
struct Evaluated {
    attr: String,
    drv: PathBuf,
    scope: Option<Scope>,
    watches: Vec<PathBuf>,
}

#[derive(Debug, Clone, PartialEq, Eq, Deserialize, Serialize)]
pub(crate) struct Watch {
    pub(crate) path: PathBuf,
    stamp: Option<(i64, i64, i64, i64, u64, u64)>,
    // Git rewrites its index without changing which files enter the flake
    tracked: Option<String>,
}

// --- [OPERATIONS] ----------------------------------------------------------------------

fn stamp(path: &Path) -> Option<(i64, i64, i64, i64, u64, u64)> {
    fs::metadata(path).ok().map(|meta| {
        (
            meta.mtime(),
            meta.mtime_nsec(),
            meta.ctime(),
            meta.ctime_nsec(),
            meta.dev(),
            meta.ino(),
        )
    })
}

fn git(root: &Path, env: &BTreeMap<String, String>, args: &[&str]) -> Option<Vec<u8>> {
    output(command(GIT, root, env).args(args)).ok()
}

fn tracked(root: &Path, env: &BTreeMap<String, String>) -> Option<Vec<u8>> {
    git(root, env, &["ls-files", "-z", "--cached"])
}

// Flake evaluation reads its lock, tracked Nix sources, and toolchain files, all listed in the index
fn sources(root: &Path, env: &BTreeMap<String, String>) -> Vec<Watch> {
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
            stamp: stamp(&path),
            path,
            tracked: None,
        }
    }

    pub(crate) fn current(&self) -> bool {
        stamp(&self.path) == self.stamp
    }

    fn refresh(&mut self, root: &Path, env: &BTreeMap<String, String>) -> bool {
        let now = stamp(&self.path);
        let fresh = now == self.stamp
            || self.tracked.as_ref().is_some_and(|hash| {
                tracked(root, env).is_some_and(|files| digest(&[&files]) == *hash)
            });
        if fresh {
            self.stamp = now;
        }
        fresh
    }
}

fn evaluate(
    runtime: &Runtime,
    root: &Path,
    relative: &Path,
    choice: Option<&str>,
) -> Result<Route, Error> {
    let watches = sources(root, &runtime.env);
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
    let found: Evaluated =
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
                    .map(|path| Watch::new(root.join(path))),
            )
            .collect(),
        attr: found.attr,
        drv: found.drv,
        scope: found.scope,
    })
}

// Only the first caller evaluates a new route, and a hit refreshes the index stamp in place
pub(crate) fn resolve(
    runtime: &Runtime,
    root: &Path,
    cwd: &Path,
    choice: Option<&str>,
    fresh: bool,
) -> Result<Route, Error> {
    let relative = cwd.strip_prefix(root).unwrap_or_else(|_| Path::new(""));
    let file = runtime.cache.join("routes").join(digest(&[
        root.as_os_str().as_bytes(),
        b"\0",
        runtime.system.as_bytes(),
        b"\0",
        choice.unwrap_or_default().as_bytes(),
    ]));
    let lookup = || {
        let mut routes = fs::read(&file)
            .ok()
            .and_then(|bytes| serde_json::from_slice::<Vec<Route>>(&bytes).ok())
            .unwrap_or_default();
        let before = routes.clone();
        let hit = routes.iter_mut().position(|route| {
            route
                .scope
                .as_ref()
                .is_none_or(|scope| scope.contains(relative))
                && route.drv.is_file()
                && route
                    .watches
                    .iter_mut()
                    .all(|watch| watch.refresh(root, &runtime.env))
        });
        (routes, before, hit)
    };
    let save = |routes: &[Route]| -> Result<(), Error> {
        write_atomic(&file, &serde_json::to_vec(routes)?)
    };
    let found = |(routes, before, hit): (Vec<Route>, Vec<Route>, Option<usize>)| {
        hit.and_then(|index| routes.get(index).cloned())
            .map(|route| {
                (routes != before)
                    .then(|| save(&routes))
                    .transpose()
                    .map(|_| route)
            })
    };
    if !fresh && let Some(route) = found(lookup()) {
        return route;
    }
    locked(&file.with_extension("lock"), || {
        let (routes, before, hit) = lookup();
        if !fresh && let Some(route) = found((routes.clone(), before, hit)) {
            return route;
        }
        let route = evaluate(runtime, root, relative, choice)?;
        let kept = routes
            .into_iter()
            .filter(|old| {
                old.scope
                    .as_ref()
                    .is_some_and(|scope| !scope.contains(relative))
            })
            .chain([route.clone()])
            .collect::<Vec<_>>();
        save(&kept).map(|()| route)
    })
}
