// --- [IMPORTS] ---------------------------------------------------------------------------

use std::collections::BTreeSet;
use std::env;
use std::fs::{self, Permissions};
use std::io::{self, Write};
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::{self, Command, Output, Stdio};
use std::sync::atomic::{AtomicU64, Ordering};

use serde_json::{Map, Value, json};

// --- [MODELS] ----------------------------------------------------------------------------

static CASE_SEQ: AtomicU64 = AtomicU64::new(0);

struct Fixture {
    root: PathBuf,
    nix: PathBuf,
    caller_path: String,
}

impl Fixture {
    fn new() -> io::Result<Self> {
        let seq = CASE_SEQ.fetch_add(1, Ordering::Relaxed);
        let root = env::temp_dir().join(format!("flakenv-exports-{}-{seq}", process::id()));
        fs::create_dir_all(root.join("tools/bin"))?;
        let mut seen = BTreeSet::new();
        let caller_path = env::var("PATH")
            .map_err(io::Error::other)?
            .split(':')
            .filter(|path| path.starts_with('/') && seen.insert(*path))
            .collect::<Vec<_>>()
            .join(":");
        let nix = root.join("fake-nix");
        fs::write(
            &nix,
            r#"#!/bin/sh
if [ "${NIX_CONFIG-}" = invalid-line ]; then exit 70; fi
case "$1" in
  flake) test -f fingerprint && printf '{"fingerprint":"%s"}\n' "$(cat fingerprint)" ;;
  eval) cat route.json ;;
  develop) printf '%s\n' "$(pwd -P)" "$3" ;;
  build) ln -s "$FLAKENV_TEST_PROFILE" "$3" ;;
  print-dev-env) ln -sfn "$FLAKENV_TEST_PROFILE" "$7" && cat profile ;;
  *) exit 2 ;;
esac
"#,
        )?;
        fs::set_permissions(&nix, Permissions::from_mode(0o755))?;
        Ok(Self {
            root,
            nix,
            caller_path,
        })
    }

    fn checkout(&self, name: &str, attr: &str) -> io::Result<PathBuf> {
        let project = self.root.join(name);
        fs::create_dir_all(&project)?;
        fs::write(project.join("fingerprint"), "initial")?;
        fs::write(project.join("flake.nix"), "{ outputs = _: {}; }\n")?;
        fs::write(project.join("flake.lock"), "{\"version\":7}\n")?;
        fs::write(
            project.join("route.json"),
            json!({
                "attr": attr,
                "scope": { "prefix": "", "excluded": ["alternate"] },
                "snapshot": { "watched.toml": null, "manifest.toml": null },
                "watches": ["watched.toml"],
                "activation": {
                    "version": 1,
                    "profile": self.root.join("tools"),
                    "derivation": "/nix/store/profile.drv",
                    "path": ["@root@/.venv/bin"],
                    "variables": {
                        "CALLER_RESULT": { "command": "printf '%s' \"${CALLER_INPUT-}\"" },
                        "EMPTY": { "default": "fallback" },
                        "FORCED": "project",
                        "PROJECT": "@root@",
                        "UNSET": null,
                        "VIRTUAL_ENV": { "ifDir": "@root@/.venv" }
                    },
                    "hook": "",
                    "watches": ["manifest.toml"]
                }
            })
            .to_string(),
        )?;
        Ok(project)
    }

    fn cmd(&self, cwd: &Path) -> Command {
        let mut cmd = Command::new(env!("CARGO_BIN_EXE_flakenv"));
        cmd.current_dir(cwd)
            .env("HOME", self.root.join("home"))
            .env("XDG_CACHE_HOME", self.root.join("cache"))
            .env("XDG_STATE_HOME", self.root.join("state"))
            .env("FLAKENV_TRUSTED_PREFIXES", &self.root)
            .env("FLAKENV_TEST_PROFILE", self.root.join("tools"))
            .env("FLAKENV_PATH_PRIORITY", "/machine-priority")
            .env("FLAKENV_NIX_BIN", &self.nix)
            .env("FLAKENV_BASH_BIN", "bash")
            .env("PATH", &self.caller_path)
            .env_remove("FLAKENV_ANGRR_BIN")
            .env_remove("_FLAKENV_STATE")
            .env_remove("DIRENV_DIFF");
        cmd
    }
}

impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.root);
    }
}

fn stdout(output: Output) -> io::Result<String> {
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    String::from_utf8(output.stdout).map_err(io::Error::other)
}

fn json_output(output: Output) -> io::Result<Value> {
    serde_json::from_str(&stdout(output)?).map_err(io::Error::other)
}

// --- [TESTS] -----------------------------------------------------------------------------

#[test]
fn shared_profile_rebases_every_caller_and_worktree() -> io::Result<()> {
    let fixture = Fixture::new()?;
    let first = fixture.checkout("worktree-a", "default")?;
    let second = fixture.checkout("worktree-b", "other")?;
    let output = |cwd: &Path, caller, forced: Option<&str>, empty: Option<&str>| {
        let mut cmd = fixture.cmd(cwd);
        cmd.env("CALLER_INPUT", caller).env("UNSET", "before");
        for (key, value) in [("FORCED", forced), ("EMPTY", empty)] {
            if let Some(value) = value {
                cmd.env(key, value);
            } else {
                cmd.env_remove(key);
            }
        }
        json_output(cmd.args(["export", "json", "--clean"]).output()?)
    };
    let first = fs::canonicalize(first)?;
    let second = fs::canonicalize(second)?;
    let initial = output(&first, "first", Some("project"), Some(""))?;
    assert_eq!(
        initial,
        json!({
            "CALLER_RESULT": "first",
            "PATH": format!("/machine-priority:{}/.venv/bin:{}/tools/bin:{}",
                first.display(), fixture.root.display(), fixture.caller_path),
            "PROJECT": first,
            "UNSET": null,
            "VIRTUAL_ENV": null
        })
    );
    let warm = output(&first, "second", Some("caller"), None)?;
    assert_eq!(
        warm.get("CALLER_RESULT").and_then(Value::as_str),
        Some("second")
    );
    assert_eq!(warm.get("FORCED").and_then(Value::as_str), Some("project"));
    assert_eq!(warm.get("EMPTY").and_then(Value::as_str), Some("fallback"));
    let other = output(&second, "third", None, None)?;
    assert_eq!(other.get("PROJECT"), Some(&json!(second)));
    assert_eq!(
        other.get("CALLER_RESULT").and_then(Value::as_str),
        Some("third")
    );
    let layouts = fixture.root.join("cache/flakenv/layouts");
    assert_eq!(fs::read_dir(&layouts)?.count(), 2);
    assert_eq!(fs::metadata(layouts)?.permissions().mode() & 0o777, 0o700);
    Ok(())
}

#[test]
fn shell_restores_missing_and_empty_values_and_preserves_caller_path_edits() -> io::Result<()> {
    let fixture = Fixture::new()?;
    let project = fixture.checkout("worktree", "default")?;
    let outside = fixture.root.join("outside");
    fs::create_dir(&outside)?;
    fs::create_dir(project.join("alternate"))?;
    fs::create_dir(project.join("sibling"))?;
    let output = fixture
        .cmd(&project)
        .env("EMPTY", "")
        .env("UNSET", "")
        .env_remove("FORCED")
        .args([
            "exec",
            "--",
            "bash",
            "--noprofile",
            "--norc",
            "-ec",
            r#"
            [ "$FORCED" = project ]
            [ "${UNSET+x}" = "" ]
            export PATH="/caller:$PATH"
            mv route.json unavailable
            cd sibling
            [[ -z $(command "$FLAKENV_TEST_BIN" sync) ]]
            cd ../alternate
            if command "$FLAKENV_TEST_BIN" sync >/dev/null 2>&1; then exit 1; fi
            cd "$FLAKENV_TEST_OUTSIDE"
            eval "$(command "$FLAKENV_TEST_BIN" sync)"
            printf '%s|%s|%s|%s\n' "${FORCED-absent}" "${EMPTY-absent}" "${UNSET-absent}" "$PATH"
        "#,
        ])
        .env("FLAKENV_TEST_OUTSIDE", outside)
        .env("FLAKENV_TEST_BIN", env!("CARGO_BIN_EXE_flakenv"))
        .env_remove("BASH_ENV")
        .output()?;
    assert_eq!(
        stdout(output)?,
        format!("absent|||/caller:{}\n", fixture.caller_path)
    );
    Ok(())
}

