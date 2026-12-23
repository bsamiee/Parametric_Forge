// --- [IMPORTS] -------------------------------------------------------------------------

use std::collections::{BTreeMap, BTreeSet, HashSet};
use std::ffi::OsStr;
use std::fmt;
use std::fs::{self, File, OpenOptions, TryLockError};
use std::hash::Hash;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, Instant};

use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};
use siphasher::sip128::{Hasher128, SipHasher24};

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
const FLAKE: [&str; 2] = ["flake.nix", "flake.lock"];
const PROFILE: &str = "profile";
const RECORD: &str = "shell.json";
const ROUTES: &str = "routes.json";
const ROOT_FILE: &str = "root";
const USED_FILE: &str = "used";
const CAPTURE_MARKER: &str = "_FLAKENV_CAPTURE";
const DECLARATION: &str = "_FLAKENV_ROUTES";

const DEFAULT_RETRY: Duration = Duration::from_mins(5);
const DEFAULT_IDLE: Duration = Duration::from_hours(24 * 14);
const USED_TOUCH_INTERVAL: Duration = Duration::from_hours(1);

const CAPTURE: &str = r#"source "$1" </dev/null >&2 && exec env -0"#;

const INHERITED: &[&str] = &["HOME", "LANG", "LOGNAME", "USER"];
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
    DECLARATION,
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
pub(crate) struct Caller<'a> {
    env: &'a EnvMap,
    input: EnvMap,
    pub(crate) retry: Duration,
    idle: Duration,
}

impl<'a> From<&'a EnvMap> for Caller<'a> {
    fn from(env: &'a EnvMap) -> Self {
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
            env,
            input: env
                .iter()
                .filter(|(key, _)| {
                    INHERITED.contains(&key.as_str())
                        || key.starts_with("XDG_") && key.ends_with("_HOME")
                })
                .map(|(key, value)| (key.clone(), value.clone()))
                .chain([(PATH.to_owned(), host_path.to_owned())])
                .collect(),
            retry: secs("FLAKENV_RETRY_SECS", DEFAULT_RETRY),
            idle: secs("FLAKENV_IDLE_SECS", DEFAULT_IDLE),
        }
    }
}

impl Caller<'_> {
    fn command(&self, program: impl AsRef<OsStr>, root: &Path) -> Command {
        let mut command = Command::new(program);
        command
            .current_dir(root)
            .env_clear()
            .envs(self.env.iter().filter(|(key, _)| !key.starts_with("GIT_")));
        command
    }
}

#[derive(Debug)]
pub(crate) struct Checkout {
    pub(crate) root: PathBuf,
    cache: PathBuf,
}

#[derive(Debug, Default, PartialEq, Eq, Deserialize, Serialize)]
#[serde(transparent)]
struct Routes(BTreeMap<String, Vec<PathBuf>>);

impl Routes {
    fn attr(&self, folder: &Path) -> String {
        self.0
            .iter()
            .flat_map(|(attr, prefixes)| prefixes.iter().map(move |prefix| (attr, prefix)))
            .filter(|(_, prefix)| folder.starts_with(prefix))
            .max_by_key(|(_, prefix)| prefix.components().count())
            .map_or_else(|| DEFAULT.to_owned(), |(attr, _)| attr.clone())
    }
}

#[derive(Debug, Default, PartialEq, Eq, Deserialize, Serialize)]
#[serde(default)]
struct Declaration {
    routes: Routes,
    route_watches: Vec<PathBuf>,
    route_probes: Vec<PathBuf>,
    entry_watches: Vec<PathBuf>,
    entry_probes: Vec<PathBuf>,
    inputs: Vec<String>,
    caches: BTreeMap<String, String>,
}

impl Declaration {
    fn route(&self, root: &Path) -> u128 {
        let flake = FLAKE.map(|file| content(root, Path::new(file)));
        digest(&(flake, stamp(root, &self.route_watches, &self.route_probes)))
    }

    fn entry(&self, root: &Path) -> u128 {
        stamp(root, &self.entry_watches, &self.entry_probes)
    }
}

#[derive(Debug, Deserialize, Serialize)]
struct Sources {
    input: EnvMap,
    declared: Declaration,
    route: u128,
    entry: u128,
    untracked: BTreeSet<PathBuf>,
}

#[derive(Debug, Deserialize, Serialize)]
pub(crate) struct Built {
    profile: PathBuf,
    sources: Sources,
    shell: Shell,
}

