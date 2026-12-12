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
    let json = flakenv_cmd(&case.root, &proj)
        .args(["export", "json", "--clean"])
        .output()?;
    assert_eq!(json.stdout, b"{}\n");
    assert!(!proj.join("flake.lock").exists());
    Ok(())
}

#[test]
fn delegates_envrc_to_direnv_fallback() -> io::Result<()> {
    let case = TempCase::new("envrc")?;
    let proj = case.root.join("third-party");
    fs::create_dir_all(&proj)?;
    fs::write(proj.join(".envrc"), "export FROM_ENVRC=1\n")?;
    fs::write(proj.join("flake.nix"), "{ outputs = _: {}; }\n")?;
    fs::write(proj.join("flake.lock"), "{\"version\":7}\n")?;

    let fake_direnv = case.write_exec(
        "fake-direnv",
        "#!/bin/sh\nprintf '{\"FROM_ENVRC\":\"1\"}\\n'\n",
    )?;

    let out = flakenv_cmd(&case.root, &proj)
        .env("FLAKENV_DIRENV_BIN", &fake_direnv)
        .args(["export", "zsh"])
        .output()?;
    assert!(out.status.success());
    let stdout = String::from_utf8_lossy(&out.stdout);
    assert_eq!(stdout, "export FROM_ENVRC='1';\n");
    Ok(())
}

#[test]
fn routes_follow_the_current_worktree_inputs() -> io::Result<()> {
    let case = TempCase::new("routes")?;
    let proj = case.root.join("mono");
    let sub = proj.join("libs/py/sub");
    fs::create_dir_all(&sub)?;
    fs::write(proj.join("flake.nix"), "{ outputs = _: {}; }\n")?;
    fs::write(proj.join("flake.lock"), "{\"version\":7}\n")?;
    let watcher = proj.join("libs/py/route");
    fs::write(&watcher, "one")?;
    let fake_nix = case.write_exec(
        "fake-nix",
        "#!/bin/sh\n[ \"$1\" = eval ] || exit 2\nprintf '{\"attr\":\"%s\",\"drv\":null,\"watches\":[\"libs/py/route\"],\"activation\":null}\\n' \"$(cat libs/py/route)\"\n",
    )?;
    let inspect = || {
        flakenv_cmd(&case.root, &sub)
            .env("FLAKENV_NIX_BIN", &fake_nix)
            .arg("status")
            .output()
    };
    let first = inspect()?;
    assert!(first.status.success());
    assert!(
        String::from_utf8_lossy(&first.stdout)
            .lines()
            .any(|line| line == "attr: one")
    );
    fs::write(&watcher, "two")?;
    let second = inspect()?;
    assert!(second.status.success());
    assert!(
        String::from_utf8_lossy(&second.stdout)
            .lines()
            .any(|line| line == "attr: two")
    );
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

    let fake_nix = case.write_exec("fake-nix",
        "#!/bin/sh\nprintf '{\"attr\":\"default\",\"drv\":null,\"watches\":[],\"activation\":null}\\n'\n")?;
    let status = flakenv_cmd(&case.root, &proj)
        .env("FLAKENV_TRUSTED_PREFIXES", "/")
        .env("FLAKENV_NIX_BIN", &fake_nix)
        .arg("status")
        .output()?;
    assert!(status.status.success());
    assert!(String::from_utf8_lossy(&status.stdout).contains("trust: Allowed"));
    Ok(())
}