#[test]
fn route_evaluation_and_realization_use_the_restored_caller_environment() -> io::Result<()> {
    let fixture = Fixture::new()?;
    let from = fixture.checkout("from", "default")?;
    let to = fs::canonicalize(fixture.checkout("to", "other")?)?;
    let route = from.join("route.json");
    let mut descriptor: Value =
        serde_json::from_slice(&fs::read(&route)?).map_err(io::Error::other)?;
    let variables = descriptor
        .pointer_mut("/activation/variables")
        .and_then(Value::as_object_mut)
        .ok_or_else(|| io::Error::other("fixture activation has no variables"))?;
    variables.insert("NIX_CONFIG".into(), json!("invalid-line"));
    fs::write(
        route,
        serde_json::to_vec(&descriptor).map_err(io::Error::other)?,
    )?;

    let output = fixture
        .cmd(&from)
        .env("NIX_CONFIG", "caller")
        .env_remove("BASH_ENV")
        .args([
            "exec",
            "--",
            "bash",
            "-ec",
            r#"[ "$NIX_CONFIG" = invalid-line ]; cd "$2"; "$1" export json --clean"#,
            "--",
            env!("CARGO_BIN_EXE_flakenv"),
        ])
        .arg(&to)
        .output()?;
    let patch = json_output(output)?;
    assert_eq!(
        (patch.get("NIX_CONFIG"), patch.get("PROJECT")),
        (Some(&json!("caller")), Some(&json!(to)))
    );
    Ok(())
}

#[test]
fn active_shell_observes_a_watched_directory_appearing_and_disappearing() -> io::Result<()> {
    let fixture = Fixture::new()?;
    let project = fixture.checkout("worktree", "default")?;
    let output = fixture
        .cmd(&project)
        .env_remove("VIRTUAL_ENV")
        .env_remove("BASH_ENV")
        .env("FLAKENV_TEST_BIN", env!("CARGO_BIN_EXE_flakenv"))
        .args([
            "exec",
            "--",
            "bash",
            "--noprofile",
            "--norc",
            "-ec",
            r#"
            [[ -z ${VIRTUAL_ENV+x} ]]
            mkdir .venv
            eval "$(command "$FLAKENV_TEST_BIN" sync)"
            [[ "$VIRTUAL_ENV" == "$PROJECT/.venv" ]]
            rmdir .venv
            eval "$(command "$FLAKENV_TEST_BIN" sync)"
            [[ -z ${VIRTUAL_ENV+x} ]]
            export CALLER_INPUT=reloaded
            command "$FLAKENV_TEST_BIN" reload
            eval "$(command "$FLAKENV_TEST_BIN" sync)"
            [[ "$CALLER_RESULT" == reloaded ]]
        "#,
        ])
        .output()?;
    assert_eq!(stdout(output)?, "");
    Ok(())
}