impl Built {
    fn read(folder: &Path) -> Option<Self> {
        read::<Self>(&folder.join(RECORD)).filter(|built| built.profile.exists())
    }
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

fn age(path: &Path) -> Option<Duration> {
    fs::symlink_metadata(path)
        .and_then(|meta| meta.modified())
        .ok()
        .map(|time| time.elapsed().unwrap_or_default())
}

fn cache_key(root: &Path) -> String {
    let program = std::env::current_exe().and_then(fs::canonicalize).ok();
    let key = digest(&(program, root));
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
    format!("{slug}-{key:032x}")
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

fn lock_path(shell: &Path) -> PathBuf {
    shell.with_added_extension("lock")
}

fn open_lock(path: &Path) -> Result<File, Error> {
    OpenOptions::new()
        .create(true)
        .truncate(false)
        .write(true)
        .open(path)
        .map_err(at(path))
}

// --- [STAMPS] --------------------------------------------------------------------------

fn digest(value: &impl Hash) -> u128 {
    let mut hasher = SipHasher24::new();
    value.hash(&mut hasher);
    hasher.finish128().as_u128()
}

fn destination(root: &Path, path: &Path) -> Option<PathBuf> {
    let target = fs::canonicalize(path).ok()?;
    Some(
        target
            .strip_prefix(root)
            .map_or_else(|_| target.clone(), Path::to_path_buf),
    )
}

fn content(root: &Path, path: &Path) -> Option<u128> {
    let path = root.join(path);
    let kind = fs::symlink_metadata(&path).ok()?.file_type();
    Some(if kind.is_dir() {
        digest(
            &fs::read_dir(&path)
                .ok()?
                .flatten()
                .map(|entry| (entry.file_name(), content(root, &entry.path())))
                .collect::<BTreeMap<_, _>>(),
        )
    } else {
        let target = kind.is_symlink().then(|| destination(root, &path));
        digest(&(target, fs::read(&path).ok()))
    })
}

fn stamp(root: &Path, watches: &[PathBuf], probes: &[PathBuf]) -> u128 {
    let contents = watches.iter().map(|path| content(root, path));
    let targets = probes
        .iter()
        .map(|path| destination(root, &root.join(path)));
    digest(&(contents.collect::<Vec<_>>(), targets.collect::<Vec<_>>()))
}

// --- [CHECKOUT] ------------------------------------------------------------------------

impl Checkout {
    pub(crate) fn find(cwd: &Path, within: Option<&Path>, cache: &Path) -> Option<Self> {
        let root = cwd
            .ancestors()
            .take_while(|dir| within.is_none_or(|top| dir.starts_with(top)))
            .find(|dir| FLAKE.iter().all(|file| dir.join(file).is_file()))?;
        Some(Self {
            root: root.to_path_buf(),
            cache: cache.join(cache_key(root)),
        })
    }

    fn relative<'a>(&self, cwd: &'a Path) -> &'a Path {
        cwd.strip_prefix(&self.root)
            .unwrap_or_else(|_| Path::new(""))
    }

    pub(crate) fn attr(&self, cwd: &Path) -> String {
        read::<Routes>(&self.cache.join(ROUTES))
            .unwrap_or_default()
            .attr(self.relative(cwd))
    }

    pub(crate) fn folder(&self, attr: &str) -> PathBuf {
        self.cache.join(attr)
    }

    fn lock(&self, attr: &str) -> Result<File, Error> {
        fs::create_dir_all(&self.cache).map_err(at(&self.cache))?;
        open_lock(&lock_path(&self.folder(attr)))
    }

    fn matches(&self, sources: &Sources, caller: &Caller<'_>) -> bool {
        sources.input == caller.input
            && sources.route == sources.declared.route(&self.root)
            && sources.entry == sources.declared.entry(&self.root)
            && (sources.untracked.is_empty()
                || sources.untracked == self.untracked(&sources.declared, caller))
    }

    fn untracked(&self, declared: &Declaration, caller: &Caller<'_>) -> BTreeSet<PathBuf> {
        output(
            caller
                .command(GIT, &self.root)
                .args(["ls-files", "--others", "--exclude-standard", "-z", "--"])
                .args(FLAKE)
                .args(declared.route_watches.iter().chain(&declared.route_probes)),
        )
        .unwrap_or_default()
        .split(|byte| *byte == 0)
        .filter(|path| !path.is_empty())
        .map(|path| PathBuf::from(OsStr::from_bytes(path)))
        .collect()
    }

