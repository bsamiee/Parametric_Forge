// --- [IMPORTS] ---------------------------------------------------------------------------

use std::collections::{BTreeMap, BTreeSet};
use std::io::Read;
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Output, Stdio};
use std::time::{Duration, SystemTime};
use std::{fs, io};

use serde::{Deserialize, Serialize};
use thiserror::Error;

use crate::hooks::{Env, GC_ROOT, command_in};
use crate::router::{Route, Watch};
use crate::trust::{
    StorageDirs, TrustError, ensure_dir_private, io_err, sha256_hex, with_file_lock,
    write_atomic_private,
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

const CANDIDATE_PREFIX: &str = ".profile-";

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
    pub(crate) profile: PathBuf,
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
    pub(crate) system: &'a str,
    pub(crate) nix: &'a str,
    pub(crate) bash: &'a str,
    pub(crate) priority: &'a [String],
}

#[derive(Debug, Default)]
pub(crate) struct Project {
    pub(crate) variables: Env,
    pub(crate) unsets: BTreeSet<String>,
    pub(crate) profile: Option<Profile>,
}

#[derive(Debug)]
pub(crate) struct Profile {
    path: PathBuf,
    pub(crate) file: fs::File,
    pending: Option<tempfile::TempDir>,
}

#[derive(Debug)]
pub(crate) struct Active {
    pub(crate) project: Project,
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
        if !entry.file_type()?.is_dir() || !path.join("build.lock").is_file() {
            return Ok(());
        }
        if entry.metadata()?.modified()? < cutoff && !path.join("gcroot").try_exists()? {
            return fs::remove_dir_all(path);
        }
        fs::read_dir(path)?.try_for_each(|candidate| {
            let candidate = candidate?;
            if candidate
                .file_name()
                .as_bytes()
                .starts_with(CANDIDATE_PREFIX.as_bytes())
                && candidate.file_type()?.is_dir()
                && candidate.metadata()?.modified()? < cutoff
            {
                fs::remove_dir_all(candidate.path())?;
            }
            Ok(())
        })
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

impl Profile {
    fn open(path: &Path) -> io::Result<Self> {
        Ok(Self {
            file: fs::File::open(path)?,
            path: path.to_path_buf(),
            pending: None,
        })
    }

