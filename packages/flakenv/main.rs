// --- [COMPOSITION] ---------------------------------------------------------------------

mod env;
mod hook;
mod layout;
mod route;
mod trust;

// --- [IMPORTS] -------------------------------------------------------------------------

use std::collections::BTreeMap;
use std::ffi::OsString;
use std::fmt;
use std::fs::{self, OpenOptions, TryLockError};
use std::io::{self, Write as _};
use std::os::fd::AsRawFd;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode};

use clap::{Parser, Subcommand, ValueEnum};
use rustix::io::{FdFlags, fcntl_setfd};
use sha2::{Digest, Sha256};
use thiserror::Error;

use crate::env::{Layer, STATE, base, diff, internal, render};
use crate::hook::Hook;
use crate::layout::{Layout, Profile};
use crate::route::Failure;
use crate::trust::{Trust, Verdict};

// --- [CONSTANTS] -----------------------------------------------------------------------

const fn pinned(build: Option<&'static str>, fallback: &'static str) -> &'static str {
    match build {
        Some(path) => path,
        None => fallback,
    }
}

pub(crate) const NIX: &str = pinned(option_env!("FLAKENV_NIX_BIN"), "nix");
pub(crate) const BASH: &str = pinned(option_env!("FLAKENV_BASH_BIN"), "bash");
pub(crate) const GIT: &str = pinned(option_env!("FLAKENV_GIT_BIN"), "git");

// --- [ERRORS] --------------------------------------------------------------------------

#[derive(Debug, Error)]
pub(crate) enum Error {
    #[error("{path}: {source}")]
    Io {
        path: PathBuf,
        #[source]
        source: io::Error,
    },
    #[error("cannot run {program}: {source}")]
    Spawn {
        program: PathBuf,
        #[source]
        source: io::Error,
    },
    #[error("{program} failed: {stderr}")]
    Command { program: PathBuf, stderr: String },
    #[error(transparent)]
    Json(#[from] serde_json::Error),
    #[error("shell hook of {0} exited before exporting its environment")]
    Hook(PathBuf),
    #[error("{0} is blocked; run `flakenv allow` to trust it")]
    Blocked(PathBuf),
    #[error(
        "environment of {0} is building in the background, and `flakenv exec -- <command>` waits for it"
    )]
    Pending(PathBuf),
    #[error("environment of {root} failed to build, and `flakenv reload` retries it: {error}")]
    Failed { root: PathBuf, error: String },
    #[error("no flake.nix with flake.lock at or above {0}")]
    NoFlake(PathBuf),
    #[error("HOME is unset, so the XDG cache and state directories are unknown")]
    Home,
}

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug, Parser)]
#[command(version, about = "Route locked Nix project environments by directory")]
struct Cli {
    #[command(subcommand)]
    action: Action,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, ValueEnum)]
enum Format {
    Bash,
    Zsh,
    Json,
}

#[derive(Debug, Subcommand)]
enum Action {
    /// Print the set/unset patch for this directory as shell code or plain JSON
    Export {
        #[arg(value_enum)]
        format: Format,
    },
    /// Apply or leave the directory environment in an existing shell
    Sync {
        #[arg(long)]
        leave: bool,
        #[arg(long)]
        force: bool,
    },
    /// Run a command in the directory environment
    Exec {
        #[arg(long)]
        dev_shell: Option<String>,
        #[arg(last = true, required = true)]
        command: Vec<OsString>,
    },
    /// Run an agent lifecycle hook
    Hook {
        #[command(subcommand)]
        target: Hook,
    },
    /// Evaluate the route again and rebuild its environment
    Reload,
    /// Evaluate a stale route and warm its layout, detached from the shell that found it
    #[command(hide = true)]
    Refresh {
        #[arg(long)]
        dev_shell: Option<String>,
    },
    /// Remove idle layouts whose Nix roots have expired
    Prune,
    /// Trust the locked flake at or above a path
    Allow { path: Option<PathBuf> },
    /// Block the locked flake at or above a path
    Deny { path: Option<PathBuf> },
    /// Show the selected environment, trust state and profile
    Status,
}

#[derive(Debug)]
pub(crate) struct Runtime {
    pub(crate) env: BTreeMap<String, String>,
    pub(crate) cache: PathBuf,
    pub(crate) system: String,
    pub(crate) trust: Trust,
    home: Option<PathBuf>,
    layer: Option<Layer>,
}

// --- [OPERATIONS] ----------------------------------------------------------------------

