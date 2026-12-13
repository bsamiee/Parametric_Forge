// --- [IMPORTS] -------------------------------------------------------------------------

use std::collections::BTreeMap;
use std::fs::{self, File, TryLockError};
use std::io::{BufRead as _, BufReader};
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};

use rustix::fs::{AtFlags, CWD, Timespec, Timestamps, UTIME_NOW, utimensat};

use crate::env::{identifier, internal};
use crate::{BASH, Error, NIX, at, command, digest, locked, output, removed, write_atomic};

// --- [CONSTANTS] -----------------------------------------------------------------------

// Third-party hook nix-shell temporary directories are removed once empty
const CAPTURE: &str = r#"
_flakenv_top=${NIX_BUILD_TOP-}
trap '[[ ${NIX_BUILD_TOP-} != */nix-shell.* || $NIX_BUILD_TOP == "$_flakenv_top" ]] || command rmdir -- "$NIX_BUILD_TOP" 2>/dev/null || :' EXIT
source /dev/fd/3 3<&0 </dev/null >&2
IFS=$' \t\n'
for _flakenv_key in ${ compgen -e; }; do printf '%s=%s\0' "$_flakenv_key" "${!_flakenv_key}"; done
"#;

const CANDIDATE: &str = ".profile-";

// Bash sets these itself, so they never change what a replay exports
const VOLATILE: &[&str] = &["OLDPWD", "PWD", "SHLVL", "_"];

// Bash and Nix build bookkeeping that never belongs to a project environment
const SHELL_VARS: &[&str] = &[
    "BASH",
    "BASH_ENV",
    "ENV",
    "HOSTTYPE",
    "IFS",
    "IN_NIX_SHELL",
    "MACHTYPE",
    "NIX_BUILD_CORES",
    "NIX_BUILD_TOP",
    "NIX_STORE",
    "OLDPWD",
    "OPTERR",
    "OSTYPE",
    "PS1",
    "PS2",
    "PS4",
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
    "nix_saved_PATH",
    "nix_saved_XDG_DATA_DIRS",
    "out",
    "outputs",
    "shellHook",
    "stdenv",
    "system",
];

// --- [MODELS] --------------------------------------------------------------------------

// One directory per checkout, shell and system holds its GC root and replay script
#[derive(Debug)]
pub(crate) struct Layout {
    pub(crate) dir: PathBuf,
}

// Open profiles stay Nix runtime roots while a process holds them
#[derive(Debug)]
pub(crate) struct Profile {
    pub(crate) path: PathBuf,
    pub(crate) file: File,
}

// --- [OPERATIONS] ----------------------------------------------------------------------

fn owned(key: &str) -> bool {
    identifier(key) && !internal(key) && !SHELL_VARS.contains(&key)
}

// Replay script names its derivation and profile, so a stale route can serve whichever one the layout holds
fn header(drv: &Path, profile: &Path) -> String {
    format!("# {} {}\n", drv.display(), profile.display())
}

