// --- [IMPORTS] -------------------------------------------------------------------------

use std::collections::{BTreeMap, BTreeSet};
use std::ffi::OsStr;
use std::fs::{self, File};
use std::io::{self, Write};
use std::iter;
use std::ops::ControlFlow;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::{PermissionsExt, symlink};
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, SystemTime};

use percent_encoding::{AsciiSet, NON_ALPHANUMERIC, percent_encode};
use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};
use tempfile::{Builder, NamedTempFile, TempDir};

use crate::Error;
use crate::env::{Env, Layer, PATH, Shell, digest, entries};

// --- [CONSTANTS] -----------------------------------------------------------------------

const NIX: &str = env!("FLAKENV_NIX_BIN");
const BASH: &str = env!("FLAKENV_BASH_BIN");
const GIT: &str = env!("FLAKENV_GIT_BIN");
const SYSTEM: &str = env!("FLAKENV_SYSTEM");

const DEFAULT: &str = "default";
const FLAKE: [&str; 2] = ["flake.nix", "flake.lock"];
const LOCK: &str = "lock";
const NATIVE: &str = "native";
const RECORD: &str = "shell.json";
const ROOT: &str = "root";
const URL_PATH: &AsciiSet = &NON_ALPHANUMERIC
    .remove(b'-')
    .remove(b'.')
    .remove(b'/')
    .remove(b'_')
    .remove(b'~');
const CAPTURE: &str = r#"source "$1" </dev/null >&2 && exec env -0"#;
const SELECT: &str = r"let
  first = builtins.head (builtins.attrValues shells ++ [ { } ]);
  routes = (shells.default or first).flakenv.enter or { };
  routed = builtins.concatMap (dir: if routes ? ${dir} then [ routes.${dir} ] else [ ]) query.dirs;
  attr = builtins.head (routed ++ [ query.attr ]);
in [ attr (shells.${attr}.flakenv or null) ]";
const SNAPSHOT: &str = r#"let
  files = builtins.fromJSON (builtins.readFile (builtins.getEnv "SOURCE_FILES"));
in builtins.path {
  path = /. + builtins.getEnv "SOURCE_ROOT";
  name = "source";
  filter = path: _: builtins.hasAttr path files;
}"#;
const SHELL_OWN: [&str; 8] = [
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

#[derive(Debug, Default, Deserialize, Serialize)]
struct Facts {
    read: Vec<PathBuf>,
    list: Vec<PathBuf>,
    find: Vec<PathBuf>,
    watch: Vec<PathBuf>,
    enter: BTreeMap<PathBuf, String>,
    variables: Vec<String>,
    script: Option<PathBuf>,
    drv: Option<PathBuf>,
}

#[derive(Debug, Deserialize, Serialize)]
struct Failure {
    stamp: u128,
    error: String,
}

#[derive(Debug, Deserialize, Serialize)]
struct Selection {
    attr: String,
    facts: Facts,
    stamp: u128,
}

#[derive(Debug, Deserialize, Serialize)]
pub(crate) struct Record {
    selection: Selection,
    entry: u128,
    profile: PathBuf,
    pub(crate) shell: Shell,
}

#[derive(Debug)]
pub(crate) struct Checkout<'a> {
    pub(crate) root: PathBuf,
    pub(crate) resident: Option<&'a str>,
    pub(crate) choice: Option<&'a str>,
    cwd: &'a Path,
    cache: PathBuf,
    caller: &'a Env,
}

#[derive(PartialEq, Eq)]
enum State {
    Current,
    EntryStale,
    Stale,
}

#[derive(PartialEq, Eq)]
enum Tree {
    Pinned,
    Edited,
    Copied,
}

#[derive(PartialEq, Eq)]
pub(crate) struct Source {
    pub(crate) reference: String,
    tree: Tree,
    edits: Option<u128>,
}

impl Facts {
    fn native() -> Self {
        Self {
            read: FLAKE.map(PathBuf::from).to_vec(),
            ..Self::default()
        }
    }