pub(crate) fn at(path: &Path) -> impl FnOnce(io::Error) -> Error + '_ {
    move |source| Error::Io {
        path: path.to_path_buf(),
        source,
    }
}

// Parts join with NUL, so no two part lists share a hash
pub(crate) fn digest(parts: &[&[u8]]) -> String {
    let hash = parts
        .iter()
        .flat_map(|part| [b"\0".as_slice(), part])
        .skip(1)
        .fold(Sha256::new(), Digest::chain_update)
        .finalize();
    fmt::from_fn(|out| hash.iter().try_for_each(|byte| write!(out, "{byte:02x}"))).to_string()
}

pub(crate) fn canonical(path: &Path) -> PathBuf {
    fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf())
}

pub(crate) fn parent(path: &Path) -> Result<&Path, Error> {
    let parent = path.parent().unwrap_or_else(|| Path::new("."));
    fs::create_dir_all(parent)
        .map_err(at(parent))
        .map(|()| parent)
}

pub(crate) fn write_atomic(path: &Path, content: &[u8]) -> Result<(), Error> {
    let parent = parent(path)?;
    let mut file = tempfile::NamedTempFile::new_in(parent).map_err(at(parent))?;
    file.write_all(content).map_err(at(path))?;
    file.persist(path)
        .map(drop)
        .map_err(|error| at(path)(error.error))
}

pub(crate) fn removed(path: &Path) -> Result<(), Error> {
    match fs::remove_file(path) {
        Err(error) if error.kind() != io::ErrorKind::NotFound => Err(at(path)(error)),
        Ok(()) | Err(_) => Ok(()),
    }
}

pub(crate) fn locked<T>(
    path: &Path,
    action: impl FnOnce() -> Result<T, Error>,
) -> Result<T, Error> {
    parent(path)?;
    let lock = OpenOptions::new()
        .create(true)
        .truncate(false)
        .write(true)
        .open(path)
        .map_err(at(path))?;
    lock.lock().map_err(at(path))?;
    action()
}

pub(crate) fn command(program: &str, cwd: &Path, env: &BTreeMap<String, String>) -> Command {
    let mut command = Command::new(program);
    command.current_dir(cwd).env_clear().envs(env);
    command
}

pub(crate) fn output(command: &mut Command) -> Result<Vec<u8>, Error> {
    let program = PathBuf::from(command.get_program());
    match command.output() {
        Ok(output) if output.status.success() => Ok(output.stdout),
        Ok(output) => Err(Error::Command {
            program,
            stderr: String::from_utf8_lossy(&output.stderr).trim().to_owned(),
        }),
        Err(source) => Err(Error::Spawn { program, source }),
    }
}

impl Runtime {
    fn new() -> Result<Self, Error> {
        let env: BTreeMap<String, String> = std::env::vars_os()
            .filter_map(|(key, value)| Some((key.into_string().ok()?, value.into_string().ok()?)))
            .collect();
        let get = |key: &str| {
            env.get(key)
                .filter(|value| !value.is_empty())
                .map(PathBuf::from)
        };
        let home = get("HOME");
        let xdg = |key: &str, fallback: &str| {
            get(key)
                .or_else(|| home.as_ref().map(|home| home.join(fallback)))
                .map(|dir| dir.join(env!("CARGO_PKG_NAME")))
                .ok_or(Error::Home)
        };
        Ok(Self {
            cache: xdg("XDG_CACHE_HOME", ".cache")?,
            trust: Trust::new(
                &xdg("XDG_STATE_HOME", ".local/state")?,
                env.get("FLAKENV_TRUSTED_PREFIXES")
                    .map_or("", String::as_str),
            ),
            system: format!(
                "{}-{}",
                std::env::consts::ARCH,
                cfg_select! {
                    target_os = "macos" => { "darwin" }
                    _ => { std::env::consts::OS }
                }
            ),
            layer: env
                .get(STATE)
                .and_then(|state| serde_json::from_str(state).ok()),
            home: home.as_deref().map(canonical),
            env,
        })
    }

    pub(crate) fn root(&self, cwd: &Path) -> Option<PathBuf> {
        cwd.ancestors()
            .take_while(|dir| *dir != Path::new("/") && Some(*dir) != self.home.as_deref())
            .find(|dir| dir.join("flake.nix").is_file() && dir.join("flake.lock").is_file())
            .map(Path::to_path_buf)
    }

    fn layout(&self, root: &Path, attr: &str) -> Layout {
        Layout::new(&self.cache, root, attr, &self.system)
    }

