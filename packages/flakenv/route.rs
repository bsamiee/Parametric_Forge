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

// --- [OPERATIONS] ----------------------------------------------------------------------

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
    fn reused(&self, relative: &Path, root: &Path, env: &BTreeMap<String, String>) -> Option<Self> {
        (self
            .scope
            .as_ref()
            .is_none_or(|scope| scope.contains(relative))
            && self.drv.is_file())
        .then(|| {
            self.watches
                .iter()
                .map(|watch| watch.refreshed(root, env))
                .collect::<Option<Vec<_>>>()
        })
        .flatten()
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
                    .map(|path| Watch::new(root.join(path))),
            )
            .collect(),
        attr: found.attr,
        drv: found.drv,
        scope: found.scope,
    })
}

// Only the first caller evaluates a new route, and a hit refreshes its stamps in place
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
        runtime.system.as_bytes(),
        choice.unwrap_or_default().as_bytes(),
    ]));
    let cached = || {
        fs::read(&file)
            .ok()
            .and_then(|bytes| serde_json::from_slice::<Vec<Route>>(&bytes).ok())
            .unwrap_or_default()
    };
    let save = |routes: &[Route]| write_atomic(&file, &serde_json::to_vec(routes)?);
    let hit = |routes: &[Route]| {
        routes
            .iter()
            .enumerate()
            .filter(|_| !fresh)
            .find_map(|(index, route)| {
                route.reused(relative, root, &runtime.env).map(|next| {
                    (next != *route)
                        .then(|| {
                            save(
                                &routes
                                    .iter()
                                    .take(index)
                                    .chain([&next])
                                    .chain(routes.iter().skip(index + 1))
                                    .cloned()
                                    .collect::<Vec<_>>(),
                            )
                        })
                        .transpose()
                        .map(|_| next)
                })
            })
    };
    hit(&cached()).unwrap_or_else(|| {
        locked(&file.with_extension("lock"), || {
            let routes = cached();
            hit(&routes).unwrap_or_else(|| {
                let route = evaluate(runtime, root, relative, choice)?;
                save(
                    &routes
                        .into_iter()
                        .filter(|old| {
                            old.scope
                                .as_ref()
                                .is_some_and(|scope| !scope.contains(relative))
                        })
                        .chain([route.clone()])
                        .collect::<Vec<_>>(),
                )
                .map(|()| route)
            })
        })
    })
}
