// --- [IMPORTS] -------------------------------------------------------------------------

use std::collections::{BTreeMap, HashSet};
use std::ffi::OsStr;
use std::fs::{self, File, Metadata, OpenOptions, TryLockError};
use std::hash::Hash;
use std::iter;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, Instant, SystemTime};

use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};
use siphasher::sip128::{Hasher128, SipHasher24};

use crate::Error;
use crate::env::{EnvMap, PATH, Shell, identifier};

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

#[derive(Debug, Default, Clone, PartialEq, Eq, Deserialize, Serialize)]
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

#[derive(Debug, Default, Clone, PartialEq, Eq, Deserialize, Serialize)]
#[serde(default)]
struct Declaration {
    routes: Routes,
    route_watches: Vec<PathBuf>,
    route_probes: Vec<PathBuf>,
    entry_probes: Vec<PathBuf>,
    inputs: Vec<String>,
    caches: BTreeMap<String, String>,
}

#[derive(Debug, Default, PartialEq, Eq, Deserialize, Serialize)]
#[serde(default)]
struct Sources {
    input: EnvMap,
    declared: Declaration,
    route: u128,
    entry: u128,
}

#[derive(Debug, Default, Deserialize, Serialize)]
#[serde(default)]
pub(crate) struct Built {
    profile: PathBuf,
    script: String,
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
    fn create() -> Result<Self, Error> {
        let path = std::env::temp_dir().join(format!("{}-{}", env!("CARGO_PKG_NAME"), unique()));
        _ = fs::remove_dir_all(&path);
        fs::create_dir_all(&path).map_err(at(&path))?;
        Ok(Self(path))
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

fn unique() -> String {
    let seq = TEMP_SEQ.fetch_add(1, Ordering::Relaxed);
    format!("{}.{seq}", std::process::id())
}

fn read<T: DeserializeOwned>(path: &Path) -> Option<T> {
    serde_json::from_slice(&fs::read(path).ok()?).ok()
}

fn write_bytes(path: &Path, bytes: &[u8]) -> Result<(), Error> {
    let draft = path.with_added_extension(unique());
    fs::write(&draft, bytes)
        .and_then(|()| fs::rename(&draft, path))
        .inspect_err(|_| _ = fs::remove_file(&draft))
        .map_err(at(path))
}

fn age(path: &Path) -> Option<Duration> {
    fs::symlink_metadata(path)
        .and_then(|meta| meta.modified())
        .ok()
        .map(|time| time.elapsed().unwrap_or_default())
}

fn cache_key(root: &Path) -> String {
    let program = std::env::current_exe().and_then(fs::canonicalize).ok();
    let name = root.file_name().unwrap_or_default().display();
    format!("{name}-{:032x}", digest(&(program, root)))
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
    fs::canonicalize(root.join(path)).ok().map(|target| {
        target
            .strip_prefix(root)
            .map_or_else(|_| target.clone(), Path::to_path_buf)
    })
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

fn installation(root: &Path, path: &Path) -> Option<(PathBuf, Option<SystemTime>)> {
    let target = fs::canonicalize(root.join(path)).ok()?;
    let file = fs::metadata(&target).ok().filter(Metadata::is_file);
    Some((target, file.and_then(|meta| meta.modified().ok())))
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

    fn route_stamp(&self, declared: &Declaration) -> u128 {
        let watches = declared.route_watches.iter();
        let probes = declared.route_probes.iter();
        digest(&(
            FLAKE.map(|file| content(&self.root, Path::new(file))),
            digest(&(
                watches
                    .map(|path| content(&self.root, path))
                    .collect::<Vec<_>>(),
                probes
                    .map(|path| destination(&self.root, path))
                    .collect::<Vec<_>>(),
            )),
        ))
    }

    fn sources(&self, declared: Declaration, caller: &Caller<'_>) -> Sources {
        let probes = declared.entry_probes.iter();
        Sources {
            input: caller.input.clone(),
            route: self.route_stamp(&declared),
            entry: digest(
                &probes
                    .map(|path| installation(&self.root, path))
                    .collect::<Vec<_>>(),
            ),
            declared,
        }
    }

    fn matches(&self, sources: &Sources, caller: &Caller<'_>) -> bool {
        *sources == self.sources(sources.declared.clone(), caller)
    }

    pub(crate) fn source(&self, caller: &Caller<'_>) -> Result<String, Error> {
        let git = |args: &[&str]| {
            let mut command = caller.command(GIT, &self.root);
            command.args(args);
            command
        };
        output(&mut git(&[
            "rev-parse",
            "--path-format=absolute",
            "--git-path",
            "index",
        ]))
        .map_or_else(
            |_| Ok(String::new()),
            |held| {
                let scratch = ScratchDir::create()?;
                let index = scratch.0.join("index");
                _ = fs::copy(OsStr::from_bytes(held.trim_ascii_end()), &index);
                let author = ["AUTHOR", "COMMITTER"].into_iter().flat_map(|role| {
                    let name = env!("CARGO_PKG_NAME");
                    [("NAME", name), ("EMAIL", name), ("DATE", "@0 +0000")]
                        .map(|(part, value)| (format!("GIT_{role}_{part}"), value))
                });
                let git = |args: &[&str]| {
                    output(git(args).env("GIT_INDEX_FILE", &index).envs(author.clone()))
                        .map(|text| String::from_utf8_lossy(text.trim_ascii_end()).into_owned())
                };
                _ = git(&["add", "--all", "--ignore-errors"]);
                git(&["write-tree"])
                    .and_then(|tree| git(&["commit-tree", "-m", "", &tree]))
                    .map(|commit| format!("?rev={commit}"))
            },
        )
    }

    fn record_use(&self, attr: &str, built: &Built) {
        let marker = self.folder(attr).join(USED_FILE);
        _ = age(&marker)
            .is_none_or(|age| age >= USED_TOUCH_INTERVAL)
            .then(|| File::create(&marker));
        let table = self.cache.join(ROUTES);
        let routes = &built.sources.declared.routes;
        _ = (read::<Routes>(&table).as_ref() != Some(routes))
            .then(|| serde_json::to_vec(routes).map(|bytes| write_bytes(&table, &bytes)));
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

    fn failed(&self, attr: &str, error: String) -> Error {
        Error::Failed {
            root: self.root.clone(),
            attr: attr.to_owned(),
            error,
        }
    }

    pub(crate) fn status(&self, attr: &str, caller: &Caller<'_>) -> (&'static str, Option<String>) {
        let state = match Built::read(&self.folder(attr)) {
            Some(built) if self.matches(&built.sources, caller) => "current",
            Some(_) => "stale",
            None => "missing",
        };
        (state, self.failure(attr, caller.retry, caller))
    }

    // --- [SELECTION]

    pub(crate) fn serve(&self, attr: &str, caller: &Caller<'_>) -> Result<Shell, Error> {
        self.current(attr, caller)
            .map_or_else(|| self.serve_stale(attr, caller), Ok)
            .and_then(|built| self.dispatch(built, caller))
    }

    fn serve_stale(&self, attr: &str, caller: &Caller<'_>) -> Result<Built, Error> {
        let held = Built::read(&self.folder(attr));
        let claim = || self.lock(attr).ok().filter(|lock| lock.try_lock().is_ok());
        match (held, self.failure(attr, caller.retry, caller)) {
            (Some(held), failure) => {
                _ = failure
                    .is_none()
                    .then(claim)
                    .flatten()
                    .map(|lock| self.detach(attr, lock, caller));
                Ok(held)
            }
            (None, Some(error)) => Err(self.failed(attr, error)),
            (None, None) => claim()
                .and_then(|lock| {
                    let adopted = self.adopt(attr, caller);
                    _ = adopted.is_none().then(|| self.detach(attr, lock, caller));
                    adopted
                })
                .ok_or_else(|| Error::Building {
                    root: self.root.clone(),
                    attr: attr.to_owned(),
                }),
        }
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
        self.dispatch(built, caller).map(|shell| (routed, shell))
    }

    fn route(&self, cwd: &Path, caller: &Caller<'_>) -> Result<String, Error> {
        if cwd == self.root || self.cache.join(ROUTES).exists() {
            Ok(self.attr(cwd))
        } else {
            let json = output(
                caller
                    .command(NIX, &self.root)
                    .args(["eval", "--json", "--no-update-lock-file"])
                    .arg(format!(".{}#lib.devEnvRoutes", self.source(caller)?)),
            )?;
            let declared = serde_json::from_slice::<Declaration>(&json)?;
            Ok(declared.routes.attr(self.relative(cwd)))
        }
    }

    fn fresh(&self, attr: &str, caller: &Caller<'_>) -> Result<Built, Error> {
        self.current(attr, caller)
            .map_or_else(|| self.build(attr, false, caller), Ok)
    }

    fn dispatch(&self, built: Built, caller: &Caller<'_>) -> Result<Shell, Error> {
        let stated = (built.sources.declared.inputs.iter())
            .filter_map(|key| Some((key.clone(), caller.env.get(key)?.clone())))
            .filter(|(_, value)| !value.is_empty())
            .collect::<Vec<_>>();
        if stated.is_empty() {
            Ok(built.shell)
        } else {
            let input = caller.input.clone().into_iter_owned().chain(stated);
            self.capture(&built.script, &input.collect())
                .map(|(shell, _)| shell)
        }
    }

    // --- [REFRESH]

    fn detach(&self, attr: &str, lock: File, caller: &Caller<'_>) -> std::io::Result<Child> {
        caller
            .command(std::env::current_exe()?, &self.root)
            .args(["refresh", attr])
            .stdin(lock)
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .process_group(0)
            .spawn()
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
                    .map(|error| Err(self.failed(attr, error)))
            })
        };
        let adopted = || self.adopt(attr, caller).map(Ok);
        (!force)
            .then(|| settled().or_else(adopted))
            .flatten()
            .unwrap_or_else(|| self.evaluate(attr, caller))
    }

    fn adopt(&self, attr: &str, caller: &Caller<'_>) -> Option<Built> {
        self.cache
            .parent()
            .map(folders)
            .into_iter()
            .flatten()
            .filter_map(|checkout| Built::read(&checkout.join(attr)))
            .find(|Built { sources, .. }| sources.route == self.route_stamp(&sources.declared))
            .and_then(|built| {
                let route = built.sources.route;
                self.enter(attr, &built.profile, |_| route, caller).ok()
            })
    }

    fn evaluate(&self, attr: &str, caller: &Caller<'_>) -> Result<Built, Error> {
        eprintln!(
            "flakenv: building environment of {} ({attr})",
            self.root.display()
        );
        let held = Built::read(&self.folder(attr));
        let before = self.sources(held.map_or_default(|built| built.sources.declared), caller);
        self.source(caller)
            .and_then(|source| {
                let route = |declared: &Declaration| {
                    (*declared != before.declared)
                        .then(|| self.route_stamp(declared))
                        .filter(|_| self.source(caller).is_ok_and(|now| now == source))
                        .unwrap_or(before.route)
                };
                self.enter(attr, format!(".{source}#{attr}"), route, caller)
            })
            .inspect_err(|error| {
                let failure = Failure {
                    error: error.to_string(),
                    sources: before,
                };
                _ = serde_json::to_vec(&failure)
                    .map(|bytes| fs::write(lock_path(&self.folder(attr)), bytes));
            })
    }

    fn enter(
        &self,
        attr: &str,
        installable: impl AsRef<OsStr>,
        route: impl FnOnce(&Declaration) -> u128,
        caller: &Caller<'_>,
    ) -> Result<Built, Error> {
        let folder = self.folder(attr);
        let link = folder.join(PROFILE);
        fs::create_dir_all(&folder).map_err(at(&folder))?;
        write_bytes(
            &self.cache.join(ROOT_FILE),
            self.root.as_os_str().as_bytes(),
        )?;
        let script = output(
            caller
                .command(NIX, &self.root)
                .args(["print-dev-env", "--no-update-lock-file", "--profile"])
                .arg(&link)
                .arg(installable),
        )?;
        let script = String::from_utf8_lossy(&script).into_owned();
        let (shell, declared) = self.capture(&script, &caller.input)?;
        let built = Built {
            profile: fs::canonicalize(&link).map_err(at(&link))?,
            script,
            sources: Sources {
                route: route(&declared),
                ..self.sources(declared, caller)
            },
            shell,
        };
        write_bytes(&folder.join(RECORD), &serde_json::to_vec(&built)?)?;
        let lock = lock_path(&folder);
        fs::write(&lock, "").map_err(at(&lock))?;
        self.record_use(attr, &built);
        Ok(built)
    }

    fn capture(&self, script: &str, input: &EnvMap) -> Result<(Shell, Declaration), Error> {
        let scratch = ScratchDir::create()?;
        let hook = scratch.0.join("hook");
        fs::write(&hook, script).map_err(at(&hook))?;
        let exported = output(
            Command::new(BASH)
                .current_dir(&self.root)
                .env_clear()
                .envs(input.iter())
                .env("TMPDIR", &scratch.0)
                .env(CAPTURE_MARKER, "1")
                .args(["--noprofile", "--norc", "-c", CAPTURE, "bash"])
                .arg(&hook),
        )?;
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

fn idle(paths: impl IntoIterator<Item = PathBuf>, caller: &Caller<'_>) -> bool {
    let last = paths.into_iter().filter_map(|path| age(&path)).min();
    last.is_none_or(|last| last >= caller.idle)
}

fn retire_shell(shell: &Path, gone: bool, caller: &Caller<'_>) -> Result<(), Error> {
    let marker = lock_path(shell);
    let unused = idle([shell.join(USED_FILE), marker.clone()], caller);
    let lock = open_lock(&marker)?;
    match lock.try_lock() {
        Err(TryLockError::WouldBlock) => Ok(()),
        Err(TryLockError::Error(source)) => Err(at(&marker)(source)),
        Ok(()) if gone || unused => fs::remove_dir_all(shell).map_err(at(shell)),
        Ok(()) => {
            let link = shell.join(PROFILE);
            Built::read(shell)
                .filter(|built| fs::canonicalize(&link).is_ok_and(|path| path == built.profile))
                .map_or(Ok(()), |_| {
                    output(
                        Command::new(NIX)
                            .args(["profile", "wipe-history", "--older-than", "1d"])
                            .arg("--profile")
                            .arg(&link),
                    )
                    .map(drop)
                })
        }
    }
}

fn retire_checkout(checkout: &Path, caller: &Caller<'_>) -> Vec<Error> {
    let gone = fs::read(checkout.join(ROOT_FILE)).is_ok_and(|root| {
        !Path::new(OsStr::from_bytes(&root))
            .join("flake.nix")
            .is_file()
    });
    let emptied = || {
        (gone && folders(checkout).is_empty())
            .then(|| fs::remove_dir_all(checkout).map_err(at(checkout)).err())
            .flatten()
    };
    folders(checkout)
        .iter()
        .filter_map(|shell| retire_shell(shell, gone, caller).err())
        .chain(iter::once_with(emptied).flatten())
        .collect()
}

fn retire_caches(cache: &Path, caller: &Caller<'_>) -> Vec<Error> {
    let records = folders(cache)
        .iter()
        .flat_map(|checkout| folders(checkout))
        .filter_map(|shell| read::<Built>(&shell.join(RECORD)))
        .collect::<Vec<_>>();
    let named = records
        .iter()
        .flat_map(|built| built.shell.variables.iter())
        .map(|(_, value)| Path::new(value))
        .collect::<HashSet<_>>();
    records
        .iter()
        .flat_map(|Built { sources, shell, .. }| {
            (sources.declared.caches.iter()).filter_map(|(variable, retire)| {
                Some((Path::new(shell.variables.get(variable)?).parent()?, retire))
            })
        })
        .collect::<BTreeMap<_, _>>()
        .into_iter()
        .flat_map(|(family, retire)| {
            folders(family)
                .into_iter()
                .filter(|partition| !named.contains(partition.as_path()))
                .filter(|partition| {
                    idle(
                        folders(partition).into_iter().chain([partition.clone()]),
                        caller,
                    )
                })
                .map(move |partition| (partition, retire))
        })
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
    let failures = folders(cache)
        .iter()
        .flat_map(|checkout| retire_checkout(checkout, caller))
        .chain(iter::once_with(|| retire_caches(cache, caller)).flatten())
        .collect::<Vec<_>>();
    if failures.is_empty() {
        Ok(())
    } else {
        Err(Error::Prune(failures))
    }
}
