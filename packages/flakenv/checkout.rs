// --- [IMPORTS] -------------------------------------------------------------------------

use std::collections::{BTreeMap, BTreeSet, HashSet};
use std::ffi::OsStr;
use std::fs::{self, File, OpenOptions};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::MetadataExt;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, SystemTime};

use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};

use crate::Error;
use crate::env::{Env, PATH, Shell, identifier};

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
const CAPTURE_MARKER: &str = "_FLAKENV_CAPTURE";
const ROUTES_ENV: &str = "_FLAKENV_ROUTES";

// Default retention and refresh durations, overridable via FLAKENV_* environment variables
const DEFAULT_RENEW: Duration = Duration::from_hours(24);
const DEFAULT_RETRY: Duration = Duration::from_mins(5);
const DEFAULT_SUPERSEDED: Duration = Duration::from_hours(1);
const DEFAULT_IDLE: Duration = Duration::from_hours(24 * 14);

const CAPTURE: &str = r#"source "$1" </dev/null >&2 && exec env -0"#;

// Capture starts from the user and their XDG homes alone, so its result holds for every caller
const INHERITED: &[&str] = &["HOME", "LANG", "LOGNAME", "TERM", "USER"];
const DEFAULT_HOST_PATH: &str = "/usr/bin:/bin:/usr/sbin:/sbin:/run/current-system/sw/bin";

// Sorted Nix mkDerivation and shell bookkeeping variables no project means to export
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

const _: () = {
    const fn bytes_lt(left: &[u8], right: &[u8]) -> bool {
        match (left, right) {
            ([a, left @ ..], [b, right @ ..]) => {
                if *a == *b {
                    bytes_lt(left, right)
                } else {
                    *a < *b
                }
            }
            ([], [_, ..]) => true,
            _ => false,
        }
    }
    const fn sorted(items: &[&str]) -> bool {
        match items {
            [first, rest @ ..] => match rest {
                [second, ..] => bytes_lt(first.as_bytes(), second.as_bytes()) && sorted(rest),
                [] => true,
            },
            [] => true,
        }
    }
    assert!(
        sorted(BOOKKEEPING),
        "BOOKKEEPING must remain strictly sorted for binary_search"
    );
};

static TEMP_SEQ: AtomicU64 = AtomicU64::new(0);

// --- [MODELS] --------------------------------------------------------------------------

// Runtime timing and path policy decoded once at process entry
#[derive(Debug)]
pub(crate) struct Policy {
    pub(crate) renew: Duration,
    pub(crate) retry: Duration,
    pub(crate) superseded: Duration,
    pub(crate) idle: Duration,
    pub(crate) host_path: String,
}

impl Policy {
    pub(crate) fn from_env(env: &Env) -> Self {
        let secs = |key: &str, default: Duration| {
            env.get(key)
                .and_then(|raw| raw.parse::<u64>().ok())
                .map_or(default, Duration::from_secs)
        };
        Self {
            renew: secs("FLAKENV_RENEW_SECS", DEFAULT_RENEW),
            retry: secs("FLAKENV_RETRY_SECS", DEFAULT_RETRY),
            superseded: secs("FLAKENV_SUPERSEDED_SECS", DEFAULT_SUPERSEDED),
            idle: secs("FLAKENV_IDLE_SECS", DEFAULT_IDLE),
            host_path: env
                .get("FLAKENV_HOST_PATH")
                .filter(|path| !path.is_empty())
                .cloned()
                .unwrap_or_else(|| DEFAULT_HOST_PATH.to_owned()),
        }
    }
}

// One flake checkout and its cache folder, which holds a folder per shell
#[derive(Debug)]
pub(crate) struct Checkout {
    pub(crate) root: PathBuf,
    cache: PathBuf,
}

// Flake output `lib.devEnvRoutes`: folders served by a shell other than the default, and files evaluation reads
#[derive(Debug, Default, PartialEq, Eq, Deserialize, Serialize)]
#[serde(default)]
struct RouteTable {
    routes: BTreeMap<String, Vec<PathBuf>>,
    route_watches: Vec<PathBuf>,
}

type Stamp = (i64, i64, u64, u64);

#[derive(Debug, PartialEq, Eq, Deserialize, Serialize)]
struct Watch {
    path: PathBuf,
    stamp: Option<Stamp>,
}

#[derive(Debug, Deserialize, Serialize)]
struct Sources {
    files: Vec<Watch>,
}

#[derive(Debug, Deserialize, Serialize)]
struct Built {
    captured: SystemTime,
    sources: Sources,
    shell: Shell,
}

