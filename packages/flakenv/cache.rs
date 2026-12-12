// --- [IMPORTS] ---------------------------------------------------------------------------

use std::collections::{BTreeMap, BTreeSet};
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Output, Stdio};
use std::time::{Duration, SystemTime};
use std::{fs, io};

use serde::{Deserialize, Serialize};
use thiserror::Error;

use crate::hooks::{Env, command_in};
use crate::router::{Route, Watch};
use crate::trust::{
    StorageDirs, TrustError, ensure_dir_private, io_err, remove_if_exists, sha256_hex,
    with_file_lock, write_atomic_private,
};

// --- [CONSTANTS] -------------------------------------------------------------------------

const RUN_PROFILE: &str = r#"
watch_file() { :; }
watch_dir() { :; }
_flakenv_old_top=${NIX_BUILD_TOP-}
trap '
  if [[ ${NIX_BUILD_TOP-} == */nix-shell.* && $NIX_BUILD_TOP != "$_flakenv_old_top" ]]; then
    command rmdir -- "$NIX_BUILD_TOP" 2>/dev/null || :
  fi
' EXIT
source /dev/fd/3 3<&0 </dev/null >&2
"#;

const SHELL_VARS: &[&str] = &[
    "BASH",
    "BASH_ENV",
    "ENV",
    "HOSTTYPE",
    "IFS",
    "IN_NIX_SHELL",
    "LINENO",
    "MACHTYPE",
    "NIX_BUILD_CORES",
    "NIX_BUILD_TOP",
    "NIX_STORE",
    "OLDPWD",
    "OPTERR",
    "OSTYPE",
    "PS1",
    "PS2",
    "PS4",
    "PWD",
    "SHELL",
    "SHLVL",
    "TEMP",
    "TEMPDIR",
    "TMP",
    "TMPDIR",
    "_",
    "builder",
    "dontAddDisableDepTrack",
    "name",
    "nix_saved_PATH",
    "nix_saved_XDG_DATA_DIRS",
    "out",
    "outputs",
    "shellHook",
    "stdenv",
    "system",
];

// --- [MODELS] ----------------------------------------------------------------------------

#[derive(Debug, Deserialize, Serialize)]
pub(crate) struct Activation {
    version: u32,
    profile: PathBuf,
    pub(crate) derivation: String,
    path: Vec<Value>,
    variables: BTreeMap<String, Variable>,
    hook: String,
    pub(crate) watches: Vec<PathBuf>,
}

#[derive(Debug, Deserialize, Serialize)]
#[serde(untagged)]
enum Value {
    Literal(String),
    Command { command: String },
}

#[derive(Debug, Deserialize, Serialize)]
#[serde(untagged)]
enum Variable {
    Value(Value),
    Default {
        default: String,
    },
    IfDir {
        #[serde(rename = "ifDir")]
        directory: String,
    },
    Unset,
}

#[derive(Debug)]
pub(crate) struct Target<'a> {
    pub(crate) dirs: &'a StorageDirs,
    pub(crate) root: &'a Path,
    pub(crate) route: &'a Route,
    pub(crate) nix: &'a str,
    pub(crate) bash: &'a str,
    pub(crate) angrr: Option<&'a str>,
    pub(crate) priority: &'a [String],
}

#[derive(Debug)]
pub(crate) struct Active {
    pub(crate) variables: Env,
    pub(crate) unsets: BTreeSet<String>,
    pub(crate) watches: Vec<Watch>,
    pub(crate) layout: PathBuf,
}

// --- [ERRORS] ----------------------------------------------------------------------------

