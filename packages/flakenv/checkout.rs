// --- [IMPORTS] -------------------------------------------------------------------------

use std::collections::BTreeMap;
use std::ffi::OsStr;
use std::fs::{self, File, OpenOptions};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::MetadataExt;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, SystemTime};

use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};

use crate::Error;
use crate::env::{Env, PATH, Shell, identifier};

// --- [CONSTANTS] -----------------------------------------------------------------------

const fn pinned(build: Option<&'static str>, fallback: &'static str) -> &'static str {
    match build {
        Some(path) => path,
        None => fallback,
    }
}

const NIX: &str = pinned(option_env!("FLAKENV_NIX_BIN"), "nix");
const BASH: &str = pinned(option_env!("FLAKENV_BASH_BIN"), "bash");
const GIT: &str = pinned(option_env!("FLAKENV_GIT_BIN"), "git");

const DEFAULT: &str = "default";
const ROUTES: &str = "routes.json";

// Daily renewal covers what no watch names: SDK updates, installed apps, cache contents
const RENEW: Duration = Duration::from_hours(24);
// Failed refresh with unchanged sources runs again after this, as its cause can lie outside them
const RETRY: Duration = Duration::from_mins(5);
// Processes started from a replaced environment keep its store paths this long
const SUPERSEDED: Duration = Duration::from_hours(48);
// Use renews an environment daily, so one this old has no users
const IDLE: Duration = Duration::from_hours(24 * 14);

const CAPTURE: &str = r#"source "$1" </dev/null >&2 && exec env -0"#;

// Capture starts from the user and their XDG homes alone, so its result holds for every caller
const INHERITED: &[&str] = &["HOME", "LANG", "LOGNAME", "TERM", "USER"];
const HOST_PATH: &str = "/usr/bin:/bin:/usr/sbin:/sbin:/run/current-system/sw/bin";

// Build and shell bookkeeping no project means to export
const BOOKKEEPING: &[&str] = &[
    "IN_NIX_SHELL",
    "NIX_BUILD_CORES",
    "NIX_BUILD_TOP",
    "NIX_STORE",
    "OLDPWD",
    PATH,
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
    "out",
    "outputs",
    "shellHook",
    "stdenv",
    "system",
];

// --- [MODELS] --------------------------------------------------------------------------

// One flake checkout and its cache folder, which holds a folder per shell
#[derive(Debug)]
pub(crate) struct Checkout {
    pub(crate) root: PathBuf,
    cache: PathBuf,
    env: Env,
}

// Flake output `lib.devEnvRoutes`: folders served by a shell other than the default, and files evaluation reads
#[derive(Debug, Default, Deserialize, Serialize)]
#[serde(default)]
struct Routes {
    routes: BTreeMap<String, Vec<PathBuf>>,
    route_watches: Vec<PathBuf>,
}

#[derive(Debug, PartialEq, Eq, Deserialize, Serialize)]
struct Watch {
    path: PathBuf,
    stamp: Option<(i64, i64, u64, u64)>,
}