#[derive(Debug, Deserialize, Serialize)]
struct Failure {
    error: String,
    sources: Sources,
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

// Unique per-process temp file + atomic rename publishes a whole file without cross-shell races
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
            // Nix prints its trace first and the cause last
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

fn clean_env(env: &Env) -> impl Iterator<Item = (&String, &String)> {
    // Git hooks point these at their own repository and a temporary index
    env.iter().filter(|(key, _)| !key.starts_with("GIT_"))
}

// --- [FRESHNESS] -----------------------------------------------------------------------

fn stamp(path: &Path) -> Option<Stamp> {
    fs::metadata(path)
        .ok()
        .map(|meta| (meta.mtime(), meta.mtime_nsec(), meta.size(), meta.ino()))
}

impl Watch {
    fn new(path: PathBuf) -> Self {
        let stamp = stamp(&path);
        Self { path, stamp }
    }
}

impl Sources {
    fn current(&self) -> bool {
        self.files
            .iter()
            .all(|watch| watch.stamp == stamp(&watch.path))
    }
}

impl Failure {
    fn held(folder: &Path, retry: Duration) -> Option<Self> {
        let lock = folder.join("lock");
        (age(&lock) < retry)
            .then(|| read::<Self>(&lock))?
            .filter(|failure| failure.sources.current())
    }
}

// --- [CHECKOUT] ------------------------------------------------------------------------

impl Checkout {
    // Nearest locked flake at or above a folder, no higher than the folder automatic activation stays within
    pub(crate) fn find(cwd: &Path, within: Option<&Path>, cache: &Path) -> Option<Self> {
        let root = cwd
            .ancestors()
            .take_while(|dir| within.is_none_or(|top| dir.starts_with(top)))
            .find(|dir| dir.join("flake.nix").is_file() && dir.join("flake.lock").is_file())?;
        Some(Self {
            root: root.to_path_buf(),
            cache: cache.join(root.to_string_lossy().replace('/', "%")),
        })
    }

    fn routes(&self) -> RouteTable {
        read(&self.cache.join(ROUTES)).unwrap_or_default()
    }

    fn record_root(&self) {
        let marker = self.cache.join(ROOT_FILE);
        _ = (!marker.exists()).then(|| write_bytes(&marker, self.root.as_os_str().as_bytes()));
    }

    // Evaluates `lib.devEnvRoutes` when needed ahead of a cold routed build or for flakes without `_FLAKENV_ROUTES`
    fn fetch_routes(&self, env: &Env) -> RouteTable {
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

    // Longest route prefix holding the folder names its shell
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

    // Collected profile leaves nothing to run, so its record counts as missing
    fn built(&self, attr: &str) -> Option<Built> {
        let folder = self.folder(attr);
        folder
            .join("profile")
            .exists()
            .then(|| read(&folder.join("shell.json")))?
    }

    // Shells never wait on Nix: a stale environment serves while one detached refresh prepares its successor
    pub(crate) fn serve(&self, attr: &str, env: &Env, policy: &Policy) -> Result<Shell, Error> {
        match self.built(attr) {
            Some(built) if built.current(policy.renew) => Ok(built.shell),
            built => {
                self.detach(attr, env, policy.retry);
                built
                    .map(|built| built.shell)
                    .ok_or_else(|| self.missing(attr, policy.retry))
            }
        }
    }

    // Explicit commands resolve routes first on cold subfolders so routed folders never build default first
    pub(crate) fn wait(
        &self,
        cwd: &Path,
        choice: Option<&str>,
        env: &Env,
        policy: &Policy,
    ) -> Result<Shell, Error> {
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
        if self.built(&attr).is_some() {
            self.serve(&attr, env, policy)
        } else {
            let shell = self.build(&attr, false, env, policy)?;
            match choice {
                None => {
                    let next = self.attr(cwd);
                    if next == attr {
                        Ok(shell)
                    } else {
                        self.build(&next, false, env, policy)
                    }
                }
                Some(_) => Ok(shell),
            }
        }
    }

    pub(crate) fn failure(&self, attr: &str, retry: Duration) -> Option<String> {
        Failure::held(&self.folder(attr), retry).map(|failure| failure.error)
    }

    fn missing(&self, attr: &str, retry: Duration) -> Error {
        Error::Missing {
            root: self.root.clone(),
            state: self.failure(attr, retry).map_or_else(
                || "is building, and `flakenv exec -- <command>` waits for it".to_owned(),
                |error| format!("failed, and `flakenv reload` retries it: {error}"),
            ),
        }
    }

    pub(crate) fn status(&self, attr: &str, renew: Duration) -> &'static str {
        match self.built(attr) {
            Some(built) if built.current(renew) => "current",
            Some(_) => "stale",
            None => "missing",
        }
    }

    // --- [REFRESH]

