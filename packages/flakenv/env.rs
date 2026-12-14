// --- [IMPORTS] -------------------------------------------------------------------------

use std::collections::{BTreeMap, HashSet};
use std::fmt;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

// --- [CONSTANTS] -----------------------------------------------------------------------

pub(crate) const PATH: &str = "PATH";
pub(crate) const STATE: &str = "_FLAKENV_STATE";
// Root and shell attr whose missing environment was already reported, so nested shells stay silent
pub(crate) const REPORTED: &str = "_FLAKENV_REPORTED";
// Session entries that stay ahead of every project's tools
const PRIORITY: &str = "SESSION_PATH_PRIORITY";
// Session reload overwrites variables a project also sets, so its stamp is part of a layer's identity
const SESSION: &str = "SESSION_ENV_STAMP";

// SipHash-2-4-128 standard initialization vectors (fixed zero key for deterministic cross-version hashing)
const SIP_V0: u64 = 0x736f_6d65_7073_6575;
const SIP_V1: u64 = 0x646f_7261_6e64_6f6d ^ 0xee;
const SIP_V2: u64 = 0x6c79_6765_6e65_7261;
const SIP_V3: u64 = 0x7465_6462_7974_6573;

// --- [MODELS] --------------------------------------------------------------------------

// Deterministic SipHash-2-4-128 streaming hasher stable across compiler releases and architectures
#[derive(Debug, Clone, Copy)]
pub(crate) struct StableHash {
    v0: u64,
    v1: u64,
    v2: u64,
    v3: u64,
    tail: u64,
    tail_len: u8,
    total_len: u64,
}

impl StableHash {
    pub(crate) const fn new() -> Self {
        Self {
            v0: SIP_V0,
            v1: SIP_V1,
            v2: SIP_V2,
            v3: SIP_V3,
            tail: 0,
            tail_len: 0,
            total_len: 0,
        }
    }

    const fn sip_round(&mut self) {
        self.v0 = self.v0.wrapping_add(self.v1);
        self.v1 = self.v1.rotate_left(13) ^ self.v0;
        self.v0 = self.v0.rotate_left(32);
        self.v2 = self.v2.wrapping_add(self.v3);
        self.v3 = self.v3.rotate_left(16) ^ self.v2;
        self.v0 = self.v0.wrapping_add(self.v3);
        self.v3 = self.v3.rotate_left(21) ^ self.v0;
        self.v2 = self.v2.wrapping_add(self.v1);
        self.v1 = self.v1.rotate_left(17) ^ self.v2;
        self.v2 = self.v2.rotate_left(32);
    }

    const fn compress(&mut self, block: u64) {
        self.v3 ^= block;
        self.sip_round();
        self.sip_round();
        self.v0 ^= block;
    }

    pub(crate) fn update(&mut self, bytes: &[u8]) {
        bytes.iter().copied().for_each(|byte| {
            self.tail |= u64::from(byte) << (u32::from(self.tail_len) * 8);
            self.tail_len += 1;
            self.total_len = self.total_len.wrapping_add(1);
            if self.tail_len == 8 {
                let block = self.tail;
                self.tail = 0;
                self.tail_len = 0;
                self.compress(block);
            }
        });
    }

    pub(crate) fn update_field(&mut self, bytes: &[u8]) {
        let len = u64::try_from(bytes.len()).unwrap_or(u64::MAX);
        self.update(&len.to_le_bytes());
        self.update(bytes);
    }

    pub(crate) fn finish_u128(mut self) -> (u64, u64) {
        let last = self.tail | ((self.total_len & 0xff) << 56);
        self.compress(last);
        self.v2 ^= 0xee;
        (0..4).for_each(|_| self.sip_round());
        let low = self.v0 ^ self.v1 ^ self.v2 ^ self.v3;
        self.v1 ^= 0xdd;
        (0..4).for_each(|_| self.sip_round());
        let high = self.v0 ^ self.v1 ^ self.v2 ^ self.v3;
        (low, high)
    }

    pub(crate) fn finish_u64(self) -> u64 {
        self.finish_u128().0
    }
}

#[derive(Debug, Default, Clone, PartialEq, Eq, Deserialize, Serialize)]
#[serde(transparent)]
pub(crate) struct EnvMap(BTreeMap<String, String>);