// Layouts idle past an hour with a collected root go, and so do abandoned candidates
pub(crate) fn prune(cache: &Path) -> Result<(), Error> {
    let layouts = cache.join("layouts");
    let cutoff = SystemTime::now() - Duration::from_hours(1);
    let stale = |path: &Path| {
        fs::symlink_metadata(path)
            .and_then(|meta| meta.modified())
            .is_ok_and(|time| time < cutoff)
    };
    let dirs = |dir: &Path| {
        fs::read_dir(dir)
            .into_iter()
            .flatten()
            .flatten()
            .map(|entry| entry.path())
            .filter(|path| path.is_dir())
            .collect::<Vec<_>>()
    };
    let Ok(guard) = File::open(&layouts) else {
        return Ok(());
    };
    match guard.try_lock() {
        Err(TryLockError::WouldBlock) => Ok(()),
        Err(TryLockError::Error(error)) => Err(at(&layouts)(error)),
        Ok(()) => {
            let (expired, held): (Vec<_>, Vec<_>) = dirs(&layouts)
                .into_iter()
                .partition(|layout| stale(layout) && !layout.join("gcroot").exists());
            let abandoned = held
                .iter()
                .flat_map(|layout| dirs(layout))
                .filter(|candidate| {
                    candidate
                        .file_name()
                        .is_some_and(|name| name.as_bytes().starts_with(CANDIDATE.as_bytes()))
                        && stale(candidate)
                });
            let captures = held
                .iter()
                .flat_map(|layout| fs::read_dir(layout.join("captures")).into_iter().flatten())
                .flatten()
                .map(|entry| entry.path())
                .filter(|capture| stale(capture));
            expired
                .into_iter()
                .chain(abandoned)
                .try_for_each(|dir| fs::remove_dir_all(&dir).map_err(at(&dir)))
                .and_then(|()| {
                    captures
                        .into_iter()
                        .try_for_each(|capture| fs::remove_file(&capture).map_err(at(&capture)))
                })
        }
    }
}

impl Layout {
    pub(crate) fn new(cache: &Path, root: &Path, attr: &str, system: &str) -> Self {
        Self {
            dir: cache.join("layouts").join(digest(&[
                root.as_os_str().as_bytes(),
                attr.as_bytes(),
                system.as_bytes(),
            ])),
        }
    }

    pub(crate) fn script(&self) -> PathBuf {
        self.dir.join("profile.rc")
    }

    fn gcroot(&self) -> PathBuf {
        self.dir.join("gcroot")
    }

    fn captures(&self) -> PathBuf {
        self.dir.join("captures")
    }

    // Reload replays the hook again, so remembered exports go with the script
    pub(crate) fn forget(&self) -> Result<(), Error> {
        removed(&self.script())?;
        match fs::remove_dir_all(self.captures()) {
            Err(error) if error.kind() != std::io::ErrorKind::NotFound => {
                Err(at(&self.captures())(error))
            }
            Ok(()) | Err(_) => Ok(()),
        }
    }

    pub(crate) fn ready(&self, drv: &Path, stale: bool) -> bool {
        self.held(drv, stale).is_some()
    }

    pub(crate) fn alive(&self) -> bool {
        self.gcroot().exists()
    }

    // Each use renews root mtime, and redeploy clean expires roots unused for two weeks
    pub(crate) fn touch(&self) {
        let now = Timespec {
            tv_sec: 0,
            tv_nsec: UTIME_NOW,
        };
        _ = utimensat(
            CWD,
            self.gcroot(),
            &Timestamps {
                last_access: now,
                last_modification: now,
            },
            AtFlags::SYMLINK_NOFOLLOW,
        );
    }

    // Replay scripts bind to their derivation and profile, so a stale one is never reused
    fn build(
        &self,
        root: &Path,
        drv: &Path,
        env: &BTreeMap<String, String>,
    ) -> Result<Profile, Error> {
        let candidate = tempfile::Builder::new()
            .prefix(CANDIDATE)
            .tempdir_in(&self.dir)
            .map_err(at(&self.dir))?;
        let link = candidate.path().join("profile");
        let script = output(
            command(NIX, root, env)
                .args(["print-dev-env", "--profile"])
                .arg(&link)
                .arg(format!("{}^out", drv.display())),
        )?;
        let path = fs::canonicalize(&link).map_err(at(&link))?;
        let file = File::open(&path).map_err(at(&path))?;
        write_atomic(
            &self.script(),
            &[header(drv, &path).as_bytes(), &script].concat(),
        )?;
        (fs::read_link(self.gcroot()).ok().as_ref() != Some(&path))
            .then(|| {
                output(
                    command(NIX, root, env)
                        .args(["build", "--out-link"])
                        .arg(self.gcroot())
                        .arg(&path),
                )
            })
            .transpose()?;
        Ok(Profile { path, file })
    }

