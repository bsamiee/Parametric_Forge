// --- [IMPORTS] -------------------------------------------------------------------------

use std::collections::{BTreeMap, BTreeSet};
use std::fmt;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

use crate::Error;
use crate::route::{Route, Scope, Watch};

// --- [CONSTANTS] -----------------------------------------------------------------------

pub(crate) const STATE: &str = "_FLAKENV_STATE";
const ACTIVE: &str = "_FLAKENV_ACTIVE_DIR";
const GC_ROOT: &str = "_FLAKENV_GCROOT";

// Shell bookkeeping no project environment owns or exports
const INTERNAL: [&str; 3] = ["_FLAKENV_", "_DF_", "BASH_FUNC_"];

// Replacement descriptor opens before PATH changes or the previous shell's descriptor closes
const RELEASE: &str =
    "if [[ -n ${_flakenv_fd-} ]]; then exec {_flakenv_fd}<&-; unset _flakenv_fd; fi";

// --- [MODELS] --------------------------------------------------------------------------

// Values a shell held before activation, restored when it leaves
#[derive(Debug, Serialize, Deserialize)]
pub(crate) struct Layer {
    pub(crate) root: PathBuf,
    cwd: PathBuf,
    pub(crate) attr: String,
    pub(crate) drv: PathBuf,
    pub(crate) scope: Option<Scope>,
    pub(crate) script: Watch,
    changes: BTreeMap<String, Change>,
}

#[derive(Debug, Serialize, Deserialize)]
struct Change {
    before: Option<String>,
    after: Option<String>,
}

// --- [OPERATIONS] ----------------------------------------------------------------------

pub(crate) fn quote(raw: &str) -> impl fmt::Display + '_ {
    fmt::from_fn(move |out| write!(out, "'{}'", raw.replace('\'', r"'\''")))
}

pub(crate) fn identifier(key: &str) -> bool {
    match key.as_bytes() {
        [first, rest @ ..] => {
            (first.is_ascii_alphabetic() || *first == b'_')
                && rest
                    .iter()
                    .all(|byte| byte.is_ascii_alphanumeric() || *byte == b'_')
        }
        [] => false,
    }
}

pub(crate) fn internal(key: &str) -> bool {
    INTERNAL.iter().any(|prefix| key.starts_with(prefix))
}

pub(crate) fn diff(
    before: &BTreeMap<String, String>,
    after: &BTreeMap<String, String>,
) -> BTreeMap<String, Option<String>> {
    before
        .keys()
        .filter(|key| !after.contains_key(*key))
        .map(|key| (key.clone(), None))
        .chain(
            after
                .iter()
                .filter(|(key, value)| before.get(*key) != Some(*value))
                .map(|(key, value)| (key.clone(), Some(value.clone()))),
        )
        .collect()
}

fn patched(
    env: &BTreeMap<String, String>,
    patch: &BTreeMap<String, Option<String>>,
) -> BTreeMap<String, String> {
    env.iter()
        .filter(|(key, _)| !patch.contains_key(*key))
        .chain(
            patch
                .iter()
                .filter_map(|(key, value)| Some((key, value.as_ref()?))),
        )
        .map(|(key, value)| (key.clone(), value.clone()))
        .collect()
}

pub(crate) fn base(
    env: &BTreeMap<String, String>,
    layer: Option<&Layer>,
) -> BTreeMap<String, String> {
    patched(
        env,
        &layer
            .into_iter()
            .flat_map(|layer| layer.restore(env))
            .chain([STATE, ACTIVE, GC_ROOT].map(|key| (key.to_owned(), None)))
            .collect(),
    )
}

pub(crate) fn render(patch: &BTreeMap<String, Option<String>>) -> impl fmt::Display + '_ {
    let script = fmt::from_fn(move |out| {
        patch
            .iter()
            .filter(|(key, _)| identifier(key))
            .try_for_each(|(key, value)| match value {
                Some(value) => writeln!(out, "export {key}={};", quote(value)),
                None => writeln!(out, "unset {key};"),
            })
    });
    fmt::from_fn(move |out| match patch.get(GC_ROOT) {
        Some(Some(root)) => write!(
            out,
            "if typeset -f _flakenv_open >/dev/null; then _flakenv_open {path}; else exec {{_flakenv_next}}<{path}; fi && {{\n{RELEASE}\n_flakenv_fd=$_flakenv_next\nunset _flakenv_next\n{script}}}\n",
            path = quote(root)
        ),
        Some(None) => write!(out, "{RELEASE}\n{script}"),
        None => write!(out, "{script}"),
    })
}

impl Change {
    fn added(&self) -> impl Iterator<Item = &str> {
        let before = self.before.as_deref().unwrap_or_default();
        self.after
            .iter()
            .flat_map(|path| path.split(':'))
            .filter(move |part| !before.split(':').any(|path| path == *part))
    }

    // PATH edits made after activation survive, and only the entries this layer added leave
    fn stripped(&self, current: &str) -> Option<String> {
        let added = self.added().collect::<BTreeSet<_>>();
        Some(
            current
                .split(':')
                .filter(|path| !added.contains(path))
                .collect::<Vec<_>>()
                .join(":"),
        )
        .filter(|path| !path.is_empty())
    }
}

impl Layer {
    pub(crate) fn new(
        route: Route,
        root: &Path,
        cwd: &Path,
        script: PathBuf,
        base: &BTreeMap<String, String>,
        env: &BTreeMap<String, String>,
    ) -> Self {
        Self {
            changes: diff(base, env)
                .into_iter()
                .map(|(key, after)| {
                    let before = base.get(&key).cloned();
                    (key, Change { before, after })
                })
                .collect(),
            root: root.to_path_buf(),
            cwd: cwd.to_path_buf(),
            script: Watch::new(script),
            attr: route.attr,
            drv: route.drv,
            scope: route.scope,
        }
    }

    pub(crate) fn marks(&self, gcroot: &Path) -> Result<[(String, String); 3], Error> {
        Ok([
            (
                ACTIVE.to_owned(),
                format!("{}#{}", self.root.display(), self.attr),
            ),
            (STATE.to_owned(), serde_json::to_string(self)?),
            (GC_ROOT.to_owned(), gcroot.display().to_string()),
        ])
    }

    pub(crate) fn covers(&self, cwd: &Path) -> bool {
        self.scope.as_ref().map_or(self.cwd == cwd, |scope| {
            cwd.strip_prefix(&self.root)
                .is_ok_and(|relative| scope.contains(relative))
        })
    }

    // Shells that reset PATH since activation lost the tools this layer added
    pub(crate) fn owns_path(&self, env: &BTreeMap<String, String>) -> bool {
        let current = env.get("PATH").map_or("", String::as_str);
        self.changes.get("PATH").is_none_or(|change| {
            change
                .added()
                .all(|part| current.split(':').any(|path| path == part))
        })
    }

    fn restore(
        &self,
        env: &BTreeMap<String, String>,
    ) -> impl Iterator<Item = (String, Option<String>)> {
        self.changes
            .iter()
            .filter_map(|(key, change)| match env.get(key) {
                current if current == change.after.as_ref() => {
                    Some((key.clone(), change.before.clone()))
                }
                Some(current) if key == "PATH" => Some((key.clone(), change.stripped(current))),
                Some(_) | None => None,
            })
    }
}
