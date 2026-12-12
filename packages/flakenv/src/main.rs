// --- [COMPOSITION] -----------------------------------------------------------------------

mod cache;
mod hooks;
mod router;
mod trust;

// --- [IMPORTS] ---------------------------------------------------------------------------

use std::collections::BTreeMap;
use std::env;
use std::io::{self, Read};
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode};

use clap::{Parser, Subcommand, ValueEnum};
use thiserror::Error;

use crate::cache::{
    BuildConfig, CacheError, EnvDiff, compute_env, gcroot_alive, invalidate_layout, layout_dir_for,
};
use crate::hooks::{
    ExportFormat, HookError, parse_claude_input, render_claude_output, render_json_export,
    render_shell_exports,
};
use crate::router::{
    RootKind, RouteIndex, RouterError, discover_root, load_route_index, purge_fast_cache_for_root,
    resolve_attr, write_fast_routes,
};
use crate::trust::{
    StorageDirs, TrustError, TrustState, allow_root, deny_root, evaluate_trust, hash_flake_inputs,
    parse_trusted_prefixes,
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
    Hook(#[from] HookError),
    #[error("unable to determine current working directory: {0}")]
    CurrentDir(#[source] io::Error),
    #[error("failed to exec {program}: {source}")]
    Exec {
        program: String,
        #[source]
        source: io::Error,
    },
    #[error("{root} is blocked; run `flakenv allow` to trust it")]
    Blocked { root: PathBuf },
    #[error("no flake.nix + flake.lock found at or above {cwd}")]
    NoFlake { cwd: PathBuf },
}

// --- [MODELS] ----------------------------------------------------------------------------

#[derive(Debug, Parser)]
#[command(
    name = "flakenv",
    version,
    about = "Zero-.envrc Nix project environment router and cache engine"
)]
struct Cli {
    #[command(subcommand)]
    command: SubCmd,
}

#[derive(Debug, Clone, Copy, ValueEnum)]
enum ShellArg {
    Zsh,
    Bash,
    Json,
}

impl From<ShellArg> for ExportFormat {
    fn from(value: ShellArg) -> Self {
        match value {
            ShellArg::Zsh => Self::Zsh,
            ShellArg::Bash => Self::Bash,
            ShellArg::Json => Self::Json,
        }
    }
}

#[derive(Debug, Subcommand)]
enum SubCmd {
    /// Emit environment exports for zsh, bash, or json (VS Code / DAP adapters)
    Export {
        #[arg(value_enum)]
        shell: ShellArg,
        /// Strip inherited flakenv/direnv state before diffing
        #[arg(long)]
        clean: bool,
    },
    /// Run agent lifecycle hook
    Hook {
        #[command(subcommand)]
        target: HookTarget,
    },
    /// Explicitly enter a devShell via nix develop (never runs automatically on cd)
    Shell {
        /// Flake installable reference (defaults to resolved route or .#default)
        flake_ref: Option<String>,
        /// Command to execute inside the shell
        #[arg(last = true)]
        command: Vec<String>,
    },
    /// Invalidate cached layout and fast cache for the current flake route
    Reload,
    /// Trust the flake at or above path (defaults to current directory)
    Allow { path: Option<PathBuf> },
    /// Block the flake at or above path (overrides trusted prefixes)
    Deny { path: Option<PathBuf> },
    /// Show resolved flake root, route, trust state, and cache paths
    Status,
}

#[derive(Debug, Subcommand)]
enum HookTarget {
    /// Claude Code `SessionStart` / `CwdChanged` / `FileChanged` hook
    Claude,
}

#[derive(Debug)]
struct RuntimeEnv {
    dirs: StorageDirs,
    home: Option<PathBuf>,
    trusted_prefixes: Vec<PathBuf>,
    nix_bin: String,
    bash_bin: String,
    direnv_bin: String,
    angrr_bin: Option<String>,
    claude_env_file: Option<PathBuf>,
    vars: BTreeMap<String, String>,
}

impl RuntimeEnv {
    fn from_process() -> Result<Self, CliError> {
        let vars: BTreeMap<String, String> = env::vars().collect();
        let non_empty = |k: &str| vars.get(k).map(String::as_str).filter(|v| !v.is_empty());
        let bin_or = |k: &str, default: &str| non_empty(k).unwrap_or(default).to_owned();
        let dirs = StorageDirs::resolve(
            non_empty("XDG_CACHE_HOME"),
            non_empty("XDG_STATE_HOME"),
            non_empty("HOME"),
        )?;
        Ok(Self {
            dirs,
            home: non_empty("HOME").map(PathBuf::from),
            trusted_prefixes: parse_trusted_prefixes(non_empty("FLAKENV_TRUSTED_PREFIXES")),
            nix_bin: bin_or("FLAKENV_NIX_BIN", "nix"),
            bash_bin: bin_or("FLAKENV_BASH_BIN", "bash"),
            direnv_bin: bin_or("FLAKENV_DIRENV_BIN", "direnv"),
            angrr_bin: non_empty("FLAKENV_ANGRR_BIN").map(str::to_owned),
            claude_env_file: non_empty("CLAUDE_ENV_FILE").map(PathBuf::from),
            vars,
        })
    }

