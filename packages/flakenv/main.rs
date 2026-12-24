// --- [COMPOSITION] ---------------------------------------------------------------------

mod checkout;
mod env;

// --- [IMPORTS] -------------------------------------------------------------------------

use std::ffi::OsString;
use std::io;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode};
use std::time::Duration;

use clap::Parser;
use thiserror::Error;

use crate::checkout::Checkout;
use crate::env::{Env, Layer, Shell};

// --- [ERRORS] --------------------------------------------------------------------------

#[derive(Debug, Error)]
pub(crate) enum Error {
    #[error("{path}: {source}")]
    Io { path: PathBuf, source: io::Error },
    #[error("cannot run {program}: {source}")]
    Spawn { program: PathBuf, source: io::Error },
    #[error("{program}: {cause}")]
    Command { program: PathBuf, cause: String },
    #[error(transparent)]
    Json(#[from] serde_json::Error),
    #[error("shell hook of {0} exited before exporting its environment")]
    Hook(PathBuf),
    #[error("inputs changed while entering {0}")]
    Changed(PathBuf),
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
    #[error("HOME and XDG_CACHE_HOME are unset")]
    NoCache,
    #[error("{} folders stayed:\n  {}", .0.len(), .0.iter().map(ToString::to_string).collect::<Vec<_>>().join("\n  "))]
    Prune(Vec<Self>),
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
    },
    /// Run a command in the environment, refreshing a stale or missing one first
    Exec {
        /// Folder whose project environment applies, the working folder by default
        #[arg(long)]
        root: Option<PathBuf>,
        /// Shell every process of the command stays in, the folder's own by default
        #[arg(long)]
        dev_shell: Option<String>,
        #[arg(last = true, required = true)]
        command: Vec<OsString>,
    },
    /// Evaluate and capture the environment again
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
    /// Drop the environments of deleted checkouts and those unused for a while
    Prune {
        /// Days an environment stays without use
        #[arg(long)]
        days: u64,
    },
}

// --- [OPERATIONS] ----------------------------------------------------------------------

fn cache_dir() -> Result<PathBuf, Error> {
    let folder = |key: &str| {
        std::env::var_os(key)
            .filter(|value| !value.is_empty())
            .map(PathBuf::from)
    };
    folder("XDG_CACHE_HOME")
        .or_else(|| folder("HOME").map(|home| home.join(".cache")))
        .ok_or(Error::NoCache)
        .map(|root| root.join(env!("CARGO_PKG_NAME")))
}

fn sync(cwd: &Path, within: &Path, cache: &Path, env: &Env, held: Option<&Layer>, base: &Env) {
    let within = within
        .canonicalize()
        .unwrap_or_else(|_| within.to_path_buf());
    let next = Checkout::find(cwd, Some(&within), cache, base).map(|checkout| {
        let resident = held.filter(|layer| layer.root == checkout.root);
        let chosen = resident.filter(|layer| layer.chosen);
        let choice = chosen.map(|layer| layer.attr.as_str());
        let attr = choice.map_or_else(|| checkout.attr(cwd), str::to_owned);
        let enter =
            |shell| Layer::enter(held, env, (&checkout.root, &attr, chosen.is_some()), shell);
        match checkout.serve(cwd, choice, &attr) {
            Ok(record) => enter(record.shell),
            Err(_) if resident.is_some_and(|layer| layer.attr == attr) => env.clone(),
            Err(error) => {
                eprintln!("flakenv: {error}");
                enter(Shell::default())
            }
        }
    });
    print!("{}", env::render(env, next.as_ref().unwrap_or(base)));
}

fn run() -> Result<(), Error> {
    let action = Action::parse();
    let cache = cache_dir()?;
    let cwd = std::env::current_dir().unwrap_or_default();
    let env = env::current();
    let held = Layer::of(&env);
    let base = Layer::leave(held.as_ref(), &env);
    let checkout =
        || Checkout::find(&cwd, None, &cache, &base).ok_or_else(|| Error::NoFlake(cwd.clone()));
    match action {
        Action::Sync { within } => {
            sync(&cwd, &within, &cache, &env, held.as_ref(), &base);
            Ok(())
        }
        Action::Exec {
            root,
            dev_shell,
            command,
        } => {
            let root_is_implicit = root.is_none();
            let folder =
                root.map_or_else(|| cwd.clone(), |root| root.canonicalize().unwrap_or(root));
            let next = match Checkout::find(&folder, None, &cache, &base) {
                _ if dev_shell.is_none()
                    && root_is_implicit
                    && env.contains_key("IN_NIX_SHELL") =>
                {
                    Ok(env)
                }
                Some(checkout) => {
                    let chosen = dev_shell.as_deref().or_else(|| {
                        held.as_ref()
                            .filter(|layer| layer.chosen && checkout.root == layer.root)
                            .map(|layer| layer.attr.as_str())
                    });
                    checkout.wait(&folder, chosen, false).map(|(attr, record)| {
                        let place = (
                            &*checkout.root,
                            &*attr,
                            !root_is_implicit || chosen.is_some(),
                        );
                        Layer::enter(held.as_ref(), &env, place, record.shell)
                    })
                }
                None if dev_shell.is_some() => Err(Error::NoFlake(folder)),
                None => Ok(base.clone()),
            }?;
            let (program, args) = command
                .split_first()
                .map_or_else(Default::default, |(head, tail)| (head.clone(), tail));
            let source = Command::new(&program)
                .args(args)
                .env_clear()
                .envs(next)
                .exec();
            Err(Error::Spawn {
                program: program.into(),
                source,
            })
        }
        Action::Reload => {
            let checkout = checkout()?;
            let chosen = held
                .as_ref()
                .filter(|layer| layer.root == checkout.root && layer.chosen)
                .map(|layer| layer.attr.as_str());
            checkout.wait(&cwd, chosen, true).map(drop)
        }
        Action::Refresh { folder, attr } => checkout()?.refresh(&folder, attr.as_deref()),
        Action::Source => {
            let checkout = checkout()?;
            println!("{}", checkout.source()?);
            Ok(())
        }
        Action::Status => {
            let checkout = checkout()?;
            let attr = held
                .as_ref()
                .filter(|layer| layer.root == checkout.root && layer.chosen)
                .map_or_else(|| checkout.attr(&cwd), |layer| layer.attr.clone());
            let (state, failure) = checkout.status(&attr);
            let failure = failure.map_or_default(|error| format!("\nrefresh: {error}"));
            println!(
                "root: {}\nshell: {attr}\nstate: {state}\ncache: {}{failure}",
                checkout.root.display(),
                checkout.folder(&attr).display(),
            );
            Ok(())
        }
        Action::Prune { days } => checkout::prune(&cache, Duration::from_hours(24 * days)),
    }
}

fn main() -> ExitCode {
    run().map_or_else(
        |error| {
            eprintln!("flakenv: {error}");
            ExitCode::FAILURE
        },
        |()| ExitCode::SUCCESS,
    )
}
