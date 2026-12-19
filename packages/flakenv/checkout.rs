// --- [IMPORTS] -------------------------------------------------------------------------

use std::collections::{BTreeMap, HashSet};
use std::ffi::OsStr;
use std::fmt;
use std::fs::{self, File, OpenOptions, TryLockError};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::MetadataExt;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::Duration;

use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};
use siphasher::sip128::{Hash128, SipHasher24};

use crate::env::{EnvMap, PATH, Shell, identifier};
use crate::{Error, MissingReason};

// --- [CONSTANTS] -----------------------------------------------------------------------

const NIX: &str = match option_env!("FLAKENV_NIX_BIN") {
    Some(path) => path,
    None => "nix",
};
const BASH: &str = match option_env!("FLAKENV_BASH_BIN") {
    Some(path) => path,
    None => "bash",
};
const GIT: &str = match option_env!("FLAKENV_GIT_BIN") {
    Some(path) => path,
    None => "git",
};

const DEFAULT: &str = "default";
const ROUTES: &str = "routes.json";
const ROOT_FILE: &str = "root";
const USED_FILE: &str = "used";
const CAPTURE_MARKER: &str = "_FLAKENV_CAPTURE";
const ROUTES_ENV: &str = "_FLAKENV_ROUTES";

const DEFAULT_RETRY: Duration = Duration::from_mins(5);
const DEFAULT_IDLE: Duration = Duration::from_hours(24 * 14);
const USED_TOUCH_INTERVAL: Duration = Duration::from_hours(1);

const CAPTURE: &str = r#"source "$1" </dev/null >&2 && exec env -0"#;

const INHERITED: &[&str] = &["HOME", "LANG", "LOGNAME", "TERM", "USER"];
const DEFAULT_HOST_PATH: &str = "/usr/bin:/bin:/usr/sbin:/sbin:/run/current-system/sw/bin";

const BOOKKEEPING: &[&str] = &[
    "CONFIG_SHELL",
    "HOST_PATH",
    "IN_NIX_SHELL",
    "NIX_BUILD_CORES",
    "NIX_BUILD_TOP",
    "NIX_ENFORCE_NO_NATIVE",
    "NIX_INDENT_MAKE",
    "NIX_LOG_FD",
    "NIX_STORE",
    "OLDPWD",
    PATH,
    "PWD",
    "SHELL",
    "SHLVL",
    "SOURCE_DATE_EPOCH",
    "TEMP",
    "TEMPDIR",
    "TMP",
    "TMPDIR",
    "_",
    CAPTURE_MARKER,
    ROUTES_ENV,
    "__darwinAllowLocalNetworking",
    "__impureHostDeps",
    "__propagatedImpureHostDeps",
    "__propagatedSandboxProfile",
    "__sandboxProfile",
    "__structuredAttrs",
    "buildInputs",
    "buildPhase",
    "builder",
    "checkPhase",
    "cmakeFlags",
    "configureFlags",
    "configurePhase",
    "depsBuildBuild",
    "depsBuildBuildPropagated",
    "depsBuildTarget",
    "depsBuildTargetPropagated",
    "depsHostHost",
    "depsHostHostPropagated",
    "depsTargetTarget",
    "depsTargetTargetPropagated",
    "distPhase",
    "doCheck",
    "doInstallCheck",
    "dontAddDisableDepTrack",
    "dontDisableStatic",
    "dontFixup",
    "dontPatchELF",
    "dontStrip",
    "enableParallelBuilding",
    "enableParallelChecking",
    "enableParallelInstalling",
    "fixupPhase",
    "installCheckPhase",
    "installPhase",
    "mesonFlags",
    "name",
    "nativeBuildInputs",
    "out",
    "outputs",
    "patchPhase",
    "patches",
    "phases",
    "pname",
    "postBuild",
    "postCheck",
    "postConfigure",
    "postFixup",
    "postInstall",
    "postPatch",
    "postUnpack",
    "preBuild",
    "preCheck",
    "preConfigure",
    "preFixup",
    "preInstall",
    "prePatch",
    "preUnpack",
    "preferLocalBuild",
    "propagatedBuildInputs",
    "propagatedNativeBuildInputs",
    "shell",
    "shellHook",
    "src",
    "stdenv",
    "strictDeps",
    "system",
    "unpackPhase",
    "version",
];

static TEMP_SEQ: AtomicU64 = AtomicU64::new(0);