    fn activate(
        &self,
        root: &Path,
        cwd: &Path,
        choice: Option<&str>,
        base: &BTreeMap<String, String>,
        tracked: bool,
        wait: bool,
    ) -> Result<(BTreeMap<String, String>, Profile), Error> {
        self.trust.admit(root)?;
        let route::Resolved { route, current } = route::resolve(self, root, cwd, choice, wait)?;
        let layout = self.layout(root, &route.attr);
        // Collected layouts rebuild in the background too
        (wait || layout.ready(&route.drv, !current))
            .then_some(())
            .ok_or_else(|| route::pending(self, root, cwd, choice))?;
        let (env, profile) = layout.activate(root, &route.drv, base, !current)?;
        layout.touch();
        let marks = tracked
            .then(|| Layer::new(route, root, cwd, layout.script(), base, &env).marks(&profile.path))
            .transpose()?;
        Ok((
            env.into_iter().chain(marks.into_iter().flatten()).collect(),
            profile,
        ))
    }

    // Explicit `nix develop` sessions keep their own environment
    fn project(
        &self,
        cwd: &Path,
        choice: Option<&str>,
        tracked: bool,
    ) -> Result<(BTreeMap<String, String>, Option<Profile>), Error> {
        let base = || base(&self.env, self.layer.as_ref());
        match (self.root(cwd), choice) {
            (_, None) if self.env.contains_key("IN_NIX_SHELL") => Ok((self.env.clone(), None)),
            (Some(root), _) => self
                .activate(&root, cwd, choice, &base(), tracked, true)
                .map(|(env, profile)| (env, Some(profile))),
            (None, Some(_)) => Err(Error::NoFlake(cwd.to_path_buf())),
            (None, None) => Ok((base(), None)),
        }
    }

    fn current(&self, layer: &Layer, cwd: &Path) -> bool {
        let choice = layer.scope.is_none().then_some(layer.attr.as_str());
        self.trust.of(&layer.root) == Some(Verdict::Allowed)
            && layer.script.current()
            && route::resolve(self, &layer.root, cwd, choice, false).is_ok_and(|resolved| {
                resolved.route.attr == layer.attr && resolved.route.drv == layer.drv
            })
    }

    fn sync(&self, cwd: &Path, leave: bool, force: bool) -> Result<(), Error> {
        let root = (!leave).then(|| self.root(cwd)).flatten();
        let resident = self.layer.as_ref().filter(|layer| {
            root.as_ref() == Some(&layer.root) && layer.covers(cwd) && layer.owns_path(&self.env)
        });
        resident
            .filter(|layer| !force && self.current(layer, cwd))
            .map_or_else(
                || {
                    let base = base(&self.env, self.layer.as_ref());
                    // Pending and failed environments keep the tools the shell already holds
                    let (env, outcome) = match (
                        root.map(|root| self.activate(&root, cwd, None, &base, true, false)),
                        resident,
                    ) {
                        (Some(Ok((env, _))), _) => Ok((env, Ok(()))),
                        (None | Some(Err(Error::Blocked(_))), _) => Ok((base, Ok(()))),
                        (Some(Err(error)), Some(_)) => Err(error),
                        (Some(Err(error)), None) => Ok((base, Err(error))),
                    }?;
                    print!("{}", render(&diff(&self.env, &env)));
                    outcome
                },
                |layer| {
                    self.layout(&layer.root, &layer.attr).touch();
                    Ok(())
                },
            )
    }

    fn export(&self, cwd: &Path, format: Format) -> Result<(), Error> {
        let (env, _) = self.project(cwd, None, format != Format::Json)?;
        let patch = diff(&self.env, &env);
        match format {
            Format::Bash | Format::Zsh => print!("{}", render(&patch)),
            // IPC consumers receive plain values and only the removal of inherited layer state
            Format::Json => println!(
                "{}",
                serde_json::to_string(
                    &patch
                        .into_iter()
                        .filter(|(key, value)| !internal(key) || value.is_none())
                        .collect::<BTreeMap<_, _>>()
                )?
            ),
        }
        Ok(())
    }

    fn exec(&self, cwd: &Path, choice: Option<&str>, command: &[OsString]) -> Result<(), Error> {
        match command {
            [] => Ok(()),
            [program, args @ ..] => {
                let (env, profile) = self.project(cwd, choice, true)?;
                // Exec replaces the launcher, so the child inherits the open profile as its runtime root
                let inherited = profile
                    .as_ref()
                    .map(|Profile { file, .. }| {
                        fcntl_setfd(file, FdFlags::empty())
                            .map(|()| ("_flakenv_fd", file.as_raw_fd().to_string()))
                    })
                    .transpose()
                    .map_err(|errno| at(Path::new("/dev/fd"))(errno.into()))?;
                Err(Error::Spawn {
                    program: PathBuf::from(program),
                    source: Command::new(program)
                        .args(args)
                        .env_clear()
                        .envs(&env)
                        .envs(inherited)
                        .exec(),
                })
            }
        }
    }

