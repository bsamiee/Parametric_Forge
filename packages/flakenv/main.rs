// --- [COMPOSITION] ---------------------------------------------------------------------

mod checkout;
mod env;

// --- [IMPORTS] -------------------------------------------------------------------------

use std::ffi::{OsStr, OsString};
use std::io;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode};

use clap::{Parser, ValueEnum};
use thiserror::Error;

use crate::checkout::{Checkout, Policy};
use crate::env::{Env, Layer, Patch};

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
    #[error("environment of {root} {state}")]
    Missing { root: PathBuf, state: String },
    #[error("no flake.nix with flake.lock at or above {0}")]
    NoFlake(PathBuf),
    #[error("HOME and XDG_CACHE_HOME are unset")]
    NoCache,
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
    /// Drop environments without use and replaced ones past their term
    Prune,
    /// Accept the agent hook the published terminal plugin still runs, which `CLAUDE_ENV_FILE` replaced
    #[command(hide = true)]
    Hook { agent: String },
}

#[derive(Debug, Clone, Copy, ValueEnum)]
enum Format {
    Json,
}

// --- [OPERATIONS] ----------------------------------------------------------------------

// Shells go on with what they have, so a missing environment costs one message and no failure
fn sync(
    env: &Env,
    layer: Option<&Layer>,
    cwd: &Path,
    within: &Path,
    cache: &Path,
    policy: &Policy,
) {
    let within = within
        .canonicalize()
        .unwrap_or_else(|_| within.to_path_buf());
    let patch = match Checkout::find(cwd, Some(&within), cache) {
        None => env::leave_patch(env, layer),
        Some(checkout) => match checkout.serve(&checkout.attr(cwd), env, policy) {
            Ok(shell) => env::enter_patch(env, layer, &checkout.root, &shell),
            Err(_) if layer.is_some_and(|held| held.is_resident(&checkout.root)) => Patch::new(),
            Err(error) => {
                _ = (!env::reported(env, &checkout.root)).then(|| eprintln!("flakenv: {error}"));
                env::report_patch(env, layer, &checkout.root)
            }
        },
    };
    print!("{}", env::render(&patch));
}

// Explicit `nix develop` sessions keep their own environment
fn project_patch(
    env: &Env,
    layer: Option<&Layer>,
    cwd: &Path,
    cache: &Path,
    choice: Option<&str>,
    policy: &Policy,
) -> Result<Patch, Error> {
    match Checkout::find(cwd, None, cache) {
        _ if choice.is_none() && env.contains_key("IN_NIX_SHELL") => Ok(Patch::new()),
        Some(checkout) => {
            let base = env::leave_with(env, layer);
            checkout
                .wait(cwd, choice, &base, policy)
                .map(|shell| env::enter_patch(env, layer, &checkout.root, &shell))
        }
        None if choice.is_some() => Err(Error::NoFlake(cwd.to_path_buf())),
        None => Ok(env::leave_patch(env, layer)),
    }
}

fn run() -> Result<(), Error> {
    let action = Action::parse();
    let env = std::env::vars_os()
        .filter_map(|(key, value)| Some((key.into_string().ok()?, value.into_string().ok()?)))
        .collect::<Env>();
    let layer = Layer::of(&env);
    let policy = Policy::from_env(&env);
    let folder = |key: &str| {
        env.get(key)
            .filter(|value| !value.is_empty())
            .map(PathBuf::from)
    };
    let cache = folder("XDG_CACHE_HOME")
        .or_else(|| folder("HOME").map(|home| home.join(".cache")))
        .ok_or(Error::NoCache)?
        .join(env!("CARGO_PKG_NAME"));
    // Removed working folder belongs to no project
    let cwd = std::env::current_dir().unwrap_or_default();
    let checkout = || Checkout::find(&cwd, None, &cache).ok_or_else(|| Error::NoFlake(cwd.clone()));
    match action {
        Action::Sync { within } => {
            sync(&env, layer.as_ref(), &cwd, &within, &cache, &policy);
            Ok(())
        }
        Action::Exec { dev_shell, command } => {
            let patch = project_patch(
                &env,
                layer.as_ref(),
                &cwd,
                &cache,
                dev_shell.as_deref(),
                &policy,
            )?;
            let target = env::apply(env, patch);
            let (program, args) = command.split_first().map_or_else(
                || (OsStr::new(""), [].as_slice()),
                |(head, tail)| (head.as_os_str(), tail),
            );
            let source = Command::new(program)
                .args(args)
                .env_clear()
                .envs(target)
                .exec();
            Err(Error::Spawn {
                program: program.into(),
                source,
            })
        }
        Action::Export {
            format: Format::Json,
        } => {
            let patch = env::plain(project_patch(
                &env,
                layer.as_ref(),
                &cwd,
                &cache,
                None,
                &policy,
            )?);
            println!("{}", serde_json::to_string(&patch)?);
            Ok(())
        }
        Action::Reload => {
            let checkout = checkout()?;
            let base = env::leave_with(&env, layer.as_ref());
            checkout
                .build(&checkout.attr(&cwd), true, &base, &policy)
                .map(drop)
        }
        Action::Refresh { attr } => {
            released();
            let base = env::leave_with(&env, layer.as_ref());
            checkout()?.refresh(&attr, false, &base, &policy).map(drop)
        }
        Action::Status => {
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
        Action::Prune => checkout::prune(&cache, &policy),
        Action::Hook { .. } => io::copy(&mut io::stdin(), &mut io::sink())
            .map(drop)
            .map_err(|source| Error::Io {
                path: "/dev/stdin".into(),
                source,
            }),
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