    fn record_use(&self, attr: &str, built: &Built) {
        let marker = self.folder(attr).join(USED_FILE);
        _ = age(&marker)
            .is_none_or(|age| age >= USED_TOUCH_INTERVAL)
            .then(|| File::create(&marker));
        let table = self.cache.join(ROUTES);
        let routes = &built.sources.declared.routes;
        _ = (read::<Routes>(&table).as_ref() != Some(routes)).then(|| write(&table, routes));
    }

    fn current(&self, attr: &str, caller: &Caller<'_>) -> Option<Built> {
        Built::read(&self.folder(attr))
            .filter(|built| self.matches(&built.sources, caller))
            .inspect(|built| self.record_use(attr, built))
    }

    fn failure(&self, attr: &str, within: Duration, caller: &Caller<'_>) -> Option<String> {
        let lock = lock_path(&self.folder(attr));
        age(&lock)
            .filter(|age| *age < within)
            .and_then(|_| read::<Failure>(&lock))
            .filter(|failure| self.matches(&failure.sources, caller))
            .map(|failure| failure.error)
    }

    fn missing(&self, attr: &str, reason: MissingReason) -> Error {
        Error::Missing {
            root: self.root.clone(),
            attr: attr.to_owned(),
            reason,
        }
    }

    pub(crate) fn status(&self, attr: &str, caller: &Caller<'_>) -> (ShellState, Option<String>) {
        let state = match Built::read(&self.folder(attr)) {
            Some(built) if self.matches(&built.sources, caller) => ShellState::Current,
            Some(_) => ShellState::Stale,
            None => ShellState::Missing,
        };
        (state, self.failure(attr, caller.retry, caller))
    }

    // --- [SELECTION]

    pub(crate) fn serve(&self, attr: &str, caller: &Caller<'_>) -> Result<Shell, Error> {
        let built = self.current(attr, caller).map_or_else(
            || {
                let held = Built::read(&self.folder(attr));
                match (held, self.failure(attr, caller.retry, caller)) {
                    (None, None) if self.evaluated(attr).is_some() => {
                        self.build(attr, false, caller)
                    }
                    (held, None) => {
                        self.detach(attr, caller);
                        held.ok_or_else(|| self.missing(attr, MissingReason::Building))
                    }
                    (held, Some(error)) => {
                        held.ok_or_else(|| self.missing(attr, MissingReason::Failed(error)))
                    }
                }
            },
            Ok,
        )?;
        self.dispatch(attr, built, caller)
    }

    pub(crate) fn wait(
        &self,
        cwd: &Path,
        choice: Option<&str>,
        caller: &Caller<'_>,
    ) -> Result<(String, Shell), Error> {
        let first = choice.map_or_else(|| self.route(cwd, caller), |attr| Ok(attr.to_owned()))?;
        let built = self.fresh(&first, caller)?;
        let routed = choice.map_or_else(
            || built.sources.declared.routes.attr(self.relative(cwd)),
            str::to_owned,
        );
        let built = if routed == first {
            built
        } else {
            self.fresh(&routed, caller)?
        };
        self.dispatch(&routed, built, caller)
            .map(|shell| (routed, shell))
    }

    fn route(&self, cwd: &Path, caller: &Caller<'_>) -> Result<String, Error> {
        if cwd == self.root || self.cache.join(ROUTES).exists() {
            Ok(self.attr(cwd))
        } else {
            let json = output(caller.command(NIX, &self.root).args([
                "eval",
                "--json",
                "--no-update-lock-file",
                ".#lib.devEnvRoutes",
            ]))?;
            let declared = serde_json::from_slice::<Declaration>(&json)?;
            Ok(declared.routes.attr(self.relative(cwd)))
        }
    }

    fn fresh(&self, attr: &str, caller: &Caller<'_>) -> Result<Built, Error> {
        self.current(attr, caller)
            .map_or_else(|| self.build(attr, false, caller), Ok)
    }

