// --- [IMPORTS] -------------------------------------------------------------------------

use std::collections::BTreeSet;
use std::fs::OpenOptions;
use std::io::{self, Write as _};
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};

use clap::Subcommand;
use serde::{Deserialize, Serialize};

use crate::env::quote;
use crate::trust::Verdict;
use crate::{Error, Runtime, at, canonical, route};

// --- [TYPES] ---------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, Subcommand)]
pub(crate) enum Hook {
    Claude,
}

#[derive(Debug, Clone, Copy, Default, Deserialize, Serialize)]
enum Event {
    #[default]
    SessionStart,
    CwdChanged,
    FileChanged,
}

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug, Default, Deserialize)]
struct Input {
    #[serde(default)]
    hook_event_name: Event,
    cwd: Option<PathBuf>,
    new_cwd: Option<PathBuf>,
}

// --- [OPERATIONS] ----------------------------------------------------------------------

impl Event {
    // Claude sources its env file before each command, so session and directory events refresh it
    const fn syncs_shell(self) -> bool {
        match self {
            Self::SessionStart | Self::CwdChanged => true,
            Self::FileChanged => false,
        }
    }
}

impl Hook {
    pub(crate) fn run(self, runtime: &Runtime, cwd: &Path) -> Result<(), Error> {
        match self {
            Self::Claude => claude(runtime, cwd),
        }
    }
}

fn claude(runtime: &Runtime, cwd: &Path) -> Result<(), Error> {
    let text = io::read_to_string(io::stdin()).map_err(at(Path::new("/dev/stdin")))?;
    let input: Input = match text.trim() {
        "" => Input::default(),
        text => serde_json::from_str(text)?,
    };
    let cwd = canonical(input.new_cwd.or(input.cwd).as_deref().unwrap_or(cwd));
    let watches = runtime
        .root(&cwd)
        .filter(|root| runtime.trust.of(root) == Some(Verdict::Allowed))
        .map(|root| {
            route::resolve(runtime, &root, &cwd, None, false).map(|route| {
                route
                    .watches
                    .into_iter()
                    .map(|watch| watch.path)
                    .filter(|path| {
                        path.strip_prefix(&root)
                            .is_ok_and(|relative| !relative.starts_with(".git"))
                    })
                    .collect::<BTreeSet<_>>()
            })
        })
        .transpose()?
        .unwrap_or_default();
    runtime
        .env
        .get("CLAUDE_ENV_FILE")
        .filter(|_| input.hook_event_name.syncs_shell())
        .map(Path::new)
        .into_iter()
        .try_for_each(|file| {
            let executable = std::env::current_exe().map_err(at(Path::new("/proc/self/exe")))?;
            OpenOptions::new()
                .create(true)
                .append(true)
                .mode(0o600)
                .open(file)
                .and_then(|mut env_file| {
                    writeln!(
                        env_file,
                        "if [ -z \"${{IN_NIX_SHELL-}}\" ] && ! command -v _flakenv_sync >/dev/null 2>&1; then\n  _flakenv_patch=$(command {} sync) || :\n  eval \"$_flakenv_patch\"\n  unset _flakenv_patch\nfi",
                        quote(&executable.to_string_lossy())
                    )
                })
                .map_err(at(file))
        })?;
    println!(
        "{}",
        serde_json::json!({ "hookSpecificOutput": { "hookEventName": input.hook_event_name, "watchPaths": watches } })
    );
    Ok(())
}
