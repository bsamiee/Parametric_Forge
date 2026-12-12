// --- [IMPORTS] ---------------------------------------------------------------------------

use std::fs::{self, Permissions};
use std::io::{self, Write};
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::{self, Command, Stdio};
use std::sync::atomic::{AtomicU64, Ordering};

use serde_json::Value;

// --- [CONSTANTS] -------------------------------------------------------------------------

static CASE_SEQ: AtomicU64 = AtomicU64::new(0);

// --- [HELPERS] ---------------------------------------------------------------------------

struct TempCase {
    root: PathBuf,
}

impl TempCase {
    fn new(tag: &str) -> io::Result<Self> {
        let seq = CASE_SEQ.fetch_add(1, Ordering::Relaxed);
        let root =
            std::env::temp_dir().join(format!("flakenv-exports-{tag}-{}-{seq}", process::id()));
        let _ = fs::remove_dir_all(&root);
        fs::create_dir_all(&root)?;
        Ok(Self { root })
    }

    fn write_exec(&self, name: &str, body: &str) -> io::Result<PathBuf> {
        let path = self.root.join(name);
        fs::write(&path, body)?;
        fs::set_permissions(&path, Permissions::from_mode(0o755))?;
        Ok(path)
    }
}

impl Drop for TempCase {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.root);
    }
}

fn setup_fake_flake(case: &TempCase) -> io::Result<(PathBuf, PathBuf, PathBuf)> {
    let proj = case.root.join("project");
    let fake_store = case.root.join("store-env");
    fs::create_dir_all(&proj)?;
    fs::create_dir_all(fake_store.join("bin"))?;
    fs::write(proj.join("flake.nix"), "{ outputs = _: {}; }\n")?;
    fs::write(proj.join("flake.lock"), "{\"version\":7}\n")?;
    fs::write(proj.join("watched.toml"), "v = 1\n")?;

    let fail_flag = case.root.join("fail-nix");
    let fake_nix = case.write_exec(
        "fake-nix",
        &format!(
            "#!/bin/sh\n\
             if [ \"$1\" = \"eval\" ]; then\n\
               exit 1\n\
             fi\n\
             if [ \"$1\" = \"print-dev-env\" ]; then\n\
               if [ -f '{fail}' ]; then\n\
                 printf 'syntax error in flake.nix\\n' >&2\n\
                 exit 1\n\
               fi\n\
               profile=\"\"\n\
               while [ $# -gt 0 ]; do\n\
                 if [ \"$1\" = \"--profile\" ]; then shift; profile=\"$1\"; fi\n\
                 shift\n\
               done\n\
               ln -sfn '{store}' \"$profile\"\n\
               cat <<'SCRIPT'\n\
export PATH=\"{store}/bin:$PATH\"\n\
export DEMO_VAR=\"hello-world\"\n\
unset DROP_ME\n\
_DEV_ENV_DEFAULTS[DEFAULT_KEY]=\"default-val\"\n\
[[ -n ${{DEFAULT_KEY-}} ]] || export DEFAULT_KEY=\"default-val\"\n\
watch_file \"$PWD/watched.toml\"\n\
SCRIPT\n\
               exit 0\n\
             fi\n\
             exit 1\n",
            fail = fail_flag.display(),
            store = fake_store.display(),
        ),
    )?;
    Ok((proj, fake_nix, fail_flag))
}

fn base_cmd(case_dir: &Path, cwd: &Path, fake_nix: &Path) -> Command {
    let mut cmd = Command::new(env!("CARGO_BIN_EXE_flakenv"));
    cmd.current_dir(cwd)
        .env("HOME", case_dir.join("home"))
        .env("XDG_CACHE_HOME", case_dir.join("cache"))
        .env("XDG_STATE_HOME", case_dir.join("state"))
        .env("FLAKENV_TRUSTED_PREFIXES", case_dir)
        .env("FLAKENV_NIX_BIN", fake_nix)
        .env("FLAKENV_BASH_BIN", "bash")
        .env_remove("FLAKENV_ANGRR_BIN")
        .env_remove("DIRENV_DIR")
        .env_remove("DIRENV_WATCHES")
        .env_remove("DIRENV_DIFF");
    cmd
}

// --- [TESTS] -----------------------------------------------------------------------------

#[test]
fn export_writes_private_fast_cache_and_preserves_defaults() -> io::Result<()> {
    let case = TempCase::new("fast-cache")?;
    let (proj, fake_nix, _) = setup_fake_flake(&case)?;

    let out = base_cmd(&case.root, &proj, &fake_nix)
        .env("DEFAULT_KEY", "caller-override")
        .env("DROP_ME", "stale")
        .args(["export", "zsh"])
        .output()?;
    assert!(
        out.status.success(),
        "stderr: {}",
        String::from_utf8_lossy(&out.stderr)
    );
    let stdout = String::from_utf8_lossy(&out.stdout);
    assert!(stdout.contains("export DEMO_VAR='hello-world';"));
    assert!(stdout.contains("unset DROP_ME;"));
    assert!(!stdout.contains("DEFAULT_KEY="));

    let fast_dir = case.root.join("cache/flakenv/fast");
    let dir_mode = fs::metadata(&fast_dir)?.permissions().mode() & 0o777;
    assert_eq!(dir_mode, 0o700);

    let env_files: Vec<PathBuf> = fs::read_dir(&fast_dir)?
        .flatten()
        .map(|e| e.path())
        .filter(|p| p.extension().is_some_and(|e| e == "env"))
        .collect();
    assert_eq!(env_files.len(), 1);
    let Some(first_env) = env_files.first() else {
        return Err(io::Error::other("missing fast cache file"));
    };
    let file_mode = fs::metadata(first_env)?.permissions().mode() & 0o777;
    assert_eq!(file_mode, 0o600);
    let body = fs::read_to_string(first_env)?;
    assert!(body.contains("_df_d 'DEFAULT_KEY' 'default-val'"));
    assert!(body.contains("watched.toml"));
    Ok(())
}