// --- [TYPES] ---------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum ShellState {
    Current,
    Stale,
    Missing,
}

impl fmt::Display for ShellState {
    fn fmt(&self, out: &mut fmt::Formatter<'_>) -> fmt::Result {
        out.write_str(match self {
            Self::Current => "current",
            Self::Stale => "stale",
            Self::Missing => "missing",
        })
    }
}

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug)]
pub(crate) struct Policy {
    retry: Duration,
    idle: Duration,
    input: EnvMap,
}

impl Policy {
    pub(crate) fn from_env(env: &EnvMap) -> Self {
        let secs = |key: &str, default: Duration| {
            env.get(key)
                .and_then(|raw| raw.parse::<u64>().ok())
                .map_or(default, Duration::from_secs)
        };
        let host_path = env
            .get("FLAKENV_HOST_PATH")
            .filter(|path| !path.is_empty())
            .map_or(DEFAULT_HOST_PATH, String::as_str);
        Self {
            retry: secs("FLAKENV_RETRY_SECS", DEFAULT_RETRY),
            idle: secs("FLAKENV_IDLE_SECS", DEFAULT_IDLE),
            input: env
                .iter()
                .filter(|(key, _)| {
                    INHERITED.contains(&key.as_str())
                        || key.starts_with("XDG_") && key.ends_with("_HOME")
                })
                .map(|(key, value)| (key.clone(), value.clone()))
                .chain([(PATH.to_owned(), host_path.to_owned())])
                .collect(),
        }
    }
}

#[derive(Debug)]
pub(crate) struct Checkout {
    pub(crate) root: PathBuf,
    cache: PathBuf,
}

#[derive(Debug, Default, PartialEq, Eq, Deserialize, Serialize)]
#[serde(default)]
struct RouteTable {
    routes: BTreeMap<String, Vec<PathBuf>>,
    route_watches: Vec<PathBuf>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize, Serialize)]
struct FileStamp {
    mtime_sec: i64,
    mtime_nsec: i64,
    size: u64,
    ino: u64,
}

impl FileStamp {
    fn read(path: &Path) -> Option<Self> {
        fs::metadata(path).ok().map(|meta| Self {
            mtime_sec: meta.mtime(),
            mtime_nsec: meta.mtime_nsec(),
            size: meta.size(),
            ino: meta.ino(),
        })
    }
}

#[derive(Debug, Deserialize, Serialize)]
struct Sources {
    input: EnvMap,
    files: BTreeMap<PathBuf, Option<FileStamp>>,
    watches: BTreeMap<PathBuf, Option<FileStamp>>,
}

#[derive(Debug, Deserialize, Serialize)]
struct Built {
    sources: Sources,
    shell: Shell,
}

#[derive(Debug, Deserialize, Serialize)]
struct Failure {
    error: String,
    sources: Sources,
}

#[derive(Debug)]
struct ScratchDir(PathBuf);

impl ScratchDir {
    fn create(path: PathBuf) -> Result<Self, Error> {
        _ = fs::remove_dir_all(&path);
        fs::create_dir_all(&path).map_err(at(&path))?;
        Ok(Self(path))
    }

    fn path(&self) -> &Path {
        &self.0
    }
}

impl Drop for ScratchDir {
    fn drop(&mut self) {
        _ = fs::remove_dir_all(&self.0);
    }
}

// --- [FILES] ---------------------------------------------------------------------------

fn at(path: &Path) -> impl FnOnce(std::io::Error) -> Error + '_ {
    move |source| Error::Io {
        path: path.to_path_buf(),
        source,
    }
}

fn read<T: DeserializeOwned>(path: &Path) -> Option<T> {
    serde_json::from_slice(&fs::read(path).ok()?).ok()
}

fn write_bytes(path: &Path, bytes: &[u8]) -> Result<(), Error> {
    let parent = path.parent().unwrap_or_else(|| Path::new("."));
    fs::create_dir_all(parent).map_err(at(parent))?;
    let name = path.file_name().and_then(OsStr::to_str).unwrap_or("file");
    let seq = TEMP_SEQ.fetch_add(1, Ordering::Relaxed);
    let draft = parent.join(format!(".{name}.{}.{seq}.tmp", std::process::id()));
    fs::write(&draft, bytes)
        .and_then(|()| fs::rename(&draft, path))
        .map_err(|source| {
            _ = fs::remove_file(&draft);
            Error::Io {
                path: path.to_path_buf(),
                source,
            }
        })
}

