// --- [IMPORTS] -------------------------------------------------------------------------

use std::collections::{BTreeMap, BTreeSet};
use std::fs::{self, File, Metadata, OpenOptions};
use std::io::{self, Write};
use std::os::unix::fs::{PermissionsExt, symlink};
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
const SYSTEM: &str = env!("FLAKENV_SYSTEM");

const fn built(path: Option<&'static str>, name: &'static str) -> &'static str {
    match path {
        Some(path) => path,
        None => name,
    }
}

const DEFAULT: &str = "default";
const FLAKE: [&str; 2] = ["flake.nix", "flake.lock"];
const LOCK: &str = "lock";
const PROFILE: &str = "profile";
const RECORD: &str = "shell.json";
const ROOT: &str = "root";
const CAPTURE: &str = r#"source "$1" </dev/null >&2 && exec env -0"#;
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

#[derive(Debug, Deserialize, Serialize)]
struct Facts {
    read: Vec<PathBuf>,
    list: Vec<PathBuf>,
    find: Vec<PathBuf>,
    watch: Vec<PathBuf>,
    enter: BTreeMap<PathBuf, String>,
    variables: Vec<String>,
    script: PathBuf,
    drv: PathBuf,
}

#[derive(Debug, Deserialize)]
struct Selection {
    attr: String,
    facts: Option<Facts>,
}

#[derive(Debug, Deserialize, Serialize)]
pub(crate) struct Record {
    attr: String,
    facts: Option<Facts>,
    stamp: u128,
    entry: u128,
    profile: PathBuf,
    pub(crate) shell: Shell,
}

#[derive(Debug)]
pub(crate) struct Checkout<'a> {
    pub(crate) root: PathBuf,
    cache: PathBuf,
    caller: &'a Env,
}

// --- [FILES] ---------------------------------------------------------------------------

fn at(path: &Path) -> impl FnOnce(io::Error) -> Error + '_ {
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

fn run(command: &mut Command) -> Result<String, Error> {
    let program = PathBuf::from(command.get_program());
    let output = command
        .stdin(Stdio::null())
        .output()
        .map_err(|source| Error::Spawn {
            program: program.clone(),
            source,
        })?;
    match output.status.success() {
        true => Ok(String::from_utf8_lossy(&output.stdout).into_owned()),
        false => Err(Error::Command {
            program,
            cause: format!(
                "{} {}",
                output.status,
                String::from_utf8_lossy(&output.stderr).trim()
            ),
        }),
    }
}