    // Child inherits the held lock as its standard input, so two hundred shells start one refresh
    fn detach(&self, attr: &str, env: &Env, retry: Duration) {
        _ = self
            .failure(attr, retry)
            .is_none()
            .then(|| self.lock(attr).ok())
            .flatten()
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
        env: &Env,
        policy: &Policy,
    ) -> Result<Shell, Error> {
        let lock = self.lock(attr)?;
        lock.lock().map_err(at(&self.folder(attr)))?;
        match self
            .built(attr)
            .filter(|built| !force && built.current(policy.renew))
        {
            Some(built) => Ok(built.shell),
            None => self.refresh(attr, force, env, policy),
        }
    }

    // Caller holds the lock, whose file keeps the last error and its time
    pub(crate) fn refresh(
        &self,
        attr: &str,
        force: bool,
        env: &Env,
        policy: &Policy,
    ) -> Result<Shell, Error> {
        self.record_root();
        let folder = self.folder(attr);
        let lock = folder.join("lock");
        fs::write(&lock, "").map_err(at(&lock))?;
        let routes = self.routes();
        // Sources are stamped once before evaluation, so an edit made during it leaves the result stale
        let sources = self.sources(&routes, env);
        let built = match self.built(attr) {
            Some(built)
                if !force && built.young(policy.renew) && built.sources.files == sources.files =>
            {
                Built { sources, ..built }
            }
            _ => {
                self.evaluate(attr, &routes, sources, env, policy)
                    .map_err(|(error, stamped)| {
                        _ = serde_json::to_vec(&Failure {
                            error: error.to_string(),
                            sources: stamped,
                        })
                        .ok()
                        .map(|bytes| fs::write(&lock, bytes));
                        error
                    })?
            }
        };
        write(&folder.join("shell.json"), &built)?;
        retire(&folder, policy.superseded).map(|()| built.shell)
    }

    // Coalesces evaluation into one `nix print-dev-env` call; `_FLAKENV_ROUTES` carries updated route metadata from the same evaluation
    fn evaluate(
        &self,
        attr: &str,
        routes: &RouteTable,
        sources: Sources,
        env: &Env,
        policy: &Policy,
    ) -> Result<Built, (Error, Sources)> {
        let folder = self.folder(attr);
        let result = output(
            self.command(NIX, env)
                .args(["print-dev-env", "--no-update-lock-file", "--profile"])
                .arg(folder.join("profile"))
                .arg(format!(".#{attr}")),
        )
        .and_then(|script| self.capture(&folder, &script, env, policy));
        match result {
            Err(error) => Err((error, sources)),
            Ok((shell, captured_routes)) => {
                let next_routes = match captured_routes {
                    Some(next) => {
                        _ = write(&self.cache.join(ROUTES), &next);
                        Some(next)
                    }
                    None if !self.cache.join(ROUTES).exists() => Some(self.fetch_routes(env)),
                    None => None,
                };
                let sources = match next_routes {
                    Some(next) if next.route_watches != routes.route_watches => {
                        self.merge_watches(sources, &next)
                    }
                    _ => sources,
                };
                Ok(Built {
                    captured: SystemTime::now(),
                    sources,
                    shell,
                })
            }
        }
    }

    // One replay turns the shell hook into values, so no caller runs project code to enter
    fn capture(
        &self,
        folder: &Path,
        script: &[u8],
        env: &Env,
        policy: &Policy,
    ) -> Result<(Shell, Option<RouteTable>), Error> {
        let scratch = folder.join("scratch");
        _ = fs::remove_dir_all(&scratch);
        fs::create_dir_all(&scratch).map_err(at(&scratch))?;
        let hook = scratch.join("hook");
        fs::write(&hook, script).map_err(at(&hook))?;
        let input = env
            .iter()
            .filter(|(key, _)| {
                INHERITED.contains(&key.as_str())
                    || key.starts_with("XDG_") && key.ends_with("_HOME")
            })
            .map(|(key, value)| (key.clone(), value.clone()))
            .chain([
                (PATH.to_owned(), policy.host_path.clone()),
                ("TMPDIR".to_owned(), scratch.display().to_string()),
                (CAPTURE_MARKER.to_owned(), "1".to_owned()),
            ])
            .collect::<Env>();
        let exported = output(
            self.command(BASH, env)
                .env_clear()
                .envs(&input)
                .args(["--noprofile", "--norc", "-c", CAPTURE, "bash"])
                .arg(&hook),
        )?;
        _ = fs::remove_dir_all(&scratch);
        let exported = String::from_utf8_lossy(&exported)
            .split('\0')
            .filter_map(|entry| entry.split_once('='))
            .map(|(key, value)| (key.to_owned(), value.to_owned()))
            .collect::<Env>();
        let routes = exported
            .get(ROUTES_ENV)
            .and_then(|path| read::<RouteTable>(Path::new(path)));
        let path = exported
            .get(PATH)
            .ok_or_else(|| Error::Hook(self.root.clone()))?;
        let host_entries = policy.host_path.split(':').collect::<HashSet<_>>();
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
                .into_iter()
                .filter(|(key, value)| {
                    identifier(key)
                        && BOOKKEEPING.binary_search(&key.as_str()).is_err()
                        && input.get(key) != Some(value)
                })
                .collect(),
        };
        Ok((shell, routes))
    }