#[test]
fn active_shell_observes_implicit_flake_inputs_without_a_watch_contract() -> io::Result<()> {
    let fixture = Fixture::new()?;
    let project = fixture.checkout("worktree", "default")?;
    let route_file = project.join("route.json");
    let mut route: Map<String, Value> =
        serde_json::from_slice(&fs::read(&route_file)?).map_err(io::Error::other)?;
    route.remove("snapshot");
    fs::write(
        &route_file,
        serde_json::to_vec(&route).map_err(io::Error::other)?,
    )?;
    let mut route = Value::Object(route);
    let forced = route
        .pointer_mut("/activation/variables/FORCED")
        .ok_or_else(|| io::Error::other("fixture activation has no FORCED variable"))?;
    *forced = json!("new");
    fs::write(
        project.join("route.next"),
        serde_json::to_vec(&route).map_err(io::Error::other)?,
    )?;

    let output = fixture
        .cmd(&project)
        .env_remove("BASH_ENV")
        .args([
            "exec",
            "--",
            "bash",
            "-ec",
            r#"
            [ "$FORCED" = project ]
            [ -z "$("$1" sync)" ]
            mv route.next route.json
            printf changed > fingerprint
            patch=$("$1" sync)
            eval "$patch"
            [ "$FORCED" = new ]
        "#,
            "--",
            env!("CARGO_BIN_EXE_flakenv"),
        ])
        .output()?;
    assert_eq!(stdout(output)?, "");
    Ok(())
}

#[test]
fn failed_evaluation_never_emits_a_previous_environment_and_retries() -> io::Result<()> {
    let fixture = Fixture::new()?;
    let project = fixture.checkout("worktree", "default")?;
    let mut cmd = fixture.cmd(&project);
    cmd.args(["export", "json", "--clean"]);
    assert!(cmd.output()?.status.success());
    let route = project.join("route.json");
    let valid = fs::read(&route)?;
    fs::remove_file(&route)?;
    // A realized profile survives collection of its derivation until a flake input changes.
    assert!(cmd.output()?.status.success());
    fs::write(project.join("fingerprint"), "updated")?;
    let failed = cmd.output()?;
    assert!(!failed.status.success());
    assert_eq!(failed.stdout, b"");
    assert!(String::from_utf8_lossy(&failed.stderr).contains("could not resolve"));
    fs::write(route, valid)?;
    assert!(cmd.output()?.status.success());
    fs::write(project.join("manifest.toml"), "edited")?;
    let route = project.join("route.json");
    let mut info: Map<String, Value> =
        serde_json::from_slice(&fs::read(&route)?).map_err(io::Error::other)?;
    // Nix hashFile "sha256" for the original contents, "evaluated".
    let digest = "e255d11c7ad7a1c7badd38a0f46779596cf1fec4d64d96dfcfd1a5b61a9b2ddb";
    info.insert(
        "snapshot".to_owned(),
        json!({ "watched.toml": null, "manifest.toml": digest }),
    );
    fs::write(route, serde_json::to_vec(&info).map_err(io::Error::other)?)?;
    let raced = cmd.output()?;
    assert!(!raced.status.success());
    assert_eq!(raced.stdout, b"");
    assert!(String::from_utf8_lossy(&raced.stderr).contains("changed during evaluation"));
    fs::write(project.join("manifest.toml"), "evaluated")?;
    assert!(cmd.output()?.status.success());
    Ok(())
}

#[test]
fn failing_native_profile_hook_stops_capture() -> io::Result<()> {
    let fixture = Fixture::new()?;
    let project = fixture.checkout("worktree", "default")?;
    fs::write(
        project.join("route.json"),
        json!({
            "attr": "default", "drv": null, "activation": null, "watches": []
        })
        .to_string(),
    )?;
    let profile = project.join("profile");
    fs::write(
        &profile,
        "export PRECAPTURE=stale\nprintf 'hook failed\\n' >&2\nreturn 41\n",
    )?;
    let mut cmd = fixture.cmd(&project);
    cmd.args(["export", "json", "--clean"]);
    let output = cmd.output()?;
    assert!(!output.status.success());
    assert_eq!(output.stdout, b"");
    assert!(String::from_utf8_lossy(&output.stderr).contains("hook failed"));
    fs::write(&profile, "echo stopped >&2\nexit 0\n")?;
    let incomplete = cmd.output()?;
    assert!(!incomplete.status.success());
    assert_eq!(incomplete.stdout, b"");
    assert!(String::from_utf8_lossy(&incomplete.stderr).contains("stopped"));
    fs::write(profile, "export PRECAPTURE=correct\n")?;
    assert_eq!(
        json_output(cmd.output()?)?.get("PRECAPTURE"),
        Some(&json!("correct"))
    );
    Ok(())
}