#[test]
fn json_export_is_clean_and_idempotent_for_ide() -> io::Result<()> {
    let case = TempCase::new("json")?;
    let (proj, fake_nix, _) = setup_fake_flake(&case)?;

    let first = base_cmd(&case.root, &proj, &fake_nix)
        .env("DROP_ME", "stale")
        .args(["export", "json", "--clean"])
        .output()?;
    assert!(first.status.success());
    let parsed: Value = serde_json::from_slice(&first.stdout)
        .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?;
    assert_eq!(
        parsed.get("DEMO_VAR").and_then(Value::as_str),
        Some("hello-world")
    );
    assert_eq!(
        parsed.get("DEFAULT_KEY").and_then(Value::as_str),
        Some("default-val")
    );
    assert_eq!(parsed.get("DROP_ME"), Some(&Value::Null));
    let dir_val = parsed
        .get("DIRENV_DIR")
        .and_then(Value::as_str)
        .unwrap_or_default();
    let watches_val = parsed
        .get("DIRENV_WATCHES")
        .and_then(Value::as_str)
        .unwrap_or_default();
    let diff_val = parsed
        .get("DIRENV_DIFF")
        .and_then(Value::as_str)
        .unwrap_or_default();
    assert_ne!(dir_val, "");
    assert_ne!(watches_val, "");
    assert_ne!(diff_val, "");

    // Re-running with identical DIRENV_DIR and DIRENV_WATCHES emits empty no-op stdout
    let second = base_cmd(&case.root, &proj, &fake_nix)
        .env("DIRENV_DIR", dir_val)
        .env("DIRENV_WATCHES", watches_val)
        .env("DIRENV_DIFF", diff_val)
        .args(["export", "json"])
        .output()?;
    assert!(second.status.success());
    assert_eq!(second.stdout, b"");

    // Leaving directory emits unload diff restoring previous values
    let outside = case.root.join("outside");
    fs::create_dir_all(&outside)?;
    let unload = base_cmd(&case.root, &outside, &fake_nix)
        .env("DIRENV_DIR", dir_val)
        .env("DIRENV_WATCHES", watches_val)
        .env("DIRENV_DIFF", diff_val)
        .args(["export", "json"])
        .output()?;
    assert!(unload.status.success());
    let unload_val: Value = serde_json::from_slice(&unload.stdout)
        .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?;
    assert_eq!(unload_val.get("DEMO_VAR"), Some(&Value::Null));
    assert_eq!(
        unload_val.get("DROP_ME").and_then(Value::as_str),
        Some("stale")
    );
    assert_eq!(unload_val.get("DIRENV_DIR"), Some(&Value::Null));
    Ok(())
}

#[test]
fn fallback_uses_last_good_without_poisoning_fast_cache() -> io::Result<()> {
    let case = TempCase::new("fallback")?;
    let (proj, fake_nix, fail_flag) = setup_fake_flake(&case)?;

    // Warm build populates .last-good
    let warm = base_cmd(&case.root, &proj, &fake_nix)
        .args(["export", "zsh"])
        .output()?;
    assert!(warm.status.success());

    // Break flake.nix and flip fake-nix to fail
    fs::write(&fail_flag, "1")?;
    fs::write(proj.join("flake.nix"), "{ broken = ; }\n")?;

    let fallback = base_cmd(&case.root, &proj, &fake_nix)
        .args(["export", "zsh"])
        .output()?;
    assert!(!fallback.status.success());
    let stdout = String::from_utf8_lossy(&fallback.stdout);
    assert!(stdout.contains("export FLAKENV_DID_FALLBACK='1';"));
    assert!(stdout.contains("export DEMO_VAR='hello-world';"));
    Ok(())
}

#[test]
fn hook_claude_emits_watch_paths_and_writes_env_file() -> io::Result<()> {
    let case = TempCase::new("claude")?;
    let (proj, fake_nix, _) = setup_fake_flake(&case)?;
    let claude_env = case.root.join("claude.env");

    let mut child = base_cmd(&case.root, &proj, &fake_nix)
        .env("CLAUDE_ENV_FILE", &claude_env)
        .args(["hook", "claude"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()?;
    if let Some(mut stdin) = child.stdin.take() {
        stdin.write_all(b"{\"hook_event_name\":\"SessionStart\"}\n")?;
    }
    let out = child.wait_with_output()?;
    assert!(out.status.success());
    let parsed: Value = serde_json::from_slice(&out.stdout)
        .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?;
    let hook_out = parsed
        .get("hookSpecificOutput")
        .ok_or_else(|| io::Error::other("hookSpecificOutput missing"))?;
    assert_eq!(
        hook_out.get("hookEventName").and_then(Value::as_str),
        Some("SessionStart")
    );
    let watches = hook_out
        .get("watchPaths")
        .and_then(Value::as_array)
        .ok_or_else(|| io::Error::other("watchPaths missing"))?;
    assert_ne!(watches.len(), 0);
    assert!(
        watches
            .iter()
            .all(|v| !v.as_str().unwrap_or_default().ends_with(".touched"))
    );
    let env_text = fs::read_to_string(&claude_env)?;
    assert!(env_text.contains("export DEMO_VAR='hello-world';"));
    Ok(())
}