#[derive(Debug, Error)]
pub(crate) enum CacheError {
    #[error(transparent)]
    Storage(#[from] TrustError),
    #[error("failed to execute {program}: {source}")]
    Spawn {
        program: String,
        #[source]
        source: io::Error,
    },
    #[error("{operation} failed for {attr}: {stderr}")]
    Command {
        operation: &'static str,
        attr: String,
        stderr: String,
    },
    #[error("shell hook exited before exporting the environment: {0}")]
    MissingEnvironment(String),
    #[error("unsupported environment descriptor version {0}")]
    Version(u32),
    #[error("invalid exported variable name {0}")]
    Variable(String),
    #[error("{0} produced output that is not valid UTF-8")]
    Text(&'static str),
}

// --- [OPERATIONS] ------------------------------------------------------------------------

pub(crate) fn shell_identifier(key: &str) -> bool {
    let mut chars = key.chars();
    chars
        .next()
        .is_some_and(|ch| ch.is_ascii_alphabetic() || ch == '_')
        && chars.all(|ch| ch.is_ascii_alphanumeric() || ch == '_')
}

pub(crate) fn internal(key: &str) -> bool {
    ["_FLAKENV_", "_DF_", "DIRENV_", "BASH_FUNC_"]
        .iter()
        .any(|prefix| key.starts_with(prefix))
}

fn legacy(key: &str) -> bool {
    shell_identifier(key) && !internal(key) && !SHELL_VARS.contains(&key)
}

pub(crate) fn prepend_path<'a>(
    priority: impl IntoIterator<Item = &'a str>,
    before: Option<&'a str>,
) -> Option<String> {
    let mut seen = BTreeSet::new();
    let joined = priority
        .into_iter()
        .filter(|path| !path.is_empty())
        .chain(
            before
                .filter(|path| !path.is_empty())
                .into_iter()
                .flat_map(|path| path.split(':')),
        )
        .filter(|path| seen.insert(*path))
        .collect::<Vec<_>>();
    (!joined.is_empty()).then(|| joined.join(":"))
}

// The parent stays in place even when an expired layout and its build lock disappear.
pub(crate) fn prune(dirs: &StorageDirs) -> io::Result<()> {
    let root = dirs.layouts_dir();
    if !root.try_exists()? {
        return Ok(());
    }
    let guard = fs::File::open(&root)?;
    match guard.try_lock() {
        Err(fs::TryLockError::WouldBlock) => return Ok(()),
        Err(fs::TryLockError::Error(error)) => return Err(error),
        Ok(()) => {}
    }
    let cutoff = SystemTime::now() - Duration::from_hours(1);
    fs::read_dir(root)?.try_for_each(|entry| {
        let entry = entry?;
        let path = entry.path();
        if entry.file_type()?.is_dir()
            && entry.metadata()?.modified()? < cutoff
            && path.join("build.lock").is_file()
            && !path.join("gcroot").try_exists()?
        {
            fs::remove_dir_all(path)?;
        }
        Ok(())
    })
}

pub(crate) fn lease(dirs: &StorageDirs) -> Result<fs::File, TrustError> {
    let dir = dirs.layouts_dir();
    if !dir.is_dir() {
        ensure_dir_private(&dir)?;
    }
    let file = fs::File::open(&dir).map_err(io_err(&dir))?;
    file.lock_shared().map_err(io_err(&dir))?;
    Ok(file)
}

impl Target<'_> {
    pub(crate) fn layout(&self) -> PathBuf {
        let key = sha256_hex(&[
            self.root.as_os_str().as_bytes(),
            b"\0",
            self.route.attr.as_bytes(),
            b"\0",
            self.route.drv.as_deref().unwrap_or_default().as_bytes(),
        ]);
        self.dirs.layouts_dir().join(key)
    }

    fn command(
        &self,
        command: &mut Command,
        operation: &'static str,
    ) -> Result<Output, CacheError> {
        let output = command.output().map_err(|source| CacheError::Spawn {
            program: command.get_program().to_string_lossy().into_owned(),
            source,
        })?;
        if output.status.success() {
            Ok(output)
        } else {
            Err(CacheError::Command {
                operation,
                attr: self.route.attr.clone(),
                stderr: String::from_utf8_lossy(&output.stderr).trim().to_owned(),
            })
        }
    }

