// --- [IMPORTS] ---------------------------------------------------------------------------

use std::collections::BTreeMap;
use std::fmt::Write as _;
use std::fs::{self, OpenOptions};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};

use base64::Engine;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use flate2::Compression;
use flate2::read::ZlibDecoder;
use flate2::write::ZlibEncoder;
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
use thiserror::Error;

use crate::cache::EnvDiff;
use crate::router::{shell_quote, stat_stamp};
use crate::trust::{TrustError, io_err};

// --- [ERRORS] ----------------------------------------------------------------------------

#[derive(Debug, Error)]
pub(crate) enum HookError {
    #[error(transparent)]
    Trust(#[from] TrustError),
    #[error("JSON serialization failure: {0}")]
    Json(#[from] serde_json::Error),
}

// --- [MODELS] ----------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum ExportFormat {
    Zsh,
    Bash,
    Json,
}

impl ExportFormat {
    pub(crate) const fn as_str(self) -> &'static str {
        match self {
            Self::Zsh => "zsh",
            Self::Bash => "bash",
            Self::Json => "json",
        }
    }
}

#[derive(Debug, Serialize, Deserialize)]
struct DirenvDiffPayload {
    #[serde(rename = "p")]
    prev: BTreeMap<String, Option<String>>,
    #[serde(rename = "n")]
    next: BTreeMap<String, Option<String>>,
}

#[derive(Debug, Deserialize, Default)]
struct ClaudeHookInput {
    #[serde(default)]
    hook_event_name: Option<String>,
    #[serde(default)]
    cwd: Option<String>,
}

#[derive(Debug, Serialize)]
struct ClaudeHookOutput {
    #[serde(rename = "hookSpecificOutput")]
    hook_specific_output: ClaudeHookSpecific,
}

#[derive(Debug, Serialize)]
struct ClaudeHookSpecific {
    #[serde(rename = "hookEventName")]
    hook_event_name: String,
    #[serde(rename = "watchPaths")]
    watch_paths: Vec<String>,
}

// --- [OPERATIONS] ------------------------------------------------------------------------

pub(crate) fn compute_effective_changes(
    diff: &EnvDiff,
    before_env: &BTreeMap<String, String>,
) -> BTreeMap<String, Option<String>> {
    let mut changes: BTreeMap<String, Option<String>> = BTreeMap::new();

    if !diff.added_path.is_empty() {
        let joined = diff.added_path.join(":");
        let full = before_env
            .get("PATH")
            .filter(|p| !p.is_empty())
            .map_or_else(|| joined.clone(), |p| format!("{joined}:{p}"));
        changes.insert("PATH".to_owned(), Some(full));
    } else if let Some(ref ovr) = diff.path_override {
        changes.insert("PATH".to_owned(), Some(ovr.clone()));
    }

    changes.extend(
        diff.exports
            .iter()
            .map(|(k, v)| (k.clone(), Some(v.clone()))),
    );
    changes.extend(
        diff.defaults
            .iter()
            .filter(|(k, _)| before_env.get(*k).is_none_or(String::is_empty))
            .map(|(k, v)| (k.clone(), Some(v.clone()))),
    );
    changes.extend(diff.unsets.iter().map(|k| (k.clone(), None)));
    if diff.did_fallback {
        changes.insert("FLAKENV_DID_FALLBACK".to_owned(), Some("1".to_owned()));
    }

    changes
}

pub(crate) fn render_shell_exports(
    diff: &EnvDiff,
    before_env: &BTreeMap<String, String>,
) -> String {
    let changes = compute_effective_changes(diff, before_env);
    let mut out = String::new();
    for (key, value) in changes {
        match value {
            Some(val) => {
                let _ = writeln!(out, "export {key}={};", shell_quote(&val));
            }
            None => {
                let _ = writeln!(out, "unset {key};");
            }
        }
    }
    out
}

pub(crate) fn encode_watches(watches: &[PathBuf]) -> String {
    let mut raw = String::new();
    for path in watches {
        if path.file_name().is_some_and(|n| n == ".touched") {
            continue;
        }
        let _ = writeln!(raw, "{}\t{}", path.display(), stat_stamp(path));
    }
    compress_b64(raw.as_bytes()).unwrap_or_default()
}

