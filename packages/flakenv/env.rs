// --- [IMPORTS] -------------------------------------------------------------------------

use std::collections::{BTreeMap, HashSet};
use std::fmt;
use std::hash::{BuildHasher as _, BuildHasherDefault, DefaultHasher};
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

// --- [TYPES] ---------------------------------------------------------------------------

pub(crate) type Env = BTreeMap<String, String>;
pub(crate) type Patch = BTreeMap<String, Option<String>>;

// --- [CONSTANTS] -----------------------------------------------------------------------

pub(crate) const PATH: &str = "PATH";
const STATE: &str = "_FLAKENV_STATE";
// Root whose missing environment was already reported, so nested shells stay silent
const REPORTED: &str = "_FLAKENV_REPORTED";
// Session entries that stay ahead of every project's tools
const PRIORITY: &str = "SESSION_PATH_PRIORITY";
// Session reload overwrites variables a project also sets, so its stamp is part of a layer's identity
const SESSION: &str = "SESSION_ENV_STAMP";

// --- [MODELS] --------------------------------------------------------------------------

// Everything a development shell adds to its caller
#[derive(Debug, Hash, Deserialize, Serialize)]
pub(crate) struct Shell {
    pub(crate) variables: Env,
    pub(crate) path: Vec<String>,
}

// What entering changed, carried in the environment so any descendant can undo it
#[derive(Debug, Default, Deserialize, Serialize)]
pub(crate) struct Layer {
    id: u64,
    root: PathBuf,
    path: Vec<String>,
    changes: BTreeMap<String, Change>,
}

#[derive(Debug, Deserialize, Serialize)]
struct Change {
    before: Option<String>,
    after: String,
}

// --- [OPERATIONS] ----------------------------------------------------------------------

fn entries(env: &Env) -> impl Iterator<Item = &str> {
    env.get(PATH)
        .map_or("", String::as_str)
        .split(':')
        .filter(|entry| !entry.is_empty())
}

fn absent(env: &Env, path: &[String]) -> Vec<String> {
    let held = entries(env).collect::<HashSet<_>>();
    path.iter()
        .filter(|entry| !held.contains(entry.as_str()))
        .cloned()
        .collect()
}

// Session priority entries lead wherever the caller's PATH holds them, the project's follow, and the rest keeps its order
fn prepended(env: &Env, added: &[String]) -> Option<(String, String)> {
    let priority = env
        .get(PRIORITY)
        .map_or("", String::as_str)
        .split(':')
        .filter(|entry| !entry.is_empty())
        .collect::<Vec<_>>();
    let leading = priority
        .iter()
        .copied()
        .chain(added.iter().map(String::as_str))
        .collect::<HashSet<_>>();
    let path = priority
        .iter()
        .copied()
        .chain(added.iter().map(String::as_str))
        .chain(entries(env).filter(|entry| !leading.contains(entry)))
        .collect::<Vec<_>>()
        .join(":");
    (env.get(PATH).map_or("", String::as_str) != path).then(|| (PATH.to_owned(), path))
}

fn stripped_path(env: &Env, added: &[String]) -> Option<String> {
    (!added.is_empty() && env.contains_key(PATH)).then(|| {
        let removed = added.iter().map(String::as_str).collect::<HashSet<_>>();
        entries(env)
            .filter(|entry| !removed.contains(entry))
            .collect::<Vec<_>>()
            .join(":")
    })
}

impl Layer {
    pub(crate) fn of(env: &Env) -> Option<Self> {
        serde_json::from_str(env.get(STATE)?).ok()
    }

    pub(crate) fn is_resident(&self, root: &Path) -> bool {
        self.root == root
    }
}

// Values changed since entry stay, and PATH loses the added entries alone
pub(crate) fn leave_with(env: &Env, layer: Option<&Layer>) -> Env {
    let restored_path = layer.and_then(|held| stripped_path(env, &held.path));
    env.iter()
        .filter(|(key, _)| ![STATE, REPORTED].contains(&key.as_str()))
        .filter_map(|(key, value)| {
            let restored = match layer.and_then(|held| held.changes.get(key)) {
                Some(Change { before, after }) if after == value => before.clone(),
                _ if key == PATH => restored_path.clone().or_else(|| Some(value.clone())),
                _ => Some(value.clone()),
            };
            Some((key.clone(), restored?))
        })
        .collect()
}

