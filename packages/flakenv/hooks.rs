// --- [IMPORTS] ---------------------------------------------------------------------------

use std::collections::BTreeMap;
use std::fmt::Write as _;
use std::fs::OpenOptions;
use std::io::{self, Write};
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};
use std::process::Command;

use serde::{Deserialize, Serialize};

use crate::cache::shell_identifier;
use crate::router::{Route, Scope, Watch, fingerprint, route_cache, shell_quote};

// --- [MODELS] ----------------------------------------------------------------------------

pub(crate) type Env = BTreeMap<String, String>;
pub(crate) type Patch = BTreeMap<String, Option<String>>;
pub(crate) const STATE: &str = "_FLAKENV_STATE";
pub(crate) const GC_ROOT: &str = "_FLAKENV_GCROOT";
pub(crate) const ACTIVE_DIR: &str = "_FLAKENV_ACTIVE_DIR";
pub(crate) const NATIVE_ROOT: &str = "_FLAKENV_NATIVE_ROOT";
pub(crate) const NATIVE_STATE: &str = "_FLAKENV_NATIVE_STATE";

#[derive(Debug, Serialize, Deserialize)]
pub(crate) struct Layer {
    pub(crate) cwd: PathBuf,
    pub(crate) root: PathBuf,
    pub(crate) attr: String,
    scope: Option<Scope>,
    pub(crate) watches: Vec<Watch>,
    pub(crate) layout: PathBuf,
    context: Option<PathBuf>,
    fingerprint: Option<String>,
    changes: Changes,
}

#[derive(Debug, Serialize, Deserialize)]
#[serde(transparent)]
pub(crate) struct Changes(BTreeMap<String, Change>);

#[derive(Debug, Serialize, Deserialize)]
struct Change {
    before: Option<String>,
    after: Option<String>,
}

#[derive(Debug, Default, Deserialize)]
pub(crate) struct ClaudeInput {
    pub(crate) hook_event_name: Option<String>,
    pub(crate) cwd: Option<PathBuf>,
    pub(crate) new_cwd: Option<PathBuf>,
}

// --- [OPERATIONS] ------------------------------------------------------------------------

pub(crate) fn command_in(program: &str, cwd: &Path, env: &Env) -> Command {
    let mut command = Command::new(program);
    command.current_dir(cwd).env_clear().envs(env);
    command
}

impl Layer {
    pub(crate) fn new(
        cwd: PathBuf,
        root: PathBuf,
        route: Route,
        watches: Vec<Watch>,
        layout: PathBuf,
        before: &Env,
        after: &Env,
    ) -> Self {
        let changes = Changes(
            diff(before, after)
                .into_iter()
                .filter(|(key, _)| key != GC_ROOT)
                .map(|(key, value)| {
                    let previous = before.get(&key).cloned();
                    (
                        key,
                        Change {
                            before: previous,
                            after: value,
                        },
                    )
                })
                .collect(),
        );
        Self {
            cwd,
            root,
            attr: route.attr,
            scope: route.scope,
            watches,
            layout,
            context: route.context,
            fingerprint: route.fingerprint,
            changes,
        }
    }

    pub(crate) fn source_is_current(&self, runtime: &crate::Runtime, env: &Env) -> bool {
        let choice = self.scope.is_none().then_some(self.attr.as_str());
        self.context.is_some()
            && self.context == route_cache(runtime, &self.root, choice, env)
            && self.watches.iter().all(Watch::is_current)
            && self.fingerprint.as_ref().is_none_or(|expected| {
                fingerprint(&runtime.nix, &self.root, env).as_ref() == Some(expected)
            })
    }

    pub(crate) fn covers(&self, cwd: &Path) -> bool {
        self.scope.as_ref().map_or(self.cwd == cwd, |scope| {
            cwd.strip_prefix(&self.root)
                .is_ok_and(|relative| scope.contains(relative))
        })
    }

    pub(crate) fn owns_path_in(&self, env: &Env) -> bool {
        let Some(change) = self.changes.0.get("PATH") else {
            return true;
        };
        let current = env.get("PATH").map_or("", String::as_str);
        change
            .path_additions()
            .all(|part| current.split(':').any(|path| path == part))
    }

    pub(crate) fn undo(&self, env: &mut Env) {
        self.changes.undo(env);
    }
}

impl Change {
    fn path_additions(&self) -> impl Iterator<Item = &str> {
        let before = self.before.as_deref().unwrap_or_default();
        self.after
            .iter()
            .flat_map(|path| path.split(':'))
            .filter(move |part| !before.split(':').any(|path| path == *part))
    }
}

impl Changes {
    pub(crate) fn undo(&self, env: &mut Env) {
        for (key, change) in &self.0 {
            if env.get(key) == change.after.as_ref() {
                apply_value(env, key, change.before.clone());
            } else if key == "PATH"
                && let Some(current) = env.get(key)
            {
                let owned = change
                    .path_additions()
                    .collect::<std::collections::BTreeSet<_>>();
                let restored = current
                    .split(':')
                    .filter(|path| !owned.contains(path))
                    .collect::<Vec<_>>();
                if restored.len() != current.split(':').count() {
                    apply_value(env, key, (!restored.is_empty()).then(|| restored.join(":")));
                }
            }
        }
    }
}

fn apply_value(env: &mut Env, key: &str, value: Option<String>) {
    match value {
        Some(value) => {
            env.insert(key.to_owned(), value);
        }
        None => {
            env.remove(key);
        }
    }
}

pub(crate) fn apply(env: &mut Env, patch: Patch) {
    for (key, value) in patch {
        apply_value(env, &key, value);
    }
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

pub(crate) fn render_shell(patch: &Patch) -> String {
    let mut script = String::new();
    for (key, value) in patch.iter().filter(|(key, _)| shell_identifier(key)) {
        match value {
            Some(value) => {
                let _ = writeln!(script, "export {key}={};", shell_quote(value));
            }
            None => {
                let _ = writeln!(script, "unset {key};");
            }
        }
    }
    // Hold the replacement before changing PATH or closing the previous shell's descriptor.
    let release = "if [[ -n ${_flakenv_fd-} ]]; then exec {_flakenv_fd}<&-; unset _flakenv_fd; fi";
    match patch.get(GC_ROOT) {
        Some(Some(root)) => format!(
            "if typeset -f _flakenv_open >/dev/null; then _flakenv_open {path}; else exec {{_flakenv_next}}<{path}; fi && {{\n{release}\n_flakenv_fd=$_flakenv_next\nunset _flakenv_next\n{script}}}\n",
            path = shell_quote(root)
        ),
        Some(None) => format!("{release}\n{script}"),
        None => script,
    }
}

pub(crate) fn append_claude(path: &Path, executable: &Path) -> io::Result<()> {
    let mut file = OpenOptions::new()
        .create(true)
        .append(true)
        .mode(0o600)
        .open(path)?;
    let executable = shell_quote(&executable.to_string_lossy());
    let preamble = format!(
        concat!(
            "if [ -z \"${{IN_NIX_SHELL-}}${{DIRENV_DISABLE-}}\" ] && ! command -v _flakenv_sync >/dev/null 2>&1; then\n",
            "  _flakenv_patch=$(command {} sync) || :\n",
            "  eval \"$_flakenv_patch\"\n",
            "  unset _flakenv_patch\n",
            "fi\n",
        ),
        executable
    );
    file.write_all(preamble.as_bytes())
}