// Git rewrites its index without changing which files enter the flake, so it counts apart from them
#[derive(Debug, Deserialize, Serialize)]
struct Sources {
    index: Watch,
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

// Rename publishes a whole file, so readers need no lock
fn write(path: &Path, value: &impl Serialize) -> Result<(), Error> {
    let draft = path.with_extension("draft");
    fs::write(&draft, serde_json::to_vec(value)?).map_err(at(&draft))?;
    fs::rename(&draft, path).map_err(at(path))
}

fn age(path: &Path) -> Duration {
    fs::symlink_metadata(path)
        .and_then(|meta| meta.modified())
        .ok()
        .and_then(|time| time.elapsed().ok())
        .unwrap_or_default()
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

// --- [FRESHNESS] -----------------------------------------------------------------------

impl Watch {
    fn new(path: PathBuf) -> Self {
        let stamp = fs::metadata(&path)
            .ok()
            .map(|meta| (meta.mtime(), meta.mtime_nsec(), meta.size(), meta.ino()));
        Self { path, stamp }
    }
}

impl Sources {
    fn current(&self) -> bool {
        std::iter::once(&self.index)
            .chain(&self.files)
            .all(|watch| *watch == Watch::new(watch.path.clone()))
    }
}

impl Failure {
    fn held(folder: &Path) -> Option<Self> {
        let lock = folder.join("lock");
        (age(&lock) < RETRY)
            .then(|| read::<Self>(&lock))?
            .filter(|failure| failure.sources.current())
    }
}

// --- [CHECKOUT] ------------------------------------------------------------------------

impl Checkout {
    // Nearest locked flake at or above a folder, no higher than the folder automatic activation stays within
    pub(crate) fn find(cwd: &Path, within: Option<&Path>, cache: &Path, env: &Env) -> Option<Self> {
        let root = cwd
            .ancestors()
            .take_while(|dir| within.is_none_or(|top| dir.starts_with(top)))
            .find(|dir| dir.join("flake.nix").is_file() && dir.join("flake.lock").is_file())?;
        Some(Self {
            root: root.to_path_buf(),
            cache: cache.join(root.to_string_lossy().replace('/', "%")),
            // Git hooks point these at their own repository and a temporary index
            env: env
                .iter()
                .filter(|(key, _)| !key.starts_with("GIT_"))
                .map(|(key, value)| (key.clone(), value.clone()))
                .collect(),
        })
    }

    fn routes(&self) -> Routes {
        read(&self.cache.join(ROUTES)).unwrap_or_default()
    }

    // Longest route prefix holding the folder names its shell
    pub(crate) fn attr(&self, cwd: &Path) -> String {
        let relative = cwd
            .strip_prefix(&self.root)
            .unwrap_or_else(|_| Path::new(""));
        self.routes()
            .routes
            .into_iter()
            .flat_map(|(attr, prefixes)| {
                prefixes
                    .into_iter()
                    .map(move |prefix| (attr.clone(), prefix))
            })
            .filter(|(_, prefix)| relative.starts_with(prefix))
            .max_by_key(|(_, prefix)| prefix.components().count())
            .map_or_else(|| DEFAULT.to_owned(), |(attr, _)| attr)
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
    pub(crate) fn serve(&self, attr: &str) -> Result<Shell, Error> {
        let built = self.built(attr);
        match built {
            Some(built) if built.current() => Ok(built.shell),
            built => {
                self.detach(attr);
                built
                    .map(|built| built.shell)
                    .ok_or_else(|| self.missing(attr))
            }
        }
    }

    // Explicit commands wait for a missing environment, whose first evaluation can route the folder to another shell
    pub(crate) fn wait(&self, cwd: &Path, choice: Option<&str>) -> Result<Shell, Error> {
        let attr = choice.map_or_else(|| self.attr(cwd), str::to_owned);
        match self.built(&attr) {
            Some(_) => self.serve(&attr),
            None => self
                .build(&attr, false)
                .and_then(|_| self.wait(cwd, choice)),
        }
    }

    pub(crate) fn failure(&self, attr: &str) -> Option<String> {
        Failure::held(&self.folder(attr)).map(|failure| failure.error)
    }

    fn missing(&self, attr: &str) -> Error {
        let root = self.root.clone();
        Error::Missing {
            root,
            state: self.failure(attr).map_or_else(
                || "is building, and `flakenv exec -- <command>` waits for it".to_owned(),
                |error| format!("failed, and `flakenv reload` retries it: {error}"),
            ),
        }
    }

    pub(crate) fn status(&self, attr: &str) -> &'static str {
        match self.built(attr) {
            Some(built) if built.current() => "current",
            Some(_) => "stale",
            None => "missing",
        }
    }

    // --- [REFRESH]

    // Child inherits the held lock as its standard input, so two hundred shells start one refresh
    fn detach(&self, attr: &str) {
        _ = (self.failure(attr).is_none())
            .then(|| self.lock(attr).ok())
            .flatten()
            .filter(|lock| lock.try_lock().is_ok())
            .map(|lock| {
                Command::new(std::env::current_exe()?)
                    .args(["refresh", attr])
                    .current_dir(&self.root)
                    .env_clear()
                    .envs(&self.env)
                    .stdin(lock)
                    .stdout(Stdio::null())
                    .stderr(Stdio::null())
                    .process_group(0)
                    .spawn()
            });
    }

    pub(crate) fn build(&self, attr: &str, force: bool) -> Result<Shell, Error> {
        let lock = self.lock(attr)?;
        lock.lock().map_err(at(&self.folder(attr)))?;
        match self.built(attr).filter(|built| !force && built.current()) {
            Some(built) => Ok(built.shell),
            None => self.refresh(attr, force),
        }
    }

    // Caller holds the lock, whose file keeps the last error and its time
    pub(crate) fn refresh(&self, attr: &str, force: bool) -> Result<Shell, Error> {
        let folder = self.folder(attr);
        let lock = folder.join("lock");
        fs::write(&lock, "").map_err(at(&lock))?;
        // Sources are stamped before evaluation, so an edit made during it leaves the result stale
        let sources = self.sources(&self.routes());
        let built = match self.built(attr) {
            Some(built) if !force && built.young() && built.sources.files == sources.files => {
                Built { sources, ..built }
            }
            _ => self.evaluate(attr).or_else(|error| {
                let failure = Failure {
                    error: error.to_string(),
                    sources,
                };
                fs::write(&lock, serde_json::to_vec(&failure)?).map_err(at(&lock))?;
                Err(error)
            })?,
        };
        write(&folder.join("shell.json"), &built)?;
        retire(&folder).map(|()| built.shell)
    }

    fn evaluate(&self, attr: &str) -> Result<Built, Error> {
        let folder = self.folder(attr);
        // Flake without this output serves its default shell, and a broken one keeps the table it had
        let routes = output(self.command(NIX).args([
            "eval",
            "--json",
            "--no-update-lock-file",
            ".#lib.devEnvRoutes",
        ]))
        .ok()
        .and_then(|json| serde_json::from_slice::<Routes>(&json).ok());
        routes
            .iter()
            .try_for_each(|routes| write(&self.cache.join(ROUTES), routes))?;
        let routes = routes.unwrap_or_else(|| self.routes());
        let sources = self.sources(&routes);
        let script = output(
            self.command(NIX)
                .args(["print-dev-env", "--no-update-lock-file", "--profile"])
                .arg(folder.join("profile"))
                .arg(format!(".#{attr}")),
        )?;
        Ok(Built {
            captured: SystemTime::now(),
            sources,
            shell: self.capture(&folder, &script)?,
        })
    }

    // One replay turns the shell hook into values, so no caller runs project code to enter
    fn capture(&self, folder: &Path, script: &[u8]) -> Result<Shell, Error> {
        let scratch = folder.join("scratch");
        _ = fs::remove_dir_all(&scratch);
        fs::create_dir_all(&scratch).map_err(at(&scratch))?;
        let hook = scratch.join("hook");
        fs::write(&hook, script).map_err(at(&hook))?;
        let input = self
            .env
            .iter()
            .filter(|(key, _)| {
                INHERITED.contains(&key.as_str())
                    || key.starts_with("XDG_") && key.ends_with("_HOME")
            })
            .map(|(key, value)| (key.clone(), value.clone()))
            .chain([
                (PATH.to_owned(), HOST_PATH.to_owned()),
                ("TMPDIR".to_owned(), scratch.display().to_string()),
            ])
            .collect::<Env>();
        let exported = output(
            self.command(BASH)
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
        let path = exported
            .get(PATH)
            .ok_or_else(|| Error::Hook(self.root.clone()))?;
        Ok(Shell {
            path: path
                .split(':')
                .filter(|entry| {
                    entry.starts_with('/')
                        && *entry != "/path-not-set"
                        && HOST_PATH.split(':').all(|host| host != *entry)
                })
                .map(str::to_owned)
                .collect(),
            variables: exported
                .into_iter()
                .filter(|(key, value)| {
                    identifier(key)
                        && !BOOKKEEPING.contains(&key.as_str())
                        && input.get(key) != Some(value)
                })
                .collect(),
        })
    }

    fn command(&self, program: &str) -> Command {
        let mut command = Command::new(program);
        command.current_dir(&self.root).env_clear().envs(&self.env);
        command
    }

    // Tracked Nix and toolchain files decide the flake, and a declared file Git starts tracking lists twice
    fn sources(&self, routes: &Routes) -> Sources {
        let declared = &routes.route_watches;
        let git = |command: &mut Command| output(command).unwrap_or_default();
        let index = git(self.command(GIT).args([
            "rev-parse",
            "--path-format=absolute",
            "--git-path",
            "index",
        ]));
        let tracked = git(self
            .command(GIT)
            .args(["ls-files", "-z", "--", "*.nix", "*toolchain.toml"])
            .args(declared.iter().filter(|path| path.is_relative())));
        Sources {
            index: Watch::new(PathBuf::from(OsStr::from_bytes(index.trim_ascii_end()))),
            files: tracked
                .split(|byte| *byte == 0)
                .filter(|path| !path.is_empty())
                .map(|path| Path::new(OsStr::from_bytes(path)))
                .chain(["flake.nix", "flake.lock"].map(Path::new))
                .chain(declared.iter().map(PathBuf::as_path))
                .map(|path| Watch::new(self.root.join(path)))
                .collect(),
        }
    }
}

impl Built {
    fn young(&self) -> bool {
        self.captured.elapsed().is_ok_and(|age| age < RENEW)
    }

    fn current(&self) -> bool {
        self.young() && self.sources.current()
    }
}

// --- [RETENTION] -----------------------------------------------------------------------

// Profile generation goes once its successor has served long enough
fn retire(folder: &Path) -> Result<(), Error> {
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
    generations.sort();
    generations
        .iter()
        .zip(generations.iter().skip(1))
        .filter(|(_, (_, successor))| age(successor) > SUPERSEDED)
        .try_for_each(|((_, old), _)| fs::remove_file(old).map_err(at(old)))
}

// Garbage collection frees what the removed folders and generations held
pub(crate) fn prune(cache: &Path) -> Result<(), Error> {
    folders(cache).iter().try_for_each(|checkout| {
        folders(checkout).iter().try_for_each(|folder| {
            match fs::symlink_metadata(folder.join("lock")) {
                Ok(_) if age(&folder.join("lock")) < IDLE => retire(folder),
                _ => fs::remove_dir_all(folder).map_err(at(folder)),
            }
        })?;
        folders(checkout)
            .is_empty()
            .then_some(checkout)
            .into_iter()
            .try_for_each(|empty| fs::remove_dir_all(empty).map_err(at(empty)))
    })
}