    fn candidate(layout: &Path) -> Result<tempfile::TempDir, TrustError> {
        tempfile::Builder::new()
            .prefix(CANDIDATE_PREFIX)
            .tempdir_in(layout)
            .map_err(io_err(layout))
    }
}

impl From<Env> for Project {
    fn from(variables: Env) -> Self {
        Self {
            variables,
            ..Self::default()
        }
    }
}

impl Target<'_> {
    pub(crate) fn layout(&self) -> PathBuf {
        let key = sha256_hex(&[
            self.root.as_os_str().as_bytes(),
            b"\0",
            self.route.attr.as_bytes(),
            b"\0",
            self.system.as_bytes(),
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

    fn prepare(
        &self,
        layout: &Path,
        activation: &Activation,
        env: &Env,
    ) -> Result<Profile, CacheError> {
        if activation.version != 1 {
            return Err(CacheError::Version(activation.version));
        }
        let open = || Profile::open(&activation.profile);
        match open() {
            Err(error) if error.kind() == io::ErrorKind::NotFound => {
                let candidate = Profile::candidate(layout)?;
                self.command(
                    command_in(self.nix, self.root, env)
                        .args(["build", "--out-link"])
                        .arg(candidate.path().join("result"))
                        .arg(format!("{}^out", activation.derivation)),
                    "nix build",
                )?;
                let mut profile = open().map_err(io_err(&activation.profile))?;
                profile.pending = Some(candidate);
                Ok(profile)
            }
            result => Ok(result.map_err(io_err(&activation.profile))?),
        }
    }

    pub(crate) fn publish(&self, active: &mut Active, env: &Env) -> Result<(), CacheError> {
        let Some(profile) = &mut active.project.profile else {
            return Ok(());
        };
        if let Some(staged) = &profile.pending
            && self.route.activation.is_none()
            && self.route.drv.is_some()
        {
            let rc = active.layout.join("profile.rc");
            fs::rename(staged.path().join("profile.rc"), &rc).map_err(io_err(&rc))?;
        }
        let link = active.layout.join("gcroot");
        if !fs::read_link(&link).is_ok_and(|p| p == profile.path) {
            self.command(
                command_in(self.nix, self.root, env)
                    .args(["build", "--out-link"])
                    .arg(&link)
                    .arg(&profile.path),
                "nix build",
            )?;
        }
        profile.pending = None;
        active.project.variables.insert(
            GC_ROOT.to_owned(),
            profile.path.to_string_lossy().into_owned(),
        );
        active.watches.push(Watch::new(link));
        Ok(())
    }

    pub(crate) fn rooted(&self, layout: &Path) -> bool {
        let Ok(profile) = fs::read_link(layout.join("gcroot")) else {
            return false;
        };
        profile.exists()
            && self.route.activation.as_ref().map_or_else(
                || self.cached_script(layout, &profile).is_some(),
                |activation| activation.profile == profile,
            )
    }

    // Bind a native script to its input and output. A rejected revision can never reuse another root.
    fn header(&self, profile: &Path) -> String {
        let drv = self.route.drv.as_deref().unwrap_or_default();
        format!(
            "# {}\n",
            sha256_hex(&[drv.as_bytes(), b"\0", profile.as_os_str().as_bytes()])
        )
    }

    fn cached_script(&self, layout: &Path, profile: &Path) -> Option<fs::File> {
        self.route.drv.as_ref()?;
        let mut script = fs::File::open(layout.join("profile.rc")).ok()?;
        if let Ok(epoch) = fs::metadata(layout.join("invalidated"))
            && epoch.modified().ok()? >= script.metadata().ok()?.modified().ok()?
        {
            return None;
        }
        let header = self.header(profile);
        let mut bytes = vec![0; header.len()];
        script.read_exact(&mut bytes).ok()?;
        (header.as_bytes() == bytes).then_some(script)
    }

    fn native(&self, layout: &Path, env: &Env) -> Result<(Profile, fs::File), CacheError> {
        if let Ok(profile) = fs::read_link(layout.join("gcroot"))
            && let Some(script) = self.cached_script(layout, &profile)
            && let Ok(selected) = Profile::open(&profile)
        {
            return Ok((selected, script));
        }
        let candidate = Profile::candidate(layout)?;
        let link = candidate.path().join("profile");
        let installable = self.route.drv.as_ref().map_or_else(
            || match self.route.attr.as_str() {
                "default" => ".".to_owned(),
                attr => format!(".#{attr}"),
            },
            |drv| format!("{drv}^out"),
        );
        let output = self.command(
            command_in(self.nix, self.root, env)
                .args([
                    "print-dev-env",
                    "--no-update-lock-file",
                    "--option",
                    "allow-import-from-derivation",
                    "false",
                    "--profile",
                ])
                .arg(&link)
                .arg(installable),
            "nix print-dev-env",
        )?;
        let profile = link.canonicalize().map_err(io_err(&link))?;
        let rc = candidate.path().join("profile.rc");
        write_atomic_private(
            &rc,
            &[self.header(&profile).as_bytes(), &output.stdout].concat(),
        )?;
        let script = fs::File::open(&rc).map_err(io_err(&rc))?;
        let mut selected = Profile::open(&profile).map_err(io_err(&profile))?;
        selected.pending = Some(candidate);
        Ok((selected, script))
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
        let layout = self.layout();
        watches.push(Watch::new(layout.join("invalidated")));
        let profile = if let Some(activation) = &self.route.activation {
            let selected = with_file_lock(&layout.join("build.lock"), || {
                self.prepare(&layout, activation, before)
            })?;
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
            selected
        } else {
            let (selected, script) =
                with_file_lock(&layout.join("build.lock"), || self.native(&layout, before))?;
            self.hook(RUN_PROFILE, script.into(), &mut env)?;
            selected
        };
        if !self.priority.is_empty()
            && self.route.activation.as_ref().is_none_or(|activation| {
                activation.variables.contains_key("PATH") || !activation.hook.is_empty()
            })
        {
            let path = prepend_path(
                self.priority.iter().map(String::as_str),
                env.get("PATH").map(String::as_str),
            );
            env.extend(path.map(|p| ("PATH".to_owned(), p)));
        }
        unsets.retain(|key| !env.contains_key(key));
        Ok(Active {
            project: Project {
                variables: env,
                unsets,
                profile: Some(profile),
            },
            watches,
            layout,
        })
    }

    pub(crate) fn invalidate(&self) -> Result<(), CacheError> {
        let _lease = lease(self.dirs)?;
        let layout = self.layout();
        with_file_lock(&layout.join("build.lock"), || {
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
