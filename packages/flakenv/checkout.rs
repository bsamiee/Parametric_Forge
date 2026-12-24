// --- [IMPORTS] -------------------------------------------------------------------------

use std::collections::{BTreeMap, BTreeSet};
use std::ffi::OsStr;
use std::fs::{self, File, TryLockError};
use std::io::{self, Write};
use std::iter;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::PermissionsExt;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

use percent_encoding::{AsciiSet, NON_ALPHANUMERIC, percent_encode};
use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use tempfile::{NamedTempFile, TempDir};

use crate::Error;
use crate::env::{Env, Layer, PATH, Shell, digest, entries};

// --- [CONSTANTS] -----------------------------------------------------------------------

const NIX: &str = env!("FLAKENV_NIX_BIN");
const BASH: &str = env!("FLAKENV_BASH_BIN");
const GIT: &str = env!("FLAKENV_GIT_BIN");
const SYSTEM: &str = env!("FLAKENV_SYSTEM");

const DEFAULT: &str = "default";
const FLAKE: [&str; 2] = ["flake.nix", "flake.lock"];
const CACHE: &str = concat!(".cache/", env!("CARGO_PKG_NAME"));
const SHELL: &str = "shell";
const ENTRY: &str = "entry";
const INPUTS: &str = concat!(env!("CARGO_PKG_NAME"), ".json");
const RECORD: &str = "record.json";
const URL_PATH: &AsciiSet = &NON_ALPHANUMERIC
    .remove(b'-')
    .remove(b'.')
    .remove(b'/')
    .remove(b'_')
    .remove(b'~');
const CAPTURE: &str = r#"source "$1" </dev/null >&2 && exec env -0"#;
const SNAPSHOT: &str = r#"let
  files = builtins.fromJSON (builtins.readFile (builtins.getEnv "SOURCE_FILES"));
in builtins.path {
  path = /. + builtins.getEnv "SOURCE_ROOT";
  name = "source";
  filter = path: _: builtins.hasAttr path files;
}"#;
const SHELL_OWN: [&str; 9] = [
    "BASH_ENV",
    "IN_NIX_SHELL",
    "OLDPWD",
    PATH,
    "PWD",
    "SHELL",
    "SHLVL",
    "_",
    "shellHook",
];

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug, Deserialize)]
struct Input {
    path: PathBuf,
    keys: Vec<Vec<String>>,
}

#[derive(Debug, Default, Deserialize)]
pub(crate) struct Facts {
    read: Vec<Input>,
    list: Vec<PathBuf>,
    find: Vec<PathBuf>,
    enter: BTreeMap<PathBuf, String>,
}

#[derive(Debug, Deserialize, Serialize)]
struct Failure {
    stamp: u128,
    error: String,
}

#[derive(Debug, Default, Deserialize, Serialize)]
struct Record {
    built: Option<u128>,
    failure: Option<Failure>,
}

#[derive(Debug)]
pub(crate) struct Held {
    inputs: Option<Facts>,
    script: PathBuf,
    stamp: u128,
    pub(crate) current: bool,
}

#[derive(Debug)]
pub(crate) struct Checkout<'a> {
    pub(crate) root: PathBuf,
    pub(crate) resident: Option<&'a str>,
    pub(crate) choice: Option<&'a str>,
    cwd: &'a Path,
    caller: &'a Env,
}

impl Held {
    pub(crate) fn entry(&self) -> u128 {
        let written = fs::metadata(&self.script).and_then(|meta| meta.modified());
        digest(&(fs::canonicalize(&self.script).ok(), written.ok()))
    }
}

