// --- [IMPORTS] -------------------------------------------------------------------------

use std::collections::BTreeMap;
use std::fs::{self, File, TryLockError};
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};

use rustix::fs::{AtFlags, CWD, Timespec, Timestamps, UTIME_NOW, utimensat};

use crate::{
    BASH, Error, NIX, at, command, digest, identifier, internal, locked, output, write_atomic,
};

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

fn header(drv: &Path, profile: &Path) -> String {
    format!(
        "# {}\n",
        digest(&[
            drv.as_os_str().as_bytes(),
            b"\0",
            profile.as_os_str().as_bytes()
        ])
    )
}

// Layouts idle past an hour with a collected root go, and so do abandoned candidates
pub(crate) fn prune(cache: &Path) -> Result<(), Error> {
    let layouts = cache.join("layouts");
    let Ok(guard) = File::open(&layouts) else {
        return Ok(());
    };
    match guard.try_lock() {
        Ok(()) => {}
        Err(TryLockError::WouldBlock) => return Ok(()),
        Err(TryLockError::Error(error)) => return Err(at(&layouts)(error)),
    }
    let cutoff = SystemTime::now() - Duration::from_hours(1);
    let stale = |path: &Path| {
        fs::symlink_metadata(path)
            .and_then(|meta| meta.modified())
            .is_ok_and(|time| time < cutoff)
    };
    let entries = |dir: &Path| {
        fs::read_dir(dir)
            .into_iter()
            .flatten()
            .flatten()
            .map(|entry| entry.path())
            .filter(|path| path.is_dir())
            .collect::<Vec<_>>()
    };
    entries(&layouts)
        .into_iter()
        .flat_map(|layout| {
            if stale(&layout) && !layout.join("gcroot").exists() {
                vec![layout]
            } else {
                entries(&layout)
                    .into_iter()
                    .filter(|candidate| {
                        candidate
                            .file_name()
                            .is_some_and(|name| name.as_bytes().starts_with(CANDIDATE.as_bytes()))
                            && stale(candidate)
                    })
                    .collect()
            }
        })
        .try_for_each(|dir| fs::remove_dir_all(&dir).map_err(at(&dir)))
}

impl Layout {
    pub(crate) fn new(cache: &Path, root: &Path, attr: &str, system: &str) -> Self {
        Self {
            dir: cache.join("layouts").join(digest(&[
                root.as_os_str().as_bytes(),
                b"\0",
                attr.as_bytes(),
                b"\0",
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
        fs::create_dir_all(&self.dir).map_err(at(&self.dir))?;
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
        if fs::read_link(self.gcroot()).ok().as_ref() != Some(&path) {
            output(
                command(NIX, root, env)
                    .args(["build", "--out-link"])
                    .arg(self.gcroot())
                    .arg(&path),
            )?;
        }
        Ok(Profile { path, file })
    }

    pub(crate) fn activate(
        &self,
        root: &Path,
        drv: &Path,
        base: &BTreeMap<String, String>,
    ) -> Result<(BTreeMap<String, String>, Profile), Error> {
        let layouts = self.dir.parent().unwrap_or(&self.dir);
        fs::create_dir_all(layouts).map_err(at(layouts))?;
        // Shared lease keeps prune away from a layout under construction
        let lease = File::open(layouts).map_err(at(layouts))?;
        lease.lock_shared().map_err(at(layouts))?;
        let profile = locked(&self.dir.join("build.lock"), || {
            let cached = fs::read_link(self.gcroot()).ok().and_then(|path| {
                fs::read(self.script())
                    .ok()?
                    .starts_with(header(drv, &path).as_bytes())
                    .then_some(())?;
                let file = File::open(&path).ok()?;
                Some(Profile { path, file })
            });
            cached.map_or_else(|| self.build(root, drv, base), Ok)
        })?;
        let script = File::open(self.script()).map_err(at(&self.script()))?;
        let stdout = output(
            command(
                BASH,
                root,
                &base
                    .iter()
                    .filter(|(key, _)| {
                        !internal(key) && !matches!(key.as_str(), "BASH_ENV" | "ENV")
                    })
                    .map(|(key, value)| (key.clone(), value.clone()))
                    .collect(),
            )
            .args(["--noprofile", "--norc", "-ec", CAPTURE])
            .stdin(script),
        )?;
        let captured = String::from_utf8(stdout)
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
            .ok_or_else(|| Error::Hook(root.to_path_buf()))?;
        // Project keys the hook unset leave, and caller-owned bookkeeping stays as it was
        let mut env = base
            .iter()
            .filter(|(key, _)| !owned(key) || captured.contains_key(*key))
            .map(|(key, value)| (key.clone(), value.clone()))
            .collect::<BTreeMap<_, _>>();
        env.extend(captured);
        Ok((env, profile))
    }
}