#[test]
fn native_shell_is_kept_within_its_root_and_rebased_elsewhere() -> io::Result<()> {
    let fixture = Fixture::new()?;
    let native = fs::canonicalize(fixture.checkout("native", "default")?)?;
    let target = fs::canonicalize(fixture.checkout("another", "default")?)?;
    let shell = fixture
        .cmd(&target)
        .args(["shell", "../native#default"])
        .output()?;
    assert_eq!(stdout(shell)?, format!("{}\n.#default\n", native.display()));
    let native_path = format!("/native/bin:{}", fixture.caller_path);
    let export = |cwd: &Path| {
        let out = fixture
            .cmd(cwd)
            .env("IN_NIX_SHELL", "pure")
            .env("_FLAKENV_NATIVE_ROOT", &native)
            .env(
                "_FLAKENV_NATIVE_STATE",
                json!({
                    "PATH": {"before": fixture.caller_path, "after": native_path},
                    "NATIVE_VAR": {"before": null, "after": "native"}
                })
                .to_string(),
            )
            .env("PATH", &native_path)
            .env("NATIVE_VAR", "native")
            .args(["export", "json", "--clean"])
            .output()?;
        json_output(out)
    };
    assert_eq!(export(&native)?, json!({}));
    let crossed = export(&target)?;
    assert_eq!(crossed.get("NATIVE_VAR"), Some(&Value::Null));
    assert_eq!(crossed.get("IN_NIX_SHELL"), Some(&Value::Null));
    assert_eq!(crossed.get("_FLAKENV_NATIVE_STATE"), Some(&Value::Null));
    assert_eq!(crossed.get("PROJECT"), Some(&json!(target)));
    assert!(
        crossed
            .get("PATH")
            .and_then(Value::as_str)
            .is_some_and(|path| !path.split(':').any(|part| part == "/native/bin"))
    );
    Ok(())
}

#[test]
fn claude_resolves_new_cwd_and_emits_empty_watch_set_outside_projects() -> io::Result<()> {
    let fixture = Fixture::new()?;
    let project = fixture.checkout("worktree", "default")?;
    let outside = fixture.root.join("outside");
    fs::create_dir(&outside)?;
    let env_file = fixture.root.join("claude-env.sh");
    let hook = |cwd: &Path| -> io::Result<Value> {
        let mut child = fixture
            .cmd(&project)
            .env("CLAUDE_ENV_FILE", &env_file)
            .args(["hook", "claude"])
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()?;
        if let Some(mut stdin) = child.stdin.take() {
            stdin.write_all(
                json!({
                    "hook_event_name": "CwdChanged", "cwd": project, "new_cwd": cwd
                })
                .to_string()
                .as_bytes(),
            )?;
        }
        json_output(child.wait_with_output()?)
    };
    let root = fs::canonicalize(&project)?;
    assert_eq!(
        hook(&project)?.pointer("/hookSpecificOutput/watchPaths"),
        Some(&json!([
            root.join("flake.lock"),
            root.join("flake.nix"),
            root.join("manifest.toml"),
            root.join("watched.toml")
        ]))
    );
    assert_eq!(
        hook(&outside)?.pointer("/hookSpecificOutput/watchPaths"),
        Some(&json!([]))
    );
    let script = fs::read_to_string(env_file)?;
    assert!(script.contains(" sync)"));
    assert!(!script.contains("export PATH="));
    Ok(())
}