    fn cleaned_vars(&self, clean: bool) -> BTreeMap<String, String> {
        if !clean {
            return self.vars.clone();
        }
        self.vars
            .iter()
            .filter(|(k, _)| {
                !k.starts_with("_FLAKENV_") && !k.starts_with("_DF_") && !k.starts_with("DIRENV_")
            })
            .map(|(k, v)| (k.clone(), v.clone()))
            .collect()
    }
}

// --- [OPERATIONS] ------------------------------------------------------------------------

fn exec_direnv(rt: &RuntimeEnv, args: &[&str]) -> CliError {
    let err = Command::new(&rt.direnv_bin).args(args).exec();
    CliError::Exec {
        program: rt.direnv_bin.clone(),
        source: err,
    }
}

fn resolve_route(
    rt: &RuntimeEnv,
    root: &Path,
    cwd: &Path,
    force_reload: bool,
) -> Result<(String, RouteIndex, String), CliError> {
    let base_hash = hash_flake_inputs(root)?;
    let idx = load_route_index(&rt.dirs, &rt.nix_bin, root, &base_hash, force_reload)?;
    let attr = resolve_attr(root, cwd, &idx);
    Ok((base_hash, idx, attr))
}

fn compute_trusted_env(
    rt: &RuntimeEnv,
    root: &Path,
    cwd: &Path,
    before: &BTreeMap<String, String>,
) -> Result<EnvDiff, CliError> {
    let base_hash = hash_flake_inputs(root)?;
    if evaluate_trust(&rt.dirs, root, &base_hash, &rt.trusted_prefixes) != TrustState::Allowed {
        return Err(CliError::Blocked {
            root: root.to_path_buf(),
        });
    }
    let route_index = load_route_index(&rt.dirs, &rt.nix_bin, root, &base_hash, false)?;
    let _ = write_fast_routes(&rt.dirs, root, &route_index)?;
    let attr = resolve_attr(root, cwd, &route_index);
    let cfg = BuildConfig {
        dirs: &rt.dirs,
        nix_bin: &rt.nix_bin,
        bash_bin: &rt.bash_bin,
        angrr_bin: rt.angrr_bin.as_deref(),
        root,
        attr: &attr,
        base_hash: &base_hash,
        route_watches: &route_index.route_watches,
        force_reload: false,
    };
    Ok(compute_env(&cfg, before)?)
}

fn handle_export(rt: &RuntimeEnv, format: ExportFormat, clean: bool) -> Result<ExitCode, CliError> {
    let cwd = env::current_dir().map_err(CliError::CurrentDir)?;
    let before = rt.cleaned_vars(clean);

    match discover_root(&cwd, rt.home.as_deref()) {
        None => {
            if format == ExportFormat::Json
                && let Some(json) = render_json_export(clean, None, None, &before)?
            {
                println!("{json}");
            }
            Ok(ExitCode::SUCCESS)
        }
        Some(RootKind::Envrc(_)) => Err(exec_direnv(rt, &["export", format.as_str()])),
        Some(RootKind::Flake(root)) => {
            let diff = compute_trusted_env(rt, &root, &cwd, &before)?;
            match format {
                ExportFormat::Zsh | ExportFormat::Bash => {
                    let rendered = render_shell_exports(&diff, &before);
                    if !rendered.is_empty() {
                        print!("{rendered}");
                    }
                }
                ExportFormat::Json => {
                    if let Some(json) =
                        render_json_export(clean, Some(&root), Some(&diff), &before)?
                    {
                        println!("{json}");
                    }
                }
            }
            Ok(if diff.did_fallback {
                ExitCode::FAILURE
            } else {
                ExitCode::SUCCESS
            })
        }
    }
}

fn handle_hook_claude(rt: &RuntimeEnv) -> Result<ExitCode, CliError> {
    let mut stdin_buf = String::new();
    let _ = io::stdin().read_to_string(&mut stdin_buf);
    let (event_name, input_cwd) = parse_claude_input(&stdin_buf);
    let cwd = match input_cwd {
        Some(path) => path,
        None => env::current_dir().map_err(CliError::CurrentDir)?,
    };

    let Some(RootKind::Flake(root)) = discover_root(&cwd, rt.home.as_deref()) else {
        println!("{{}}");
        return Ok(ExitCode::SUCCESS);
    };

    let before = rt.cleaned_vars(true);
    let diff = match compute_trusted_env(rt, &root, &cwd, &before) {
        Ok(diff) => diff,
        Err(CliError::Blocked { .. }) => {
            println!("{{}}");
            return Ok(ExitCode::SUCCESS);
        }
        Err(err) => return Err(err),
    };
    let out = render_claude_output(event_name, &diff, &before, rt.claude_env_file.as_deref())?;
    println!("{out}");
    Ok(ExitCode::SUCCESS)
}