    // Held layouts serve without a lock, so a background rebuild never stalls a shell; a collected root rebuilds
    fn held(&self, drv: &Path, stale: bool) -> Option<(String, Profile)> {
        fs::read_link(self.gcroot()).ok()?;
        let mut line = String::new();
        BufReader::new(File::open(self.script()).ok()?)
            .read_line(&mut line)
            .ok()?;
        let (from, path) = line
            .strip_prefix("# ")?
            .strip_suffix('\n')?
            .split_once(' ')?;
        let path = PathBuf::from(path);
        (stale || Path::new(from) == drv).then_some(())?;
        let file = File::open(&path).ok()?;
        Some((line, Profile { path, file }))
    }

    pub(crate) fn profile(
        &self,
        root: &Path,
        drv: &Path,
        base: &BTreeMap<String, String>,
        stale: bool,
    ) -> Result<(String, Profile), Error> {
        self.held(drv, stale).map_or_else(
            || {
                let layouts = self.dir.parent().unwrap_or(&self.dir);
                fs::create_dir_all(layouts).map_err(at(layouts))?;
                // Shared lease keeps prune away from a layout under construction
                let lease = File::open(layouts).map_err(at(layouts))?;
                lease.lock_shared().map_err(at(layouts))?;
                locked(&self.dir.join("build.lock"), || {
                    self.held(drv, stale).map_or_else(
                        || {
                            self.build(root, drv, base)
                                .map(|profile| (header(drv, &profile.path), profile))
                        },
                        Ok,
                    )
                })
            },
            Ok,
        )
    }

    // One replay per script and caller environment, so later shells read its exports instead of running bash
    fn capture(
        &self,
        root: &Path,
        header: &str,
        base: &BTreeMap<String, String>,
    ) -> Result<BTreeMap<String, String>, Error> {
        let input = base
            .iter()
            .filter(|(key, _)| !internal(key) && !matches!(key.as_str(), "BASH_ENV" | "ENV"))
            .map(|(key, value)| (key.clone(), value.clone()))
            .collect::<BTreeMap<_, _>>();
        let memo = self.captures().join(digest(&[
            header.as_bytes(),
            &serde_json::to_vec(
                &input
                    .iter()
                    .filter(|(key, _)| !VOLATILE.contains(&key.as_str()))
                    .collect::<BTreeMap<_, _>>(),
            )?,
        ]));
        let stdout = fs::read(&memo).or_else(|_| {
            let script = File::open(self.script()).map_err(at(&self.script()))?;
            output(
                command(BASH, root, &input)
                    .args(["--noprofile", "--norc", "-ec", CAPTURE])
                    .stdin(script),
            )
            .and_then(|stdout| write_atomic(&memo, &stdout).map(|()| stdout))
        })?;
        String::from_utf8(stdout)
            .ok()
            .and_then(|text| {
                text.strip_suffix('\0').map(|text| {
                    text.split('\0')
                        .filter_map(|entry| entry.split_once('='))
                        .filter(|(key, _)| owned(key))
                        .map(|(key, value)| (key.to_owned(), value.to_owned()))
                        .collect::<BTreeMap<_, _>>()
                })
            })
            .ok_or_else(|| Error::Hook(root.to_path_buf()))
    }

    pub(crate) fn activate(
        &self,
        root: &Path,
        drv: &Path,
        base: &BTreeMap<String, String>,
        stale: bool,
    ) -> Result<(BTreeMap<String, String>, Profile), Error> {
        let (header, profile) = self.profile(root, drv, base, stale)?;
        let captured = self.capture(root, &header, base)?;
        // Project keys the hook unset leave, and caller-owned bookkeeping stays as it was
        Ok((
            base.iter()
                .filter(|(key, _)| !owned(key))
                .map(|(key, value)| (key.clone(), value.clone()))
                .chain(captured)
                .collect(),
            profile,
        ))
    }
}
