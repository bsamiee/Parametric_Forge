// --- [IMPORTS] ---------------------------------------------------------------------------

use std::fs::{self, Permissions};
use std::io;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::{self, Command};
use std::sync::atomic::{AtomicU64, Ordering};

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
            std::env::temp_dir().join(format!("flakenv-routing-{tag}-{}-{seq}", process::id()));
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

fn flakenv_cmd(case_dir: &Path, cwd: &Path) -> Command {
    let mut cmd = Command::new(env!("CARGO_BIN_EXE_flakenv"));
    cmd.current_dir(cwd)
        .env("HOME", case_dir.join("home"))
        .env("XDG_CACHE_HOME", case_dir.join("cache"))
        .env("XDG_STATE_HOME", case_dir.join("state"))
        .env("FLAKENV_TRUSTED_PREFIXES", case_dir)
        .env_remove("DIRENV_DIR")
        .env_remove("DIRENV_WATCHES")
        .env_remove("DIRENV_DIFF");
    cmd
}

// --- [TESTS] -----------------------------------------------------------------------------

#[test]
fn skips_flake_without_lockfile() -> io::Result<()> {
    let case = TempCase::new("no-lock")?;
    let proj = case.root.join("template-proj");
    fs::create_dir_all(&proj)?;
    fs::write(proj.join("flake.nix"), "{ outputs = _: {}; }\n")?;

    let out = flakenv_cmd(&case.root, &proj)
        .args(["export", "zsh"])
        .output()?;
    assert!(out.status.success());
    assert_eq!(out.stdout, b"");
    assert!(!proj.join("flake.lock").exists());
    Ok(())
}

#[test]
fn delegates_envrc_to_direnv_fallback() -> io::Result<()> {
    let case = TempCase::new("envrc")?;
    let proj = case.root.join("third-party");
    fs::create_dir_all(&proj)?;
    fs::write(proj.join(".envrc"), "export FROM_ENVRC=1\n")?;

    let fake_direnv = case.write_exec(
        "fake-direnv",
        "#!/bin/sh\nprintf 'DIRENV_FALLBACK:%s\\n' \"$*\"\n",
    )?;

    let out = flakenv_cmd(&case.root, &proj)
        .env("FLAKENV_DIRENV_BIN", &fake_direnv)
        .args(["export", "zsh"])
        .output()?;
    assert!(out.status.success());
    let stdout = String::from_utf8_lossy(&out.stdout);
    assert!(stdout.contains("DIRENV_FALLBACK:export zsh"));
    Ok(())
}

#[test]
fn routes_subdirectories_and_invalidates_on_route_watch() -> io::Result<()> {
    let case = TempCase::new("routes")?;
    let proj = case.root.join("mono");
    let sub = proj.join("libs/py/sub");
    fs::create_dir_all(&sub)?;
    fs::write(proj.join("flake.nix"), "{ outputs = _: {}; }\n")?;
    fs::write(proj.join("flake.lock"), "{\"version\":7}\n")?;
    fs::write(
        proj.join("libs/py/pyproject.toml"),
        "members = [\"libs/py/sub\"]\n",
    )?;

    let eval_log = case.root.join("eval.log");
    let fake_nix = case.write_exec(
        "fake-nix",
        &format!(
            "#!/bin/sh\n\
             if [ \"$1\" = \"eval\" ]; then\n\
               printf 'eval\\n' >> '{}'\n\
               printf '{{\"routes\":{{\"sub\":[\"libs/py/sub\"],\"default\":[\".\"]}},\"route_watches\":[\"libs/py/pyproject.toml\"]}}'\n\
               exit 0\n\
             fi\n\
             exit 1\n",
            eval_log.display()
        ),
    )?;

    let first = flakenv_cmd(&case.root, &sub)
        .env("FLAKENV_NIX_BIN", &fake_nix)
        .arg("status")
        .output()?;
    assert!(first.status.success());
    let first_out = String::from_utf8_lossy(&first.stdout);
    assert!(first_out.contains("attr: sub"));

    // Second call uses cached routes.tsv without re-running nix eval
    let second = flakenv_cmd(&case.root, &sub)
        .env("FLAKENV_NIX_BIN", &fake_nix)
        .arg("status")
        .output()?;
    assert!(second.status.success());
    let evals_before = fs::read_to_string(&eval_log)?.lines().count();
    assert_eq!(evals_before, 1);

    // Mutating route_watches invalidates routes.tsv and re-runs nix eval
    fs::write(
        proj.join("libs/py/pyproject.toml"),
        "members = [\"libs/py/sub\", \"libs/py/other\"]\n",
    )?;
    let third = flakenv_cmd(&case.root, &sub)
        .env("FLAKENV_NIX_BIN", &fake_nix)
        .arg("status")
        .output()?;
    assert!(third.status.success());
    let evals_after = fs::read_to_string(&eval_log)?.lines().count();
    assert_eq!(evals_after, 2);
    Ok(())
}

#[test]
fn deny_overrides_trusted_prefixes_and_allow_restores() -> io::Result<()> {
    let case = TempCase::new("trust-deny")?;
    let proj = case.root.join("repo");
    fs::create_dir_all(&proj)?;
    fs::write(proj.join("flake.nix"), "{ outputs = _: {}; }\n")?;
    fs::write(proj.join("flake.lock"), "{\"version\":7}\n")?;

    let deny = flakenv_cmd(&case.root, &proj)
        .env("FLAKENV_TRUSTED_PREFIXES", "/")
        .arg("deny")
        .output()?;
    assert!(deny.status.success());

    let blocked = flakenv_cmd(&case.root, &proj)
        .env("FLAKENV_TRUSTED_PREFIXES", "/")
        .args(["export", "zsh"])
        .output()?;
    assert!(!blocked.status.success());
    assert!(String::from_utf8_lossy(&blocked.stderr).contains("is blocked"));

    let allow = flakenv_cmd(&case.root, &proj)
        .env("FLAKENV_TRUSTED_PREFIXES", "/")
        .arg("allow")
        .output()?;
    assert!(allow.status.success());

    let fake_nix = case.write_exec("fake-nix", "#!/bin/sh\nexit 1\n")?;
    let status = flakenv_cmd(&case.root, &proj)
        .env("FLAKENV_TRUSTED_PREFIXES", "/")
        .env("FLAKENV_NIX_BIN", &fake_nix)
        .arg("status")
        .output()?;
    assert!(status.status.success());
    assert!(String::from_utf8_lossy(&status.stdout).contains("trust: Allowed"));
    Ok(())
}