    fn command(&self, program: &str, env: &Env) -> Command {
        let mut command = Command::new(program);
        command
            .current_dir(&self.root)
            .env_clear()
            .envs(clean_env(env));
        command
    }

    // Deduplicated tracked Nix/toolchain and declared watch files (no `.git/index` watch)
    fn sources(&self, routes: &RouteTable, env: &Env) -> Sources {
        let tracked = output(self.command(GIT, env).args([
            "ls-files",
            "-z",
            "--",
            "*.nix",
            "*toolchain.toml",
        ]))
        .unwrap_or_default();
        let files = tracked
            .split(|byte| *byte == 0)
            .filter(|path| !path.is_empty())
            .map(|path| self.root.join(Path::new(OsStr::from_bytes(path))))
            .chain(
                ["flake.nix", "flake.lock"]
                    .into_iter()
                    .map(|p| self.root.join(p)),
            )
            .chain(routes.route_watches.iter().map(|path| self.root.join(path)))
            .collect::<BTreeSet<_>>()
            .into_iter()
            .map(Watch::new)
            .collect();
        Sources { files }
    }

    fn merge_watches(&self, existing: Sources, routes: &RouteTable) -> Sources {
        let existing_map = existing
            .files
            .into_iter()
            .map(|watch| (watch.path, watch.stamp))
            .collect::<BTreeMap<_, _>>();
        let merged = existing_map
            .keys()
            .cloned()
            .chain(routes.route_watches.iter().map(|path| self.root.join(path)))
            .collect::<BTreeSet<_>>()
            .into_iter()
            .map(|path| match existing_map.get(&path) {
                Some(stamp) => Watch {
                    path,
                    stamp: *stamp,
                },
                None => Watch::new(path),
            })
            .collect();
        Sources { files: merged }
    }
}

impl Built {
    fn young(&self, renew: Duration) -> bool {
        self.captured.elapsed().is_ok_and(|age| age < renew)
    }

    fn current(&self, renew: Duration) -> bool {
        self.young(renew) && self.sources.current()
    }
}

// --- [RETENTION] -----------------------------------------------------------------------

fn checkout_root(checkout: &Path) -> Option<PathBuf> {
    fs::read(checkout.join(ROOT_FILE))
        .ok()
        .filter(|bytes| !bytes.is_empty())
        .map(|bytes| PathBuf::from(OsStr::from_bytes(&bytes)))
        .or_else(|| {
            checkout
                .file_name()?
                .to_str()
                .map(|name| PathBuf::from(name.replace('%', "/")))
        })
}

// Profile generation goes once its successor has served long enough
fn retire(folder: &Path, superseded: Duration) -> Result<(), Error> {
    let mut generations = fs::read_dir(folder)
        .map_err(at(folder))?
        .flatten()
        .filter_map(|entry| {
            let name = entry.file_name().into_string().ok()?;
            let number = name
                .strip_prefix("profile-")?
                .strip_suffix("-link")?
                .parse::<u64>()
                .ok()?;
            Some((number, entry.path()))
        })
        .collect::<Vec<_>>();
    generations.sort_by_key(|(number, _)| *number);
    generations
        .array_windows::<2>()
        .filter(|[_, (_, successor)]| age(successor) > superseded)
        .try_for_each(|[(_, old), _]| fs::remove_file(old).map_err(at(old)))
}

// Garbage collection drops deleted checkouts immediately and retires superseded/idle generations
pub(crate) fn prune(cache: &Path, policy: &Policy) -> Result<(), Error> {
    folders(cache).iter().try_for_each(|checkout| {
        if checkout_root(checkout).is_some_and(|root| !root.join("flake.nix").is_file()) {
            fs::remove_dir_all(checkout).map_err(at(checkout))
        } else {
            folders(checkout).iter().try_for_each(|folder| {
                match fs::symlink_metadata(folder.join("lock")) {
                    Ok(meta) if metadata_age(&meta) < policy.idle => {
                        retire(folder, policy.superseded)
                    }
                    _ => fs::remove_dir_all(folder).map_err(at(folder)),
                }
            })?;
            if folders(checkout).is_empty() {
                fs::remove_dir_all(checkout).map_err(at(checkout))
            } else {
                Ok(())
            }
        }
    })
}
