// --- [COMPOSITION] ---------------------------------------------------------------------

mod layout;
mod route;

// --- [IMPORTS] -------------------------------------------------------------------------

use std::collections::{BTreeMap, BTreeSet};
use std::env;
use std::ffi::OsString;
use std::fmt::Write as _;
use std::fs::{self, OpenOptions};
use std::io::{self, Write as _};
use std::os::fd::AsRawFd;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::OpenOptionsExt;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode};

use clap::{Parser, Subcommand, ValueEnum};
use rustix::io::{FdFlags, fcntl_setfd};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use thiserror::Error;

use crate::layout::{Layout, Profile};
use crate::route::{Scope, Watch};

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

const STATE: &str = "_FLAKENV_STATE";
const ACTIVE: &str = "_FLAKENV_ACTIVE_DIR";
const GC_ROOT: &str = "_FLAKENV_GCROOT";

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
        program: String,
        #[source]
        source: io::Error,
    },
    #[error("{program} failed: {stderr}")]
    Command { program: String, stderr: String },
    #[error(transparent)]
    Json(#[from] serde_json::Error),
    #[error("shell hook of {0} exited before exporting its environment")]
    Hook(PathBuf),
    #[error("{0} is blocked; run `flakenv allow` to trust it")]
    Blocked(PathBuf),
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

#[derive(Debug, Clone, Copy, ValueEnum)]
enum Format {
    Bash,
    Zsh,
    Json,
}

#[derive(Debug, Subcommand)]
enum Action {
    /// Print the set/unset patch for this directory as shell code or plain JSON.
    Export {
        #[arg(value_enum)]
        format: Format,
    },
    /// Apply or leave the directory environment in an existing shell.
    Sync {
        #[arg(long)]
        leave: bool,
        #[arg(long)]
        force: bool,
    },
    /// Run a command in the directory environment.
    Exec {
        #[arg(long)]
        dev_shell: Option<String>,
        #[arg(last = true, required = true)]
        command: Vec<OsString>,
    },
    /// Run an agent lifecycle hook.
    Hook {
        #[command(subcommand)]
        target: HookTarget,
    },
    /// Evaluate the route again and rebuild its environment.
    Reload,
    /// Remove idle layouts whose Nix roots have expired.
    Prune,
    /// Trust the locked flake at or above a path.
    Allow { path: Option<PathBuf> },
    /// Block the locked flake at or above a path.
    Deny { path: Option<PathBuf> },
    /// Show the selected environment, trust state and profile.
    Status,
}

#[derive(Debug, Subcommand)]
enum HookTarget {
    Claude,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Trust {
    Allowed,
    Denied,
    Untrusted,
}

// Values a shell held before activation, restored when it leaves
#[derive(Debug, Serialize, Deserialize)]
struct Layer {
    root: PathBuf,
    cwd: PathBuf,
    attr: String,
    drv: PathBuf,
    scope: Option<Scope>,
    script: Watch,
    changes: BTreeMap<String, Change>,
}

#[derive(Debug, Serialize, Deserialize)]
struct Change {
    before: Option<String>,
    after: Option<String>,
}

#[derive(Debug, Default, Deserialize)]
struct ClaudeInput {
    hook_event_name: Option<String>,
    cwd: Option<PathBuf>,
    new_cwd: Option<PathBuf>,
}

#[derive(Debug)]
pub(crate) struct Runtime {
    pub(crate) env: BTreeMap<String, String>,
    pub(crate) cache: PathBuf,
    pub(crate) system: String,
    state: PathBuf,
    home: Option<PathBuf>,
    trusted: Vec<PathBuf>,
    layer: Option<Layer>,
}

// --- [OPERATIONS] ----------------------------------------------------------------------

pub(crate) fn at(path: &Path) -> impl FnOnce(io::Error) -> Error + '_ {
    move |source| Error::Io {
        path: path.to_path_buf(),
        source,
    }
}

pub(crate) fn digest(parts: &[&[u8]]) -> String {
    parts
        .iter()
        .fold(Sha256::new(), Digest::chain_update)
        .finalize()
        .iter()
        .fold(String::new(), |mut hex, byte| {
            _ = write!(hex, "{byte:02x}");
            hex
        })
}

pub(crate) fn canonical(path: &Path) -> PathBuf {
    fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf())
}