    fn reload(&self, cwd: &Path) -> Result<(), Error> {
        let root = self
            .root(cwd)
            .ok_or_else(|| Error::NoFlake(cwd.to_path_buf()))?;
        self.trust.admit(&root)?;
        self.layout(
            &root,
            &route::renew(self, &root, cwd, None, true, |_| Ok(()))?.attr,
        )
        .forget()
    }

    // One refresh per route runs at a time, and a failed one leaves the stale route serving and its error behind
    fn refresh(&self, cwd: &Path, choice: Option<&str>) -> Result<(), Error> {
        let Some(root) = self.root(cwd) else {
            return Ok(());
        };
        let guard = route::guard(self, &root, choice);
        parent(&guard)?;
        let lock = OpenOptions::new()
            .create(true)
            .truncate(false)
            .write(true)
            .open(&guard)
            .map_err(at(&guard))?;
        match lock.try_lock() {
            Err(TryLockError::WouldBlock) => Ok(()),
            Err(TryLockError::Error(error)) => Err(at(&guard)(error)),
            // The successor's layout is built before its route publishes, so no shell meets a route without one
            Ok(()) => {
                let watches = route::sources(&root, &self.env);
                let outcome = route::renew(self, &root, cwd, choice, false, |route| {
                    self.layout(&root, &route.attr)
                        .profile(
                            &root,
                            &route.drv,
                            &base(&self.env, self.layer.as_ref()),
                            false,
                        )
                        .map(drop)
                })
                .map(drop);
                match &outcome {
                    Ok(()) => removed(&guard),
                    Err(error) => write_atomic(
                        &guard,
                        &serde_json::to_vec(&Failure {
                            error: error.to_string(),
                            watches,
                        })?,
                    ),
                }?;
                outcome
            }
        }
    }

    fn mark(&self, cwd: &Path, path: Option<&Path>, verdict: Verdict) -> Result<(), Error> {
        let given = canonical(path.unwrap_or(cwd));
        self.root(&given)
            .ok_or(Error::NoFlake(given))
            .and_then(|root| self.trust.mark(&root, verdict))
    }

    fn status(&self, cwd: &Path) -> Result<(), Error> {
        let Some(root) = self.root(cwd) else {
            println!("flakenv: no flake at or above {}", cwd.display());
            return Ok(());
        };
        let trust = self.trust.of(&root);
        println!(
            "root: {}\ntrust: {}",
            root.display(),
            fmt::from_fn(|out| match trust {
                Some(verdict) => write!(out, "{verdict:?}"),
                None => out.write_str("Untrusted"),
            })
        );
        match trust {
            Some(Verdict::Allowed) => {
                let route = route::resolve(self, &root, cwd, None, false)?.route;
                let layout = self.layout(&root, &route.attr);
                println!(
                    "attr: {}\nlayout: {}\ngcroot_alive: {}",
                    route.attr,
                    layout.dir.display(),
                    layout.alive()
                );
                if let Some(Failure { error, .. }) = route::failure(self, &root, None) {
                    println!("refresh: {error}");
                }
                Ok(())
            }
            Some(Verdict::Denied) | None => Ok(()),
        }
    }
}

fn run() -> Result<(), Error> {
    let cli = Cli::parse();
    let cwd = std::env::current_dir().map_err(at(Path::new(".")))?;
    let runtime = Runtime::new()?;
    match cli.action {
        Action::Export { format } => runtime.export(&cwd, format),
        Action::Sync { leave, force } => runtime.sync(&cwd, leave, force),
        Action::Exec { dev_shell, command } => runtime.exec(&cwd, dev_shell.as_deref(), &command),
        Action::Hook { target } => target.run(&runtime),
        Action::Reload => runtime.reload(&cwd),
        Action::Refresh { dev_shell } => runtime.refresh(&cwd, dev_shell.as_deref()),
        Action::Prune => layout::prune(&runtime.cache),
        Action::Allow { path } => runtime.mark(&cwd, path.as_deref(), Verdict::Allowed),
        Action::Deny { path } => runtime.mark(&cwd, path.as_deref(), Verdict::Denied),
        Action::Status => runtime.status(&cwd),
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