fn handle_shell(
    rt: &RuntimeEnv,
    flake_ref: Option<String>,
    command: &[String],
) -> Result<ExitCode, CliError> {
    let cwd = env::current_dir().map_err(CliError::CurrentDir)?;
    let target_ref = match flake_ref {
        Some(r) => r,
        None => match discover_root(&cwd, rt.home.as_deref()) {
            Some(RootKind::Flake(root)) => {
                let (_, _, attr) = resolve_route(rt, &root, &cwd, false)?;
                format!("{}#{attr}", root.display())
            }
            _ => ".#default".to_owned(),
        },
    };
    let mut cmd = Command::new(&rt.nix_bin);
    cmd.args([
        "develop",
        "--no-write-lock-file",
        "--option",
        "allow-import-from-derivation",
        "false",
        &target_ref,
    ]);
    if !command.is_empty() {
        cmd.arg("--command").args(command);
    }
    let err = cmd.exec();
    Err(CliError::Exec {
        program: rt.nix_bin.clone(),
        source: err,
    })
}

fn handle_allow_deny(
    rt: &RuntimeEnv,
    target_path: Option<PathBuf>,
    allow: bool,
) -> Result<ExitCode, CliError> {
    let base = match target_path {
        Some(p) => p,
        None => env::current_dir().map_err(CliError::CurrentDir)?,
    };
    let search_dir = if base.is_file() {
        base.parent()
            .map_or_else(|| base.clone(), Path::to_path_buf)
    } else {
        base
    };

    match discover_root(&search_dir, rt.home.as_deref()) {
        Some(RootKind::Flake(root)) => {
            let base_hash = hash_flake_inputs(&root)?;
            if allow {
                allow_root(&rt.dirs, &root, &base_hash)?;
            } else {
                deny_root(&rt.dirs, &root)?;
                purge_fast_cache_for_root(&rt.dirs, &root)?;
            }
            Ok(ExitCode::SUCCESS)
        }
        Some(RootKind::Envrc(root)) => {
            let verb = if allow { "allow" } else { "deny" };
            let root_str = root.to_string_lossy().into_owned();
            Err(exec_direnv(rt, &[verb, &root_str]))
        }
        None => Err(CliError::NoFlake { cwd: search_dir }),
    }
}

fn handle_reload(rt: &RuntimeEnv) -> Result<ExitCode, CliError> {
    let cwd = env::current_dir().map_err(CliError::CurrentDir)?;
    match discover_root(&cwd, rt.home.as_deref()) {
        Some(RootKind::Flake(root)) => {
            let (base_hash, _, attr) = resolve_route(rt, &root, &cwd, true)?;
            purge_fast_cache_for_root(&rt.dirs, &root)?;
            invalidate_layout(&rt.dirs, &root, &attr, &base_hash)?;
            Ok(ExitCode::SUCCESS)
        }
        Some(RootKind::Envrc(_)) => Err(exec_direnv(rt, &["reload"])),
        None => Err(CliError::NoFlake { cwd }),
    }
}

fn handle_status(rt: &RuntimeEnv) -> Result<ExitCode, CliError> {
    let cwd = env::current_dir().map_err(CliError::CurrentDir)?;
    match discover_root(&cwd, rt.home.as_deref()) {
        None => {
            println!("flakenv: no active flake (cwd: {})", cwd.display());
            Ok(ExitCode::SUCCESS)
        }
        Some(RootKind::Envrc(root)) => {
            println!("flakenv: delegating .envrc at {} to direnv", root.display());
            Err(exec_direnv(rt, &["status"]))
        }
        Some(RootKind::Flake(root)) => {
            let (base_hash, _, attr) = resolve_route(rt, &root, &cwd, false)?;
            let trust = evaluate_trust(&rt.dirs, &root, &base_hash, &rt.trusted_prefixes);
            let layout = layout_dir_for(&rt.dirs, &root, &attr, &base_hash);
            println!("root: {}", root.display());
            println!("attr: {attr}");
            println!("trust: {trust:?}");
            println!("layout: {}", layout.display());
            println!("gcroot_alive: {}", gcroot_alive(&layout));
            Ok(ExitCode::SUCCESS)
        }
    }
}

fn run() -> Result<ExitCode, CliError> {
    let cli = Cli::parse();
    let rt = RuntimeEnv::from_process()?;
    match cli.command {
        SubCmd::Export { shell, clean } => handle_export(&rt, shell.into(), clean),
        SubCmd::Hook {
            target: HookTarget::Claude,
        } => handle_hook_claude(&rt),
        SubCmd::Shell { flake_ref, command } => handle_shell(&rt, flake_ref, &command),
        SubCmd::Reload => handle_reload(&rt),
        SubCmd::Allow { path } => handle_allow_deny(&rt, path, true),
        SubCmd::Deny { path } => handle_allow_deny(&rt, path, false),
        SubCmd::Status => handle_status(&rt),
    }
}

fn main() -> ExitCode {
    match run() {
        Ok(code) => code,
        Err(err) => {
            eprintln!("flakenv: {err}");
            ExitCode::FAILURE
        }
    }
}