impl Input {
    fn stamp(&self, root: &Path) -> Option<u128> {
        let path = root.join(&self.path);
        match &*self.keys {
            [] => tree(&path, true),
            keys => {
                let text = fs::read_to_string(&path).ok()?;
                let document = serde_json::from_str::<Value>(&text)
                    .ok()
                    .or_else(|| toml::from_str(&text).ok())?;
                let chosen = keys.iter().map(|key| {
                    key.iter()
                        .try_fold(&document, |held, part| held.get(part))
                        .map(ToString::to_string)
                });
                Some(digest(&chosen.collect::<Vec<_>>()))
            }
        }
    }
}

impl Facts {
    fn native() -> Self {
        Self {
            read: FLAKE
                .map(|file| Input {
                    path: file.into(),
                    keys: Vec::new(),
                })
                .into(),
            ..Self::default()
        }
    }

    fn stamp(&self, root: &Path) -> u128 {
        let read = self.read.iter().map(|input| input.stamp(root));
        let list = self.list.iter().map(|path| tree(&root.join(path), false));
        let find = (self.find.iter()).map(|path| fs::symlink_metadata(root.join(path)).is_ok());
        digest(&(
            (SYSTEM, NIX, GIT, BASH),
            std::env::current_exe().and_then(fs::canonicalize).ok(),
            read.collect::<Vec<_>>(),
            list.collect::<Vec<_>>(),
            find.collect::<Vec<_>>(),
        ))
    }
}

// --- [FILES] ---------------------------------------------------------------------------

fn at(path: &Path) -> impl FnOnce(io::Error) -> Error + '_ {
    move |source| Error::Io {
        path: path.to_path_buf(),
        source,
    }
}

fn except(kind: io::ErrorKind) -> impl FnOnce(io::Error) -> io::Result<()> {
    move |error| (error.kind() == kind).ok_or(error)
}

fn read<T: DeserializeOwned>(path: &Path) -> Option<T> {
    serde_json::from_slice(&fs::read(path).ok()?).ok()
}

fn folders(dir: &Path) -> impl Iterator<Item = PathBuf> + use<> {
    (fs::read_dir(dir).into_iter().flatten().flatten())
        .filter(|entry| entry.file_type().is_ok_and(|kind| kind.is_dir()))
        .map(|entry| entry.path())
}

fn tree(path: &Path, bytes: bool) -> Option<u128> {
    let meta = fs::symlink_metadata(path).ok()?;
    let kind = meta.file_type();
    Some(if kind.is_dir() {
        let entries = fs::read_dir(path).ok()?.flatten().map(|entry| {
            let content = bytes.then(|| tree(&entry.path(), true));
            (entry.file_name(), (entry.file_type().ok(), content))
        });
        digest(&entries.collect::<BTreeMap<_, _>>())
    } else {
        let (link, file) = if kind.is_symlink() {
            (fs::read_link(path).ok(), fs::metadata(path).ok())
        } else {
            (None, Some(meta))
        };
        let file = file.filter(|meta| bytes && meta.is_file());
        let content = file.map(|meta| (meta.permissions().mode() & 0o100, fs::read(path).ok()));
        digest(&(kind, link, content))
    })
}

fn run(command: &mut Command) -> Result<String, Error> {
    let program = PathBuf::from(command.get_program());
    let output = (command.stdin(Stdio::null()).output()).map_err(|source| Error::Spawn {
        program: program.clone(),
        source,
    })?;
    let failure = || Error::Command {
        program,
        cause: format!(
            "{} {}",
            output.status,
            String::from_utf8_lossy(&output.stderr).trim()
        ),
    };
    output.status.success().ok_or_else(failure)?;
    Ok(String::from_utf8_lossy(&output.stdout).into_owned())
}

// --- [CHECKOUT] ------------------------------------------------------------------------

impl<'a> Checkout<'a> {
    pub(crate) fn find(
        cwd: &'a Path,
        caller: &'a Env,
        held: Option<&'a Layer>,
        choice: Option<&'a str>,
    ) -> Option<Self> {
        let root = (cwd.ancestors())
            .find(|dir| FLAKE.iter().all(|file| dir.join(file).is_file()))?
            .to_path_buf();
        let layer = held.filter(|layer| layer.root == root);
        let chosen = layer.filter(|layer| layer.chosen);
        Some(Self {
            resident: layer.map(|layer| layer.attr.as_str()),
            choice: choice.or_else(|| chosen.map(|layer| layer.attr.as_str())),
            cwd,
            root,
            caller,
        })
    }