fn write(path: &Path, value: &impl Serialize) -> Result<(), Error> {
    write_bytes(path, &serde_json::to_vec(value)?)
}

fn metadata_age(meta: &fs::Metadata) -> Duration {
    meta.modified()
        .ok()
        .and_then(|time| time.elapsed().ok())
        .unwrap_or_default()
}

fn age(path: &Path) -> Duration {
    fs::symlink_metadata(path)
        .ok()
        .as_ref()
        .map_or(Duration::ZERO, metadata_age)
}

fn touch_used(folder: &Path) {
    let marker = folder.join(USED_FILE);
    let needs_touch = fs::symlink_metadata(&marker)
        .ok()
        .is_none_or(|meta| metadata_age(&meta) >= USED_TOUCH_INTERVAL);
    if needs_touch {
        _ = File::create(&marker);
    }
}

fn cache_key(root: &Path) -> String {
    let Hash128 { h1, h2 } = SipHasher24::new().hash(root.as_os_str().as_bytes());
    let slug = root
        .file_name()
        .and_then(OsStr::to_str)
        .map(|name| {
            name.chars()
                .map(|ch| {
                    if ch.is_ascii_alphanumeric() || matches!(ch, '-' | '_' | '.') {
                        ch
                    } else {
                        '_'
                    }
                })
                .collect::<String>()
        })
        .filter(|name| !name.is_empty() && !name.starts_with('.'))
        .unwrap_or_else(|| "root".to_owned());
    format!("{slug}-{h1:016x}{h2:016x}")
}

fn folders(dir: &Path) -> Vec<PathBuf> {
    fs::read_dir(dir)
        .into_iter()
        .flatten()
        .flatten()
        .filter(|entry| entry.file_type().is_ok_and(|kind| kind.is_dir()))
        .map(|entry| entry.path())
        .collect()
}

fn output(command: &mut Command) -> Result<Vec<u8>, Error> {
    let program = PathBuf::from(command.get_program());
    match command.stdin(Stdio::null()).output() {
        Ok(output) if output.status.success() => Ok(output.stdout),
        Ok(output) => {
            let stderr = String::from_utf8_lossy(&output.stderr);
            let cause = stderr
                .rsplit_once("error:")
                .map_or(&*stderr, |(_, cause)| cause);
            Err(Error::Command {
                program,
                cause: cause.trim().to_owned(),
            })
        }
        Err(source) => Err(Error::Spawn { program, source }),
    }
}

fn clean_env(env: &EnvMap) -> impl Iterator<Item = (&String, &String)> {
    env.iter().filter(|(key, _)| !key.starts_with("GIT_"))
}

// --- [FRESHNESS] -----------------------------------------------------------------------

impl Sources {
    fn routed(self, root: &Path, paths: impl IntoIterator<Item = PathBuf>) -> Self {
        let watches = paths
            .into_iter()
            .map(|path| root.join(path))
            .filter(|path| !self.files.contains_key(path))
            .map(|path| {
                let stamp = self
                    .watches
                    .get(&path)
                    .copied()
                    .unwrap_or_else(|| FileStamp::read(&path));
                (path, stamp)
            })
            .collect();
        Self { watches, ..self }
    }

    fn current(&self, policy: &Policy) -> bool {
        self.input == policy.input
            && self
                .files
                .iter()
                .chain(&self.watches)
                .all(|(path, stamp)| *stamp == FileStamp::read(path))
    }
}

impl Failure {
    fn held(folder: &Path, policy: &Policy) -> Option<Self> {
        let lock = folder.join("lock");
        (age(&lock) < policy.retry)
            .then(|| read::<Self>(&lock))?
            .filter(|failure| failure.sources.current(policy))
    }
}

// --- [CHECKOUT] ------------------------------------------------------------------------

impl Checkout {
    pub(crate) fn find(cwd: &Path, within: Option<&Path>, cache: &Path) -> Option<Self> {
        let root = cwd
            .ancestors()
            .take_while(|dir| within.is_none_or(|top| dir.starts_with(top)))
            .find(|dir| dir.join("flake.nix").is_file() && dir.join("flake.lock").is_file())?;
        Some(Self {
            root: root.to_path_buf(),
            cache: cache.join(cache_key(root)),
        })
    }

