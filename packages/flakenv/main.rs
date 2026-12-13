// --- [COMPOSITION] ---------------------------------------------------------------------

mod checkout;
mod env;

// --- [IMPORTS] -------------------------------------------------------------------------

use std::ffi::OsString;
use std::io;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode};

use clap::{Parser, ValueEnum};
use thiserror::Error;

use crate::checkout::Checkout;
use crate::env::Env;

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
fn sync(env: &Env, cwd: &Path, within: &Path, cache: &Path) {
    let within = within
        .canonicalize()
        .unwrap_or_else(|_| within.to_path_buf());
    let target = match Checkout::find(cwd, Some(&within), cache, &env::leave(env)) {
        None => env::leave(env),
        Some(checkout) => match checkout.serve(&checkout.attr(cwd)) {
            Ok(shell) => env::enter(env, &checkout.root, &shell),
            Err(_) if env::resident(env, &checkout.root) => env.clone(),
            Err(error) => {
                _ = (!env::reported(env, &checkout.root)).then(|| eprintln!("flakenv: {error}"));
                env::report(env, &checkout.root)
            }
        },
    };
    print!("{}", env::render(&env::diff(env, &target)));
}

// Explicit `nix develop` sessions keep their own environment
fn project(env: &Env, cwd: &Path, cache: &Path, choice: Option<&str>) -> Result<Env, Error> {
    let base = env::leave(env);
    match Checkout::find(cwd, None, cache, &base) {
        _ if choice.is_none() && env.contains_key("IN_NIX_SHELL") => Ok(env.clone()),
        Some(checkout) => checkout
            .wait(cwd, choice)
            .map(|shell| env::enter(env, &checkout.root, &shell)),
        None if choice.is_some() => Err(Error::NoFlake(cwd.to_path_buf())),
        None => Ok(base),
    }
}

fn run() -> Result<(), Error> {
    let action = Action::parse();
    let env = std::env::vars_os()
        .filter_map(|(key, value)| Some((key.into_string().ok()?, value.into_string().ok()?)))
        .collect::<Env>();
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
    let checkout = || {
        Checkout::find(&cwd, None, &cache, &env::leave(&env))
            .ok_or_else(|| Error::NoFlake(cwd.clone()))
    };
    match action {
        Action::Sync { within } => {
            sync(&env, &cwd, &within, &cache);
            Ok(())
        }
        Action::Exec { dev_shell, command } => {
            let env = project(&env, &cwd, &cache, dev_shell.as_deref())?;
            let mut words = command.into_iter();
            let program = words.next().unwrap_or_default();
            let source = Command::new(&program)
                .args(words)
                .env_clear()
                .envs(env)
                .exec();
            Err(Error::Spawn {
                program: program.into(),
                source,
            })
        }
        Action::Export {
            format: Format::Json,
        } => {
            let target = project(&env, &cwd, &cache, None)?;
            let patch = env::plain(env::diff(&env, &target));
            println!("{}", serde_json::to_string(&patch)?);
            Ok(())
        }
        Action::Reload => {
            let checkout = checkout()?;
            checkout.build(&checkout.attr(&cwd), true).map(drop)
        }
        Action::Refresh { attr } => {
            released();
            checkout()?.refresh(&attr, false).map(drop)
        }
        Action::Status => {
            let checkout = checkout()?;
            let attr = checkout.attr(&cwd);
            println!(
                "root: {}\nshell: {attr}\nstate: {}\ncache: {}",
                checkout.root.display(),
                checkout.status(&attr),
                checkout.folder(&attr).display()
            );
            checkout
                .failure(&attr)
                .into_iter()
                .for_each(|error| println!("refresh: {error}"));
            Ok(())
        }
        Action::Prune => checkout::prune(&cache),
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
