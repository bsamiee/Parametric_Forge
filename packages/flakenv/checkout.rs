// --- [IMPORTS] -------------------------------------------------------------------------

use std::collections::{BTreeMap, BTreeSet};
use std::ffi::OsStr;
use std::fs::{self, File, Metadata, OpenOptions};
use std::io::Write;
use std::iter;
use std::os::unix::fs::symlink;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, SystemTime};

use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};
use tempfile::{NamedTempFile, TempDir};

use crate::Error;
use crate::env::{Env, PATH, Shell, digest, entries};

// --- [CONSTANTS] -----------------------------------------------------------------------

const NIX: &str = built(option_env!("FLAKENV_NIX_BIN"), "nix");
const BASH: &str = built(option_env!("FLAKENV_BASH_BIN"), "bash");
const GIT: &str = built(option_env!("FLAKENV_GIT_BIN"), "git");

const fn built(path: Option<&'static str>, name: &'static str) -> &'static str {
    match path {
        Some(path) => path,
        None => name,
    }
}

const DEFAULT: &str = "default";
const FLAKE: [&str; 2] = ["flake.nix", "flake.lock"];
const FOLDERS: &str = "folders.json";
const LOCK: &str = "lock";
const PROFILE: &str = "profile";
const RECORD: &str = "shell.json";
const ROOT: &str = "root";

const CAPTURE: &str = r#"source "$1" </dev/null >&2 && exec env -0"#;
const SHELL_OWN: [&str; 7] = ["IN_NIX_SHELL", "OLDPWD", PATH, "PWD", "SHELL", "SHLVL", "_"];

// --- [MODELS] --------------------------------------------------------------------------

type Folders = BTreeMap<PathBuf, String>;

#[derive(Debug, Default, Deserialize, Serialize)]
#[serde(default)]
struct Facts {
    read: BTreeSet<PathBuf>,
    find: BTreeSet<PathBuf>,
    watch: BTreeSet<PathBuf>,
    enter: Folders,
}

impl Facts {
    fn logged(log: &str) -> Self {
        let own = (log.lines()).find_map(|line| {
            line.strip_prefix("evaluating file '")?
                .strip_suffix("/flake.nix'")
        });
        let named = (own.into_iter())
            .flat_map(|own| log.split(own).skip(1))
            .filter_map(|rest| rest.strip_prefix('/')?.split_once('\''))
            .filter_map(|(path, _)| (!path.is_empty()).then_some(path));
        let read = named.chain(FLAKE).map(PathBuf::from).collect();
        log.lines()
            .filter_map(|line| serde_json::from_str::<Self>(line.strip_prefix("trace: ")?).ok())
            .fold(
                Self {
                    read,
                    ..Self::default()
                },
                |all, next| Self {
                    read: all.read.into_iter().chain(next.read).collect(),
                    find: all.find.into_iter().chain(next.find).collect(),
                    watch: all.watch.into_iter().chain(next.watch).collect(),
                    enter: all.enter.into_iter().chain(next.enter).collect(),
                },
            )
    }
}

#[derive(Debug, Deserialize, Serialize)]
struct Reads {
    facts: Facts,
    stamp: Option<u128>,
}

#[derive(Debug, Deserialize, Serialize)]
pub(crate) struct Record {
    reads: Reads,
    entry: u128,
    profile: PathBuf,
    pub(crate) shell: Shell,
}

#[derive(Debug, Deserialize, Serialize)]
struct Failure {
    error: String,
    reads: Reads,
    until: SystemTime,
}

#[derive(Debug)]
pub(crate) struct Checkout<'a> {
    pub(crate) root: PathBuf,
    cache: PathBuf,
    caller: &'a Env,
}

// --- [FILES] ---------------------------------------------------------------------------

fn at(path: &Path) -> impl FnOnce(std::io::Error) -> Error + '_ {
    move |source| Error::Io {
        path: path.to_path_buf(),
        source,
    }
}

fn scratch() -> Result<TempDir, Error> {
    TempDir::with_prefix(env!("CARGO_PKG_NAME")).map_err(at(&std::env::temp_dir()))
}

fn read<T: DeserializeOwned>(path: &Path) -> Option<T> {
    serde_json::from_slice(&fs::read(path).ok()?).ok()
}

