// --- [COMPOSITION] ---------------------------------------------------------------------

mod checkout;
mod env;

// --- [IMPORTS] -------------------------------------------------------------------------

use std::ffi::{OsStr, OsString};
use std::fmt;
use std::io;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode};

use clap::{Parser, ValueEnum};
use thiserror::Error;

use crate::checkout::{Checkout, Policy};
use crate::env::{EnvMap, EnvPatch, Layer, REPORTED, STATE};

// --- [ERRORS] --------------------------------------------------------------------------

#[derive(Debug)]
pub(crate) enum MissingReason {
    Building,
    Failed(String),
}

impl fmt::Display for MissingReason {
    fn fmt(&self, out: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Building => {
                out.write_str("is building, and `flakenv exec -- <command>` waits for it")
            }
            Self::Failed(error) => {
                write!(out, "failed, and `flakenv reload` retries it: {error}")
            }
        }
    }
}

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
    #[error("environment of {} ({attr}) {reason}", root.display())]
    Missing {
        root: PathBuf,
        attr: String,
        reason: MissingReason,
    },
    #[error("no flake.nix with flake.lock at or above {0}")]
    NoFlake(PathBuf),
    #[error("HOME and XDG_CACHE_HOME are unset")]
    NoCache,
    #[error("{} cache folders stayed:\n  {}", .0.len(), .0.iter().map(ToString::to_string).collect::<Vec<_>>().join("\n  "))]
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
    /// Run a command in the environment, building a missing one first
    Exec {
        /// Folder whose project environment applies, the working folder by default
        #[arg(long)]
        root: Option<PathBuf>,
        #[arg(long)]
        dev_shell: Option<String>,
        #[arg(last = true, required = true)]
        command: Vec<OsString>,
    },
    /// Print the environment's changes for a program, building a missing one first
    Export { format: Format },
    /// Evaluate and capture the environment again
    Reload,
    /// Refresh a shell whose lock the starting process hands over
    #[command(hide = true)]
    Refresh { attr: String },
    /// Show this folder's environment
    Status,
    /// Drop idle environments and deleted checkouts
    Prune,
}

