// --- [IMPORTS] -------------------------------------------------------------------------

use std::collections::BTreeMap;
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
struct Layer {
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
    path.iter()
        .filter(|entry| entries(env).all(|held| held != *entry))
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
    let path =
        priority
            .iter()
            .copied()
            .chain(added.iter().map(String::as_str))
            .chain(entries(env).filter(|entry| {
                !priority.contains(entry) && added.iter().all(|held| held != *entry)
            }))
            .collect::<Vec<_>>()
            .join(":");
    (env.get(PATH).map_or("", String::as_str) != path).then(|| (PATH.to_owned(), path))
}

impl Layer {
    fn of(env: &Env) -> Option<Self> {
        serde_json::from_str(env.get(STATE)?).ok()
    }
}

// Values changed since entry stay, and PATH loses the added entries alone
pub(crate) fn leave(env: &Env) -> Env {
    let Layer { path, changes, .. } = Layer::of(env).unwrap_or_default();
    env.iter()
        .filter(|(key, _)| ![STATE, REPORTED].contains(&key.as_str()))
        .filter_map(|(key, value)| {
            let restored = match changes.get(key) {
                Some(Change { before, after }) if after == value => before.clone(),
                _ if key == PATH && !path.is_empty() => Some(
                    entries(env)
                        .filter(|entry| path.iter().all(|added| added != *entry))
                        .collect::<Vec<_>>()
                        .join(":"),
                ),
                _ => Some(value.clone()),
            };
            Some((key.clone(), restored?))
        })
        .collect()
}

// Fresh layer over what the shell held before any project
fn layered(env: &Env, id: u64, root: &Path, shell: &Shell) -> Env {
    let base = leave(env);
    let layer = Layer {
        id,
        root: root.to_path_buf(),
        path: absent(&base, &shell.path),
        changes: shell
            .variables
            .iter()
            .filter(|(key, after)| base.get(*key) != Some(*after))
            .map(|(key, after)| {
                let before = base.get(key).cloned();
                (
                    key.clone(),
                    Change {
                        before,
                        after: after.clone(),
                    },
                )
            })
            .collect(),
    };
    let path = prepended(&base, &layer.path);
    let state = serde_json::to_string(&layer).map(|state| (STATE.to_owned(), state));
    base.into_iter()
        .chain(shell.variables.clone())
        .chain(path)
        .chain(state)
        .collect()
}

// Entering again only restores PATH order a profile or snapshot changed, so later exports hold
pub(crate) fn enter(env: &Env, root: &Path, shell: &Shell) -> Env {
    let id = BuildHasherDefault::<DefaultHasher>::new().hash_one((root, env.get(SESSION), shell));
    Layer::of(env).filter(|layer| layer.id == id).map_or_else(
        || layered(env, id, root, shell),
        |layer| {
            env.clone()
                .into_iter()
                .chain(prepended(env, &layer.path))
                .collect()
        },
    )
}

pub(crate) fn resident(env: &Env, root: &Path) -> bool {
    Layer::of(env).is_some_and(|layer| layer.root == root)
}

pub(crate) fn reported(env: &Env, root: &Path) -> bool {
    env.get(REPORTED)
        .is_some_and(|held| Path::new(held) == root)
}

pub(crate) fn report(env: &Env, root: &Path) -> Env {
    leave(env)
        .into_iter()
        .chain([(REPORTED.to_owned(), root.display().to_string())])
        .collect()
}

pub(crate) fn identifier(key: &str) -> bool {
    !key.starts_with(|first: char| first.is_ascii_digit())
        && !key.is_empty()
        && key
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || byte == b'_')
}

pub(crate) fn diff(before: &Env, after: &Env) -> Patch {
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

// Plain values for programs, which keep no layer of their own
pub(crate) fn plain(patch: Patch) -> Patch {
    patch
        .into_iter()
        .filter(|(key, value)| value.is_none() || ![STATE, REPORTED].contains(&key.as_str()))
        .collect()
}

pub(crate) fn render(patch: &Patch) -> impl fmt::Display + '_ {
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
