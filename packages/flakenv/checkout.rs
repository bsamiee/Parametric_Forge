// --- [IMPORTS] -------------------------------------------------------------------------

use std::collections::BTreeMap;
use std::ffi::OsStr;
use std::fs::{self, File, TryLockError};
use std::io;
use std::iter;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::PermissionsExt;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

use percent_encoding::{AsciiSet, NON_ALPHANUMERIC, percent_encode};
use regex_lite::Regex;
use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use tempfile::{NamedTempFile, TempDir};

use crate::Error;
use crate::env::{Env, LEVEL, Layer, PATH, Shell, digest};

// --- [CONSTANTS] -----------------------------------------------------------------------

const DEFAULT: &str = "default";
const FLAKE: [&str; 2] = ["flake.nix", "flake.lock"];
const CACHE: &str = concat!(".cache/", env!("CARGO_PKG_NAME"));
const SHELL: &str = "shell";
const ENTRY: &str = "entry";
const RECORD: &str = "record.json";
const SHELL_OWN: [&str; 8] = [
    "BASH_ENV",
    "IN_NIX_SHELL",
    "OLDPWD",
    PATH,
    "PWD",
    "SHELL",
    LEVEL,
    "_",
];

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug, Deserialize, PartialEq)]
struct Input {
    path: PathBuf,
    #[serde(default)]
    keys: Vec<Vec<String>>,
    #[serde(default)]
    pattern: Option<String>,
}

#[derive(Debug, Default, Deserialize, PartialEq)]
pub(crate) struct Facts {
    read: Vec<Input>,
    list: Vec<PathBuf>,
    find: Vec<PathBuf>,
    enter: BTreeMap<PathBuf, String>,
}

#[derive(Debug, Deserialize, Serialize)]
enum Record {
    Built(u64),
    Failed { stamp: u64, error: String },
}

#[derive(Debug)]
pub(crate) struct Held {
    inputs: Option<Facts>,
    script: PathBuf,
    stamp: u64,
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
    pub(crate) fn entry(&self) -> u64 {
        let written = fs::metadata(&self.script).and_then(|meta| meta.modified());
        digest(&(fs::canonicalize(&self.script).ok(), written.ok()))
    }
}