    fn routes(&self) -> RouteTable {
        read(&self.cache.join(ROUTES)).unwrap_or_default()
    }

    fn record_root(&self) {
        let marker = self.cache.join(ROOT_FILE);
        _ = (!marker.exists()).then(|| write_bytes(&marker, self.root.as_os_str().as_bytes()));
    }

    fn fetch_routes(&self, env: &EnvMap) -> RouteTable {
        self.record_root();
        let routes = output(self.command(NIX, env).args([
            "eval",
            "--json",
            "--no-update-lock-file",
            ".#lib.devEnvRoutes",
        ]))
        .ok()
        .and_then(|json| serde_json::from_slice::<RouteTable>(&json).ok())
        .unwrap_or_default();
        _ = write(&self.cache.join(ROUTES), &routes);
        routes
    }

    fn attr_in(&self, table: &RouteTable, cwd: &Path) -> String {
        let relative = cwd
            .strip_prefix(&self.root)
            .unwrap_or_else(|_| Path::new(""));
        table
            .routes
            .iter()
            .flat_map(|(attr, prefixes)| prefixes.iter().map(move |prefix| (attr, prefix)))
            .filter(|(_, prefix)| relative.starts_with(prefix))
            .max_by_key(|(_, prefix)| prefix.components().count())
            .map_or_else(|| DEFAULT.to_owned(), |(attr, _)| attr.clone())
    }

    pub(crate) fn attr(&self, cwd: &Path) -> String {
        self.attr_in(&self.routes(), cwd)
    }

    pub(crate) fn folder(&self, attr: &str) -> PathBuf {
        self.cache.join(attr)
    }

    fn lock(&self, attr: &str) -> Result<File, Error> {
        let folder = self.folder(attr);
        fs::create_dir_all(&folder).map_err(at(&folder))?;
        let lock = folder.join("lock");
        OpenOptions::new()
            .create(true)
            .truncate(false)
            .write(true)
            .open(&lock)
            .map_err(at(&lock))
    }

    fn built(&self, attr: &str) -> Option<Built> {
        let folder = self.folder(attr);
        folder
            .join("profile")
            .exists()
            .then(|| read(&folder.join("shell.json")))?
    }

    fn cached(&self, attr: &str, env: &EnvMap, policy: &Policy) -> Option<Shell> {
        self.built(attr).map(|built| {
            if !built.sources.current(policy) && self.failure(attr, policy).is_none() {
                self.detach(attr, env);
            }
            touch_used(&self.folder(attr));
            built.shell
        })
    }

    pub(crate) fn serve(&self, attr: &str, env: &EnvMap, policy: &Policy) -> Result<Shell, Error> {
        self.cached(attr, env, policy).ok_or_else(|| {
            let reason = self.failure(attr, policy).map_or_else(
                || {
                    self.detach(attr, env);
                    MissingReason::Building
                },
                MissingReason::Failed,
            );
            self.missing(attr, reason)
        })
    }

    pub(crate) fn wait(
        &self,
        cwd: &Path,
        choice: Option<&str>,
        env: &EnvMap,
        policy: &Policy,
    ) -> Result<(String, Shell), Error> {
        let attr = choice.map_or_else(
            || {
                let table = match read::<RouteTable>(&self.cache.join(ROUTES)) {
                    Some(table) => table,
                    None if cwd != self.root => self.fetch_routes(env),
                    None => RouteTable::default(),
                };
                self.attr_in(&table, cwd)
            },
            str::to_owned,
        );
        match self.cached(&attr, env, policy) {
            Some(shell) => Ok((attr, shell)),
            None => {
                let shell = self.build(&attr, false, env, policy)?;
                match choice.is_none().then(|| self.attr(cwd)) {
                    Some(next) if next != attr => self
                        .build(&next, false, env, policy)
                        .map(|routed| (next, routed)),
                    _ => Ok((attr, shell)),
                }
            }
        }
    }

    pub(crate) fn failure(&self, attr: &str, policy: &Policy) -> Option<String> {
        Failure::held(&self.folder(attr), policy).map(|failure| failure.error)
    }

    fn missing(&self, attr: &str, reason: MissingReason) -> Error {
        Error::Missing {
            root: self.root.clone(),
            attr: attr.to_owned(),
            reason,
        }
    }