fn tree(path: &Path, bytes: bool) -> Option<u128> {
    let kind = fs::symlink_metadata(path).ok()?.file_type();
    Some(match (kind.is_dir(), bytes) {
        (true, false) => digest(
            &fs::read_dir(path)
                .ok()?
                .flatten()
                .map(|entry| (entry.file_name(), entry.file_type().ok()))
                .collect::<BTreeMap<_, _>>(),
        ),
        (true, true) => {
            let entries = fs::read_dir(path).ok()?.flatten();
            digest(
                &entries
                    .map(|entry| (entry.file_name(), tree(&entry.path(), bytes)))
                    .collect::<BTreeMap<_, _>>(),
            )
        }
        (false, true) => digest(&(
            fs::read_link(path).ok(),
            fs::read(path).ok(),
            fs::metadata(path).ok()?.permissions().mode() & 0o111,
        )),
        (false, false) => digest(&(kind, fs::read_link(path).ok())),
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

    fn siblings(&self) -> impl Iterator<Item = PathBuf> {
        self.cache
            .parent()
            .into_iter()
            .flat_map(folders)
            .filter(move |checkout| checkout != &self.cache && checkout.join(ROOT).is_dir())
    }

    fn open(&self) -> Result<File, Error> {
        fs::create_dir_all(&self.cache).map_err(at(&self.cache))?;
        let dir = File::open(&self.cache).map_err(at(&self.cache))?;
        dir.lock_shared().map_err(at(&self.cache))?;
        let link = self.cache.join(ROOT);
        match fs::read_link(&link) {
            Ok(path) if path == self.root => (),
            _ => {
                let draft = TempDir::new_in(&self.cache).map_err(at(&self.cache))?;
                let target = draft.path().join(ROOT);
                symlink(&self.root, &target)
                    .and_then(|()| fs::rename(target, &link))
                    .map_err(at(&link))?;
            }
        }
        Ok(dir)
    }

    // --- [STAMPS]

    fn stamp(&self, facts: &Facts) -> u128 {
        let tree_hash = |paths: &[PathBuf], bytes| {
            paths
                .iter()
                .map(|path| tree(&self.root.join(path), bytes))
                .collect::<Vec<_>>()
        };
        let found = facts
            .find
            .iter()
            .map(|path| self.root.join(path).exists())
            .collect::<Vec<_>>();
        digest(&(
            SYSTEM,
            NIX,
            GIT,
            BASH,
            std::env::current_exe().ok(),
            tree_hash(&facts.read, true),
            tree_hash(&facts.list, false),
            found,
        ))
    }

    fn input(&self) -> impl Iterator<Item = (&String, &String)> {
        self.caller.iter().filter(|(key, _)| {
            [
                "HOME",
                "USER",
                "FLAKENV_STAMP",
                PATH,
                "CI",
                "ACTIONS_RESULTS_URL",
                "ACTIONS_RUNTIME_TOKEN",
            ]
            .contains(&key.as_str())
                || key.starts_with("XDG_") && key.ends_with("_HOME")
                || key.starts_with("SCCACHE_")
        })
    }

    fn entry(&self, facts: Option<&Facts>) -> u128 {
        let watch = facts
            .into_iter()
            .flat_map(|facts| &facts.watch)
            .map(|path| installation(&self.root.join(path)));
        digest(&(self.input().collect::<Vec<_>>(), watch.collect::<Vec<_>>()))
    }

    fn matches(&self, record: &Record) -> bool {
        record
            .facts
            .as_ref()
            .is_some_and(|facts| self.stamp(facts) == record.stamp)
    }

    fn held(&self, attr: &str) -> Option<Record> {
        read::<Record>(&self.folder(attr).join(RECORD))
            .filter(|held| held.attr == attr && held.profile.is_file())
    }

    fn current(&self, attr: &str) -> Option<Record> {
        self.held(attr)
            .filter(|held| self.matches(held) && held.entry == self.entry(held.facts.as_ref()))
            .inspect(|_| {
                _ = File::open(self.folder(attr).join(RECORD))
                    .and_then(|record| record.set_modified(SystemTime::now()));
            })
    }

    fn failure(&self, attr: &str) -> Option<Error> {
        let error = fs::read_to_string(self.folder(attr).join(LOCK)).ok()?;
        (!error.is_empty()).then(|| self.failed(attr, error))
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

    fn routed(&self, cwd: &Path, facts: &Facts) -> String {
        cwd.ancestors()
            .map_while(|dir| dir.strip_prefix(&self.root).ok())
            .find_map(|dir| facts.enter.get(dir))
            .map_or_else(|| DEFAULT.to_owned(), String::clone)
    }

    fn records(dir: &Path) -> impl Iterator<Item = Record> + use<> {
        folders(dir).filter_map(|shell| read::<Record>(&shell.join(RECORD)))
    }

    pub(crate) fn attr(&self, cwd: &Path) -> String {
        Self::records(&self.cache)
            .filter(|held| self.matches(held))
            .find_map(|held| held.facts.map(|facts| self.routed(cwd, &facts)))
            .unwrap_or_else(|| DEFAULT.to_owned())
    }

    pub(crate) fn serve(
        &self,
        cwd: &Path,
        choice: Option<&str>,
        attr: &str,
    ) -> Result<Record, Error> {
        let _dir = self.open()?;
        self.current(attr).map_or_else(
            || {
                let recent = fs::metadata(self.folder(attr).join(LOCK))
                    .and_then(|meta| meta.modified())
                    .ok()
                    .is_some_and(|time| {
                        time.elapsed().unwrap_or_default() < Duration::from_secs(5)
                    });
                let error = self.failure(attr);
                if !recent || error.is_none() {
                    close_fds::set_fds_cloexec(3, &[]);
                    _ = std::env::current_exe().map(|program| {
                        self.command(&program.to_string_lossy())
                            .arg("refresh")
                            .arg(cwd)
                            .args(choice)
                            .stdin(Stdio::null())
                            .stdout(Stdio::null())
                            .stderr(Stdio::null())
                            .process_group(0)
                            .spawn()
                    });
                }
                self.held(attr).ok_or_else(|| {
                    error.unwrap_or_else(|| Error::Building {
                        root: self.root.clone(),
                        attr: attr.to_owned(),
                    })
                })
            },
            Ok,
        )
    }

    fn select(&self, cwd: &Path, choice: Option<&str>, source: &str) -> Result<Selection, Error> {
        let ancestors = cwd
            .ancestors()
            .map_while(|dir| dir.strip_prefix(&self.root).ok())
            .map(|dir| serde_json::to_string(dir))
            .collect::<Result<Vec<_>, _>>()?
            .join(" ");
        let attr = match choice {
            Some(attr) => serde_json::to_string(attr)?,
            None => format!(r#"let routes = shells.default.flakenv.enter or (builtins.head (builtins.attrValues shells)).flakenv.enter or {{}};
            matches = builtins.filter (dir: builtins.hasAttr dir routes) [ {ancestors} ];
            in if matches == [] then "default" else builtins.getAttr (builtins.head matches) routes"#),
        }.replace("$", "\\$");
        let apply = format!(
            "shells: let attr = {attr}; in {{ inherit attr; facts = (builtins.getAttr attr shells).flakenv or null; }}"
        );
        let result = run(self
            .command(NIX)
            .args(["eval", "--json", "--no-update-lock-file", "--apply", &apply])
            .arg(format!("{source}#devShells.{SYSTEM}")))?;
        Ok(serde_json::from_str(&result)?)
    }

    // --- [REFRESH]

    pub(crate) fn refresh(&self, cwd: &Path, choice: Option<&str>) -> Result<(), Error> {
        self.wait(cwd, choice, false).map(drop)
    }

    pub(crate) fn wait(
        &self,
        cwd: &Path,
        choice: Option<&str>,
        force: bool,
    ) -> Result<(String, Record), Error> {
        let _checkout = self.open()?;
        let local = || Self::records(&self.cache);
        let siblings = || self.siblings().flat_map(|dir| Self::records(&dir));
        let valid = |held: &Record| {
            choice.is_none_or(|attr| held.attr == attr)
                && held
                    .facts
                    .as_ref()
                    .is_some_and(|facts| choice.is_some() || self.routed(cwd, facts) == held.attr)
                && held.profile.is_file()
                && self.matches(held)
        };
        let reusable = match (!force).then(|| local().find(valid)).flatten() {
            Some(held) => {
                if held.entry == self.entry(held.facts.as_ref())
                    && let Ok(lock) = self.lock(&held.attr)
                    && lock.try_lock().is_ok()
                {
                    _ = File::open(self.folder(&held.attr).join(RECORD))
                        .and_then(|record| record.set_modified(SystemTime::now()));
                    return Ok((held.attr.clone(), held));
                }
                Some(held)
            }
            None => (!force).then(|| siblings().find(valid)).flatten(),
        };
        let (selection, source) = match reusable {
            Some(held) => (
                Selection {
                    attr: held.attr,
                    facts: held.facts,
                },
                None,
            ),
            None => {
                let selected = self.source().and_then(|source| {
                    self.select(cwd, choice, &source)
                        .map(|selection| (selection, Some(source)))
                });
                selected.inspect_err(|error| {
                    let attr = choice.unwrap_or(DEFAULT);
                    if let Ok(lock) = self.lock(attr)
                        && lock.try_lock().is_ok()
                    {
                        _ = fs::write(self.folder(attr).join(LOCK), error.to_string());
                    }
                })?
            }
        };
        let Selection { attr, facts } = selection;
        let folder = self.folder(&attr);
        let lock = self.lock(&attr)?;
        let joined = lock.try_lock().is_err();
        if joined {
            lock.lock().map_err(at(&folder))?;
            if let Some(error) = self.failure(&attr) {
                return Err(error);
            }
        }
        if (!force || joined)
            && let Some(record) = self.current(&attr)
        {
            return Ok((attr, record));
        }
        let stamp = facts.as_ref().map_or_default(|facts| self.stamp(facts));
        let build = || {
            let (profile, draft) =
                match self.held(&attr).filter(|held| !force && self.matches(held)) {
                    Some(held) => (held.profile, None),
                    None => {
                        let draft = tempfile::Builder::new()
                            .prefix("generation-")
                            .tempdir_in(&folder)
                            .map_err(at(&folder))?;
                        let profile = draft.path().join(PROFILE);
                        match &facts {
                            Some(facts) => {
                                let installable: std::ffi::OsString = match facts.script.is_file() {
                                    true => facts.script.clone().into_os_string(),
                                    false => format!("{}^out", facts.drv.display()).into(),
                                };
                                run(self
                                    .command(NIX)
                                    .args(["build", "--out-link"])
                                    .arg(&profile)
                                    .arg(installable))?;
                            }
                            None => {
                                let native = draft.path().join("native");
                                let script = run(self
                                    .command(NIX)
                                    .args(["print-dev-env", "--no-update-lock-file", "--profile"])
                                    .arg(native)
                                    .arg(format!("{}#{attr}", source.as_deref().unwrap_or("."))))?;
                                fs::write(&profile, script).map_err(at(&profile))?;
                            }
                        }
                        (profile, Some(draft))
                    }
                };
            let shell = self.capture(&profile, facts.as_ref())?;
            let changed = match source.as_deref() {
                Some(source) if source.contains("?rev=") => self.source()? != source,
                Some(source) if source.starts_with('/') => {
                    facts.as_ref().is_some_and(|facts| {
                        let snapshot = Self {
                            root: PathBuf::from(source),
                            cache: self.cache.clone(),
                            caller: self.caller,
                        };
                        snapshot.stamp(facts) != stamp
                    }) && self.source()? != source
                }
                _ => false,
            };
            if changed
                || facts
                    .as_ref()
                    .is_some_and(|facts| stamp != self.stamp(facts))
            {
                return Err(Error::Changed(self.root.clone()));
            }
            let record = Record {
                attr: attr.clone(),
                entry: self.entry(facts.as_ref()),
                facts,
                stamp,
                profile,
                shell,
            };
            fs::write(folder.join(LOCK), "").map_err(at(&folder))?;
            write(&folder, RECORD, &record)?;
            _ = draft.map(TempDir::keep);
            Ok((attr.clone(), record))
        };
        build().map_err(|error| {
            let message = error.to_string();
            _ = fs::write(folder.join(LOCK), &message);
            self.failed(&attr, message)
        })
    }

    fn capture(&self, hook: &Path, facts: Option<&Facts>) -> Result<Shell, Error> {
        let scratch = scratch()?;
        let exported = run(Command::new(BASH)
            .current_dir(&self.root)
            .env_clear()
            .envs(self.input())
            .env("TMPDIR", scratch.path())
            .args(["--noprofile", "--norc", "-c", CAPTURE, "bash"])
            .arg(hook))?;
        let exported = (exported.split('\0'))
            .filter_map(|entry| entry.split_once('='))
            .map(|(key, value)| (key.to_owned(), value.to_owned()))
            .collect::<Env>();
        let temporary = scratch.path().to_string_lossy();
        let _shell_path = exported
            .get(PATH)
            .ok_or_else(|| Error::Hook(self.root.clone()))?;
        let host = entries(self.caller).collect::<BTreeSet<_>>();
        let path = entries(&exported)
            .filter(|entry| *entry != "/path-not-set" && !host.contains(entry))
            .map(str::to_owned)
            .collect();
        let unset = facts
            .into_iter()
            .flat_map(|facts| &facts.variables)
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

    pub(crate) fn source(&self) -> Result<String, Error> {
        if !self.root.ancestors().any(|path| path.join(".git").exists()) {
            return Ok(format!("path:{}", self.root.display()));
        }
        let mut git = self.command(GIT);
        git.env("GIT_OPTIONAL_LOCKS", "0");
        let status = run(git.args([
            "status",
            "--porcelain=v2",
            "--branch",
            "-z",
            "--untracked-files=normal",
        ]))?;
        let mut lines = status.split('\0').filter(|line| !line.is_empty());
        let head = lines
            .next()
            .and_then(|line| line.strip_prefix("# branch.oid "));
        if let Some(head) = head.filter(|head| !head.starts_with('('))
            && self.root.join(".git").exists()
            && lines.all(|line| line.starts_with("# "))
        {
            let submodules = if self.root.join(".gitmodules").is_file() {
                "&submodules=1"
            } else {
                ""
            };
            return Ok(format!(
                "git+file://{}?rev={head}{submodules}",
                self.root.display()
            ));
        }
        let mut paths = BTreeMap::new();
        let mut roots = vec![self.root.clone()];
        while let Some(root) = roots.pop() {
            let files = run(self.command(GIT).current_dir(&root).args([
                "ls-files",
                "--cached",
                "--others",
                "--exclude-standard",
                "-z",
            ]))?;
            let modules = root.join(".gitmodules").is_file();
            for file in files.split_terminator('\0') {
                let path = root.join(file);
                if modules && !path.is_symlink() && path.join(".git").exists() {
                    roots.push(path.clone());
                }
                paths.extend(
                    Path::new(file)
                        .ancestors()
                        .map(|part| (root.join(part), true)),
                );
            }
        }
        let scratch = scratch()?;
        write(scratch.path(), "paths", &paths)?;
        run(self
            .command(NIX)
            .env("SOURCE_FILES", scratch.path().join("paths"))
            .env("SOURCE_ROOT", &self.root)
            .args([
                "eval",
                "--impure",
                "--raw",
                "--expr",
                r#"
                let files = builtins.fromJSON (builtins.readFile (builtins.getEnv "SOURCE_FILES"));
                in builtins.path {
                  path = /. + builtins.getEnv "SOURCE_ROOT";
                  name = "source";
                  filter = path: _: builtins.hasAttr path files;
                }
            "#,
            ]))
    }
}

// --- [RETENTION] -----------------------------------------------------------------------

pub(crate) fn prune(cache: &Path, idle: Duration) -> Result<(), Error> {
    fn removed(folder: &Path) -> Option<Error> {
        fs::remove_dir_all(folder).map_err(at(folder)).err()
    }
    fn open_lock(path: &Path) -> io::Result<Option<File>> {
        match File::open(path) {
            Ok(file) => Ok(Some(file)),
            Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(None),
            Err(error) => Err(error),
        }
    }
    fn remove_shell(checkout: &Path, gone: bool, shell: &Path) -> Option<Error> {
        let delete = |lock: Option<File>| {
            let outcome = lock
                .as_ref()
                .is_none_or(|file| file.try_lock().is_ok())
                .then(|| removed(shell))
                .flatten();
            drop(lock);
            outcome
        };
        match open_lock(&shell.join(LOCK)) {
            Ok(Some(file)) => delete(Some(file)),
            Ok(None) if gone => {
                let name = shell.file_name().unwrap_or_default().to_string_lossy();
                open_lock(&checkout.join(format!("{name}.lock")))
                    .ok()
                    .and_then(delete)
            }
            _ => None,
        }
    }
    let used = |shell: &Path| {
        [shell.join(RECORD), shell.join(LOCK), shell.to_path_buf()]
            .into_iter()
            .find_map(|path| fs::metadata(path).and_then(|meta| meta.modified()).ok())
            .is_none_or(|time| time.elapsed().unwrap_or_default() < idle)
    };
    let failures = folders(cache)
        .filter_map(|checkout| {
            let lock = File::open(&checkout).ok()?;
            lock.try_lock().ok()?;
            let root = checkout.join(ROOT);
            let gone = match fs::read_link(&root) {
                Ok(path) => !path.try_exists().ok()?,
                Err(error) if error.kind() == io::ErrorKind::InvalidInput => {
                    let path = fs::read_to_string(&root).ok()?;
                    !Path::new(path.trim()).try_exists().ok()?
                }
                _ => return None,
            };
            let failures = folders(&checkout)
                .filter_map(|shell| {
                    if gone || !used(&shell) {
                        return remove_shell(&checkout, gone, &shell);
                    }
                    let held = read::<Record>(&shell.join(RECORD))?;
                    let file = File::open(shell.join(LOCK)).ok()?;
                    file.try_lock().ok()?;
                    let legacy = fs::read_dir(&shell)
                        .ok()?
                        .flatten()
                        .filter(|entry| {
                            let name = entry.file_name();
                            let name = name.to_string_lossy();
                            (name == PROFILE
                                || name
                                    .strip_prefix("profile-")
                                    .and_then(|s| s.strip_suffix("-link"))
                                    .is_some_and(|n| n.parse::<u64>().is_ok()))
                                && entry.file_type().is_ok_and(|kind| kind.is_symlink())
                                && fs::symlink_metadata(entry.path())
                                    .and_then(|meta| meta.modified())
                                    .is_ok_and(|time| time.elapsed().unwrap_or_default() >= idle)
                        })
                        .find_map(|entry| {
                            fs::remove_file(entry.path())
                                .map_err(at(&entry.path()))
                                .err()
                        });
                    legacy.or_else(|| {
                        folders(&shell)
                            .filter(|dir| {
                                dir.file_name().is_some_and(|name| {
                                    name.as_encoded_bytes().starts_with(b"generation-")
                                })
                            })
                            .filter(|dir| !held.profile.starts_with(dir) && !used(dir))
                            .find_map(|dir| removed(&dir))
                    })
                })
                .collect::<Vec<_>>();
            let empty = gone && folders(&checkout).next().is_none();
            Some(
                failures
                    .into_iter()
                    .chain(empty.then(|| removed(&checkout)).flatten()),
            )
        })
        .flatten()
        .collect::<Vec<_>>();
    failures
        .is_empty()
        .then_some(())
        .ok_or_else(|| Error::Prune(failures))
}
