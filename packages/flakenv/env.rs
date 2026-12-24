// --- [IMPORTS] -------------------------------------------------------------------------

use std::collections::BTreeMap;
use std::fmt;
use std::hash::Hash;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};
use siphasher::sip128::{Hasher128, SipHasher24};

// --- [CONSTANTS] -----------------------------------------------------------------------

pub(crate) const PATH: &str = "PATH";
const STATE: &str = "_FLAKENV_STATE";
const STAMP: &str = "FLAKENV_STAMP";

// --- [TYPES] ---------------------------------------------------------------------------

pub(crate) type Env = BTreeMap<String, String>;

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug, Default)]
pub(crate) struct Shell {
    pub(crate) variables: Env,
    pub(crate) unset: Vec<String>,
    pub(crate) path: Vec<String>,
}

#[derive(Debug, Deserialize, Serialize)]
pub(crate) struct Layer {
    id: u128,
    pub(crate) root: PathBuf,
    pub(crate) attr: String,
    #[serde(default)]
    pub(crate) chosen: bool,
    path: Vec<String>,
    changes: BTreeMap<String, Change>,
}

#[derive(Debug, Deserialize, Serialize)]
struct Change {
    before: Option<String>,
    after: Option<String>,
}

// --- [OPERATIONS] ----------------------------------------------------------------------

pub(crate) fn digest(value: &impl Hash) -> u128 {
    let mut hasher = SipHasher24::new();
    value.hash(&mut hasher);
    hasher.finish128().as_u128()
}

pub(crate) fn current() -> Env {
    std::env::vars_os()
        .filter_map(|(key, value)| Some((key.into_string().ok()?, value.into_string().ok()?)))
        .collect()
}

pub(crate) fn entries(env: &Env) -> impl Iterator<Item = &str> {
    env.get(PATH)
        .into_iter()
        .flat_map(|path| path.split(':'))
        .filter(|entry| !entry.is_empty())
}

fn fronted(env: &Env, front: &[String]) -> Option<(String, String)> {
    let rest = entries(env).filter(|entry| !front.iter().any(|held| held == entry));
    let path = front.iter().map(String::as_str).chain(rest);
    let path = path.collect::<Vec<_>>().join(":");
    (!path.is_empty()).then(|| (PATH.to_owned(), path))
}

impl Layer {
    pub(crate) fn of(env: &Env) -> Option<Self> {
        serde_json::from_str(env.get(STATE)?).ok()
    }

    pub(crate) fn leave(held: Option<&Self>, env: &Env) -> Env {
        let undone = held
            .into_iter()
            .flat_map(|layer| &layer.changes)
            .filter(|(key, change)| env.get(*key) == change.after.as_ref())
            .map(|(key, change)| (key, change.before.as_ref()))
            .collect::<BTreeMap<_, _>>();
        let path = held.zip(env.get(PATH)).map(|(layer, _)| {
            let kept = entries(env).filter(|entry| !layer.path.iter().any(|added| added == entry));
            (PATH.to_owned(), kept.collect::<Vec<_>>().join(":"))
        });
        env.iter()
            .filter(|(key, _)| *key != STATE && !undone.contains_key(key))
            .chain(
                undone
                    .iter()
                    .filter_map(|(key, before)| Some((*key, (*before)?))),
            )
            .map(|(key, value)| (key.clone(), value.clone()))
            .chain(path)
            .collect()
    }

    pub(crate) fn kept(
        held: Option<&Self>,
        env: &Env,
        place: (&Path, &str, bool),
        entry: u128,
    ) -> Option<Env> {
        let id = digest(&(place, env.get(STAMP), entry));
        let layer = held.filter(|layer| layer.id == id)?;
        Some(
            (env.clone().into_iter())
                .chain(fronted(env, &layer.path))
                .collect(),
        )
    }

    pub(crate) fn enter(
        held: Option<&Self>,
        env: &Env,
        place @ (root, attr, chosen): (&Path, &str, bool),
        entry: u128,
        shell: Shell,
    ) -> Env {
        let id = digest(&(place, env.get(STAMP), entry));
        let base = Self::leave(held, env);
        let changes = shell.variables.keys().chain(&shell.unset).map(|key| {
            let before = base.get(key).cloned();
            let after = shell.variables.get(key).cloned();
            (key.clone(), Change { before, after })
        });
        let layer = Self {
            id,
            root: root.to_path_buf(),
            attr: attr.to_owned(),
            chosen,
            path: (shell.path.into_iter())
                .filter(|entry| !entries(&base).any(|held| held == entry))
                .collect(),
            changes: changes.collect(),
        };
        let state = serde_json::to_string(&layer).ok();
        let path = fronted(&base, &layer.path);
        base.into_iter()
            .filter(|(key, _)| !shell.unset.contains(key))
            .chain(shell.variables)
            .chain(path)
            .chain(state.map(|state| (STATE.to_owned(), state)))
            .collect()
    }
}

pub(crate) fn render(before: &Env, after: &Env) -> impl fmt::Display {
    fmt::from_fn(move |out| {
        (before.keys().filter(|key| !after.contains_key(*key)))
            .try_for_each(|key| writeln!(out, "unset {key};"))
            .and_then(|()| {
                (after
                    .iter()
                    .filter(|(key, value)| before.get(*key) != Some(*value)))
                .map(|(key, value)| (key, value.replace('\'', r"'\''")))
                .try_for_each(|(key, value)| writeln!(out, "export {key}='{value}';"))
            })
    })
}