pub(crate) fn watches_match(encoded: &str, watches: &[PathBuf]) -> bool {
    !encoded.is_empty() && encoded == encode_watches(watches)
}

fn encode_direnv_diff(
    before_env: &BTreeMap<String, String>,
    changes: &BTreeMap<String, Option<String>>,
) -> String {
    let prev = changes
        .keys()
        .map(|k| (k.clone(), before_env.get(k).cloned()))
        .collect();
    let payload = DirenvDiffPayload {
        prev,
        next: changes.clone(),
    };
    serde_json::to_vec(&payload)
        .ok()
        .and_then(|bytes| compress_b64(&bytes))
        .unwrap_or_default()
}

fn decode_direnv_diff(encoded: &str) -> Option<DirenvDiffPayload> {
    let compressed = URL_SAFE_NO_PAD.decode(encoded).ok()?;
    let mut decoder = ZlibDecoder::new(compressed.as_slice());
    let mut json_bytes = Vec::new();
    decoder.read_to_end(&mut json_bytes).ok()?;
    serde_json::from_slice(&json_bytes).ok()
}

fn compress_b64(bytes: &[u8]) -> Option<String> {
    let mut encoder = ZlibEncoder::new(Vec::new(), Compression::fast());
    encoder.write_all(bytes).ok()?;
    let compressed = encoder.finish().ok()?;
    Some(URL_SAFE_NO_PAD.encode(compressed))
}

fn serialize_direnv_obj(
    vars: impl IntoIterator<Item = (String, Option<String>)>,
    dir: Option<String>,
    watches: Option<String>,
    diff: Option<String>,
) -> Result<Option<String>, HookError> {
    let mut obj: Map<String, Value> = vars
        .into_iter()
        .map(|(k, v)| (k, v.map_or(Value::Null, Value::String)))
        .collect();
    for (k, v) in [
        ("DIRENV_DIR", dir),
        ("DIRENV_WATCHES", watches),
        ("DIRENV_DIFF", diff),
    ] {
        obj.insert(k.to_owned(), v.map_or(Value::Null, Value::String));
    }
    Ok(Some(serde_json::to_string(&Value::Object(obj))?))
}

pub(crate) fn render_json_export(
    clean: bool,
    root: Option<&Path>,
    diff: Option<&EnvDiff>,
    before_env: &BTreeMap<String, String>,
) -> Result<Option<String>, HookError> {
    let Some(root_path) = root else {
        // Unload previously loaded direnv diff when leaving a project directory
        if !clean
            && let Some(prev_diff) = before_env
                .get("DIRENV_DIFF")
                .and_then(|s| decode_direnv_diff(s))
        {
            return serialize_direnv_obj(prev_diff.prev, None, None, None);
        }
        return Ok(None);
    };

    let Some(env_diff) = diff else {
        return Ok(None);
    };

    let dir_tag = format!("-{}", root_path.display());
    if !clean
        && !env_diff.did_fallback
        && before_env.get("DIRENV_DIR").map(String::as_str) == Some(dir_tag.as_str())
        && before_env
            .get("DIRENV_WATCHES")
            .is_some_and(|w| watches_match(w, &env_diff.watches))
    {
        return Ok(None);
    }

    let changes = compute_effective_changes(env_diff, before_env);
    if changes.is_empty()
        && before_env.get("DIRENV_DIR").map(String::as_str) == Some(dir_tag.as_str())
    {
        return Ok(None);
    }

    let watches = encode_watches(&env_diff.watches);
    let direnv_diff = encode_direnv_diff(before_env, &changes);
    serialize_direnv_obj(changes, Some(dir_tag), Some(watches), Some(direnv_diff))
}

pub(crate) fn parse_claude_input(raw: &str) -> (String, Option<PathBuf>) {
    let parsed: ClaudeHookInput = serde_json::from_str(raw).unwrap_or_default();
    let event = parsed
        .hook_event_name
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| "SessionStart".to_owned());
    let cwd = parsed.cwd.filter(|s| !s.is_empty()).map(PathBuf::from);
    (event, cwd)
}