fn write(folder: &Path, name: &str, value: &impl Serialize) -> Result<(), Error> {
    let bytes = serde_json::to_vec(value)?;
    NamedTempFile::new_in(folder)
        .and_then(|mut draft| draft.write_all(&bytes).map(|()| draft))
        .and_then(|draft| Ok(draft.persist(folder.join(name))?))
        .map(drop)
        .map_err(at(folder))
}

fn folders(dir: &Path) -> impl Iterator<Item = PathBuf> + use<> {
    (fs::read_dir(dir).into_iter().flatten().flatten())
        .filter(|entry| entry.file_type().is_ok_and(|kind| kind.is_dir()))
        .map(|entry| entry.path())
}

fn run(command: &mut Command) -> Result<(String, String), (Error, String)> {
    let program = PathBuf::from(command.get_program());
    let output = (command.stdin(Stdio::null()).output()).map_err(|source| {
        (
            Error::Spawn {
                program: program.clone(),
                source,
            },
            String::new(),
        )
    })?;
    let [text, log] =
        [output.stdout, output.stderr].map(|bytes| String::from_utf8_lossy(&bytes).into_owned());
    if output.status.success() {
        Ok((text, log))
    } else {
        let cause = log.rsplit_once("error:").map_or(&*log, |(_, cause)| cause);
        let cause = cause.trim().to_owned();
        Err((Error::Command { program, cause }, log))
    }
}

fn content(path: &Path) -> Option<u128> {
    let kind = fs::symlink_metadata(path).ok()?.file_type();
    Some(if kind.is_dir() {
        let entries = fs::read_dir(path).ok()?.flatten();
        digest(
            &entries
                .map(|entry| (entry.file_name(), content(&entry.path())))
                .collect::<BTreeMap<_, _>>(),
        )
    } else {
        digest(&(fs::read_link(path).ok(), fs::read(path).ok()))
    })
}

fn installation(path: &Path) -> Option<(PathBuf, Option<SystemTime>)> {
    let target = fs::canonicalize(path).ok()?;
    let file = fs::metadata(&target).ok().filter(Metadata::is_file);
    Some((target, file.and_then(|meta| meta.modified().ok())))
}

// --- [CHECKOUT] ------------------------------------------------------------------------

impl<'a> Checkout<'a> {
    pub(crate) fn find(
        cwd: &Path,
        within: Option<&Path>,
        cache: &Path,
        caller: &'a Env,
    ) -> Option<Self> {
        let root = (cwd.ancestors())
            .take_while(|dir| within.is_none_or(|top| dir.starts_with(top)))
            .find(|dir| FLAKE.iter().all(|file| dir.join(file).is_file()))?;
        let name = root.file_name().unwrap_or_default().display();
        Some(Self {
            root: root.to_path_buf(),
            cache: cache.join(format!("{name}-{:032x}", digest(&root))),
            caller,
        })
    }

    pub(crate) fn folder(&self, attr: &str) -> PathBuf {
        self.cache.join(attr)
    }

    fn command(&self, program: &str) -> Command {
        let mut command = Command::new(program);
        (command.current_dir(&self.root).env_clear()).envs(
            self.caller
                .iter()
                .filter(|(key, _)| !key.starts_with("GIT_")),
        );
        command
    }

    // --- [STAMPS]

    fn stamp(&self, facts: &Facts) -> u128 {
        let read = facts.read.iter().map(|path| content(&self.root.join(path)));
        let find = facts.find.iter().map(|path| self.root.join(path).exists());
        digest(&(read.collect::<Vec<_>>(), find.collect::<Vec<_>>()))
    }

    fn unchanged(&self, Reads { facts, stamp }: &Reads) -> bool {
        *stamp == Some(self.stamp(facts))
    }

    fn input(&self) -> impl Iterator<Item = (&String, &String)> {
        (self.caller.iter()).filter(|(key, _)| {
            ["HOME", "USER", PATH].contains(&key.as_str())
                || key.starts_with("XDG_") && key.ends_with("_HOME")
        })
    }

    fn entry(&self, facts: &Facts) -> u128 {
        let input = self.input().filter(|(key, _)| *key != PATH);
        let watch = facts
            .watch
            .iter()
            .map(|path| installation(&self.root.join(path)));
        digest(&(input.collect::<Vec<_>>(), watch.collect::<Vec<_>>()))
    }