#[derive(Debug, Clone, Copy, ValueEnum)]
enum Format {
    Json,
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

// Shells go on with what they have, so a missing environment costs one message and no failure
fn sync(cwd: &Path, within: &Path, cache: &Path) {
    let within = within
        .canonicalize()
        .unwrap_or_else(|_| within.to_path_buf());
    let checkout = Checkout::find(cwd, Some(&within), cache);
    if checkout.is_none()
        && std::env::var_os(STATE).is_none()
        && std::env::var_os(REPORTED).is_none()
    {
        return;
    }
    let env = EnvMap::from_process();
    let layer = Layer::of(&env);
    let policy = Policy::from_env(&env);
    let patch = match checkout {
        None => env::leave_patch(&env, layer.as_ref()),
        Some(checkout) => {
            let attr = checkout.attr(cwd);
            match checkout.serve(&attr, &env, &policy) {
                Ok(shell) => env::enter_patch(&env, layer.as_ref(), &checkout.root, &attr, &shell),
                Err(_)
                    if layer
                        .as_ref()
                        .is_some_and(|held| held.is_resident(&checkout.root, &attr)) =>
                {
                    EnvPatch::empty()
                }
                Err(error) => {
                    _ = (!env::reported(&env, &checkout.root, &attr))
                        .then(|| eprintln!("flakenv: {error}"));
                    env::report_patch(&env, layer.as_ref(), &checkout.root, &attr)
                }
            }
        }
    };
    print!("{}", patch.render());
}

// Explicit `nix develop` sessions keep their own environment
fn project_patch(
    env: &EnvMap,
    layer: Option<&Layer>,
    cwd: &Path,
    cache: &Path,
    choice: Option<&str>,
    policy: &Policy,
) -> Result<EnvPatch, Error> {
    match Checkout::find(cwd, None, cache) {
        _ if choice.is_none() && env.contains_key("IN_NIX_SHELL") => Ok(EnvPatch::empty()),
        Some(checkout) => {
            let base = env::leave_with(env, layer);
            checkout
                .wait(cwd, choice, &base, policy)
                .map(|(attr, shell)| env::enter_patch(env, layer, &checkout.root, &attr, &shell))
        }
        None if choice.is_some() => Err(Error::NoFlake(cwd.to_path_buf())),
        None => Ok(env::leave_patch(env, layer)),
    }
}

fn run() -> Result<(), Error> {
    let action = Action::parse();
    let cache = cache_dir()?;
    // Removed working folder belongs to no project
    let cwd = std::env::current_dir().unwrap_or_default();
    let checkout = || Checkout::find(&cwd, None, &cache).ok_or_else(|| Error::NoFlake(cwd.clone()));
    match action {
        Action::Sync { within } => {
            sync(&cwd, &within, &cache);
            Ok(())
        }
        Action::Exec {
            root,
            dev_shell,
            command,
        } => {
            let env = EnvMap::from_process();
            let layer = Layer::of(&env);
            let policy = Policy::from_env(&env);
            let folder =
                root.map_or_else(|| cwd.clone(), |root| root.canonicalize().unwrap_or(root));
            let patch = project_patch(
                &env,
                layer.as_ref(),
                &folder,
                &cache,
                dev_shell.as_deref(),
                &policy,
            )?;
            let target = env.apply(patch);
            let (program, args) = command.split_first().map_or_else(
                || (OsStr::new(""), [].as_slice()),
                |(head, tail)| (head.as_os_str(), tail),
            );
            let source = Command::new(program)
                .args(args)
                .env_clear()
                .envs(target.iter())
                .exec();
            Err(Error::Spawn {
                program: program.into(),
                source,
            })
        }
        Action::Export {
            format: Format::Json,
        } => {
            let env = EnvMap::from_process();
            let layer = Layer::of(&env);
            let policy = Policy::from_env(&env);
            let patch = project_patch(&env, layer.as_ref(), &cwd, &cache, None, &policy)?.plain();
            println!("{}", serde_json::to_string(&patch)?);
            Ok(())
        }
        Action::Reload => {
            let env = EnvMap::from_process();
            let layer = Layer::of(&env);
            let policy = Policy::from_env(&env);
            let checkout = checkout()?;
            let base = env::leave_with(&env, layer.as_ref());
            checkout
                .build(&checkout.attr(&cwd), true, &base, &policy)
                .map(|_| ())
        }
        Action::Refresh { attr } => {
            released();
            let env = EnvMap::from_process();
            let layer = Layer::of(&env);
            let policy = Policy::from_env(&env);
            let base = env::leave_with(&env, layer.as_ref());
            checkout()?
                .refresh(&attr, false, &base, &policy)
                .map(|_| ())
        }
        Action::Status => {
            let policy = Policy::from_process();
            let checkout = checkout()?;
            let attr = checkout.attr(&cwd);
            println!(
                "root: {}\nshell: {attr}\nstate: {}\ncache: {}",
                checkout.root.display(),
                checkout.status(&attr, policy.renew),
                checkout.folder(&attr).display()
            );
            checkout
                .failure(&attr, policy.retry)
                .into_iter()
                .for_each(|error| println!("refresh: {error}"));
            Ok(())
        }
        Action::Prune => checkout::prune(&cache, &Policy::from_process()),
    }
}

// A detached refresh keeps no descriptor of the shell that started it beyond the lock on stdin, so no reader of an inherited pipe waits on Nix
#[expect(
    unsafe_code,
    reason = "closes inherited descriptors this process never owns"
)]
fn released() {
    std::fs::read_dir("/dev/fd")
        .into_iter()
        .flatten()
        .filter_map(|entry| entry.ok()?.file_name().to_str()?.parse::<i32>().ok())
        .filter(|fd| *fd > 2)
        .collect::<Vec<_>>()
        .into_iter()
        .for_each(|fd| unsafe { rustix::io::close(fd) });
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