impl EnvMap {
    pub(crate) fn from_process() -> Self {
        Self(
            std::env::vars_os()
                .filter_map(|(key, value)| {
                    Some((key.into_string().ok()?, value.into_string().ok()?))
                })
                .collect(),
        )
    }

    pub(crate) fn get(&self, key: &str) -> Option<&String> {
        self.0.get(key)
    }

    pub(crate) fn contains_key(&self, key: &str) -> bool {
        self.0.contains_key(key)
    }

    pub(crate) fn iter(&self) -> impl Iterator<Item = (&String, &String)> {
        self.0.iter()
    }

    pub(crate) fn keys(&self) -> impl Iterator<Item = &String> {
        self.0.keys()
    }

    pub(crate) fn into_iter_owned(self) -> impl Iterator<Item = (String, String)> {
        self.0.into_iter()
    }

    pub(crate) fn apply(mut self, patch: EnvPatch) -> Self {
        self.0.retain(|key, _| !patch.0.contains_key(key));
        self.0.extend(
            patch
                .0
                .into_iter()
                .filter_map(|(key, value)| value.map(|next| (key, next))),
        );
        self
    }
}

impl FromIterator<(String, String)> for EnvMap {
    fn from_iter<T: IntoIterator<Item = (String, String)>>(iter: T) -> Self {
        Self(iter.into_iter().collect())
    }
}

#[derive(Debug, Default, PartialEq, Eq, Serialize)]
#[serde(transparent)]
pub(crate) struct EnvPatch(BTreeMap<String, Option<String>>);

impl EnvPatch {
    pub(crate) const fn empty() -> Self {
        Self(BTreeMap::new())
    }

    // Plain values for programs, which keep no layer of their own
    pub(crate) fn plain(self) -> Self {
        Self(
            self.0
                .into_iter()
                .filter(|(key, value)| {
                    value.is_none() || ![STATE, REPORTED].contains(&key.as_str())
                })
                .collect(),
        )
    }

    pub(crate) fn render(&self) -> impl fmt::Display {
        fmt::from_fn(move |out| {
            self.0
                .iter()
                .filter(|(key, _)| identifier(key))
                .try_for_each(|(key, value)| match value {
                    Some(value) => {
                        writeln!(out, "export {key}='{}';", value.replace('\'', r"'\''"))
                    }
                    None => writeln!(out, "unset {key};"),
                })
        })
    }
}

impl FromIterator<(String, Option<String>)> for EnvPatch {
    fn from_iter<T: IntoIterator<Item = (String, Option<String>)>>(iter: T) -> Self {
        Self(iter.into_iter().collect())
    }
}

// Everything a development shell adds to its caller
#[derive(Debug, Deserialize, Serialize)]
pub(crate) struct Shell {
    pub(crate) variables: EnvMap,
    pub(crate) path: Vec<String>,
}

// What entering changed, carried in the environment so any descendant can undo it
#[derive(Debug, Default, Deserialize, Serialize)]
pub(crate) struct Layer {
    id: u64,
    root: PathBuf,
    #[serde(default)]
    attr: String,
    path: Vec<String>,
    changes: BTreeMap<String, Change>,
}

#[derive(Debug, Deserialize, Serialize)]
struct Change {
    before: Option<String>,
    after: String,
}

#[derive(Debug, Serialize)]
struct ReportKey<'a> {
    root: &'a Path,
    attr: &'a str,
}

// --- [OPERATIONS] ----------------------------------------------------------------------

fn entries(env: &EnvMap) -> impl Iterator<Item = &str> {
    env.get(PATH)
        .map_or("", String::as_str)
        .split(':')
        .filter(|entry| !entry.is_empty())
}

fn absent(env: &EnvMap, path: &[String]) -> Vec<String> {
    let held = entries(env).collect::<HashSet<_>>();
    path.iter()
        .filter(|entry| !held.contains(entry.as_str()))
        .cloned()
        .collect()
}

