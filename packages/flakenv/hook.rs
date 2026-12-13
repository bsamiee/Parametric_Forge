// --- [IMPORTS] -------------------------------------------------------------------------

use std::fs::{self, OpenOptions};
use std::io::{self, Write as _};
use std::os::unix::fs::OpenOptionsExt;
use std::path::Path;

use clap::Subcommand;

use crate::env::quote;
use crate::{Error, Runtime, at};

// --- [TYPES] ---------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, Subcommand)]
pub(crate) enum Hook {
    Claude,
}

// --- [OPERATIONS] ----------------------------------------------------------------------

impl Hook {
    pub(crate) fn run(self, runtime: &Runtime) -> Result<(), Error> {
        match self {
            Self::Claude => claude(runtime),
        }
    }
}

// Claude runs its env file after the snapshot restores PATH, so each command syncs there without the hook touching Nix; session and directory events re-run the hook, so the block lands once
fn claude(runtime: &Runtime) -> Result<(), Error> {
    io::read_to_string(io::stdin()).map_err(at(Path::new("/dev/stdin")))?;
    runtime
        .env
        .get("CLAUDE_ENV_FILE")
        .map(Path::new)
        .into_iter()
        .try_for_each(|file| {
            let executable = std::env::current_exe().map_err(at(Path::new("/proc/self/exe")))?;
            let block = format!(
                "if [ -z \"${{IN_NIX_SHELL-}}\" ]; then\n  if command -v _flakenv_sync >/dev/null 2>&1; then\n    _flakenv_sync || :\n  else\n    _flakenv_patch=$(command {} sync) || :\n    eval \"$_flakenv_patch\"\n    unset _flakenv_patch\n  fi\nfi\n",
                quote(&executable.to_string_lossy())
            );
            match fs::read_to_string(file) {
                Ok(text) if text.contains(&block) => Ok(()),
                _ => OpenOptions::new()
                    .create(true)
                    .append(true)
                    .mode(0o600)
                    .open(file)
                    .and_then(|mut env_file| env_file.write_all(block.as_bytes()))
                    .map_err(at(file)),
            }
        })
}
