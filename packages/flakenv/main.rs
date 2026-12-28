// --- [COMPOSITION] ---------------------------------------------------------------------

mod checkout;
mod env;

// --- [IMPORTS] -------------------------------------------------------------------------

use std::ffi::OsString;
use std::fmt;
use std::io::{self, Write as _};
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode};

use clap::Parser;
use thiserror::Error;

use crate::checkout::{Checkout, Held};
use crate::env::{LEVEL, Layer, Shell};

// --- [ERRORS] --------------------------------------------------------------------------

#[derive(Debug, Error)]
pub(crate) enum Error {
    #[error("{path}: {source}")]
    Io { path: PathBuf, source: io::Error },
    #[error("{program}: {cause}")]
    Command { program: PathBuf, cause: String },
    #[error(transparent)]
    Json(#[from] serde_json::Error),
    #[error(
        "environment of {root} ({attr}) is building, and `flakenv exec -- <command>` waits for it"
    )]
    Building { root: PathBuf, attr: String },
    #[error("environment of {root} ({attr}) failed, and `flakenv reload` retries it: {error}")]
    Failed {
        root: PathBuf,
        attr: String,
        error: String,
    },
    #[error("no flake.nix with flake.lock at or above {0}")]
    NoFlake(PathBuf),
}

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug, Parser)]
#[command(
    version,
    about = "Serve each folder the development shell its flake declares"
)]
enum Action {
    /// Print shell code that enters this folder's environment and leaves the previous one
    Sync {
        /// Folder above every project, outside which no environment applies
        #[arg(long)]
        within: PathBuf,
        /// Build a stale environment before entering it, in place of behind it
        #[arg(long)]
        current: bool,
    },
    /// Run a command in the environment, building a missing one first and refreshing a stale one behind it
    Exec {
        /// Folder whose project environment applies, the working folder by default
        #[arg(long)]
        root: Option<PathBuf>,
        /// Shell every process of the command stays in, the folder's own by default
        #[arg(long)]
        dev_shell: Option<String>,
        /// Build a stale environment before the command, in place of behind it
        #[arg(long, env = "FLAKENV_CURRENT")]
        current: bool,
        #[arg(last = true, required = true)]
        command: Vec<OsString>,
    },
    /// Build the environment again
    Reload,
    /// Refresh a shell no other process is refreshing
    #[command(hide = true)]
    Refresh {
        folder: PathBuf,
        attr: Option<String>,
    },
    /// Print the flake reference of this folder's project with its files as they are, new ones included
    Source,
    /// Show this folder's environment
    Status,
}

// --- [OPERATIONS] ----------------------------------------------------------------------

fn print(text: impl fmt::Display) -> Result<(), Error> {
    match write!(io::stdout(), "{text}") {
        Err(closed) if closed.kind() == io::ErrorKind::BrokenPipe => Ok(()),
        written => written.map_err(|source| Error::Io {
            path: "/dev/stdout".into(),
            source,
        }),
    }
}

pub(crate) fn warn(error: &Error) {
    drop(writeln!(io::stderr(), "flakenv: {error}"));
}

fn run() -> Result<(), Error> {
    let action = Action::parse();
    let cwd = std::env::current_dir().unwrap_or_default();
    let env = env::current();
    let held = Layer::of(&env);
    let held = held.as_ref();
    let base = Layer::leave(held, &env);
    let checkout =
        || Checkout::find(&cwd, &base, held, None).ok_or_else(|| Error::NoFlake(cwd.clone()));
    let entered = |checkout: &Checkout<'_>, place: (&Path, &str, bool), shell: &Held| {
        let entry = shell.entry();
        Layer::kept(held, &env, place, entry).map_or_else(
            || {
                let shell = checkout.capture(shell)?;
                Ok(Layer::enter(held, &env, place, entry, shell))
            },
            Ok,
        )
    };
    match action {
        Action::Sync { within, current } => {
            let within = within.canonicalize().unwrap_or(within);
            let next = Checkout::find(&cwd, &base, held, None)
                .filter(|checkout| {
                    checkout.root.starts_with(&within) || checkout.resident.is_some()
                })
                .map(|checkout| {
                    let (attr, served) = if current {
                        checkout.latest()
                    } else {
                        checkout.serve()
                    };
                    let place = (&*checkout.root, &*attr, checkout.choice.is_some());
                    served
                        .and_then(|shell| entered(&checkout, place, &shell))
                        .unwrap_or_else(|error| match checkout.resident {
                            Some(resident) if resident == attr => env.clone(),
                            _ => {
                                warn(&error);
                                Layer::enter(held, &env, place, 0, Shell::default())
                            }
                        })
                });
            print(env::render(&env, next.as_ref().unwrap_or(&base)))
        }
        Action::Exec {
            root,
            dev_shell,
            current,
            command,
        } => {
            let stated = root.is_some();
            let folder =
                root.map_or_else(|| cwd.clone(), |root| root.canonicalize().unwrap_or(root));
            let choice = dev_shell.as_deref();
            let next = if !stated && choice.is_none() && env.contains_key("IN_NIX_SHELL") {
                env
            } else if let Some(checkout) = Checkout::find(&folder, &base, held, choice) {
                let (attr, shell) = checkout.wait(|shell| shell.current || !current)?;
                let place = (&*checkout.root, &*attr, stated || checkout.choice.is_some());
                entered(&checkout, place, &shell)?
            } else if choice.is_some() {
                return Err(Error::NoFlake(folder));
            } else {
                base
            };
            let (program, args) = command
                .split_first()
                .map_or_else(Default::default, |(head, tail)| (head.clone(), tail));
            let level = (next.get(LEVEL))
                .and_then(|level| level.parse::<u32>().ok())
                .map_or(1, |level| level.max(1));
            let source = Command::new(&program)
                .args(args)
                .env_clear()
                .envs(next)
                .env(LEVEL, level.to_string())
                .exec();
            Err(Error::Io {
                path: program.into(),
                source,
            })
        }
        Action::Reload => checkout()?.wait(|_| false).map(drop),
        Action::Refresh { folder, attr } => Checkout::find(&folder, &base, held, attr.as_deref())
            .ok_or_else(|| Error::NoFlake(folder.clone()))?
            .refresh(),
        Action::Source => print(format_args!("{}\n", checkout()?.source(None)?)),
        Action::Status => {
            let checkout = checkout()?;
            let (attr, state, failure) = checkout.status();
            let failure = failure.map_or_default(|error| format!("\nrefresh: {error}"));
            print(format_args!(
                "root: {}\nshell: {attr}\nstate: {state}\ncache: {}{failure}\n",
                checkout.root.display(),
                checkout.folder(&attr).display(),
            ))
        }
    }
}

fn main() -> ExitCode {
    run().map_or_else(
        |error| {
            warn(&error);
            ExitCode::FAILURE
        },
        |()| ExitCode::SUCCESS,
    )
}