    fn stamp(&self, root: &Path) -> u128 {
        let trees = |paths: &[PathBuf], bytes| {
            (paths.iter().map(|path| tree(&root.join(path), bytes))).collect::<Vec<_>>()
        };
        let found = (self.find.iter()).map(|path| fs::symlink_metadata(root.join(path)).is_ok());
        digest(&(
            (SYSTEM, NIX, GIT, BASH),
            std::env::current_exe().and_then(fs::canonicalize).ok(),
            trees(&self.read, true),
            trees(&self.list, false),
            found.collect::<Vec<_>>(),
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

fn output(reference: &str, attr: &str, path: &str) -> String {
    format!("{reference}#.devShells.{SYSTEM}.{attr:?}{path}")
}

// --- [CHECKOUT] ------------------------------------------------------------------------

impl<'a> Checkout<'a> {
    pub(crate) fn find(
        cwd: &'a Path,
        cache: &Path,
        caller: &'a Env,
        held: Option<&'a Layer>,
        choice: Option<&'a str>,
    ) -> Option<Self> {
        let root = (cwd.ancestors())
            .find(|dir| FLAKE.iter().all(|file| dir.join(file).is_file()))?
            .to_path_buf();
        let name = root.file_name().unwrap_or_default().display();
        let layer = held.filter(|layer| layer.root == root);
        let chosen = layer.filter(|layer| layer.chosen);
        Some(Self {
            resident: layer.map(|layer| layer.attr.as_str()),
            choice: choice.or_else(|| chosen.map(|layer| layer.attr.as_str())),
            cwd,
            cache: cache.join(format!("{name}-{:032x}", digest(&root))),
            root,
            caller,
        })
    }

    pub(crate) fn folder(&self, attr: &str) -> PathBuf {
        self.cache.join(attr)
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

    fn open(&self) -> Result<File, Error> {
        fs::create_dir_all(&self.cache).map_err(at(&self.cache))?;
        let dir = File::open(&self.cache).map_err(at(&self.cache))?;
        dir.lock_shared().map_err(at(&self.cache))?;
        let link = self.cache.join(ROOT);
        if fs::read_link(&link).ok().as_ref() != Some(&self.root) {
            Builder::new()
                .make_in(&self.cache, |draft| symlink(&self.root, draft))
                .and_then(|draft| Ok(draft.persist(&link)?))
                .map_err(at(&link))?;
        }
        Ok(dir)
    }

    // --- [RECORDS]

    fn input(&self) -> impl Iterator<Item = (&String, &String)> {
        self.caller.iter().filter(|(key, _)| {
            [
                "HOME",
                "USER",
                "CI",
                "ACTIONS_RESULTS_URL",
                "ACTIONS_RUNTIME_TOKEN",
            ]
            .contains(&key.as_str())
                || key.starts_with("XDG_") && key.ends_with("_HOME")
                || key.starts_with("SCCACHE_")
        })
    }

    fn entry(&self, facts: &Facts) -> u128 {
        let installation = |path: &PathBuf| {
            let target = fs::canonicalize(self.root.join(path)).ok()?;
            let file = fs::metadata(&target).ok().filter(fs::Metadata::is_file);
            Some((target, file.and_then(|meta| meta.modified().ok())))
        };
        digest(&(
            self.input().collect::<Vec<_>>(),
            facts.script.is_none().then(|| self.caller.get(PATH)),
            entries(self.caller).any(|dir| Path::new(dir).join("sccache").is_file()),
            facts.watch.iter().map(installation).collect::<Vec<_>>(),
        ))
    }

    fn held(&self, attr: &str) -> Option<(State, Record)> {
        let record = read::<Record>(&self.folder(attr).join(RECORD))?;
        let Selection {
            attr: held,
            facts,
            stamp,
        } = &record.selection;
        let rooted = facts.script.is_some() || record.profile.with_file_name(NATIVE).exists();
        (held == attr && rooted && record.profile.is_file()).then_some(())?;
        let state = if facts.stamp(&self.root) != *stamp {
            State::Stale
        } else if self.entry(facts) != record.entry {
            State::EntryStale
        } else {
            State::Current
        };
        Some((state, record))
    }

    fn used(&self, record: Record) -> Record {
        _ = File::open(self.folder(&record.selection.attr).join(RECORD))
            .and_then(|file| file.set_modified(SystemTime::now()));
        record
    }

    fn failure(&self, attr: &str) -> Option<Failure> {
        read(&self.folder(attr).join(LOCK))
    }

    fn failed(&self, attr: &str, error: String) -> Error {
        Error::Failed {
            root: self.root.clone(),
            attr: attr.to_owned(),
            error,
        }
    }

    fn attempt(&self, held: Option<&(State, Record)>) -> u128 {
        let native = Facts::native();
        let facts = held.map_or(&native, |(_, record)| &record.selection.facts);
        digest(&(facts.stamp(&self.root), self.entry(facts)))
    }

    fn fail(&self, attr: &str, attempt: u128, cause: &Error) -> Error {
        let moving = matches!(cause, Error::Changed(_));
        let failure = Failure {
            stamp: if moving { 0 } else { attempt },
            error: cause.to_string(),
        };
        _ = serde_json::to_vec(&failure).map(|json| fs::write(self.folder(attr).join(LOCK), json));
        self.failed(attr, failure.error)
    }

    // --- [SELECTION]

    fn above(&self) -> impl Iterator<Item = &Path> {
        (self.cwd.ancestors()).map_while(|dir| dir.strip_prefix(&self.root).ok())
    }

    fn wanted(&self, enter: &BTreeMap<PathBuf, String>) -> String {
        let routed = || {
            self.above()
                .find_map(|dir| enter.get(dir))
                .map(String::as_str)
        };
        self.choice.or_else(routed).unwrap_or(DEFAULT).to_owned()
    }

    fn resolve(&self) -> (String, Option<(State, Record)>) {
        if let Some(attr) = self.choice {
            return (attr.to_owned(), self.held(attr));
        }
        let stated = self.resident.into_iter().chain([DEFAULT]);
        let cached = folders(&self.cache)
            .filter_map(|folder| Some(folder.file_name()?.to_str()?.to_owned()));
        let mut seen = BTreeSet::new();
        let records = (stated.map(str::to_owned).chain(cached))
            .filter(|attr| seen.insert(attr.clone()))
            .filter_map(|attr| self.held(&attr))
            .try_fold(None, |stale, held| match held.0 {
                State::Stale => ControlFlow::Continue(stale.or(Some(held))),
                State::Current | State::EntryStale => ControlFlow::Break(held),
            });
        let routes = match records {
            ControlFlow::Break(held) => Some(held),
            ControlFlow::Continue(stale) => stale,
        };
        let attr = routes.as_ref().map_or_else(
            || self.resident.unwrap_or(DEFAULT).to_owned(),
            |(_, record)| self.wanted(&record.selection.facts.enter),
        );
        let held = match routes {
            Some(held) if held.1.selection.attr == attr => Some(held),
            _ => self.held(&attr),
        };
        (attr, held)
    }

    pub(crate) fn status(&self) -> (String, &'static str, Option<Error>) {
        let (attr, held) = self.resolve();
        let state = match held {
            Some((State::Current, _)) => "current",
            Some((State::EntryStale | State::Stale, _)) => "stale",
            None => "missing",
        };
        let failure = self
            .failure(&attr)
            .map(|held| self.failed(&attr, held.error));
        (attr, state, failure)
    }

    pub(crate) fn serve(&self) -> (String, Result<Record, Error>) {
        let dir = self.open();
        let (attr, held) = self.resolve();
        let served = dir.and_then(|_dir| {
            if let Some((State::Current, record)) = held {
                return Ok(self.used(record));
            }
            let failure = self.failure(&attr);
            let idle = self.lock(&attr).is_ok_and(|lock| lock.try_lock().is_ok());
            if idle && failure.as_ref().map(|held| held.stamp) != Some(self.attempt(held.as_ref()))
            {
                self.spawn();
            }
            held.map(|(_, record)| record).ok_or_else(|| match failure {
                Some(held) => self.failed(&attr, held.error),
                None => Error::Building {
                    root: self.root.clone(),
                    attr: attr.clone(),
                },
            })
        });
        (attr, served)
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

    fn adopt(&self) -> Option<Selection> {
        let mut stamps = BTreeMap::new();
        (self.cache.parent().into_iter().flat_map(folders))
            .filter(|checkout| *checkout != self.cache && checkout.join(ROOT).is_dir())
            .flat_map(|checkout| folders(&checkout))
            .filter_map(|shell| read::<Record>(&shell.join(RECORD)))
            .map(|record| record.selection)
            .find(|held| {
                let facts = &held.facts;
                let inputs = digest(&(&facts.read, &facts.list, &facts.find));
                let stamp = stamps.entry(inputs);
                held.attr == self.wanted(&facts.enter)
                    && facts.script.as_ref().is_some_and(|script| script.is_file())
                    && held.stamp == *stamp.or_insert_with(|| facts.stamp(&self.root))
            })
    }

    fn select(&self) -> Result<(Selection, Option<Source>), Error> {
        let source = self.edited()?;
        let cached = (source.tree == Tree::Pinned).then(|| self.cached(&source.reference));
        let (attr, facts) = (cached.flatten()).map_or_else(|| self.evaluated(&source), Ok)?;
        let stamp = facts.stamp(&self.root);
        Ok((Selection { attr, facts, stamp }, Some(source)))
    }

    fn cached(&self, reference: &str) -> Option<(String, Facts)> {
        let built = |attr: &str, file: &str| {
            let output = output(reference, attr, &format!(".flakenvFiles.{file}"));
            let path = run(self
                .nix("build")
                .args(["--no-link", "--print-out-paths"])
                .arg(output));
            path.ok().map(|path| PathBuf::from(path.trim()))
        };
        let first = match self.choice {
            Some(attr) => attr.to_owned(),
            None if self.cwd == self.root => DEFAULT.to_owned(),
            None => self.wanted(&read(&built(DEFAULT, "routes")?)?),
        };
        let facts = read::<Facts>(&built(&first, "facts")?)?;
        match self.wanted(&facts.enter) {
            attr if attr == first => Some((attr, facts)),
            attr => read(&built(&attr, "facts")?).map(|facts| (attr, facts)),
        }
    }

    fn evaluated(&self, source: &Source) -> Result<(String, Facts), Error> {
        let dirs = self
            .above()
            .filter(|_| self.choice.is_none())
            .collect::<Vec<_>>();
        let query = serde_json::json!({ "dirs": dirs, "attr": self.choice.unwrap_or(DEFAULT) });
        let text = serde_json::to_string(&query.to_string())?.replace('$', "\\$");
        let selected = run((self.nix("eval"))
            .args(["--json", "--apply"])
            .arg(format!(
                "shells: let query = builtins.fromJSON {text}; in {SELECT}"
            ))
            .arg(format!("{}#.devShells.{SYSTEM}", source.reference)))?;
        let (attr, facts) = serde_json::from_str::<(_, Option<_>)>(&selected)?;
        Ok((attr, facts.unwrap_or_else(Facts::native)))
    }

    // --- [REFRESH]

    fn lock(&self, attr: &str) -> Result<File, Error> {
        let folder = self.folder(attr);
        (fs::create_dir_all(&folder))
            .and_then(|()| {
                File::options()
                    .append(true)
                    .create(true)
                    .open(folder.join(LOCK))
            })
            .map_err(at(&folder))
    }

    fn acquire(
        &self,
        attr: &str,
        held: Vec<File>,
        force: bool,
    ) -> Result<(Vec<File>, bool), Error> {
        let lock = self.lock(attr)?;
        if lock.try_lock().is_ok() {
            return Ok((held.into_iter().chain([lock]).collect(), false));
        }
        drop(held);
        lock.lock().map_err(at(&self.folder(attr)))?;
        match self.failure(attr) {
            Some(failure) if !force && failure.stamp == self.attempt(self.held(attr).as_ref()) => {
                Err(self.failed(attr, failure.error))
            }
            _ => Ok((vec![lock], true)),
        }
    }

    pub(crate) fn wait(&self, force: bool) -> Result<(String, Record), Error> {
        let _dir = self.open()?;
        let (guess, held) = self.resolve();
        let (locks, joined) = self.acquire(&guess, Vec::new(), force)?;
        let force = force && !joined;
        let held = if joined { self.resolve().1 } else { held };
        let (selection, source) = match held {
            Some((State::Current, record)) if !force => {
                return Ok((record.selection.attr.clone(), self.used(record)));
            }
            Some((State::EntryStale, record)) if !force => (record.selection, None),
            held => {
                let attempt = self.attempt(held.as_ref());
                (!force)
                    .then(|| self.adopt())
                    .flatten()
                    .map_or_else(|| self.select(), |selection| Ok((selection, None)))
                    .map_err(|cause| self.fail(&guess, attempt, &cause))?
            }
        };
        let attr = selection.attr.clone();
        let (_locks, joined) = if attr == guess {
            (locks, false)
        } else {
            self.acquire(&attr, locks, force)?
        };
        let held = self.held(&attr);
        let attempt = self.attempt(held.as_ref());
        match held {
            Some((State::Current, record)) if joined => Ok((attr, self.used(record))),
            _ => self
                .publish(selection, source, held.filter(|_| !force))
                .map_err(|cause| self.fail(&attr, attempt, &cause))
                .map(|record| (attr, record)),
        }
    }

    fn publish(
        &self,
        selection: Selection,
        source: Option<Source>,
        held: Option<(State, Record)>,
    ) -> Result<Record, Error> {
        let Selection { attr, facts, stamp } = &selection;
        let folder = self.folder(attr);
        let draft =
            (Builder::new().prefix("generation-").tempdir_in(&folder)).map_err(at(&folder))?;
        let reused = held.filter(|(state, record)| {
            let link = fs::read_link(&record.profile);
            *state != State::Stale || link.is_ok_and(|link| Some(&link) == facts.script.as_ref())
        });
        let profile = match reused {
            Some((_, record)) => record.profile,
            None => self.materialize(&selection, source.as_ref(), draft.path())?,
        };
        let shell = self.capture(&profile, facts)?;
        let settled = facts.stamp(&self.root) == *stamp
            && match source {
                Some(Source {
                    reference,
                    tree: Tree::Copied,
                    ..
                }) if facts.stamp(Path::new(&reference)) == *stamp => true,
                Some(before) => self.edited()? == before,
                None => true,
            };
        settled.ok_or_else(|| Error::Changed(self.root.clone()))?;
        let record = Record {
            entry: self.entry(facts),
            selection,
            profile,
            shell,
        };
        let json = serde_json::to_vec(&record)?;
        (NamedTempFile::new_in(&folder))
            .and_then(|mut file| file.write_all(&json).map(|()| file))
            .and_then(|file| Ok(file.persist(folder.join(RECORD))?))
            .and_then(|_| fs::write(folder.join(LOCK), ""))
            .map_err(at(&folder))?;
        if record.profile.starts_with(draft.path()) {
            _ = draft.keep();
        }
        Ok(record)
    }

    fn materialize(
        &self,
        Selection { attr, facts, .. }: &Selection,
        source: Option<&Source>,
        draft: &Path,
    ) -> Result<PathBuf, Error> {
        let shell = output(source.map_or(".", |source| &source.reference), attr, "");
        let profile = draft.join("profile");
        if let Some(script) = &facts.script {
            let installable = iter::once((script, ""))
                .chain(facts.drv.iter().map(|drv| (drv, "^out")))
                .find(|(path, _)| path.is_file())
                .map_or(shell, |(path, output)| {
                    format!("{}{output}", path.display())
                });
            run((self.nix("build").arg("--out-link").arg(&profile)).arg(installable))?;
        } else {
            let mut script = self.nix("print-dev-env");
            script.arg("--profile").arg(draft.join(NATIVE)).arg(shell);
            fs::write(&profile, run(&mut script)?).map_err(at(&profile))?;
        }
        Ok(profile)
    }

    fn capture(&self, hook: &Path, facts: &Facts) -> Result<Shell, Error> {
        let scratch = TempDir::new().map_err(at(&std::env::temp_dir()))?;
        let temporary = scratch.path().to_string_lossy();
        let search = iter::once(&*temporary).chain(entries(self.caller));
        let exported = run(Command::new(BASH)
            .current_dir(&self.root)
            .env_clear()
            .envs(self.input())
            .env(PATH, search.collect::<Vec<_>>().join(":"))
            .env("TMPDIR", scratch.path())
            .args(["--noprofile", "--norc", "-c", CAPTURE, "bash"])
            .arg(hook))?;
        let exported = (exported.split('\0'))
            .filter_map(|entry| entry.split_once('='))
            .map(|(key, value)| (key.to_owned(), value.to_owned()))
            .collect::<Env>();
        let path = (exported.get(PATH)).ok_or_else(|| Error::Hook(self.root.clone()))?;
        let (own, rest) = path.split_once(&*temporary).unwrap_or(("", path));
        let host = entries(self.caller).collect::<BTreeSet<_>>();
        let path = (own.split(':'))
            .chain(rest.split(':').filter(|entry| !host.contains(entry)))
            .filter(|entry| !entry.is_empty() && *entry != "/path-not-set")
            .map(str::to_owned)
            .collect();
        let unset = (facts.variables.iter())
            .filter(|key| !exported.contains_key(*key))
            .cloned()
            .collect();
        let variables = (exported.into_iter())
            .filter(|(key, value)| {
                let attribute =
                    key.starts_with(|first: char| first.is_ascii_lowercase()) && !key.contains('_');
                key.bytes()
                    .all(|byte| byte.is_ascii_alphanumeric() || byte == b'_')
                    && !(attribute || key.starts_with("__") || SHELL_OWN.contains(&key.as_str()))
                    && !value.starts_with(&*temporary)
                    && self.input().all(|entry| entry != (key, value))
            })
            .collect();
        Ok(Shell {
            variables,
            unset,
            path,
        })
    }

    // --- [SOURCE]

    pub(crate) fn source(&self) -> Result<Source, Error> {
        let encoded =
            |path: &Path| percent_encode(path.as_os_str().as_bytes(), URL_PATH).to_string();
        let source = |tree, reference| Source {
            reference,
            tree,
            edits: None,
        };
        let Some(git_root) = self.root.ancestors().find(|dir| dir.join(".git").exists()) else {
            return Ok(source(
                Tree::Pinned,
                format!("path:{}", encoded(&self.root)),
            ));
        };
        let status = run(&mut self.git([
            "status",
            "--porcelain=v2",
            "--branch",
            "-z",
            "--untracked-files=normal",
        ]))?;
        let (headers, changes) =
            (status.split_terminator('\0')).partition::<Vec<_>, _>(|line| line.starts_with("# "));
        let head = (headers.iter())
            .find_map(|line| line.strip_prefix("# branch.oid "))
            .filter(|head| !head.starts_with('('));
        let hidden = changes.iter().any(|line| {
            let module = line.split(' ').nth(2);
            line.starts_with('?') || module.is_some_and(|sub| sub.starts_with('S') && sub != "S...")
        });
        let url = |rev: Option<&str>| {
            let folder = self.root.strip_prefix(git_root).ok().map(encoded);
            let query = [
                rev.map(|rev| format!("rev={rev}")),
                folder
                    .filter(|dir| !dir.is_empty())
                    .map(|dir| format!("dir={dir}")),
                (git_root.join(".gitmodules").is_file()).then(|| "submodules=1".to_owned()),
            ];
            let query = query.into_iter().flatten().collect::<Vec<_>>().join("&");
            format!("git+file://{}?{query}", encoded(git_root))
        };
        match head {
            Some(head) if changes.is_empty() => Ok(source(Tree::Pinned, url(Some(head)))),
            Some(_) if !hidden => Ok(source(Tree::Edited, url(None))),
            _ => self.copied().map(|store| source(Tree::Copied, store)),
        }
    }

    fn edited(&self) -> Result<Source, Error> {
        let source = self.source()?;
        let diff = ["diff", "HEAD", "--binary", "--no-ext-diff", "--no-textconv"];
        let edits = (source.tree == Tree::Edited)
            .then(|| run(&mut self.git(diff)))
            .transpose()?;
        Ok(Source {
            edits: edits.as_ref().map(digest),
            ..source
        })
    }

    fn copied(&self) -> Result<String, Error> {
        let mut files = BTreeMap::new();
        let mut roots = vec![self.root.clone()];
        while let Some(root) = roots.pop() {
            let visible = [
                "ls-files",
                "--cached",
                "--others",
                "--exclude-standard",
                "-z",
            ];
            let listed = run(self.git(visible).current_dir(&root))?;
            for file in listed
                .split_terminator('\0')
                .filter(|file| !file.ends_with('/'))
            {
                let path = root.join(file);
                let Ok(meta) = fs::symlink_metadata(&path) else {
                    continue;
                };
                if meta.is_dir() && path.join(".git").exists() {
                    roots.push(path.clone());
                }
                for part in path.ancestors() {
                    if files.insert(part.to_path_buf(), true).is_some() {
                        break;
                    }
                }
            }
        }
        let list = NamedTempFile::new().map_err(at(&std::env::temp_dir()))?;
        fs::write(list.path(), serde_json::to_vec(&files)?).map_err(at(list.path()))?;
        run((self
            .nix("eval")
            .args(["--impure", "--raw", "--expr", SNAPSHOT]))
        .env("SOURCE_FILES", list.path())
        .env("SOURCE_ROOT", &self.root))
    }
}

// --- [RETENTION] -----------------------------------------------------------------------

pub(crate) fn prune(cache: &Path, idle: Duration) -> Result<(), Error> {
    let old = |meta: fs::Metadata| {
        (meta.modified()).is_ok_and(|time| time.elapsed().unwrap_or_default() >= idle)
    };
    let remove = |path: PathBuf| {
        let removed = if path.is_dir() {
            fs::remove_dir_all(&path)
        } else {
            fs::remove_file(&path)
        };
        removed.map_err(at(&path)).err()
    };
    let retire = |shell: PathBuf, gone: bool| {
        let lock = File::open(shell.join(LOCK)).ok();
        if lock.as_ref().is_some_and(|file| file.try_lock().is_err()) {
            return Vec::new();
        }
        let used = [shell.join(RECORD), shell.join(LOCK), shell.clone()];
        let used = used.iter().find_map(|path| fs::metadata(path).ok());
        let expired = if gone || used.is_some_and(old) {
            vec![shell]
        } else {
            read::<Record>(&shell.join(RECORD)).map_or_default(|record| {
                (fs::read_dir(&shell).into_iter().flatten().flatten())
                    .filter(|entry| {
                        ![RECORD, LOCK]
                            .map(OsStr::new)
                            .contains(&&*entry.file_name())
                    })
                    .filter(|entry| entry.metadata().is_ok_and(old))
                    .map(|entry| entry.path())
                    .filter(|path| !record.profile.starts_with(path))
                    .collect()
            })
        };
        expired.into_iter().filter_map(remove).collect()
    };
    let failures = folders(cache).filter_map(|checkout| {
        let lock = File::open(&checkout).ok()?;
        lock.try_lock().ok()?;
        let gone = !checkout.join(ROOT).try_exists().ok()?;
        let mut failures = (folders(&checkout))
            .flat_map(|shell| retire(shell, gone))
            .collect::<Vec<_>>();
        if folders(&checkout).next().is_none() {
            failures.extend(remove(checkout));
        }
        Some(failures)
    });
    let failures = failures.flatten().collect::<Vec<_>>();
    failures.is_empty().ok_or(Error::Prune(failures))
}