// Direct diff for leaving the active layer with zero full-env clones
pub(crate) fn leave_patch(env: &Env, layer: Option<&Layer>) -> Patch {
    let unset_meta = [STATE, REPORTED]
        .into_iter()
        .filter(|key| env.contains_key(*key))
        .map(|key| (key.to_owned(), None));
    let restored_vars = layer
        .into_iter()
        .flat_map(|held| held.changes.iter())
        .filter(|(key, change)| env.get(*key) == Some(&change.after))
        .map(|(key, change)| (key.clone(), change.before.clone()));
    let restored_path = layer
        .and_then(|held| stripped_path(env, &held.path))
        .filter(|path| env.get(PATH) != Some(path))
        .map(|path| (PATH.to_owned(), Some(path)));
    unset_meta
        .chain(restored_vars)
        .chain(restored_path)
        .collect()
}

// Fresh layer diff over what the shell held before any project
fn layered_patch(env: &Env, layer: Option<&Layer>, id: u64, root: &Path, shell: &Shell) -> Patch {
    let base = leave_with(env, layer);
    let next = Layer {
        id,
        root: root.to_path_buf(),
        path: absent(&base, &shell.path),
        changes: shell
            .variables
            .iter()
            .filter(|(key, after)| base.get(*key) != Some(*after))
            .map(|(key, after)| {
                (
                    key.clone(),
                    Change {
                        before: base.get(key).cloned(),
                        after: after.clone(),
                    },
                )
            })
            .collect(),
    };
    let final_path = prepended(&base, &next.path)
        .map(|(_, path)| path)
        .or_else(|| base.get(PATH).cloned());
    let state = serde_json::to_string(&next).ok();
    let removals = env
        .keys()
        .filter(|key| {
            let name = key.as_str();
            name != STATE
                && name != PATH
                && !base.contains_key(name)
                && !shell.variables.contains_key(name)
        })
        .map(|key| (key.clone(), None));
    let base_restored = base
        .iter()
        .filter(|(key, value)| {
            let name = key.as_str();
            name != PATH && !shell.variables.contains_key(name) && env.get(name) != Some(*value)
        })
        .map(|(key, value)| (key.clone(), Some(value.clone())));
    let shell_sets = shell
        .variables
        .iter()
        .filter(|(key, value)| env.get(*key) != Some(*value))
        .map(|(key, value)| (key.clone(), Some(value.clone())));
    let path_entry = match (env.get(PATH), final_path) {
        (Some(before), Some(after)) if *before == after => None,
        (None, None) => None,
        (_, after) => Some((PATH.to_owned(), after)),
    };
    let state_entry = state
        .filter(|value| env.get(STATE) != Some(value))
        .map(|value| (STATE.to_owned(), Some(value)));
    removals
        .chain(base_restored)
        .chain(shell_sets)
        .chain(path_entry)
        .chain(state_entry)
        .collect()
}

// Entering again only restores PATH order a profile or snapshot changed, so later exports hold with zero clones
pub(crate) fn enter_patch(env: &Env, layer: Option<&Layer>, root: &Path, shell: &Shell) -> Patch {
    let id = BuildHasherDefault::<DefaultHasher>::new().hash_one((root, env.get(SESSION), shell));
    layer.filter(|held| held.id == id).map_or_else(
        || layered_patch(env, layer, id, root, shell),
        |held| {
            prepended(env, &held.path)
                .map(|(key, value)| (key, Some(value)))
                .into_iter()
                .collect()
        },
    )
}

pub(crate) fn reported(env: &Env, root: &Path) -> bool {
    env.get(REPORTED)
        .is_some_and(|held| Path::new(held) == root)
}

pub(crate) fn report_patch(env: &Env, layer: Option<&Layer>, root: &Path) -> Patch {
    let marker = root.display().to_string();
    leave_patch(env, layer)
        .into_iter()
        .filter(|(key, _)| key != REPORTED)
        .chain((env.get(REPORTED) != Some(&marker)).then(|| (REPORTED.to_owned(), Some(marker))))
        .collect()
}

pub(crate) fn apply(mut env: Env, patch: Patch) -> Env {
    env.retain(|key, _| !patch.contains_key(key));
    env.extend(
        patch
            .into_iter()
            .filter_map(|(key, value)| value.map(|next| (key, next))),
    );
    env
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

// Plain values for programs, which keep no layer of their own
pub(crate) fn plain(patch: Patch) -> Patch {
    patch
        .into_iter()
        .filter(|(key, value)| value.is_none() || ![STATE, REPORTED].contains(&key.as_str()))
        .collect()
}

pub(crate) fn render(patch: &Patch) -> impl fmt::Display {
    fmt::from_fn(move |out| {
        patch
            .iter()
            .filter(|(key, _)| identifier(key))
            .try_for_each(|(key, value)| match value {
                Some(value) => writeln!(out, "export {key}='{}';", value.replace('\'', r"'\''")),
                None => writeln!(out, "unset {key};"),
            })
    })
}