pub(crate) fn render_claude_output(
    event_name: String,
    diff: &EnvDiff,
    before_env: &BTreeMap<String, String>,
    claude_env_file: Option<&Path>,
) -> Result<String, HookError> {
    if let Some(env_file) = claude_env_file {
        let exports = render_shell_exports(diff, before_env);
        if !exports.is_empty() {
            if let Some(parent) = env_file.parent() {
                let _ = fs::create_dir_all(parent);
            }
            let mut file = OpenOptions::new()
                .create(true)
                .append(true)
                .open(env_file)
                .map_err(io_err(env_file))?;
            file.write_all(exports.as_bytes())
                .map_err(io_err(env_file))?;
        }
    }

    let watch_paths = diff
        .watches
        .iter()
        .filter(|p| p.file_name().is_none_or(|n| n != ".touched"))
        .map(|p| p.to_string_lossy().into_owned())
        .collect();

    let payload = ClaudeHookOutput {
        hook_specific_output: ClaudeHookSpecific {
            hook_event_name: event_name,
            watch_paths,
        },
    };
    Ok(serde_json::to_string(&payload)?)
}

// --- [TESTS] -----------------------------------------------------------------------------

#[cfg(test)]
mod tests {
    use std::collections::BTreeSet;

    use super::*;

    fn sample_diff() -> EnvDiff {
        EnvDiff {
            added_path: vec!["/nix/store/abc/bin".to_owned()],
            path_override: None,
            exports: BTreeMap::from([("FOO".to_owned(), "bar".to_owned())]),
            defaults: BTreeMap::from([("DEF_VAR".to_owned(), "fallback".to_owned())]),
            unsets: BTreeSet::from(["UV_PYTHON".to_owned()]),
            watches: vec![
                PathBuf::from("/tmp/ws/flake.nix"),
                PathBuf::from("/tmp/ws/.touched"),
            ],
            layout_dir: PathBuf::from("/tmp/layout"),
            did_fallback: false,
        }
    }

    #[test]
    fn defaults_respect_caller_preset_values() {
        let diff = sample_diff();
        let before = BTreeMap::from([
            ("PATH".to_owned(), "/usr/bin".to_owned()),
            ("DEF_VAR".to_owned(), "caller".to_owned()),
        ]);
        let changes = compute_effective_changes(&diff, &before);
        assert!(!changes.contains_key("DEF_VAR"));
        assert_eq!(changes.get("FOO"), Some(&Some("bar".to_owned())));
        assert_eq!(changes.get("UV_PYTHON"), Some(&None));
    }

    #[test]
    fn json_export_excludes_touched_and_emits_direnv_diff() -> Result<(), HookError> {
        let diff = sample_diff();
        let before = BTreeMap::from([("PATH".to_owned(), "/usr/bin".to_owned())]);
        let rendered = render_json_export(false, Some(Path::new("/tmp/ws")), Some(&diff), &before)?
            .unwrap_or_default();
        let parsed: Value = serde_json::from_str(&rendered)?;
        assert_eq!(parsed.get("FOO").and_then(Value::as_str), Some("bar"));
        assert_eq!(parsed.get("UV_PYTHON"), Some(&Value::Null));
        assert!(parsed.get("DIRENV_DIFF").is_some_and(Value::is_string));
        assert_eq!(
            parsed.get("DIRENV_DIR").and_then(Value::as_str),
            Some("-/tmp/ws")
        );

        let watches_b64 = parsed
            .get("DIRENV_WATCHES")
            .and_then(Value::as_str)
            .unwrap_or_default();
        let decoded = URL_SAFE_NO_PAD.decode(watches_b64).unwrap_or_default();
        let mut z = ZlibDecoder::new(decoded.as_slice());
        let mut text = String::new();
        let _ = z.read_to_string(&mut text);
        assert!(!text.contains(".touched"));
        assert!(text.contains("flake.nix"));
        Ok(())
    }
}