    fn bash(&self, script: &str, env: &Env) -> Command {
        let mut cmd = Command::new(self.bash);
        cmd.current_dir(self.root)
            .env_clear()
            .envs(
                env.iter().filter(|(key, _)| {
                    !internal(key) && !matches!(key.as_str(), "BASH_ENV" | "ENV")
                }),
            )
            .args(["--noprofile", "--norc", "-ec", script, "--"])
            .stdin(Stdio::null());
        cmd
    }

    fn value(&self, value: &Value, env: &Env) -> Result<String, CacheError> {
        let root = self.root.to_string_lossy();
        match value {
            Value::Literal(text) => Ok(text.replace("@root@", &root)),
            Value::Command { command } => {
                let script = command.replace("@root@", &crate::router::shell_quote(&root));
                let output = self.command(&mut self.bash(&script, env), "variable command")?;
                let text = String::from_utf8(output.stdout)
                    .map_err(|_| CacheError::Text("variable command"))?;
                Ok(text.trim_end_matches('\n').to_owned())
            }
        }
    }

    fn realize(&self, layout: &Path, activation: &Activation, env: &Env) -> Result<(), CacheError> {
        let link = layout.join("gcroot");
        with_file_lock(&layout.join("build.lock"), || {
            if !fs::read_link(&link).is_ok_and(|p| p == activation.profile)
                || !activation.profile.is_dir()
            {
                self.command(
                    command_in(self.nix, self.root, env)
                        .args(["build", "--out-link"])
                        .arg(&link)
                        .arg(format!("{}^out", activation.derivation)),
                    "nix build",
                )?;
            }
            Ok(())
        })
    }

    fn apply_profile(&self, layout: &Path, env: &mut Env) -> Result<(), CacheError> {
        let rc = layout.join("profile.rc");
        let profile = with_file_lock(&layout.join("build.lock"), || -> Result<_, CacheError> {
            if self.route.drv.is_none() || !rc.is_file() || !layout.join("gcroot").exists() {
                let args_prefix = [
                    "print-dev-env",
                    "--no-update-lock-file",
                    "--option",
                    "allow-import-from-derivation",
                    "false",
                    "--profile",
                ];
                let installable = self.route.drv.as_ref().map_or_else(
                    || {
                        if self.route.attr == "default" {
                            ".".to_owned()
                        } else {
                            format!(".#{}", self.route.attr)
                        }
                    },
                    |drv| format!("{drv}^out"),
                );
                let output = self.command(
                    command_in(self.nix, self.root, env)
                        .args(args_prefix)
                        .arg(layout.join("gcroot"))
                        .arg(installable),
                    "nix print-dev-env",
                )?;
                write_atomic_private(&rc, &output.stdout)?;
            }
            // An open file keeps this revision alive across concurrent reloads.
            Ok(fs::File::open(&rc).map_err(io_err(&rc))?)
        })?;
        self.hook(RUN_PROFILE, profile.into(), env)
    }

    fn hook(&self, script: &str, input: Stdio, env: &mut Env) -> Result<(), CacheError> {
        let dump = crate::router::shell_quote(option_env!("FLAKENV_ENV_BIN").unwrap_or("env"));
        let script = format!("{script}\ncommand {dump} -0");
        let output = self.command(self.bash(&script, env).stdin(input), "shell hook")?;
        let text = String::from_utf8(output.stdout).map_err(|_| CacheError::Text("shell hook"))?;
        let captured: BTreeMap<_, _> = text
            .strip_suffix('\0')
            .ok_or_else(|| {
                CacheError::MissingEnvironment(
                    String::from_utf8_lossy(&output.stderr).trim().to_owned(),
                )
            })?
            .split('\0')
            .filter_map(|entry| entry.split_once('='))
            .filter(|(key, _)| legacy(key))
            .map(|(key, value)| (key.to_owned(), value.to_owned()))
            .collect();
        env.retain(|key, _| !legacy(key) || captured.contains_key(key));
        env.extend(captured);
        Ok(())
    }