    pub(crate) fn status(&self, attr: &str, policy: &Policy) -> ShellState {
        match self.built(attr) {
            Some(built) if built.sources.current(policy) => ShellState::Current,
            Some(_) => ShellState::Stale,
            None => ShellState::Missing,
        }
    }

    // --- [REFRESH]

    fn detach(&self, attr: &str, env: &EnvMap) {
        _ = self
            .lock(attr)
            .ok()
            .filter(|lock| lock.try_lock().is_ok())
            .map(|lock| {
                Command::new(std::env::current_exe()?)
                    .args(["refresh", attr])
                    .current_dir(&self.root)
                    .env_clear()
                    .envs(clean_env(env))
                    .stdin(lock)
                    .stdout(Stdio::null())
                    .stderr(Stdio::null())
                    .process_group(0)
                    .spawn()
            });
    }

    pub(crate) fn build(
        &self,
        attr: &str,
        force: bool,
        env: &EnvMap,
        policy: &Policy,
    ) -> Result<Shell, Error> {
        let lock = self.lock(attr)?;
        match lock.try_lock() {
            Ok(()) => Ok(()),
            Err(TryLockError::WouldBlock) => {
                eprintln!(
                    "flakenv: waiting for another process building environment of {} ({attr})",
                    self.root.display()
                );
                lock.lock()
            }
            Err(TryLockError::Error(error)) => Err(error),
        }
        .map_err(at(&self.folder(attr)))?;
        self.refresh(attr, force, env, policy)
    }

    pub(crate) fn refresh(
        &self,
        attr: &str,
        force: bool,
        env: &EnvMap,
        policy: &Policy,
    ) -> Result<Shell, Error> {
        match self.built(attr) {
            Some(built) if !force && built.sources.current(policy) => {
                touch_used(&self.folder(attr));
                Ok(built.shell)
            }
            previous => (!force)
                .then(|| self.failure(attr, policy))
                .flatten()
                .map_or_else(
                    || self.rebuild(attr, previous.map(|built| built.sources), env, policy),
                    |error| Err(self.missing(attr, MissingReason::Failed(error))),
                ),
        }
    }

    fn rebuild(
        &self,
        attr: &str,
        previous: Option<Sources>,
        env: &EnvMap,
        policy: &Policy,
    ) -> Result<Shell, Error> {
        self.record_root();
        let folder = self.folder(attr);
        let lock = folder.join("lock");
        fs::write(&lock, "").map_err(at(&lock))?;
        let watches = previous.map_or_else(
            || self.routes().route_watches,
            |sources| sources.watches.into_keys().collect(),
        );
        let sources = self.sources(watches, env, policy);
        eprintln!(
            "flakenv: building environment of {} ({attr})",
            self.root.display()
        );
        let result = output(
            self.command(NIX, env)
                .args(["print-dev-env", "--no-update-lock-file", "--profile"])
                .arg(folder.join("profile"))
                .arg(format!(".#{attr}")),
        )
        .and_then(|script| self.capture(&folder, &script, policy));
        match result {
            Err(error) => {
                if let Ok(bytes) = serde_json::to_vec(&Failure {
                    error: error.to_string(),
                    sources,
                }) {
                    _ = fs::write(&lock, bytes);
                }
                Err(error)
            }
            Ok((shell, captured_routes)) => {
                let next_routes = captured_routes
                    .inspect(|next| {
                        _ = write(&self.cache.join(ROUTES), next);
                    })
                    .or_else(|| {
                        (!self.cache.join(ROUTES).exists()).then(|| self.fetch_routes(env))
                    });
                let sources = match next_routes {
                    Some(next) => sources.routed(&self.root, next.route_watches),
                    None => sources,
                };
                let built = Built { sources, shell };
                write(&folder.join("shell.json"), &built)?;
                touch_used(&folder);
                retire(&folder).map(|()| built.shell)
            }
        }
    }