// Session priority entries lead wherever the caller's PATH holds them, the project's follow, and the rest keeps its order
fn prepended(env: &EnvMap, added: &[String]) -> Option<(String, String)> {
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

fn stripped_path(env: &EnvMap, added: &[String]) -> Option<String> {
    (!added.is_empty() && env.contains_key(PATH)).then(|| {
        let removed = added.iter().map(String::as_str).collect::<HashSet<_>>();
        entries(env)
            .filter(|entry| !removed.contains(entry))
            .collect::<Vec<_>>()
            .join(":")
    })
}

fn layer_id(root: &Path, attr: &str, session: Option<&String>, shell: &Shell) -> u64 {
    let mut hasher = StableHash::new();
    hasher.update_field(root.as_os_str().as_encoded_bytes());
    hasher.update_field(attr.as_bytes());
    hasher.update_field(session.map_or(&[], String::as_bytes));
    let var_count = u64::try_from(shell.variables.0.len()).unwrap_or(u64::MAX);
    hasher.update(&var_count.to_le_bytes());
    shell.variables.iter().for_each(|(key, value)| {
        hasher.update_field(key.as_bytes());
        hasher.update_field(value.as_bytes());
    });
    let path_count = u64::try_from(shell.path.len()).unwrap_or(u64::MAX);
    hasher.update(&path_count.to_le_bytes());
    shell
        .path
        .iter()
        .for_each(|entry| hasher.update_field(entry.as_bytes()));
    hasher.finish_u64()
}

fn report_marker(root: &Path, attr: &str) -> String {
    serde_json::to_string(&ReportKey { root, attr })
        .unwrap_or_else(|_| format!("{}\t{attr}", root.display()))
}

impl Layer {
    pub(crate) fn of(env: &EnvMap) -> Option<Self> {
        serde_json::from_str(env.get(STATE)?).ok()
    }

    pub(crate) fn is_resident(&self, root: &Path, attr: &str) -> bool {
        self.root == root && self.attr == attr
    }
}

// Values changed since entry stay, and PATH loses the added entries alone
pub(crate) fn leave_with(env: &EnvMap, layer: Option<&Layer>) -> EnvMap {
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
pub(crate) fn leave_patch(env: &EnvMap, layer: Option<&Layer>) -> EnvPatch {
    let unset_meta = [STATE, REPORTED]
        .into_iter()
        .filter(|key| env.contains_key(key))
        .map(|key| (key.to_owned(), None));
    let restored_vars = layer
        .into_iter()
        .flat_map(|held| held.changes.iter())
        .filter(|(key, change)| env.get(key) == Some(&change.after))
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
fn layered_patch(
    env: &EnvMap,
    layer: Option<&Layer>,
    id: u64,
    root: &Path,
    attr: &str,
    shell: &Shell,
) -> EnvPatch {
    let base = leave_with(env, layer);
    let next = Layer {
        id,
        root: root.to_path_buf(),
        attr: attr.to_owned(),
        path: absent(&base, &shell.path),
        changes: shell
            .variables
            .iter()
            .filter(|(key, after)| base.get(key) != Some(*after))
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
        .filter(|(key, value)| env.get(key) != Some(*value))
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
pub(crate) fn enter_patch(
    env: &EnvMap,
    layer: Option<&Layer>,
    root: &Path,
    attr: &str,
    shell: &Shell,
) -> EnvPatch {
    let id = layer_id(root, attr, env.get(SESSION), shell);
    layer
        .filter(|held| held.id == id && held.is_resident(root, attr))
        .map_or_else(
            || layered_patch(env, layer, id, root, attr, shell),
            |held| {
                prepended(env, &held.path)
                    .map(|(key, value)| (key, Some(value)))
                    .into_iter()
                    .collect()
            },
        )
}

pub(crate) fn reported(env: &EnvMap, root: &Path, attr: &str) -> bool {
    let marker = report_marker(root, attr);
    env.get(REPORTED).is_some_and(|held| held == &marker)
}

pub(crate) fn report_patch(
    env: &EnvMap,
    layer: Option<&Layer>,
    root: &Path,
    attr: &str,
) -> EnvPatch {
    let marker = report_marker(root, attr);
    leave_patch(env, layer)
        .0
        .into_iter()
        .filter(|(key, _)| key != REPORTED)
        .chain((env.get(REPORTED) != Some(&marker)).then(|| (REPORTED.to_owned(), Some(marker))))
        .collect()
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