    pub(crate) fn compute(
        &self,
        before: &Env,
        mut watches: Vec<Watch>,
    ) -> Result<Active, CacheError> {
        let mut env = before.clone();
        let mut unsets = BTreeSet::new();
        let _lease = lease(self.dirs)?;
        let layout = self.layout();
        watches.push(Watch::new(layout.join("invalidated")));
        if let Some(activation) = &self.route.activation {
            if activation.version != 1 {
                return Err(CacheError::Version(activation.version));
            }
            self.realize(&layout, activation, before)?;
            let bin = activation.profile.join("bin");
            let path = prepend_path(
                [bin.to_string_lossy().as_ref()],
                env.get("PATH").map(String::as_str),
            );
            env.extend(path.map(|p| ("PATH".to_owned(), p)));
            let paths = activation
                .path
                .iter()
                .map(|value| self.value(value, &env))
                .collect::<Result<Vec<_>, _>>()?;
            let path = prepend_path(
                self.priority.iter().chain(&paths).map(String::as_str),
                env.get("PATH").map(String::as_str),
            );
            env.extend(path.map(|p| ("PATH".to_owned(), p)));
            for (key, value) in &activation.variables {
                if !shell_identifier(key) || internal(key) {
                    return Err(CacheError::Variable(key.clone()));
                }
                let value = match value {
                    Variable::Value(value) => Some(self.value(value, &env)?),
                    Variable::Default { default } => env
                        .get(key)
                        .cloned()
                        .or_else(|| Some(default.replace("@root@", &self.root.to_string_lossy()))),
                    Variable::IfDir { directory } => {
                        let directory = directory.replace("@root@", &self.root.to_string_lossy());
                        let directory = self.root.join(directory);
                        watches.push(Watch::new(directory.clone()));
                        directory
                            .is_dir()
                            .then(|| directory.to_string_lossy().into_owned())
                    }
                    Variable::Unset => None,
                };
                if let Some(value) = value {
                    env.insert(key.clone(), value);
                } else {
                    env.remove(key);
                    unsets.insert(key.clone());
                }
            }
            if !activation.hook.is_empty() {
                let script = format!("{{\n{}\n}} >&2", activation.hook);
                self.hook(&script, Stdio::null(), &mut env)?;
            }
            watches.push(Watch::new(bin));
        } else {
            self.apply_profile(&layout, &mut env)?;
        }
        if !self.priority.is_empty() {
            let path = prepend_path(
                self.priority.iter().map(String::as_str),
                env.get("PATH").map(String::as_str),
            );
            env.extend(path.map(|p| ("PATH".to_owned(), p)));
        }
        unsets.retain(|key| !env.contains_key(key));
        watches.push(Watch::new(layout.join("gcroot")));
        touch(self.angrr, &layout);
        Ok(Active {
            variables: env,
            unsets,
            watches,
            layout,
        })
    }

    pub(crate) fn invalidate(&self) -> Result<(), CacheError> {
        let _lease = lease(self.dirs)?;
        let layout = self.layout();
        with_file_lock(&layout.join("build.lock"), || {
            remove_if_exists(&layout.join("profile.rc"))?;
            write_atomic_private(&layout.join("invalidated"), b"")?;
            Ok(())
        })
    }
}

pub(crate) fn touch(angrr: Option<&str>, layout: &Path) {
    let Some(angrr) = angrr else {
        return;
    };
    let marker = layout.join(".touched");
    if fs::metadata(&marker)
        .and_then(|m| m.modified())
        .is_ok_and(|time| {
            time.elapsed()
                .is_ok_and(|elapsed| elapsed < Duration::from_hours(24))
        })
    {
        return;
    }
    if Command::new(angrr)
        .args(["touch", "--silent"])
        .arg(layout)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .is_ok_and(|status| status.success())
    {
        let _ = write_atomic_private(&marker, b"");
    }
}