    // --- [STATE]

    fn held(&self, attr: &str) -> Option<Record> {
        read::<Record>(&self.folder(attr).join(RECORD)).filter(|held| held.profile.exists())
    }

    fn current(&self, attr: &str) -> Option<Record> {
        self.held(attr)
            .filter(|held| {
                self.unchanged(&held.reads) && held.entry == self.entry(&held.reads.facts)
            })
            .inspect(|_| {
                _ = File::open(self.folder(attr).join(RECORD))
                    .and_then(|record| record.set_modified(SystemTime::now()));
            })
    }

    fn failure(&self, attr: &str) -> Option<Error> {
        read::<Failure>(&self.folder(attr).join(LOCK))
            .filter(|failure| failure.until > SystemTime::now() && self.unchanged(&failure.reads))
            .map(|failure| self.failed(attr, failure.error))
    }

    fn failed(&self, attr: &str, error: String) -> Error {
        Error::Failed {
            root: self.root.clone(),
            attr: attr.to_owned(),
            error,
        }
    }

    fn lock(&self, attr: &str) -> Result<File, Error> {
        let folder = self.folder(attr);
        let path = folder.join(LOCK);
        fs::create_dir_all(&folder)
            .and_then(|()| {
                OpenOptions::new()
                    .create(true)
                    .truncate(false)
                    .write(true)
                    .open(&path)
            })
            .map_err(at(&path))
    }

    pub(crate) fn status(&self, attr: &str) -> (&'static str, Option<Error>) {
        let state = match (self.current(attr), self.held(attr)) {
            (Some(_), _) => "current",
            (None, Some(_)) => "stale",
            (None, None) => "missing",
        };
        (state, self.failure(attr))
    }

    // --- [SELECTION]

    pub(crate) fn attr(&self, cwd: &Path) -> String {
        self.routed(cwd, &read(&self.cache.join(FOLDERS)).unwrap_or_default())
    }

    fn routed(&self, cwd: &Path, folders: &Folders) -> String {
        (cwd.ancestors())
            .map_while(|dir| dir.strip_prefix(&self.root).ok())
            .find_map(|dir| folders.get(dir))
            .map_or_else(|| DEFAULT.to_owned(), String::clone)
    }

    pub(crate) fn serve(&self, attr: &str) -> Result<Record, Error> {
        self.current(attr).map_or_else(
            || match (self.held(attr), self.failure(attr)) {
                (Some(held), Some(_)) => Ok(held),
                (None, Some(error)) => Err(error),
                (Some(held), None) => {
                    self.detach(attr);
                    Ok(held)
                }
                (None, None) => (self.lock(attr).ok())
                    .filter(|lock| lock.try_lock().is_ok())
                    .and_then(|_lock| self.adopt(attr))
                    .ok_or_else(|| {
                        self.detach(attr);
                        Error::Building {
                            root: self.root.clone(),
                            attr: attr.to_owned(),
                        }
                    }),
            },
            Ok,
        )
    }

    pub(crate) fn wait(&self, cwd: &Path, choice: Option<&str>) -> Result<(String, Record), Error> {
        let first = choice.map_or_else(|| self.route(cwd), |attr| Ok(attr.to_owned()))?;
        let record = self.fresh(&first, false)?;
        let routed = choice.map_or_else(|| self.attr(cwd), str::to_owned);
        if routed == first {
            Ok((first, record))
        } else {
            self.fresh(&routed, false).map(|record| (routed, record))
        }
    }

    fn route(&self, cwd: &Path) -> Result<String, Error> {
        if cwd == self.root || self.cache.join(FOLDERS).exists() {
            Ok(self.attr(cwd))
        } else {
            let source = self.source()?;
            run(self
                .evaluation("path-info")
                .arg("--derivation")
                .arg(format!(".{source}#{DEFAULT}")))
            .map(|(_, log)| self.routed(cwd, &Facts::logged(&log).enter))
            .map_err(|(error, _)| error)
        }
    }

    // --- [REFRESH]

    fn detach(&self, attr: &str) {
        close_fds::set_fds_cloexec(3, &[]);
        _ = std::env::current_exe().map(|program| {
            (self
                .command(&program.to_string_lossy())
                .args(["refresh", attr]))
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .process_group(0)
            .spawn()
        });
    }