    fn dispatch(&self, attr: &str, built: Built, caller: &Caller<'_>) -> Result<Shell, Error> {
        let inputs = &built.sources.declared.inputs;
        let stated = inputs
            .iter()
            .filter_map(|key| Some((key.clone(), caller.env.get(key)?.clone())))
            .filter(|(_, value)| !value.is_empty())
            .collect::<Vec<_>>();
        if stated.is_empty() {
            Ok(built.shell)
        } else {
            let input = caller.input.clone().into_iter_owned().chain(stated);
            output(
                caller
                    .command(NIX, &self.root)
                    .arg("print-dev-env")
                    .arg(&built.profile),
            )
            .and_then(|script| self.capture(attr, &script, &input.collect()))
            .map(|(shell, _)| shell)
        }
    }

    // --- [REFRESH]

    fn detach(&self, attr: &str, caller: &Caller<'_>) {
        _ = self
            .lock(attr)
            .ok()
            .filter(|lock| lock.try_lock().is_ok())
            .map(|lock| {
                caller
                    .command(std::env::current_exe()?, &self.root)
                    .args(["refresh", attr])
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
        caller: &Caller<'_>,
    ) -> Result<Built, Error> {
        let started = Instant::now();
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
        self.refresh(attr, force, started.elapsed(), caller)
    }

    pub(crate) fn refresh(
        &self,
        attr: &str,
        force: bool,
        joined: Duration,
        caller: &Caller<'_>,
    ) -> Result<Built, Error> {
        let settled = || {
            self.current(attr, caller).map(Ok).or_else(|| {
                self.failure(attr, joined, caller)
                    .map(|error| Err(self.missing(attr, MissingReason::Failed(error))))
            })
        };
        (!force)
            .then(settled)
            .flatten()
            .unwrap_or_else(|| self.rebuild(attr, force, caller))
    }

    fn evaluated(&self, attr: &str) -> Option<Built> {
        self.cache
            .parent()
            .map(folders)
            .into_iter()
            .flatten()
            .filter_map(|checkout| Built::read(&checkout.join(attr)))
            .find(|Built { sources, .. }| {
                sources.untracked.is_empty() && sources.route == sources.declared.route(&self.root)
            })
    }

    fn rebuild(&self, attr: &str, force: bool, caller: &Caller<'_>) -> Result<Built, Error> {
        let folder = self.folder(attr);
        let lock = lock_path(&folder);
        let link = folder.join(PROFILE);
        fs::create_dir_all(&folder).map_err(at(&folder))?;
        write_bytes(
            &self.cache.join(ROOT_FILE),
            self.root.as_os_str().as_bytes(),
        )?;
        fs::write(&lock, "").map_err(at(&lock))?;
        let held = (!force).then(|| self.evaluated(attr)).flatten();
        let (installable, before) = held.map_or_else(
            || {
                eprintln!(
                    "flakenv: building environment of {} ({attr})",
                    self.root.display()
                );
                let declared = Built::read(&folder).map_or_default(|built| built.sources.declared);
                let before = self.sources(declared, None, caller);
                (PathBuf::from(format!(".#{attr}")), before)
            },
            |built| (built.profile, built.sources),
        );
        let evaluates = !installable.is_absolute();
        let captured = output(
            caller
                .command(NIX, &self.root)
                .args(["print-dev-env", "--no-update-lock-file", "--profile"])
                .arg(&link)
                .arg(installable),
        )
        .and_then(|script| self.capture(attr, &script, &caller.input))
        .and_then(|(shell, declared)| {
            let moved = before.route != before.declared.route(&self.root);
            let route = (moved || declared == before.declared).then_some(before.route);
            let sources = self.sources(declared, route, caller);
            let untracked = if evaluates {
                self.untracked(&sources.declared, caller)
            } else {
                BTreeSet::new()
            };
            let built = Built {
                profile: fs::canonicalize(&link).map_err(at(&link))?,
                sources: Sources {
                    untracked,
                    ..sources
                },
                shell,
            };
            write(&folder.join(RECORD), &built).map(|()| built)
        });
        match captured {
            Err(error) => {
                let failure = Failure {
                    error: error.to_string(),
                    sources: before,
                };
                _ = serde_json::to_vec(&failure).map(|bytes| fs::write(&lock, bytes));
                Err(error)
            }
            Ok(built) => {
                for path in &built.sources.untracked {
                    eprintln!(
                        "flakenv: Nix cannot read {} until Git tracks it",
                        path.display()
                    );
                }
                self.record_use(attr, &built);
                Ok(built)
            }
        }
    }

    fn sources(&self, declared: Declaration, route: Option<u128>, caller: &Caller<'_>) -> Sources {
        Sources {
            input: caller.input.clone(),
            route: route.unwrap_or_else(|| declared.route(&self.root)),
            entry: declared.entry(&self.root),
            untracked: BTreeSet::new(),
            declared,
        }
    }

    fn capture(
        &self,
        attr: &str,
        script: &[u8],
        input: &EnvMap,
    ) -> Result<(Shell, Declaration), Error> {
        let scratch = ScratchDir::create(
            self.folder(attr)
                .join(format!("scratch-{}", std::process::id())),
        )?;
        let hook = scratch.path().join("hook");
        fs::write(&hook, script).map_err(at(&hook))?;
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
        let declaration = exported
            .get(DECLARATION)
            .and_then(|path| read::<Declaration>(Path::new(path)))
            .unwrap_or_default();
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
        Ok((shell, declaration))
    }
}

// --- [RETENTION] -----------------------------------------------------------------------

fn checkout_root(checkout: &Path) -> Option<PathBuf> {
    fs::read(checkout.join(ROOT_FILE))
        .ok()
        .filter(|bytes| !bytes.is_empty())
        .map(|bytes| PathBuf::from(OsStr::from_bytes(&bytes)))
}

fn retire_shell(shell: &Path, gone: bool, caller: &Caller<'_>) -> Result<(), Error> {
    let marker = lock_path(shell);
    let idle = [shell.join(USED_FILE), marker.clone()]
        .iter()
        .filter_map(|path| age(path))
        .min()
        .is_none_or(|last| last >= caller.idle);
    let lock = open_lock(&marker)?;
    match lock.try_lock() {
        Err(TryLockError::WouldBlock) => Ok(()),
        Err(TryLockError::Error(source)) => Err(at(&marker)(source)),
        Ok(()) if gone || idle => fs::remove_dir_all(shell).map_err(at(shell)),
        Ok(()) => {
            let link = shell.join(PROFILE);
            Built::read(shell)
                .filter(|built| fs::canonicalize(&link).is_ok_and(|path| path == built.profile))
                .map_or(Ok(()), |_| {
                    output(
                        Command::new(NIX)
                            .args(["profile", "wipe-history", "--profile"])
                            .arg(&link),
                    )
                    .map(drop)
                })
        }
    }
}

fn retire_checkout(checkout: &Path, caller: &Caller<'_>) -> Vec<Error> {
    let gone = checkout_root(checkout).is_some_and(|root| !root.join("flake.nix").is_file());
    let mut failures = folders(checkout)
        .iter()
        .filter_map(|shell| retire_shell(shell, gone, caller).err())
        .collect::<Vec<_>>();
    failures.extend(
        folders(checkout)
            .is_empty()
            .then(|| fs::remove_dir_all(checkout).map_err(at(checkout)).err())
            .flatten(),
    );
    failures
}

fn retire_caches(cache: &Path) -> Vec<Error> {
    let live = folders(cache)
        .iter()
        .flat_map(|checkout| folders(checkout))
        .filter_map(|shell| Built::read(&shell))
        .flat_map(|Built { sources, shell, .. }| {
            sources
                .declared
                .caches
                .into_iter()
                .filter_map(move |(variable, retire)| {
                    Some((PathBuf::from(shell.variables.get(&variable)?), retire))
                })
        })
        .collect::<BTreeMap<_, _>>();
    live.iter()
        .filter_map(|(held, retire)| Some((held.parent()?, retire)))
        .collect::<BTreeMap<_, _>>()
        .into_iter()
        .flat_map(|(family, retire)| {
            folders(family)
                .into_iter()
                .map(move |partition| (partition, retire))
        })
        .filter(|(partition, _)| !live.contains_key(partition))
        .filter_map(|(partition, retire)| {
            output(
                Command::new(BASH)
                    .args(["--noprofile", "--norc", "-c", retire, "retire"])
                    .arg(partition),
            )
            .err()
        })
        .collect()
}

pub(crate) fn prune(cache: &Path, caller: &Caller<'_>) -> Result<(), Error> {
    let mut failures = folders(cache)
        .iter()
        .flat_map(|checkout| retire_checkout(checkout, caller))
        .collect::<Vec<_>>();
    failures.extend(retire_caches(cache));
    if failures.is_empty() {
        Ok(())
    } else {
        Err(Error::Prune(failures))
    }
}
