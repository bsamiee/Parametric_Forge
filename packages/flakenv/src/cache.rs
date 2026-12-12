// --- [IMPORTS] ---------------------------------------------------------------------------

use std::collections::{BTreeMap, BTreeSet};
use std::fmt::Write as _;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

use serde::{Deserialize, Serialize};
use thiserror::Error;

use crate::router::{
    RouterError, combined_stamp, encode_path_key, git_common_slug, shell_quote, stat_stamp,
};
use crate::trust::{
    StorageDirs, TrustError, ensure_dir_private, sha256_hex, with_file_lock, write_atomic_private,
};

// --- [CONSTANTS] -------------------------------------------------------------------------

const IGNORED_ENV_KEYS: &[&str] = &[
    "BASH",
    "BASH_ENV",
    "DIRENV_DIFF",
    "DIRENV_DIR",
    "DIRENV_IN_ENVRC",
    "DIRENV_WATCHES",
    "ENV",
    "HOSTTYPE",
    "IFS",
    "IN_NIX_SHELL",
    "LINENO",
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

const ISOLATED_RUNNER: &str = r#"
enable -f mktemp mktemp 2>/dev/null || :
declare -A _DEV_ENV_DEFAULTS=()
declare -a _FLAKENV_WATCH_FILES=()
declare -a _FLAKENV_WATCH_DIRS=()
watch_file() {
  local p
  for p in "$@"; do
    _FLAKENV_WATCH_FILES+=("$p")
  done
}
watch_dir() {
  local p
  for p in "$@"; do
    _FLAKENV_WATCH_DIRS+=("$p")
  done
}
_flakenv_had_tmpdir=${TMPDIR+1}; _flakenv_orig_tmpdir=${TMPDIR-}
_flakenv_had_temp=${TEMP+1}; _flakenv_orig_temp=${TEMP-}
_flakenv_had_tempdir=${TEMPDIR+1}; _flakenv_orig_tempdir=${TEMPDIR-}
_flakenv_had_tmp=${TMP+1}; _flakenv_orig_tmp=${TMP-}
_flakenv_had_shell=${SHELL+1}; _flakenv_orig_shell=${SHELL-}
_flakenv_had_oldpwd=${OLDPWD+1}; _flakenv_orig_oldpwd=${OLDPWD-}
_flakenv_had_in_nix=${IN_NIX_SHELL+1}; _flakenv_orig_in_nix=${IN_NIX_SHELL-}

source "$1" >&2

_flakenv_tmp_top=${NIX_BUILD_TOP-}
unset NIX_BUILD_TOP
if [[ -n $_flakenv_had_tmpdir ]]; then export TMPDIR="$_flakenv_orig_tmpdir"; else unset TMPDIR; fi
if [[ -n $_flakenv_had_temp ]]; then export TEMP="$_flakenv_orig_temp"; else unset TEMP; fi
if [[ -n $_flakenv_had_tempdir ]]; then export TEMPDIR="$_flakenv_orig_tempdir"; else unset TEMPDIR; fi
if [[ -n $_flakenv_had_tmp ]]; then export TMP="$_flakenv_orig_tmp"; else unset TMP; fi
if [[ -n $_flakenv_had_shell ]]; then export SHELL="$_flakenv_orig_shell"; else unset SHELL; fi
if [[ -n $_flakenv_had_oldpwd ]]; then export OLDPWD="$_flakenv_orig_oldpwd"; else unset OLDPWD; fi
if [[ -n $_flakenv_had_in_nix ]]; then export IN_NIX_SHELL="$_flakenv_orig_in_nix"; else unset IN_NIX_SHELL; fi
unset DIRENV_IN_ENVRC _flakenv_had_tmpdir _flakenv_orig_tmpdir _flakenv_had_temp _flakenv_orig_temp \
  _flakenv_had_tempdir _flakenv_orig_tempdir _flakenv_had_tmp _flakenv_orig_tmp \
  _flakenv_had_shell _flakenv_orig_shell _flakenv_had_oldpwd _flakenv_orig_oldpwd \
  _flakenv_had_in_nix _flakenv_orig_in_nix

[[ -z $_flakenv_tmp_top ]] || printf 'T\0%s\0' "$_flakenv_tmp_top"
while IFS= read -r _k; do
  [[ $_k == _flakenv_* || $_k == _DEV_ENV_* ]] && continue
  printf 'E\0%s\0%s\0' "$_k" "${!_k}"
done < <(compgen -e)
for _k in "${!_DEV_ENV_DEFAULTS[@]}"; do
  printf 'D\0%s\0%s\0' "$_k" "${_DEV_ENV_DEFAULTS[$_k]}"
done
for _p in "${_FLAKENV_WATCH_FILES[@]}"; do
  printf 'F\0%s\0' "$_p"
done
for _p in "${_FLAKENV_WATCH_DIRS[@]}"; do
  printf 'R\0%s\0' "$_p"
done
"#;

// --- [ERRORS] ----------------------------------------------------------------------------

#[derive(Debug, Error)]
pub(crate) enum CacheError {
    #[error(transparent)]
    Trust(#[from] TrustError),
    #[error(transparent)]
    Router(#[from] RouterError),
    #[error("I/O failure at {path}: {source}")]
    Io {
        path: PathBuf,
        #[source]
        source: std::io::Error,
    },
    #[error("failed to execute {program}: {source}")]
    Spawn {
        program: String,
        #[source]
        source: std::io::Error,
    },
    #[error("nix print-dev-env failed for {attr}: {stderr}")]
    NixBuild { attr: String, stderr: String },
    #[error("isolated shellHook execution failed for {attr}: {stderr}")]
    ShellHook { attr: String, stderr: String },
}

// --- [MODELS] ----------------------------------------------------------------------------

#[derive(Debug, Clone, Serialize, Deserialize)]
pub(crate) struct EnvDiff {
    pub(crate) added_path: Vec<String>,
    pub(crate) path_override: Option<String>,
    pub(crate) exports: BTreeMap<String, String>,
    pub(crate) defaults: BTreeMap<String, String>,
    pub(crate) unsets: BTreeSet<String>,
    pub(crate) watches: Vec<PathBuf>,
    pub(crate) layout_dir: PathBuf,
    pub(crate) did_fallback: bool,
}

#[derive(Debug)]
struct RunnerCapture {
    env: BTreeMap<String, String>,
    defaults: BTreeMap<String, String>,
    watch_files: Vec<PathBuf>,
    watch_dirs: Vec<PathBuf>,
    nix_build_top: Option<PathBuf>,
}

#[derive(Debug, Clone)]
pub(crate) struct BuildConfig<'a> {
    pub(crate) dirs: &'a StorageDirs,
    pub(crate) nix_bin: &'a str,
    pub(crate) bash_bin: &'a str,
    pub(crate) angrr_bin: Option<&'a str>,
    pub(crate) root: &'a Path,
    pub(crate) attr: &'a str,
    pub(crate) base_hash: &'a str,
    pub(crate) route_watches: &'a [PathBuf],
    pub(crate) force_reload: bool,
}

// --- [OPERATIONS] ------------------------------------------------------------------------

pub(crate) fn layout_dir_for(
    dirs: &StorageDirs,
    root: &Path,
    attr: &str,
    base_hash: &str,
) -> PathBuf {
    let slug = git_common_slug(root);
    let key_hash = sha256_hex(&[
        base_hash.as_bytes(),
        b"\0",
        attr.as_bytes(),
        b"\0",
        std::env::consts::ARCH.as_bytes(),
        b"-",
        std::env::consts::OS.as_bytes(),
    ]);
    let short = key_hash.get(..16).unwrap_or(&key_hash);
    dirs.layouts_dir().join(format!("{slug}-{attr}-{short}"))
}

fn last_good_path(dirs: &StorageDirs, root: &Path, attr: &str) -> PathBuf {
    let slug = git_common_slug(root);
    dirs.layouts_dir()
        .join(format!(".last-good-{slug}-{attr}.json"))
}

pub(crate) fn gcroot_alive(layout_dir: &Path) -> bool {
    let gcroot = layout_dir.join("gcroot");
    fs::symlink_metadata(&gcroot).is_ok_and(|meta| meta.file_type().is_symlink())
        && fs::metadata(&gcroot).is_ok()
}

fn layout_watches_valid(layout_dir: &Path) -> bool {
    let watches_file = layout_dir.join("watches.tsv");
    let Ok(text) = fs::read_to_string(watches_file) else {
        return false;
    };
    text.lines()
        .filter(|line| !line.trim().is_empty())
        .all(|line| {
            let mut parts = line.split('\t');
            matches!(
                (parts.next(), parts.next()),
                (Some(path), Some(stamp)) if stat_stamp(Path::new(path)) == stamp
            )
        })
}

fn write_layout_watches(layout_dir: &Path, watches: &[PathBuf]) -> Result<(), CacheError> {
    let mut out = String::new();
    for path in watches {
        if path.file_name().is_some_and(|n| n == ".touched") {
            continue;
        }
        let _ = writeln!(out, "{}\t{}", path.display(), stat_stamp(path));
    }
    write_atomic_private(&layout_dir.join("watches.tsv"), out.as_bytes())?;
    Ok(())
}

pub(crate) fn compute_env(
    cfg: &BuildConfig<'_>,
    before_env: &BTreeMap<String, String>,
) -> Result<EnvDiff, CacheError> {
    let layout_dir = layout_dir_for(cfg.dirs, cfg.root, cfg.attr, cfg.base_hash);
    ensure_dir_private(&layout_dir)?;
    let lock_path = layout_dir.join("build.lock");

    let profile_rc = with_file_lock(&lock_path, || {
        let rc_path = layout_dir.join("profile.rc");
        let warm = !cfg.force_reload
            && gcroot_alive(&layout_dir)
            && rc_path.is_file()
            && layout_watches_valid(&layout_dir);
        if warm {
            return Ok(rc_path);
        }

        let gcroot = layout_dir.join("gcroot");
        let installable = format!(".#{}", cfg.attr);
        let output = Command::new(cfg.nix_bin)
            .current_dir(cfg.root)
            .args([
                "print-dev-env",
                "--no-write-lock-file",
                "--option",
                "allow-import-from-derivation",
                "false",
                "--profile",
            ])
            .arg(&gcroot)
            .arg(&installable)
            .output()
            .map_err(|source| CacheError::Spawn {
                program: cfg.nix_bin.to_owned(),
                source,
            })?;

        if !output.status.success() {
            let stderr = String::from_utf8_lossy(&output.stderr).trim().to_owned();
            return Err(CacheError::NixBuild {
                attr: cfg.attr.to_owned(),
                stderr,
            });
        }

        write_atomic_private(&rc_path, &output.stdout)?;
        touch_angrr_best_effort(cfg.angrr_bin, &layout_dir);
        Ok(rc_path)
    });

    match profile_rc {
        Ok(rc_path) => {
            let diff = evaluate_profile(cfg, &layout_dir, &rc_path, before_env)?;
            write_layout_watches(&layout_dir, &diff.watches)?;
            save_last_good(cfg.dirs, cfg.root, cfg.attr, &diff)?;
            write_fast_env(cfg.dirs, cfg.root, cfg.attr, &diff)?;
            Ok(diff)
        }
        Err(err) => {
            load_last_good(cfg.dirs, cfg.root, cfg.attr).map_or(Err(err), |mut fallback| {
                fallback.did_fallback = true;
                Ok(fallback)
            })
        }
    }
}

fn evaluate_profile(
    cfg: &BuildConfig<'_>,
    layout_dir: &Path,
    profile_rc: &Path,
    before_env: &BTreeMap<String, String>,
) -> Result<EnvDiff, CacheError> {
    let capture = run_isolated_profile(cfg.bash_bin, cfg.root, profile_rc, before_env)?;
    if let Some(ref tmp_top) = capture.nix_build_top
        && tmp_top
            .file_name()
            .is_some_and(|n| n.to_string_lossy().starts_with("nix-shell."))
        && tmp_top.is_dir()
    {
        let _ = fs::remove_dir_all(tmp_top);
    }

    let profile_text = fs::read_to_string(profile_rc).unwrap_or_default();
    let explicit_unsets = extract_explicit_unsets(&profile_text);

    let (added_path, path_override) = diff_path(
        before_env.get("PATH").map(String::as_str),
        capture.env.get("PATH").map(String::as_str),
    );

    let mut exports = BTreeMap::new();
    for (key, val) in &capture.env {
        if key == "PATH"
            || is_ignored_key(key)
            || capture.defaults.contains_key(key)
            || before_env.get(key) == Some(val)
        {
            continue;
        }
        exports.insert(key.clone(), val.clone());
    }

    let mut unsets = BTreeSet::new();
    for key in before_env.keys() {
        if key == "PATH" || is_ignored_key(key) || capture.defaults.contains_key(key) {
            continue;
        }
        if !capture.env.contains_key(key) {
            unsets.insert(key.clone());
        }
    }
    for key in explicit_unsets {
        if !capture.env.contains_key(&key)
            && !exports.contains_key(&key)
            && !capture.defaults.contains_key(&key)
        {
            unsets.insert(key);
        }
    }

    let mut watches = vec![
        cfg.root.join("flake.nix"),
        cfg.root.join("flake.lock"),
        layout_dir.join("gcroot"),
        profile_rc.to_path_buf(),
    ];
    watches.extend(cfg.route_watches.iter().cloned());
    watches.extend(
        capture
            .watch_files
            .into_iter()
            .chain(capture.watch_dirs)
            .map(|p| if p.is_absolute() { p } else { cfg.root.join(p) }),
    );
    watches.retain(|p| p.file_name().is_none_or(|n| n != ".touched"));
    watches.sort();
    watches.dedup();

    Ok(EnvDiff {
        added_path,
        path_override,
        exports,
        defaults: capture.defaults,
        unsets,
        watches,
        layout_dir: layout_dir.to_path_buf(),
        did_fallback: false,
    })
}

fn run_isolated_profile(
    bash_bin: &str,
    root: &Path,
    profile_rc: &Path,
    before_env: &BTreeMap<String, String>,
) -> Result<RunnerCapture, CacheError> {
    let mut cmd = Command::new(bash_bin);
    cmd.current_dir(root)
        .env_clear()
        .envs(
            before_env
                .iter()
                .filter(|(k, _)| k.as_str() != "BASH_ENV" && k.as_str() != "ENV"),
        )
        .env("DIRENV_IN_ENVRC", "1")
        .args(["--norc", "--noprofile", "-c", ISOLATED_RUNNER, "--"])
        .arg(profile_rc)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());

    let output = cmd.output().map_err(|source| CacheError::Spawn {
        program: bash_bin.to_owned(),
        source,
    })?;
    if !output.status.success() {
        let stderr = String::from_utf8_lossy(&output.stderr).trim().to_owned();
        return Err(CacheError::ShellHook {
            attr: profile_rc.display().to_string(),
            stderr,
        });
    }

    Ok(parse_runner_capture(&output.stdout))
}

fn parse_runner_capture(bytes: &[u8]) -> RunnerCapture {
    let mut env = BTreeMap::new();
    let mut defaults = BTreeMap::new();
    let mut watch_files = Vec::new();
    let mut watch_dirs = Vec::new();
    let mut nix_build_top = None;

    let mut fields = bytes.split(|&b| b == 0);
    while let Some(tag) = fields.next() {
        match tag {
            b"E" => {
                if let (Some(k), Some(v)) = (fields.next(), fields.next()) {
                    env.insert(
                        String::from_utf8_lossy(k).into_owned(),
                        String::from_utf8_lossy(v).into_owned(),
                    );
                }
            }
            b"D" => {
                if let (Some(k), Some(v)) = (fields.next(), fields.next()) {
                    defaults.insert(
                        String::from_utf8_lossy(k).into_owned(),
                        String::from_utf8_lossy(v).into_owned(),
                    );
                }
            }
            b"F" => {
                if let Some(p) = fields.next() {
                    let s = String::from_utf8_lossy(p);
                    if !s.is_empty() {
                        watch_files.push(PathBuf::from(s.as_ref()));
                    }
                }
            }
            b"R" => {
                if let Some(p) = fields.next() {
                    let s = String::from_utf8_lossy(p);
                    if !s.is_empty() {
                        watch_dirs.push(PathBuf::from(s.as_ref()));
                    }
                }
            }
            b"T" => {
                if let Some(p) = fields.next() {
                    let s = String::from_utf8_lossy(p);
                    if !s.is_empty() {
                        nix_build_top = Some(PathBuf::from(s.as_ref()));
                    }
                }
            }
            _ => {}
        }
    }

    RunnerCapture {
        env,
        defaults,
        watch_files,
        watch_dirs,
        nix_build_top,
    }
}

fn is_ignored_key(key: &str) -> bool {
    IGNORED_ENV_KEYS.contains(&key)
        || key.starts_with("_FLAKENV_")
        || key.starts_with("_DF_")
        || key.starts_with("DIRENV_")
        || key.starts_with("BASH_FUNC_")
}

fn extract_explicit_unsets(profile_rc: &str) -> Vec<String> {
    profile_rc
        .lines()
        .filter_map(|line| {
            let trimmed = line.trim();
            let rest = trimmed.strip_prefix("unset ")?;
            if rest.starts_with('-') {
                return None;
            }
            Some(
                rest.split_whitespace()
                    .filter(|tok| is_valid_env_ident(tok) && !is_ignored_key(tok))
                    .map(str::to_owned)
                    .collect::<Vec<_>>(),
            )
        })
        .flatten()
        .collect()
}

fn is_valid_env_ident(raw: &str) -> bool {
    let mut chars = raw.chars();
    let Some(first) = chars.next() else {
        return false;
    };
    (first.is_ascii_alphabetic() || first == '_')
        && !raw.starts_with("__dev_")
        && chars.all(|c| c.is_ascii_alphanumeric() || c == '_')
}

fn diff_path(before: Option<&str>, after: Option<&str>) -> (Vec<String>, Option<String>) {
    let Some(after_val) = after else {
        return (Vec::new(), None);
    };
    let before_val = before.unwrap_or_default();
    if after_val == before_val {
        return (Vec::new(), None);
    }
    if before_val.is_empty() {
        let entries = after_val
            .split(':')
            .filter(|s| !s.is_empty())
            .map(str::to_owned)
            .collect();
        return (entries, None);
    }
    if let Some(prefix) = after_val.strip_suffix(&format!(":{before_val}")) {
        let entries = prefix
            .split(':')
            .filter(|s| !s.is_empty())
            .map(str::to_owned)
            .collect();
        return (entries, None);
    }
    (Vec::new(), Some(after_val.to_owned()))
}

fn save_last_good(
    dirs: &StorageDirs,
    root: &Path,
    attr: &str,
    diff: &EnvDiff,
) -> Result<(), CacheError> {
    if let Ok(json) = serde_json::to_vec(diff) {
        write_atomic_private(&last_good_path(dirs, root, attr), &json)?;
    }
    Ok(())
}

fn load_last_good(dirs: &StorageDirs, root: &Path, attr: &str) -> Option<EnvDiff> {
    let bytes = fs::read(last_good_path(dirs, root, attr)).ok()?;
    let diff: EnvDiff = serde_json::from_slice(&bytes).ok()?;
    gcroot_alive(&diff.layout_dir).then_some(diff)
}

pub(crate) fn write_fast_env(
    dirs: &StorageDirs,
    root: &Path,
    attr: &str,
    diff: &EnvDiff,
) -> Result<PathBuf, CacheError> {
    let fast_dir = dirs.fast_dir();
    ensure_dir_private(&fast_dir)?;
    let enc = encode_path_key(root);
    let path = fast_dir.join(format!("{enc}@{attr}.env"));

    let mut script = String::new();
    let _ = writeln!(
        script,
        "_df_l={}",
        shell_quote(&diff.layout_dir.to_string_lossy())
    );
    let _ = write!(script, "_df_w=(");
    for (idx, watch) in diff.watches.iter().enumerate() {
        if idx > 0 {
            script.push(' ');
        }
        script.push_str(&shell_quote(&watch.to_string_lossy()));
    }
    let _ = writeln!(script, ")");
    let _ = writeln!(
        script,
        "_df_s={}",
        shell_quote(&combined_stamp(&diff.watches))
    );
    let _ = writeln!(script, "_df_enter() {{");
    if !diff.added_path.is_empty() {
        let _ = write!(script, "  _df_p");
        for entry in &diff.added_path {
            script.push(' ');
            script.push_str(&shell_quote(entry));
        }
        script.push('\n');
    } else if let Some(ref full_path) = diff.path_override {
        let _ = writeln!(script, "  _df_e PATH {}", shell_quote(full_path));
    }
    for (k, v) in &diff.exports {
        let _ = writeln!(script, "  _df_e {} {}", shell_quote(k), shell_quote(v));
    }
    for (k, v) in &diff.defaults {
        let _ = writeln!(script, "  _df_d {} {}", shell_quote(k), shell_quote(v));
    }
    for k in &diff.unsets {
        let _ = writeln!(script, "  _df_u {}", shell_quote(k));
    }
    let _ = writeln!(script, "}}");

    write_atomic_private(&path, script.as_bytes())?;
    Ok(path)
}

fn touch_angrr_best_effort(angrr_bin: Option<&str>, layout_dir: &Path) {
    let Some(bin) = angrr_bin.filter(|b| !b.is_empty()) else {
        return;
    };
    let status = Command::new(bin)
        .args(["touch", "--silent"])
        .arg(layout_dir)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status();
    if status.is_ok_and(|s| s.success()) {
        let _ = write_atomic_private(&layout_dir.join(".touched"), b"");
    }
}

pub(crate) fn invalidate_layout(
    dirs: &StorageDirs,
    root: &Path,
    attr: &str,
    base_hash: &str,
) -> Result<(), CacheError> {
    let layout_dir = layout_dir_for(dirs, root, attr, base_hash);
    let rc_path = layout_dir.join("profile.rc");
    if rc_path.exists() {
        fs::remove_file(&rc_path).map_err(|source| CacheError::Io {
            path: rc_path,
            source,
        })?;
    }
    Ok(())
}

// --- [TESTS] -----------------------------------------------------------------------------

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn path_prefix_diff_extracts_prepended_bins() {
        let (added, ovr) = diff_path(
            Some("/usr/bin:/bin"),
            Some("/nix/store/abc/bin:/repo/.venv/bin:/usr/bin:/bin"),
        );
        assert_eq!(
            added,
            vec![
                "/nix/store/abc/bin".to_owned(),
                "/repo/.venv/bin".to_owned()
            ]
        );
        assert_eq!(ovr, None);
    }

    #[test]
    fn explicit_unset_extraction_ignores_internal_vars() {
        let sample = "unset NIX_BUILD_CORES builder\nunset UV_PYTHON\nunset -f __dev_default\n";
        assert_eq!(
            extract_explicit_unsets(sample),
            vec!["UV_PYTHON".to_owned()]
        );
    }
}