    pub(crate) fn refresh(&self, attr: &str) -> Result<(), Error> {
        let lock = self.lock(attr)?;
        if lock.try_lock().is_ok() {
            self.renew(attr).map(drop)
        } else {
            Ok(())
        }
    }

    fn renew(&self, attr: &str) -> Result<Record, Error> {
        (self.current(attr))
            .or_else(|| self.adopt(attr))
            .map_or_else(|| self.evaluate(attr), Ok)
    }

    pub(crate) fn fresh(&self, attr: &str, force: bool) -> Result<Record, Error> {
        let current = (!force).then(|| self.current(attr)).flatten();
        current.map_or_else(
            || {
                let lock = self.lock(attr)?;
                let joined = lock.try_lock().is_err();
                if joined {
                    eprintln!(
                        "flakenv: waiting for another process building environment of {} ({attr})",
                        self.root.display()
                    );
                    lock.lock().map_err(at(&self.folder(attr)))?;
                }
                match joined.then(|| self.failure(attr)).flatten() {
                    Some(error) => Err(error),
                    None if force => self.evaluate(attr),
                    None => self.renew(attr),
                }
            },
            Ok,
        )
    }

    fn adopt(&self, attr: &str) -> Option<Record> {
        (self.cache.parent().into_iter())
            .flat_map(folders)
            .filter_map(|checkout| read::<Record>(&checkout.join(attr).join(RECORD)))
            .find(|held| held.profile.exists() && self.unchanged(&held.reads))
            .and_then(|held| {
                self.enter(attr, held.profile.as_os_str(), |_| held.reads)
                    .ok()
            })
    }

    fn evaluate(&self, attr: &str) -> Result<Record, Error> {
        eprintln!(
            "flakenv: building environment of {} ({attr})",
            self.root.display()
        );
        let source = self.source()?;
        let reads = |log: &str| {
            let facts = Facts::logged(log);
            let stamp = self.stamp(&facts);
            let settled = self.source().is_ok_and(|now| now == source);
            Reads {
                facts,
                stamp: settled.then_some(stamp),
            }
        };
        self.enter(attr, format!(".{source}#{attr}").as_ref(), reads)
            .map_err(|(error, log)| {
                let error = error.to_string();
                let until = SystemTime::now() + self.negative_ttl();
                let failure = Failure {
                    error: error.clone(),
                    reads: reads(&log),
                    until,
                };
                _ = serde_json::to_vec(&failure)
                    .map(|bytes| fs::write(self.folder(attr).join(LOCK), bytes));
                self.failed(attr, error)
            })
    }

    fn negative_ttl(&self) -> Duration {
        run(self
            .command(NIX)
            .args(["config", "show", "narinfo-cache-negative-ttl"]))
        .ok()
        .and_then(|(seconds, _)| seconds.trim().parse().ok())
        .map_or(Duration::ZERO, Duration::from_secs)
    }

    fn evaluation(&self, verb: &str) -> Command {
        let mut command = self.command(NIX);
        command.args([
            verb,
            "-vvv",
            "--trace-verbose",
            "--no-eval-cache",
            "--no-update-lock-file",
        ]);
        command
    }

    fn enter(
        &self,
        attr: &str,
        installable: &OsStr,
        reads: impl FnOnce(&str) -> Reads,
    ) -> Result<Record, (Error, String)> {
        let folder = self.folder(attr);
        let link = folder.join(PROFILE);
        let (script, log) = run(self
            .evaluation("print-dev-env")
            .arg("--profile")
            .arg(&link)
            .arg(installable))?;
        let recorded = || {
            let (shell, reads) = (self.capture(&script)?, reads(&log));
            let profile = fs::canonicalize(&link).map_err(at(&link))?;
            let record = Record {
                entry: self.entry(&reads.facts),
                reads,
                profile,
                shell,
            };
            _ = symlink(&self.root, self.cache.join(ROOT));
            write(&self.cache, FOLDERS, &record.reads.facts.enter)?;
            write(&folder, RECORD, &record)?;
            fs::write(folder.join(LOCK), "").map_err(at(&folder))?;
            run(self
                .command(NIX)
                .args(["profile", "wipe-history", "--profile"])
                .arg(&link))
            .map(|_| record)
            .map_err(|(error, _)| error)
        };
        recorded().map_err(|error| (error, log))
    }