    fn capture(
        &self,
        folder: &Path,
        script: &[u8],
        policy: &Policy,
    ) -> Result<(Shell, Option<RouteTable>), Error> {
        let scratch = ScratchDir::create(folder.join("scratch"))?;
        let hook = scratch.path().join("hook");
        fs::write(&hook, script).map_err(at(&hook))?;
        let input = &policy.input;
        let exported = output(
            Command::new(BASH)
                .current_dir(&self.root)
                .env_clear()
                .envs(input.iter())
                .env("TMPDIR", scratch.path())
                .env(CAPTURE_MARKER, "1")
                .args(["--noprofile", "--norc", "-c", CAPTURE, "bash"])
                .arg(&hook),
        )?;
        drop(scratch);
        let exported = String::from_utf8_lossy(&exported)
            .split('\0')
            .filter_map(|entry| entry.split_once('='))
            .map(|(key, value)| (key.to_owned(), value.to_owned()))
            .collect::<EnvMap>();
        let routes = exported
            .get(ROUTES_ENV)
            .and_then(|path| read::<RouteTable>(Path::new(path)));
        let path = exported
            .get(PATH)
            .ok_or_else(|| Error::Hook(self.root.clone()))?;
        let host_entries = input
            .get(PATH)
            .into_iter()
            .flat_map(|path| path.split(':'))
            .collect::<HashSet<_>>();
        let shell = Shell {
            path: path
                .split(':')
                .filter(|entry| {
                    entry.starts_with('/')
                        && *entry != "/path-not-set"
                        && !host_entries.contains(*entry)
                })
                .map(str::to_owned)
                .collect(),
            variables: exported
                .into_iter_owned()
                .filter(|(key, value)| {
                    identifier(key)
                        && !BOOKKEEPING.contains(&key.as_str())
                        && input.get(key) != Some(value)
                })
                .collect(),
        };
        Ok((shell, routes))
    }

    fn command(&self, program: &str, env: &EnvMap) -> Command {
        let mut command = Command::new(program);
        command
            .current_dir(&self.root)
            .env_clear()
            .envs(clean_env(env));
        command
    }

    fn sources(&self, watches: Vec<PathBuf>, env: &EnvMap, policy: &Policy) -> Sources {
        let tracked =
            output(
                self.command(GIT, env)
                    .args(["ls-files", "-z", "--", "*toolchain.toml"]),
            )
            .unwrap_or_default();
        let files = tracked
            .split(|byte| *byte == 0)
            .filter(|path| !path.is_empty())
            .map(|path| self.root.join(Path::new(OsStr::from_bytes(path))))
            .chain(
                ["flake.nix", "flake.lock"]
                    .into_iter()
                    .map(|path| self.root.join(path)),
            )
            .map(|path| {
                let stamp = FileStamp::read(&path);
                (path, stamp)
            })
            .collect();
        Sources {
            input: policy.input.clone(),
            files,
            watches: BTreeMap::new(),
        }
        .routed(&self.root, watches)
    }
}

// --- [RETENTION] -----------------------------------------------------------------------

fn checkout_root(checkout: &Path) -> Option<PathBuf> {
    fs::read(checkout.join(ROOT_FILE))
        .ok()
        .filter(|bytes| !bytes.is_empty())
        .map(|bytes| PathBuf::from(OsStr::from_bytes(&bytes)))
}

fn latest_activity(folder: &Path) -> Option<Duration> {
    [folder.join(USED_FILE), folder.join("lock")]
        .into_iter()
        .filter_map(|path| fs::symlink_metadata(path).ok())
        .map(|meta| metadata_age(&meta))
        .min()
}

fn retire(folder: &Path) -> Result<(), Error> {
    output(
        Command::new(NIX)
            .args(["profile", "wipe-history", "--profile"])
            .arg(folder.join("profile")),
    )
    .map(drop)
}

pub(crate) fn prune(cache: &Path, policy: &Policy) -> Result<(), Error> {
    let remove = |path: &Path| fs::remove_dir_all(path).map_err(at(path)).err();
    let failures = folders(cache)
        .into_iter()
        .flat_map(|checkout| {
            if checkout_root(&checkout).is_some_and(|root| !root.join("flake.nix").is_file()) {
                remove(&checkout).into_iter().collect::<Vec<_>>()
            } else {
                let failed = folders(&checkout)
                    .into_iter()
                    .filter(|folder| latest_activity(folder).is_none_or(|last| last >= policy.idle))
                    .filter_map(|folder| remove(&folder))
                    .collect::<Vec<_>>();
                failed
                    .into_iter()
                    .chain(
                        folders(&checkout)
                            .is_empty()
                            .then(|| remove(&checkout))
                            .flatten(),
                    )
                    .collect()
            }
        })
        .collect::<Vec<_>>();
    if failures.is_empty() {
        Ok(())
    } else {
        Err(Error::Prune(failures))
    }
}