impl Input {
    fn stamp(&self, root: &Path) -> Option<u64> {
        let path = root.join(&self.path);
        match (&*self.keys, self.pattern.as_deref()) {
            ([], None) => tree(&path, true),
            ([], Some(pattern)) => {
                let text = fs::read_to_string(&path).ok()?;
                let regex = Regex::new(pattern).ok()?;
                let matched = regex.captures(&text).map(|captures| {
                    captures
                        .iter()
                        .map(|group| group.map(|part| part.as_str()))
                        .collect::<Vec<_>>()
                });
                Some(digest(&matched))
            }
            (keys, _) => {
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
                    pattern: None,
                })
                .into(),
            ..Self::default()
        }
    }

    fn stamp(&self, root: &Path) -> u64 {
        let read = self.read.iter().map(|input| input.stamp(root));
        let list = self.list.iter().map(|path| tree(&root.join(path), false));
        let find = (self.find.iter()).map(|path| fs::symlink_metadata(root.join(path)).is_ok());
        digest(&(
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

fn read<T: DeserializeOwned>(path: &Path) -> Option<T> {
    serde_json::from_slice(&fs::read(path).ok()?).ok()
}

fn tree(path: &Path, bytes: bool) -> Option<u64> {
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
    let output = (command.stdin(Stdio::null()).output()).map_err(at(&program))?;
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
        let mut command = self.command(env!("FLAKENV_GIT_BIN"));
        command.env("GIT_OPTIONAL_LOCKS", "0").args(args);
        command
    }

    fn nix(&self, verb: &str) -> Command {
        let mut command = self.command(env!("FLAKENV_NIX_BIN"));
        command.args([verb, "--no-update-lock-file"]);
        command
    }

    // --- [RECORDS]

    fn held(&self, attr: &str) -> Option<Held> {
        let folder = self.folder(attr);
        let shell = folder.join(SHELL);
        let inputs = read::<Facts>(&shell.join(concat!(env!("CARGO_PKG_NAME"), ".json")));
        let script = inputs.as_ref().map_or(&folder, |_| &shell).join(ENTRY);
        script.is_file().then(|| {
            let stamp = (inputs.as_ref())
                .map_or_else(|| self.attempt(None), |facts| facts.stamp(&self.root));
            let built = read(&folder.join(RECORD));
            Held {
                current: matches!(built, Some(Record::Built(built)) if built == stamp),
                inputs,
                script,
                stamp,
            }
        })
    }

    fn write(&self, attr: &str, record: &Record) -> Result<(), Error> {
        let path = self.folder(attr).join(RECORD);
        fs::write(&path, serde_json::to_vec(record)?).map_err(at(&path))
    }

    fn attempt(&self, held: Option<&Held>) -> u64 {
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
        match read(&self.folder(attr).join(RECORD))? {
            Record::Failed { stamp, error } if stamp == self.attempt(held) => {
                Some(self.failed(attr, error))
            }
            Record::Failed { .. } | Record::Built(_) => None,
        }
    }

    fn fail(&self, attr: &str, stamp: u64, cause: &Error) -> Error {
        let error = cause.to_string();
        _ = self.write(
            attr,
            &Record::Failed {
                stamp,
                error: error.clone(),
            },
        );
        self.failed(attr, error)
    }

    // --- [SELECTION]

    fn wanted(&self, held: &Held) -> String {
        let routed = || {
            let enter = &held.inputs.as_ref()?.enter;
            (self.cwd.ancestors())
                .map_while(|dir| dir.strip_prefix(&self.root).ok())
                .find_map(|dir| enter.get(dir))
                .map(String::as_str)
        };
        self.choice.or_else(routed).unwrap_or(DEFAULT).to_owned()
    }

    fn resolve(&self) -> (String, Option<Held>) {
        let cached = (fs::read_dir(self.root.join(CACHE)).into_iter())
            .flatten()
            .flatten()
            .filter_map(|entry| entry.file_name().into_string().ok());
        let stated = self.choice.into_iter().chain([DEFAULT]).map(str::to_owned);
        let known = (stated.chain(cached)).find_map(|attr| Some((self.held(&attr)?, attr)));
        match known {
            None => (self.choice.unwrap_or(DEFAULT).to_owned(), None),
            Some((held, found)) => match self.wanted(&held) {
                attr if attr == found => (attr, Some(held)),
                attr => {
                    let held = self.held(&attr);
                    (attr, held)
                }
            },
        }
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
        fs::create_dir_all(&folder)
            .and_then(|()| fs::write(self.root.join(CACHE).join(".gitignore"), "*\n"))
            .and_then(|()| File::open(&folder))
            .map_err(at(&folder))
    }

    fn follow(&self, attr: &str, held: Option<&Held>) {
        let stale = held.is_none_or(|held| !held.current);
        let idle = || self.lock(attr).is_ok_and(|lock| lock.try_lock().is_ok());
        (stale && self.failure(attr, held).is_none() && idle()).then(|| {
            close_fds::set_fds_cloexec(3, &[]);
            std::env::current_exe().and_then(|program| {
                self.command(program)
                    .arg("refresh")
                    .arg(self.cwd)
                    .args(self.choice)
                    .stdin(Stdio::null())
                    .stdout(Stdio::null())
                    .stderr(Stdio::null())
                    .process_group(0)
                    .spawn()
            })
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

    pub(crate) fn latest(&self) -> (String, Result<Held, Error>) {
        let (attr, held) = self.resolve();
        let stale = held.as_ref().is_none_or(|held| !held.current);
        (stale && self.failure(&attr, held.as_ref()).is_none())
            .then(|| self.wait(|held| held.current))
            .and_then(|built| built.inspect_err(crate::warn).ok())
            .map_or_else(|| self.serve(), |(attr, held)| (attr, Ok(held)))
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
        let produced = |held: Option<&Held>| {
            let source = self.source(held.and_then(|held| held.inputs.as_ref()))?;
            self.produce(attr, &source)?;
            self.held(attr).ok_or_else(absent)
        };
        produced(known.as_ref())
            .and_then(|first| match &first.inputs {
                Some(inputs)
                    if known.as_ref().and_then(|held| held.inputs.as_ref()) != Some(inputs) =>
                {
                    produced(Some(&first)).map(|_| first.stamp)
                }
                _ => Ok(attempt),
            })
            .and_then(|stamp| {
                self.write(attr, &Record::Built(stamp))?;
                self.held(attr).ok_or_else(absent)
            })
            .map_err(|cause| self.fail(attr, attempt, &cause))
    }

    fn produce(&self, attr: &str, source: &str) -> Result<(), Error> {
        let folder = self.folder(attr);
        let link = folder.join(SHELL);
        let shell = format!("{source}#devShells.{}.{attr:?}", env!("FLAKENV_SYSTEM"));
        let activation = format!("{shell}.activation");
        fs::create_dir_all(&folder).map_err(at(&folder))?;
        run((self.nix("build").arg("--out-link").arg(&link)).arg(activation))
            .map(|_| {
                let stale = fs::read_dir(&folder)
                    .into_iter()
                    .flatten()
                    .flatten()
                    .map(|entry| entry.path())
                    .filter(|path| {
                        path.file_name()
                            .and_then(|name| name.to_str())
                            .is_some_and(|name| {
                                name == ENTRY
                                    || name == "native"
                                    || (name.starts_with("native-") && name.ends_with("-link"))
                            })
                    });
                stale.for_each(|path| _ = fs::remove_file(path));
            })
            .or_else(|_| {
                let profile = folder.join("native");
                let script = run((self.nix("print-dev-env").arg("--profile"))
                    .arg(&profile)
                    .arg(shell))?;
                run(self
                    .command(env!("FLAKENV_NIX_BIN"))
                    .args(["profile", "wipe-history", "--profile"])
                    .arg(profile))?;
                fs::remove_file(&link)
                    .or_else(|error| (error.kind() == io::ErrorKind::NotFound).ok_or(error))
                    .and_then(|()| fs::write(folder.join(ENTRY), script))
                    .map_err(at(&folder))
            })
    }

    pub(crate) fn capture(&self, held: &Held) -> Result<Shell, Error> {
        let scratch = TempDir::new().map_err(at(&std::env::temp_dir()))?;
        let temporary = scratch.path().to_string_lossy();
        let exported = run(Command::new(env!("FLAKENV_BASH_BIN"))
            .current_dir(&self.root)
            .env_clear()
            .envs(self.caller.iter().filter(|(key, _)| *key != "BASH_ENV"))
            .env("TMPDIR", scratch.path())
            .args(["--noprofile", "--norc", "-c"])
            .args([r#"source "$1" </dev/null >&2 && exec env -0"#, "bash"])
            .arg(&held.script))?;
        let exported = (exported.split('\0'))
            .filter_map(|entry| entry.split_once('='))
            .collect::<BTreeMap<_, _>>();
        let named = |key: &str| {
            let attribute =
                key.starts_with(|first: char| first.is_ascii_lowercase()) && !key.contains('_');
            key.bytes()
                .all(|byte| byte.is_ascii_alphanumeric() || byte == b'_')
                && !(attribute || key.starts_with("__") || SHELL_OWN.contains(&key))
        };
        Ok(Shell {
            path: (exported.get(PATH).into_iter())
                .flat_map(|path| path.split(':'))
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
        const UNRESERVED: &AsciiSet = &NON_ALPHANUMERIC
            .remove(b'-')
            .remove(b'.')
            .remove(b'/')
            .remove(b'_')
            .remove(b'~');
        let encoded =
            |path: &Path| percent_encode(path.as_os_str().as_bytes(), UNRESERVED).to_string();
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
        run((self.nix("eval").args(["--impure", "--raw", "--expr"]).arg(
            r#"let
                  files = builtins.fromJSON (builtins.readFile (builtins.getEnv "SOURCE_FILES"));
                in builtins.path {
                  path = /. + builtins.getEnv "SOURCE_ROOT";
                  name = "source";
                  filter = path: _: builtins.hasAttr path files;
                }"#,
        ))
        .env("SOURCE_FILES", list.path())
        .env("SOURCE_ROOT", &self.root))
    }
}