    fn capture(&self, script: &str) -> Result<Shell, Error> {
        let scratch = scratch()?;
        let hook = scratch.path().join("hook");
        fs::write(&hook, script).map_err(at(&hook))?;
        let (exported, _) = run(Command::new(BASH)
            .current_dir(&self.root)
            .env_clear()
            .envs(self.input())
            .env("TMPDIR", scratch.path())
            .args(["--noprofile", "--norc", "-c", CAPTURE, "bash"])
            .arg(&hook))
        .map_err(|(error, _)| error)?;
        let exported = (exported.split('\0'))
            .filter_map(|entry| entry.split_once('='))
            .map(|(key, value)| (key.to_owned(), value.to_owned()))
            .collect::<Env>();
        let temporary = scratch.path().to_string_lossy();
        let host = entries(self.caller).collect::<BTreeSet<_>>();
        let path = (entries(&exported).filter(|entry| !host.contains(entry)))
            .map(str::to_owned)
            .collect();
        exported
            .contains_key(PATH)
            .then_some(())
            .ok_or_else(|| Error::Hook(self.root.clone()))?;
        let variables = (exported.into_iter())
            .filter(|(key, value)| {
                let attribute = !key.contains('_') && !key.contains(char::is_uppercase);
                key.bytes()
                    .all(|byte| byte.is_ascii_alphanumeric() || byte == b'_')
                    && !(attribute || key.starts_with("__") || SHELL_OWN.contains(&key.as_str()))
                    && !value.starts_with(&*temporary)
                    && self.input().all(|entry| entry != (key, value))
            })
            .collect();
        Ok(Shell { variables, path })
    }

    // --- [SOURCE]

    pub(crate) fn source(&self) -> Result<String, Error> {
        let git = |args: &[&str]| {
            let mut command = self.command(GIT);
            command.args(args);
            command
        };
        run(&mut git(&[
            "rev-parse",
            "--path-format=absolute",
            "--git-path",
            "index",
        ]))
        .map_or_else(
            |_| Ok(String::new()),
            |(held, _)| {
                let scratch = scratch()?;
                let index = scratch.path().join("index");
                _ = fs::copy(held.trim_end(), &index);
                let author = ["AUTHOR", "COMMITTER"].into_iter().flat_map(|role| {
                    let name = env!("CARGO_PKG_NAME");
                    [("NAME", name), ("EMAIL", name), ("DATE", "@0 +0000")]
                        .map(|(part, value)| (format!("GIT_{role}_{part}"), value))
                });
                let git = |args: &[&str]| {
                    run(git(args).env("GIT_INDEX_FILE", &index).envs(author.clone()))
                        .map(|(text, _)| text.trim_end().to_owned())
                        .map_err(|(error, _)| error)
                };
                _ = git(&["add", "--all", "--ignore-errors"])
                    .inspect_err(|error| eprintln!("flakenv: {error}"));
                git(&["write-tree"])
                    .and_then(|tree| git(&["commit-tree", "-m", "", &tree]))
                    .map(|commit| format!("?rev={commit}"))
            },
        )
    }
}

// --- [RETENTION] -----------------------------------------------------------------------

pub(crate) fn prune(cache: &Path, idle: Duration) -> Result<(), Error> {
    let removed = |folder: PathBuf| fs::remove_dir_all(&folder).map_err(at(&folder)).err();
    let used = |shell: &Path| {
        (fs::metadata(shell.join(RECORD)).and_then(|record| record.modified()))
            .is_ok_and(|time| time.elapsed().unwrap_or_default() < idle)
    };
    let failures = folders(cache)
        .flat_map(|checkout| {
            let gone = !checkout.join(ROOT).join("flake.nix").is_file();
            folders(&checkout)
                .filter(move |shell| gone || !used(shell))
                .filter(|shell| {
                    File::open(shell.join(LOCK)).is_ok_and(|lock| lock.try_lock().is_ok())
                })
                .chain(
                    iter::once_with(move || {
                        (gone && folders(&checkout).next().is_none()).then_some(checkout)
                    })
                    .flatten(),
                )
                .filter_map(removed)
        })
        .collect::<Vec<_>>();
    if failures.is_empty() {
        Ok(())
    } else {
        Err(Error::Prune(failures))
    }
}