fn parent(path: &Path) -> Result<&Path, Error> {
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
    let program = command.get_program().to_string_lossy().into_owned();
    match command.output() {
        Ok(output) if output.status.success() => Ok(output.stdout),
        Ok(output) => Err(Error::Command {
            program,
            stderr: String::from_utf8_lossy(&output.stderr).trim().to_owned(),
        }),
        Err(source) => Err(Error::Spawn { program, source }),
    }
}

fn quote(raw: &str) -> String {
    format!("'{}'", raw.replace('\'', "'\\''"))
}

pub(crate) fn identifier(key: &str) -> bool {
    key.chars().enumerate().all(|(index, ch)| {
        ch == '_' || ch.is_ascii_alphabetic() || (index > 0 && ch.is_ascii_digit())
    }) && !key.is_empty()
}

pub(crate) fn internal(key: &str) -> bool {
    ["_FLAKENV_", "_DF_", "BASH_FUNC_"]
        .iter()
        .any(|prefix| key.starts_with(prefix))
}

fn diff(
    before: &BTreeMap<String, String>,
    after: &BTreeMap<String, String>,
) -> BTreeMap<String, Option<String>> {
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

fn render(patch: &BTreeMap<String, Option<String>>) -> String {
    let script = patch.iter().filter(|(key, _)| identifier(key)).fold(
        String::new(),
        |mut script, (key, value)| {
            _ = match value {
                Some(value) => writeln!(script, "export {key}={};", quote(value)),
                None => writeln!(script, "unset {key};"),
            };
            script
        },
    );
    // Hold the replacement before changing PATH or closing the previous shell's descriptor
    let release = "if [[ -n ${_flakenv_fd-} ]]; then exec {_flakenv_fd}<&-; unset _flakenv_fd; fi";
    match patch.get(GC_ROOT) {
        Some(Some(root)) => format!(
            "if typeset -f _flakenv_open >/dev/null; then _flakenv_open {path}; else exec {{_flakenv_next}}<{path}; fi && {{\n{release}\n_flakenv_fd=$_flakenv_next\nunset _flakenv_next\n{script}}}\n",
            path = quote(root)
        ),
        Some(None) => format!("{release}\n{script}"),
        None => script,
    }
}

impl Change {
    fn added(&self) -> impl Iterator<Item = &str> {
        let before = self.before.as_deref().unwrap_or_default();
        self.after
            .iter()
            .flat_map(|path| path.split(':'))
            .filter(move |part| !before.split(':').any(|path| path == *part))
    }
}

impl Layer {
    fn covers(&self, cwd: &Path) -> bool {
        self.scope.as_ref().map_or(self.cwd == cwd, |scope| {
            cwd.strip_prefix(&self.root)
                .is_ok_and(|relative| scope.contains(relative))
        })
    }

    // Shells that reset PATH since activation lost the tools this layer added
    fn owns_path(&self, env: &BTreeMap<String, String>) -> bool {
        let current = env.get("PATH").map_or("", String::as_str);
        self.changes.get("PATH").is_none_or(|change| {
            change
                .added()
                .all(|part| current.split(':').any(|path| path == part))
        })
    }

    fn undo(&self, env: &mut BTreeMap<String, String>) {
        for (key, change) in &self.changes {
            let restored = match env.get(key) {
                current if current == change.after.as_ref() => change.before.clone(),
                Some(current) if key == "PATH" => {
                    let added = change.added().collect::<BTreeSet<_>>();
                    Some(
                        current
                            .split(':')
                            .filter(|path| !added.contains(path))
                            .collect::<Vec<_>>()
                            .join(":"),
                    )
                    .filter(|path| !path.is_empty())
                }
                Some(_) | None => continue,
            };
            match restored {
                Some(value) => env.insert(key.clone(), value),
                None => env.remove(key),
            };
        }
    }
}

impl Runtime {
    fn new() -> Result<Self, Error> {
        let env: BTreeMap<String, String> = env::vars_os()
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
            state: xdg("XDG_STATE_HOME", ".local/state")?,
            system: format!(
                "{}-{}",
                env::consts::ARCH,
                if cfg!(target_os = "macos") {
                    "darwin"
                } else {
                    env::consts::OS
                }
            ),
            trusted: env
                .get("FLAKENV_TRUSTED_PREFIXES")
                .into_iter()
                .flat_map(|prefixes| prefixes.split(':'))
                .filter(|prefix| !prefix.is_empty())
                .map(|prefix| canonical(Path::new(prefix)))
                .collect(),
            layer: env
                .get(STATE)
                .and_then(|state| serde_json::from_str(state).ok()),
            home: home.as_deref().map(canonical),
            env,
        })
    }

    fn root(&self, cwd: &Path) -> Option<PathBuf> {
        cwd.ancestors()
            .take_while(|dir| *dir != Path::new("/") && Some(*dir) != self.home.as_deref())
            .find(|dir| dir.join("flake.nix").is_file() && dir.join("flake.lock").is_file())
            .map(Path::to_path_buf)
    }

    fn marker(&self, root: &Path, trust: Trust) -> PathBuf {
        self.state
            .join("allow")
            .join(digest(&[root.as_os_str().as_bytes()]))
            .with_extension(if trust == Trust::Denied {
                "deny"
            } else {
                "allow"
            })
    }

    fn inputs(root: &Path) -> Option<String> {
        let read = |name| fs::read(root.join(name)).ok();
        Some(digest(&[&read("flake.nix")?, b"\0", &read("flake.lock")?]))
    }

    fn trust(&self, root: &Path) -> Trust {
        let allowed = || {
            fs::read_to_string(self.marker(root, Trust::Allowed))
                .ok()
                .and_then(|text| text.lines().next().map(str::to_owned))
                .is_some_and(|hash| Some(hash) == Self::inputs(root))
        };
        if self.marker(root, Trust::Denied).is_file() {
            Trust::Denied
        } else if self.trusted.iter().any(|prefix| root.starts_with(prefix)) || allowed() {
            Trust::Allowed
        } else {
            Trust::Untrusted
        }
    }

    fn admit(&self, root: &Path) -> Result<(), Error> {
        (self.trust(root) == Trust::Allowed)
            .then_some(())
            .ok_or_else(|| Error::Blocked(root.to_path_buf()))
    }

    fn base(&self) -> BTreeMap<String, String> {
        let mut env = self.env.clone();
        if let Some(layer) = &self.layer {
            layer.undo(&mut env);
        }
        for key in [STATE, ACTIVE, GC_ROOT] {
            env.remove(key);
        }
        env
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
    ) -> Result<(BTreeMap<String, String>, Profile), Error> {
        self.admit(root)?;
        let route = route::resolve(self, root, cwd, choice, false)?;
        let layout = self.layout(root, &route.attr);
        let (mut env, profile) = layout.activate(root, &route.drv, base)?;
        layout.touch();
        if tracked {
            let layer = Layer {
                changes: diff(base, &env)
                    .into_iter()
                    .map(|(key, after)| {
                        let before = base.get(&key).cloned();
                        (key, Change { before, after })
                    })
                    .collect(),
                root: root.to_path_buf(),
                cwd: cwd.to_path_buf(),
                script: Watch::new(layout.script()),
                attr: route.attr,
                drv: route.drv,
                scope: route.scope,
            };
            env.insert(
                ACTIVE.to_owned(),
                format!("{}#{}", root.display(), layer.attr),
            );
            env.insert(STATE.to_owned(), serde_json::to_string(&layer)?);
            env.insert(GC_ROOT.to_owned(), profile.path.display().to_string());
        }
        Ok((env, profile))
    }

    // Explicit `nix develop` sessions keep their own environment
    fn project(
        &self,
        cwd: &Path,
        choice: Option<&str>,
        tracked: bool,
    ) -> Result<(BTreeMap<String, String>, Option<Profile>), Error> {
        match (self.root(cwd), choice) {
            (_, None) if self.env.contains_key("IN_NIX_SHELL") => Ok((self.env.clone(), None)),
            (Some(root), _) => self
                .activate(&root, cwd, choice, &self.base(), tracked)
                .map(|(env, profile)| (env, Some(profile))),
            (None, Some(_)) => Err(Error::NoFlake(cwd.to_path_buf())),
            (None, None) => Ok((self.base(), None)),
        }
    }

    fn current(&self, layer: &Layer, cwd: &Path) -> bool {
        let choice = layer.scope.is_none().then_some(layer.attr.as_str());
        self.trust(&layer.root) == Trust::Allowed
            && layer.script.current()
            && route::resolve(self, &layer.root, cwd, choice, false)
                .is_ok_and(|route| route.attr == layer.attr && route.drv == layer.drv)
    }

    fn sync(&self, cwd: &Path, leave: bool, force: bool) -> Result<(), Error> {
        let root = (!leave).then(|| self.root(cwd)).flatten();
        let resident = self.layer.as_ref().filter(|layer| {
            root.as_ref() == Some(&layer.root) && layer.covers(cwd) && layer.owns_path(&self.env)
        });
        if !force && let Some(layer) = resident.filter(|layer| self.current(layer, cwd)) {
            self.layout(&layer.root, &layer.attr).touch();
            return Ok(());
        }
        let base = self.base();
        let next = root.map(|root| self.activate(&root, cwd, None, &base, true));
        let (env, result) = match next {
            Some(Ok((env, _))) => (env, Ok(())),
            None | Some(Err(Error::Blocked(_))) => (base, Ok(())),
            // Failed refreshes keep the tools of the route the shell already holds
            Some(Err(error)) if resident.is_some() => return Err(error),
            Some(Err(error)) => (base, Err(error)),
        };
        print!("{}", render(&diff(&self.env, &env)));
        result
    }

    fn export(&self, cwd: &Path, format: Format) -> Result<(), Error> {
        let tracked = !matches!(format, Format::Json);
        let (env, _) = self.project(cwd, None, tracked)?;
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
        let [program, args @ ..] = command else {
            return Ok(());
        };
        let (env, profile) = self.project(cwd, choice, true)?;
        let mut child = Command::new(program);
        child.args(args).env_clear().envs(&env);
        // Exec replaces the launcher, so the child inherits the open profile as its runtime root
        if let Some(Profile { file, .. }) = &profile {
            fcntl_setfd(file, FdFlags::empty())
                .map_err(|errno| at(Path::new("/dev/fd"))(errno.into()))?;
            child.env("_flakenv_fd", file.as_raw_fd().to_string());
        }
        Err(Error::Spawn {
            program: program.to_string_lossy().into_owned(),
            source: child.exec(),
        })
    }

    fn claude(&self, cwd: &Path) -> Result<(), Error> {
        let text = io::read_to_string(io::stdin()).map_err(at(Path::new("/dev/stdin")))?;
        let input: ClaudeInput = if text.trim().is_empty() {
            ClaudeInput::default()
        } else {
            serde_json::from_str(&text)?
        };
        let cwd = canonical(input.new_cwd.or(input.cwd).as_deref().unwrap_or(cwd));
        let event = input
            .hook_event_name
            .unwrap_or_else(|| "SessionStart".to_owned());
        let watches = match self.root(&cwd) {
            Some(root) if self.trust(&root) == Trust::Allowed => {
                route::resolve(self, &root, &cwd, None, false)?
                    .watches
                    .into_iter()
                    .map(|watch| watch.path)
                    .filter(|path| {
                        path.strip_prefix(&root)
                            .is_ok_and(|relative| !relative.starts_with(".git"))
                    })
                    .collect::<BTreeSet<_>>()
            }
            Some(_) | None => BTreeSet::new(),
        };
        if matches!(event.as_str(), "SessionStart" | "CwdChanged")
            && let Some(file) = self.env.get("CLAUDE_ENV_FILE").map(Path::new)
        {
            let executable = env::current_exe().map_err(at(Path::new("/proc/self/exe")))?;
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
                .map_err(at(file))?;
        }
        println!(
            "{}",
            serde_json::json!({ "hookSpecificOutput": { "hookEventName": event, "watchPaths": watches } })
        );
        Ok(())
    }

    fn reload(&self, cwd: &Path) -> Result<(), Error> {
        let root = self
            .root(cwd)
            .ok_or_else(|| Error::NoFlake(cwd.to_path_buf()))?;
        self.admit(&root)?;
        let script = self
            .layout(&root, &route::resolve(self, &root, cwd, None, true)?.attr)
            .script();
        match fs::remove_file(&script) {
            Err(error) if error.kind() != io::ErrorKind::NotFound => Err(at(&script)(error)),
            Ok(()) | Err(_) => Ok(()),
        }
    }

    fn mark(&self, cwd: &Path, path: Option<&Path>, trust: Trust) -> Result<(), Error> {
        let given = canonical(path.unwrap_or(cwd));
        let search = if given.is_file() {
            given.parent().unwrap_or(&given)
        } else {
            &given
        };
        let root = self
            .root(search)
            .ok_or_else(|| Error::NoFlake(search.to_path_buf()))?;
        let [keep, other] = [
            trust,
            if trust == Trust::Denied {
                Trust::Allowed
            } else {
                Trust::Denied
            },
        ]
        .map(|trust| self.marker(&root, trust));
        let hash = Self::inputs(&root).unwrap_or_default();
        write_atomic(&keep, format!("{hash}\n{}\n", root.display()).as_bytes())?;
        match fs::remove_file(&other) {
            Err(error) if error.kind() != io::ErrorKind::NotFound => Err(at(&other)(error)),
            Ok(()) | Err(_) => Ok(()),
        }
    }

    fn status(&self, cwd: &Path) -> Result<(), Error> {
        let Some(root) = self.root(cwd) else {
            println!("flakenv: no flake at or above {}", cwd.display());
            return Ok(());
        };
        let trust = self.trust(&root);
        println!("root: {}\ntrust: {trust:?}", root.display());
        if trust == Trust::Allowed {
            let route = route::resolve(self, &root, cwd, None, false)?;
            let layout = self.layout(&root, &route.attr);
            println!(
                "attr: {}\nlayout: {}\ngcroot_alive: {}",
                route.attr,
                layout.dir.display(),
                layout.alive()
            );
        }
        Ok(())
    }
}

fn run() -> Result<(), Error> {
    let cli = Cli::parse();
    let cwd = env::current_dir().map_err(at(Path::new(".")))?;
    let runtime = Runtime::new()?;
    match cli.action {
        Action::Export { format } => runtime.export(&cwd, format),
        Action::Sync { leave, force } => runtime.sync(&cwd, leave, force),
        Action::Exec { dev_shell, command } => runtime.exec(&cwd, dev_shell.as_deref(), &command),
        Action::Hook {
            target: HookTarget::Claude,
        } => runtime.claude(&cwd),
        Action::Reload => runtime.reload(&cwd),
        Action::Prune => layout::prune(&runtime.cache),
        Action::Allow { path } => runtime.mark(&cwd, path.as_deref(), Trust::Allowed),
        Action::Deny { path } => runtime.mark(&cwd, path.as_deref(), Trust::Denied),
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
