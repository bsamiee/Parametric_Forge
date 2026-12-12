// --- [COMPOSITION] -----------------------------------------------------------------------

mod cache;
mod hooks;
mod router;
mod trust;

// --- [IMPORTS] ---------------------------------------------------------------------------

use std::env;
use std::ffi::OsString;
use std::io::{self, Read};
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode, Stdio};

use clap::{Parser, Subcommand, ValueEnum};
use thiserror::Error;

use crate::cache::{Active, CacheError, Target, internal};
use crate::hooks::{
    ACTIVE_DIR, Changes, ClaudeInput, Env, GC_ROOT, Layer, NATIVE_ROOT, NATIVE_STATE, Patch, STATE,
    command_in,
};
use crate::router::{RootKind, Route, RouterError, discover_root};
use crate::trust::{
    StorageDirs, TrustError, TrustState, allow_root, canonical_or_self, deny_root, evaluate_trust,
    hash_flake_inputs, parse_trusted_prefixes,
};

// --- [ERRORS] ----------------------------------------------------------------------------

#[derive(Debug, Error)]
enum CliError {
    #[error(transparent)]
    Trust(#[from] TrustError),
    #[error(transparent)]
    Router(#[from] RouterError),
    #[error(transparent)]
    Cache(#[from] CacheError),
    #[error(transparent)]
    Json(#[from] serde_json::Error),
    #[error(transparent)]
    Io(#[from] io::Error),
    #[error("cannot execute {program}: {source}")]
    Exec {
        program: String,
        #[source]
        source: io::Error,
    },
    #[error("direnv export failed in {0}")]
    Direnv(PathBuf),
    #[error("{root} is blocked; run `flakenv allow` to trust it")]
    Blocked { root: PathBuf },
    #[error("no flake.nix + flake.lock found at or above {0}")]
    NoFlake(PathBuf),
    #[error("flake inputs changed during activation of {0}")]
    Changed(PathBuf),
}

// --- [MODELS] ----------------------------------------------------------------------------

#[derive(Debug, Parser)]
#[command(version, about = "Route locked Nix project environments by directory")]
struct Cli {
    #[command(subcommand)]
    command: Action,
}

#[derive(Debug, Clone, Copy, ValueEnum)]
enum Format {
    Zsh,
    Bash,
    Json,
}

#[derive(Debug, Subcommand)]
enum Action {
    /// Emit a shell or JSON set/unset patch for this process and directory.
    Export {
        #[arg(value_enum)]
        format: Format,
        /// Emit variables only, for an IPC consumer.
        #[arg(long)]
        clean: bool,
    },
    /// Apply or leave the directory environment in an existing shell.
    Sync {
        #[arg(long)]
        leave: bool,
        #[arg(long)]
        force: bool,
    },
    /// Apply the directory environment before launching a process.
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
    /// Open an explicit native nix develop session.
    Shell {
        flake_ref: Option<String>,
        #[arg(last = true)]
        command: Vec<OsString>,
    },
    /// Rebuild the current activation.
    Reload,
    /// Reclaim idle layouts whose Nix roots have expired.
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

#[derive(Debug)]
struct Runtime {
    dirs: StorageDirs,
    env: Env,
    home: Option<PathBuf>,
    layer: Option<Layer>,
    native_root: Option<PathBuf>,
    native_changes: Option<Changes>,
    trusted: Vec<PathBuf>,
    nix: String,
    bash: String,
    direnv: String,
    git: String,
    system: String,
    priority: Vec<String>,
    angrr: Option<String>,
}

// --- [OPERATIONS] ------------------------------------------------------------------------

impl Runtime {
    fn new() -> Result<Self, CliError> {
        let env: Env = env::vars_os()
            .filter_map(|(key, value)| Some((key.into_string().ok()?, value.into_string().ok()?)))
            .collect();
        let get = |key: &str| {
            env.get(key)
                .map(String::as_str)
                .filter(|value| !value.is_empty())
        };
        let program = |key, pinned, system| get(key).or(pinned).unwrap_or(system).to_owned();
        let system = || {
            format!(
                "{}-{}",
                env::consts::ARCH,
                if cfg!(target_os = "macos") {
                    "darwin"
                } else {
                    env::consts::OS
                }
            )
        };
        Ok(Self {
            dirs: StorageDirs::resolve(get("XDG_CACHE_HOME"), get("XDG_STATE_HOME"), get("HOME"))?,
            home: get("HOME").map(PathBuf::from),
            layer: get(STATE).and_then(|state| serde_json::from_str(state).ok()),
            native_root: get(NATIVE_ROOT).map(PathBuf::from),
            native_changes: get(NATIVE_STATE).and_then(|state| serde_json::from_str(state).ok()),
            trusted: parse_trusted_prefixes(get("FLAKENV_TRUSTED_PREFIXES")),
            nix: program("FLAKENV_NIX_BIN", option_env!("FLAKENV_NIX_BIN"), "nix"),
            bash: program("FLAKENV_BASH_BIN", option_env!("FLAKENV_BASH_BIN"), "bash"),
            direnv: program(
                "FLAKENV_DIRENV_BIN",
                option_env!("FLAKENV_DIRENV_BIN"),
                "direnv",
            ),
            git: program("FLAKENV_GIT_BIN", option_env!("FLAKENV_GIT_BIN"), "git"),
            system: get("FLAKENV_SYSTEM").map_or_else(system, str::to_owned),
            angrr: get("FLAKENV_ANGRR_BIN")
                .or(option_env!("FLAKENV_ANGRR_BIN"))
                .map(str::to_owned),
            priority: get("FLAKENV_PATH_PRIORITY")
                .into_iter()
                .flat_map(|path| path.split(':'))
                .map(str::to_owned)
                .collect(),
            env,
        })
    }

    fn root(&self, cwd: &Path) -> Option<RootKind> {
        discover_root(cwd, self.home.as_deref())
    }

    fn base(&self) -> Env {
        let mut env = self.env.clone();
        if self.native_root.is_some() {
            if let Some(changes) = &self.native_changes {
                changes.undo(&mut env);
            }
            for key in [NATIVE_ROOT, NATIVE_STATE, "NIX_GCROOT", "IN_NIX_SHELL"] {
                env.remove(key);
            }
        }
        if let Some(layer) = &self.layer {
            layer.undo(&mut env);
        }
        env.remove(STATE);
        env.remove(ACTIVE_DIR);
        env.remove(GC_ROOT);
        env
    }

    fn direnv(&self, cwd: &Path, env: &Env) -> Result<Patch, CliError> {
        let output = command_in(&self.direnv, cwd, env)
            .env_remove("BASH_ENV")
            .env_remove("ENV")
            .args(["export", "json"])
            .stdin(Stdio::null())
            .stderr(Stdio::inherit())
            .output()
            .map_err(|source| CliError::Exec {
                program: self.direnv.clone(),
                source,
            })?;
        if !output.status.success() {
            return Err(CliError::Direnv(cwd.to_path_buf()));
        }
        if output.stdout.iter().all(u8::is_ascii_whitespace) {
            return Ok(Patch::new());
        }
        Ok(serde_json::from_slice(&output.stdout)?)
    }

    fn leave_direnv(&self, base: &mut Env) -> Result<(), CliError> {
        if base.contains_key("DIRENV_DIFF") {
            let changes = self.direnv(Path::new("/"), base)?;
            hooks::apply(base, changes);
        }
        Ok(())
    }

    fn neutral(&self) -> Result<Env, CliError> {
        let mut base = self.base();
        self.leave_direnv(&mut base)?;
        Ok(base)
    }

    fn target<'a>(&'a self, root: &'a Path, route: &'a Route) -> Target<'a> {
        Target {
            dirs: &self.dirs,
            root,
            route,
            nix: &self.nix,
            bash: &self.bash,
            angrr: self.angrr.as_deref(),
            priority: &self.priority,
        }
    }

    fn activate(
        &self,
        root: &Path,
        cwd: &Path,
        choice: Option<&str>,
        base: &Env,
    ) -> Result<(Route, Active), CliError> {
        let hash = hash_flake_inputs(root)?;
        if evaluate_trust(&self.dirs, root, &hash, &self.trusted) != TrustState::Allowed {
            return Err(CliError::Blocked {
                root: root.to_path_buf(),
            });
        }
        let mut route = router::resolve(self, root, cwd, choice, base, false)?;
        let watches = std::mem::take(&mut route.inputs);
        let mut active = self.target(root, &route).compute(base, watches)?;
        if active
            .watches
            .iter_mut()
            .any(|watch| !watch.refresh(root, &self.git, base))
            || route.fingerprint.as_ref().is_some_and(|expected| {
                router::fingerprint(&self.nix, root, base).as_ref() != Some(expected)
            })
            || hash_flake_inputs(root)? != hash
            || evaluate_trust(&self.dirs, root, &hash, &self.trusted) != TrustState::Allowed
        {
            return Err(CliError::Changed(root.to_path_buf()));
        }
        Ok((route, active))
    }

    fn project(
        &self,
        cwd: &Path,
        choice: Option<&str>,
        launch: bool,
    ) -> Result<(Env, Vec<String>), CliError> {
        let root = self.root(cwd);
        if choice.is_none()
            && let Some(RootKind::Flake(root)) = &root
            && self.native_root.as_ref() == Some(root)
        {
            return Ok((self.env.clone(), Vec::new()));
        }
        let mut base = self.base();
        match root {
            Some(RootKind::Envrc(_)) if choice.is_none() => {
                let patch = self.direnv(cwd, &base)?;
                hooks::apply(&mut base, patch);
                Ok((base, Vec::new()))
            }
            Some(RootKind::Flake(root)) => {
                self.leave_direnv(&mut base)?;
                let (route, active) = self.activate(&root, cwd, choice, &base)?;
                let unsets = active.unsets.iter().cloned().collect();
                let env = if launch {
                    Self::track(cwd, root, route, active, &base)?
                } else {
                    active.variables
                };
                Ok((env, unsets))
            }
            None | Some(RootKind::Envrc(_)) if choice.is_some() => {
                Err(CliError::NoFlake(cwd.to_path_buf()))
            }
            None | Some(RootKind::Envrc(_)) => {
                self.leave_direnv(&mut base)?;
                Ok((base, Vec::new()))
            }
        }
    }

    fn patch(&self, env: &Env, unsets: Vec<String>, clean: bool) -> Patch {
        let mut patch = hooks::diff(&self.env, env);
        patch.extend(unsets.into_iter().map(|key| (key, None)));
        if clean {
            patch.retain(|key, value| {
                !internal(key)
                    || (value.is_none()
                        && matches!(
                            key.as_str(),
                            ACTIVE_DIR
                                | GC_ROOT
                                | STATE
                                | NATIVE_ROOT
                                | NATIVE_STATE
                                | "DIRENV_DIFF"
                                | "DIRENV_DIR"
                                | "DIRENV_WATCHES"
                        ))
            });
        }
        patch
    }

    fn track(
        cwd: &Path,
        root: PathBuf,
        route: Route,
        active: Active,
        base: &Env,
    ) -> Result<Env, CliError> {
        let mut vars = active.variables;
        let layer = Layer::new(
            cwd.to_path_buf(),
            root,
            route,
            active.watches,
            active.layout,
            base,
            &vars,
        );
        vars.insert(
            ACTIVE_DIR.to_owned(),
            format!("{}#{}", layer.root.display(), layer.attr),
        );
        vars.insert(
            GC_ROOT.to_owned(),
            layer
                .layout
                .join("gcroot")
                .canonicalize()?
                .to_string_lossy()
                .into_owned(),
        );
        vars.insert(STATE.to_owned(), serde_json::to_string(&layer)?);
        Ok(vars)
    }

    fn sync(&self, cwd: &Path, leave: bool, force: bool) -> Result<(), CliError> {
        let target = (!leave).then(|| self.root(cwd)).flatten();
        if let Some(RootKind::Flake(root)) = &target
            && self.native_root.as_ref() == Some(root)
        {
            return Ok(());
        }
        let mut clean = self.base();
        if let Some(RootKind::Flake(root)) = &target
            && !force
            && let Some(layer) = &self.layer
            && layer.root == *root
            && layer.covers(cwd)
            && layer.owns_path_in(&self.env)
            && let Ok(_lease) = cache::lease(&self.dirs)
            && layer.source_is_current(self, &clean)
            && hash_flake_inputs(root).is_ok_and(|hash| {
                evaluate_trust(&self.dirs, root, &hash, &self.trusted) == TrustState::Allowed
            })
        {
            cache::touch(self.angrr.as_deref(), &layer.layout);
            return Ok(());
        }
        let result = match target {
            Some(RootKind::Envrc(_)) => self
                .direnv(cwd, &clean)
                .map(|patch| hooks::apply(&mut clean, patch)),
            Some(RootKind::Flake(root)) => self.leave_direnv(&mut clean).and_then(|()| match self
                .activate(&root, cwd, None, &clean)
            {
                Ok((route, active)) => {
                    clean = Self::track(cwd, root, route, active, &clean)?;
                    Ok(())
                }
                Err(CliError::Blocked { .. }) => Ok(()),
                Err(err) => Err(err),
            }),
            None => self.leave_direnv(&mut clean),
        };
        print!(
            "{}",
            hooks::render_shell(&self.patch(&clean, Vec::new(), false))
        );
        result
    }

    fn claude(&self, cwd: &Path) -> Result<(), CliError> {
        let mut input = String::new();
        io::stdin().read_to_string(&mut input)?;
        let input: ClaudeInput = if input.trim().is_empty() {
            ClaudeInput::default()
        } else {
            serde_json::from_str(&input)?
        };
        let cwd = canonical_or_self(
            input
                .new_cwd
                .as_deref()
                .or(input.cwd.as_deref())
                .unwrap_or(cwd),
        );
        let event = input.hook_event_name.as_deref().unwrap_or("SessionStart");
        let mut watches = Vec::new();
        if let Some(RootKind::Flake(root)) = self.root(&cwd)
            && evaluate_trust(&self.dirs, &root, &hash_flake_inputs(&root)?, &self.trusted)
                == TrustState::Allowed
        {
            let base = self.neutral()?;
            watches = router::resolve(self, &root, &cwd, None, &base, false)?
                .inputs
                .into_iter()
                .map(|watch| watch.path)
                .filter(|path| {
                    path.strip_prefix(&root)
                        .is_ok_and(|relative| !relative.starts_with(".git"))
                })
                .collect();
            watches.sort();
            watches.dedup();
        }
        if matches!(event, "SessionStart" | "CwdChanged")
            && let Some(path) = self.env.get("CLAUDE_ENV_FILE")
        {
            hooks::append_claude(Path::new(path), &env::current_exe()?)?;
        }
        println!(
            "{}",
            serde_json::json!({ "hookSpecificOutput": {"hookEventName": event, "watchPaths": watches} })
        );
        Ok(())
    }

    fn exec(&self, cmd: &mut Command, next: &Env) -> CliError {
        for (key, value) in hooks::diff(&self.env, next) {
            match value {
                Some(value) => {
                    cmd.env(key, value);
                }
                None => {
                    cmd.env_remove(key);
                }
            }
        }
        CliError::Exec {
            program: cmd.get_program().to_string_lossy().into_owned(),
            source: cmd.exec(),
        }
    }

    fn shell(
        &self,
        cwd: &Path,
        flake_ref: Option<String>,
        command: &[OsString],
    ) -> Result<(), CliError> {
        let base = self.neutral()?;
        let mut nix = Command::new(&self.nix);
        let flake_ref = match flake_ref {
            Some(target) => {
                let (location, suffix) =
                    target.split_at(target.find(['?', '#']).unwrap_or(target.len()));
                let (scheme, path) = location
                    .strip_prefix("path:")
                    .map_or(("", location), |path| ("path:", path));
                let dir = Path::new(path);
                if dir.is_absolute() || dir.starts_with(".") || dir.starts_with("..") {
                    let root = dir.canonicalize()?;
                    nix.current_dir(&root).env("PWD", &root);
                    format!("{scheme}.{suffix}")
                } else {
                    target
                }
            }
            None => match self.root(cwd) {
                Some(RootKind::Flake(root)) => {
                    let route = router::resolve(self, &root, cwd, None, &base, false)?;
                    format!("{}#{}", root.display(), route.attr)
                }
                None | Some(RootKind::Envrc(_)) => ".".to_owned(),
            },
        };
        nix.args(["develop", "--no-write-lock-file", &flake_ref]);
        if !command.is_empty() {
            nix.arg("--command").args(command);
        }
        Err(self.exec(&mut nix, &base))
    }

    fn trust(&self, cwd: &Path, path: Option<&Path>, allow: bool) -> Result<(), CliError> {
        let given = canonical_or_self(path.unwrap_or(cwd));
        let search = if given.is_file() {
            given.parent().unwrap_or(&given)
        } else {
            &given
        };
        match self.root(search) {
            Some(RootKind::Flake(root)) if allow => {
                Ok(allow_root(&self.dirs, &root, &hash_flake_inputs(&root)?)?)
            }
            Some(RootKind::Flake(root)) => Ok(deny_root(&self.dirs, &root)?),
            Some(RootKind::Envrc(root)) => Err(self.exec(
                Command::new(&self.direnv)
                    .arg(if allow { "allow" } else { "deny" })
                    .arg(root),
                &self.env,
            )),
            None => Err(CliError::NoFlake(search.to_path_buf())),
        }
    }

    fn inspect(&self, cwd: &Path, reload: bool) -> Result<(), CliError> {
        match self.root(cwd) {
            Some(RootKind::Flake(root)) => {
                let state =
                    evaluate_trust(&self.dirs, &root, &hash_flake_inputs(&root)?, &self.trusted);
                if state != TrustState::Allowed {
                    if reload {
                        return Err(CliError::Blocked { root });
                    }
                    println!("root: {}\ntrust: {state:?}", root.display());
                    return Ok(());
                }
                let base = self.neutral()?;
                let route = router::resolve(self, &root, cwd, None, &base, reload)?;
                let target = self.target(&root, &route);
                if reload {
                    target.invalidate()?;
                } else {
                    let layout = target.layout();
                    println!(
                        "root: {}\nattr: {}\ntrust: {state:?}\nlayout: {}\ngcroot_alive: {}",
                        root.display(),
                        route.attr,
                        layout.display(),
                        layout.join("gcroot").exists()
                    );
                }
                Ok(())
            }
            Some(RootKind::Envrc(_)) => Err(self.exec(
                Command::new(&self.direnv).arg(if reload { "reload" } else { "status" }),
                &self.env,
            )),
            None if reload => Err(CliError::NoFlake(cwd.to_path_buf())),
            None => {
                println!("flakenv: no active flake (cwd: {})", cwd.display());
                Ok(())
            }
        }
    }
}

fn run() -> Result<(), CliError> {
    let cli = Cli::parse();
    let cwd = canonical_or_self(&env::current_dir()?);
    let runtime = Runtime::new()?;
    match cli.command {
        Action::Export { format, clean } => {
            let (env, unsets) = runtime.project(&cwd, None, false)?;
            let patch = runtime.patch(&env, unsets, clean || matches!(format, Format::Json));
            match format {
                Format::Bash | Format::Zsh => print!("{}", hooks::render_shell(&patch)),
                Format::Json => println!("{}", serde_json::to_string(&patch)?),
            }
            Ok(())
        }
        Action::Sync { leave, force } => runtime.sync(&cwd, leave, force),
        Action::Exec { dev_shell, command } => {
            let [program, args @ ..] = command.as_slice() else {
                return Ok(());
            };
            let (env, _) = runtime.project(&cwd, dev_shell.as_deref(), true)?;
            Err(runtime.exec(Command::new(program).args(args), &env))
        }
        Action::Hook {
            target: HookTarget::Claude,
        } => runtime.claude(&cwd),
        Action::Shell { flake_ref, command } => runtime.shell(&cwd, flake_ref, &command),
        Action::Reload => runtime.inspect(&cwd, true),
        Action::Prune => cache::prune(&runtime.dirs).map_err(Into::into),
        Action::Status => runtime.inspect(&cwd, false),
        Action::Allow { path } => runtime.trust(&cwd, path.as_deref(), true),
        Action::Deny { path } => runtime.trust(&cwd, path.as_deref(), false),
    }
}

fn main() -> ExitCode {
    match run() {
        Ok(()) => ExitCode::SUCCESS,
        Err(err) => {
            eprintln!("flakenv: {err}");
            ExitCode::FAILURE
        }
    }
}