    pub(crate) fn folder(&self, attr: &str) -> PathBuf {
        self.root.join(CACHE).join(attr)
    }

    fn command(&self, program: impl AsRef<OsStr>) -> Command {
        let mut command = Command::new(program);
        let inherited = self
            .caller
            .iter()
            .filter(|(key, _)| !key.starts_with("GIT_"));
        (command.current_dir(&self.root).env_clear()).envs(inherited);
        command
    }

    fn git<'arg>(&self, args: impl IntoIterator<Item = &'arg str>) -> Command {
        let mut command = self.command(GIT);
        command.env("GIT_OPTIONAL_LOCKS", "0").args(args);
        command
    }

    fn nix(&self, verb: &str) -> Command {
        let mut command = self.command(NIX);
        command.args([verb, "--no-update-lock-file"]);
        command
    }

    // --- [RECORDS]

    fn held(&self, attr: &str) -> Option<Held> {
        let folder = self.folder(attr);
        let shell = folder.join(SHELL);
        let inputs = read::<Facts>(&shell.join(INPUTS));
        let script = inputs.as_ref().map_or(&folder, |_| &shell).join(ENTRY);
        script.is_file().then(|| {
            let stamp = inputs.as_ref().map_or_else(
                || Facts::native().stamp(&self.root),
                |facts| facts.stamp(&self.root),
            );
            Held {
                current: self.record(attr).built == Some(stamp),
                inputs,
                script,
                stamp,
            }
        })
    }

    fn record(&self, attr: &str) -> Record {
        read(&self.folder(attr).join(RECORD)).unwrap_or_default()
    }

    fn write(&self, attr: &str, record: &Record) -> Result<(), Error> {
        let folder = self.folder(attr);
        let json = serde_json::to_vec(record)?;
        (NamedTempFile::new_in(&folder))
            .and_then(|mut file| file.write_all(&json).map(|()| file))
            .and_then(|file| Ok(file.persist(folder.join(RECORD))?))
            .map(drop)
            .map_err(at(&folder))
    }

    fn attempt(&self, held: Option<&Held>) -> u128 {
        held.map_or_else(|| Facts::native().stamp(&self.root), |held| held.stamp)
    }

    fn failed(&self, attr: &str, error: String) -> Error {
        Error::Failed {
            root: self.root.clone(),
            attr: attr.to_owned(),
            error,
        }
    }

    fn failure(&self, attr: &str, held: Option<&Held>) -> Option<Error> {
        let attempt = self.attempt(held);
        let failure = self.record(attr).failure;
        (failure.filter(|failure| failure.stamp == attempt))
            .map(|failure| self.failed(attr, failure.error))
    }

    fn fail(&self, attr: &str, stamp: u128, cause: &Error) -> Error {
        let error = cause.to_string();
        let failure = Some(Failure {
            stamp,
            error: error.clone(),
        });
        _ = self.write(
            attr,
            &Record {
                failure,
                ..self.record(attr)
            },
        );
        self.failed(attr, error)
    }

    // --- [SELECTION]

    fn above(&self) -> impl Iterator<Item = &Path> {
        (self.cwd.ancestors()).map_while(|dir| dir.strip_prefix(&self.root).ok())
    }

    fn wanted(&self, held: &Held) -> String {
        let routed = || {
            let enter = &held.inputs.as_ref()?.enter;
            self.above()
                .find_map(|dir| enter.get(dir))
                .map(String::as_str)
        };
        self.choice.or_else(routed).unwrap_or(DEFAULT).to_owned()
    }

    fn resolve(&self) -> (String, Option<Held>) {
        let stated = self.choice.or(self.resident).into_iter().chain([DEFAULT]);
        let cached = folders(&self.root.join(CACHE))
            .filter_map(|folder| Some(folder.file_name()?.to_str()?.to_owned()));
        let routes = (stated.map(str::to_owned).chain(cached))
            .find_map(|attr| self.held(&attr).map(|held| (attr, held)));
        let attr = routes.as_ref().map_or_else(
            || self.choice.or(self.resident).unwrap_or(DEFAULT).to_owned(),
            |(_, held)| self.wanted(held),
        );
        let held = match routes {
            Some((found, held)) if found == attr => Some(held),
            _ => self.held(&attr),
        };
        (attr, held)
    }

    pub(crate) fn status(&self) -> (String, &'static str, Option<Error>) {
        let (attr, held) = self.resolve();
        let failure = self.failure(&attr, held.as_ref());
        let state = match held.map(|held| held.current) {
            Some(true) => "current",
            Some(false) => "stale",
            None => "missing",
        };
        (attr, state, failure)
    }

    // --- [SERVING]

    fn lock(&self, attr: &str) -> Result<File, Error> {
        let folder = self.folder(attr);
        let ignore = self.root.join(CACHE).join(".gitignore");
        fs::create_dir_all(&folder)
            .and_then(|()| {
                File::create_new(ignore)
                    .and_then(|mut file| file.write_all(b"*\n"))
                    .or_else(except(io::ErrorKind::AlreadyExists))
            })
            .and_then(|()| File::open(&folder))
            .map_err(at(&folder))
    }

    fn follow(&self, attr: &str, held: Option<&Held>) {
        let stale = held.is_none_or(|held| !held.current);
        let idle = || self.lock(attr).is_ok_and(|lock| lock.try_lock().is_ok());
        (stale && self.failure(attr, held).is_none() && idle()).then(|| self.spawn());
    }

    fn spawn(&self) {
        close_fds::set_fds_cloexec(3, &[]);
        _ = std::env::current_exe().and_then(|program| {
            self.command(program)
                .arg("refresh")
                .arg(self.cwd)
                .args(self.choice)
                .stdin(Stdio::null())
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .process_group(0)
                .spawn()
        });
    }

    pub(crate) fn serve(&self) -> (String, Result<Held, Error>) {
        let (attr, held) = self.resolve();
        self.follow(&attr, held.as_ref());
        let building = || Error::Building {
            root: self.root.clone(),
            attr: attr.clone(),
        };
        let served = held.ok_or_else(|| self.failure(&attr, None).unwrap_or_else(building));
        (attr, served)
    }

    pub(crate) fn wait(&self, accept: impl Fn(&Held) -> bool) -> Result<(String, Held), Error> {
        let served = |(attr, held): (String, Option<Held>)| match held {
            Some(held) if accept(&held) => Ok((attr, held)),
            _ => Err(attr),
        };
        served(self.resolve())
            .inspect(|(attr, held)| self.follow(attr, Some(held)))
            .or_else(|attr| {
                let lock = self.lock(&attr)?;
                lock.lock().map_err(at(&self.folder(&attr)))?;
                served(self.resolve()).or_else(|attr| self.enter(&attr))
            })
    }

    pub(crate) fn refresh(&self) -> Result<(), Error> {
        let (attr, _) = self.resolve();
        let lock = self.lock(&attr)?;
        match lock.try_lock() {
            Ok(()) => self.enter(&attr).map(drop),
            Err(TryLockError::WouldBlock) => Ok(()),
            Err(TryLockError::Error(source)) => Err(at(&self.folder(&attr))(source)),
        }
    }

    // --- [REFRESH]

    fn enter(&self, attr: &str) -> Result<(String, Held), Error> {
        let built = self.build(attr)?;
        match self.wanted(&built) {
            wanted if wanted == attr => Ok((wanted, built)),
            wanted => self.build(&wanted).map(|built| (wanted, built)),
        }
    }

    fn build(&self, attr: &str) -> Result<Held, Error> {
        let known = self.held(attr);
        let attempt = self.attempt(known.as_ref());
        let folder = self.folder(attr);
        let absent = || at(&folder)(io::ErrorKind::NotFound.into());
        self.source(known.as_ref().and_then(|held| held.inputs.as_ref()))
            .and_then(|source| {
                self.produce(attr, &source)?;
                let settled = || {
                    let stamp = self.held(attr).ok_or_else(absent)?.stamp;
                    Ok::<_, Error>((self.source(None)? == source).then_some(stamp))
                };
                let built = (known.as_ref()).map_or_else(settled, |known| Ok(Some(known.stamp)))?;
                let record = Record {
                    built,
                    failure: None,
                };
                self.write(attr, &record)?;
                self.held(attr).ok_or_else(absent)
            })
            .map_err(|cause| self.fail(attr, attempt, &cause))
    }

    fn produce(&self, attr: &str, source: &str) -> Result<(), Error> {
        let folder = self.folder(attr);
        let link = folder.join(SHELL);
        let shell = format!("{source}#devShells.{SYSTEM}.{attr:?}");
        let activation = format!("{shell}.activation");
        fs::create_dir_all(&folder).map_err(at(&folder))?;
        run((self.nix("build").arg("--out-link").arg(&link)).arg(activation))
            .map(drop)
            .or_else(|_| {
                let mut script = self.nix("print-dev-env");
                script
                    .arg("--profile")
                    .arg(folder.join("native"))
                    .arg(shell);
                let script = run(&mut script)?;
                fs::remove_file(&link)
                    .or_else(except(io::ErrorKind::NotFound))
                    .and_then(|()| fs::write(folder.join(ENTRY), script))
                    .map_err(at(&folder))
            })
    }

    pub(crate) fn capture(&self, held: &Held) -> Result<Shell, Error> {
        let scratch = TempDir::new().map_err(at(&std::env::temp_dir()))?;
        let temporary = scratch.path().to_string_lossy();
        let search = iter::once(&*temporary).chain(entries(self.caller));
        let exported = run(Command::new(BASH)
            .current_dir(&self.root)
            .env_clear()
            .envs(self.caller.iter().filter(|(key, _)| *key != "BASH_ENV"))
            .env(PATH, search.collect::<Vec<_>>().join(":"))
            .env("TMPDIR", scratch.path())
            .args(["--noprofile", "--norc", "-c", CAPTURE, "bash"])
            .arg(&held.script))?;
        let exported = (exported.split('\0'))
            .filter_map(|entry| entry.split_once('='))
            .collect::<BTreeMap<_, _>>();
        let path = (exported.get(PATH)).ok_or_else(|| Error::Hook(self.root.clone()))?;
        let (own, rest) = path.split_once(&*temporary).unwrap_or(("", path));
        let host = entries(self.caller).collect::<BTreeSet<_>>();
        let named = |key: &str| {
            let attribute =
                key.starts_with(|first: char| first.is_ascii_lowercase()) && !key.contains('_');
            key.bytes()
                .all(|byte| byte.is_ascii_alphanumeric() || byte == b'_')
                && !(attribute || key.starts_with("__") || SHELL_OWN.contains(&key))
        };
        Ok(Shell {
            path: (own.split(':'))
                .chain(rest.split(':').filter(|entry| !host.contains(entry)))
                .filter(|entry| !entry.is_empty() && *entry != "/path-not-set")
                .map(str::to_owned)
                .collect(),
            unset: (self.caller.keys())
                .filter(|key| named(key) && !exported.contains_key(key.as_str()))
                .cloned()
                .collect(),
            variables: (exported.iter())
                .filter(|(key, value)| {
                    named(key)
                        && !value.starts_with(&*temporary)
                        && self.caller.get(**key).map(String::as_str) != Some(**value)
                })
                .map(|(key, value)| ((*key).to_owned(), (*value).to_owned()))
                .collect(),
        })
    }

    // --- [SOURCE]

    pub(crate) fn source(&self, inputs: Option<&Facts>) -> Result<String, Error> {
        let encoded =
            |path: &Path| percent_encode(path.as_os_str().as_bytes(), URL_PATH).to_string();
        let git_root = self.root.ancestors().find(|dir| dir.join(".git").exists());
        match (git_root, inputs) {
            (None, _) => Ok(format!("path:{}", encoded(&self.root))),
            (Some(_), Some(facts)) => {
                let named = (facts.read.iter().map(|input| &input.path))
                    .chain(&facts.list)
                    .chain(&facts.find)
                    .map(|path| self.root.join(path))
                    .collect::<Vec<_>>();
                self.snapshot(|file| {
                    file.extension() == Some(OsStr::new("nix"))
                        || named.iter().any(|path| file.starts_with(path))
                })
            }
            (Some(git_root), None) => {
                let status = run(&mut self.git([
                    "status",
                    "--porcelain=v2",
                    "--branch",
                    "-z",
                    "--untracked-files=normal",
                ]))?;
                let (headers, changes) = (status.split_terminator('\0'))
                    .partition::<Vec<_>, _>(|line| line.starts_with("# "));
                let head = (headers.iter()).find_map(|line| line.strip_prefix("# branch.oid "));
                head.filter(|_| changes.is_empty()).map_or_else(
                    || self.snapshot(|_| true),
                    |head| {
                        let folder = self.root.strip_prefix(git_root).ok().map(encoded);
                        let query = [
                            Some(format!("rev={head}")),
                            folder
                                .filter(|dir| !dir.is_empty())
                                .map(|dir| format!("dir={dir}")),
                            (git_root.join(".gitmodules").is_file())
                                .then(|| "submodules=1".to_owned()),
                        ];
                        let query = query.into_iter().flatten().collect::<Vec<_>>().join("&");
                        Ok(format!("git+file://{}?{query}", encoded(git_root)))
                    },
                )
            }
        }
    }

    fn visible(&self, root: &Path) -> Result<Vec<PathBuf>, Error> {
        let listed = run(self
            .git([
                "ls-files",
                "--cached",
                "--others",
                "--exclude-standard",
                "-z",
            ])
            .current_dir(root))?;
        let nested = (listed.split_terminator('\0'))
            .filter(|file| !file.ends_with('/'))
            .map(|file| root.join(file))
            .filter_map(|path| Some((fs::symlink_metadata(&path).ok()?, path)))
            .map(|(meta, path)| {
                let inner = (meta.is_dir() && path.join(".git").exists())
                    .then(|| self.visible(&path))
                    .transpose()?;
                Ok(iter::once(path).chain(inner.unwrap_or_default()))
            });
        Ok(nested
            .collect::<Result<Vec<_>, Error>>()?
            .into_iter()
            .flatten()
            .collect())
    }

    fn snapshot(&self, keep: impl Fn(&Path) -> bool) -> Result<String, Error> {
        let visible = self.visible(&self.root)?;
        let files = (visible.iter().filter(|file| keep(file)))
            .flat_map(|file| file.ancestors().take_while(|part| *part != self.root))
            .map(|part| (part, true))
            .collect::<BTreeMap<_, _>>();
        let list = NamedTempFile::new().map_err(at(&std::env::temp_dir()))?;
        fs::write(list.path(), serde_json::to_vec(&files)?).map_err(at(list.path()))?;
        run((self
            .nix("eval")
            .args(["--impure", "--raw", "--expr", SNAPSHOT]))
        .env("SOURCE_FILES", list.path())
        .env("SOURCE_ROOT", &self.root))
    }
}
