// --- [IMPORTS] ---------------------------------------------------------------------------

use std::collections::BTreeMap;
use std::fmt::Write as _;
use std::fs;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::process::Command;

use serde::Deserialize;
use thiserror::Error;

use crate::trust::{
    StorageDirs, TrustError, canonical_or_self, ensure_dir_private, io_err, sha256_hex,
    with_file_lock, write_atomic_private,
};

// --- [ERRORS] ----------------------------------------------------------------------------

#[derive(Debug, Error)]
pub(crate) enum RouterError {
    #[error(transparent)]
    Trust(#[from] TrustError),
    #[error("failed to execute {program}: {source}")]
    Spawn {
        program: String,
        #[source]
        source: std::io::Error,
    },
}

// --- [MODELS] ----------------------------------------------------------------------------

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum RootKind {
    Flake(PathBuf),
    Envrc(PathBuf),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct RouteEntry {
    pub(crate) attr: String,
    pub(crate) prefix: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct RouteIndex {
    pub(crate) routes: Vec<RouteEntry>,
    pub(crate) route_watches: Vec<PathBuf>,
}

impl RouteIndex {
    fn default_only() -> Self {
        Self {
            routes: vec![RouteEntry {
                attr: "default".to_owned(),
                prefix: ".".to_owned(),
            }],
            route_watches: Vec::new(),
        }
    }
}

#[derive(Debug, Deserialize)]
struct RawDevEnvRoutes {
    #[serde(default)]
    routes: BTreeMap<String, Vec<String>>,
    #[serde(default)]
    route_watches: Vec<String>,
}

// --- [OPERATIONS] ------------------------------------------------------------------------

pub(crate) fn discover_root(cwd: &Path, home: Option<&Path>) -> Option<RootKind> {
    let canonical_cwd = canonical_or_self(cwd);
    let canonical_home = home.map(canonical_or_self);

    std::iter::successors(Some(canonical_cwd.as_path()), |dir| dir.parent())
        .take_while(|dir| {
            *dir != Path::new("/") && canonical_home.as_deref().is_none_or(|h| *dir != h)
        })
        .find_map(|dir| {
            if dir.join("flake.nix").is_file() && dir.join("flake.lock").is_file() {
                Some(RootKind::Flake(dir.to_path_buf()))
            } else if dir.join(".envrc").is_file() {
                Some(RootKind::Envrc(dir.to_path_buf()))
            } else {
                None
            }
        })
}

pub(crate) fn stat_stamp(path: &Path) -> String {
    fs::metadata(path).map_or_else(
        |_| "missing".to_owned(),
        |meta| format!("{}:{}:{}", meta.mtime(), meta.ino(), meta.size()),
    )
}

pub(crate) fn combined_stamp(paths: &[PathBuf]) -> String {
    let mut out = String::new();
    for path in paths {
        let _ = write!(out, "{}|", stat_stamp(path));
    }
    out
}

pub(crate) fn encode_path_key(path: &Path) -> String {
    let raw = path.to_string_lossy();
    raw.replace('%', "%%").replace('/', "%")
}

pub(crate) fn sanitize_slug(name: &str) -> String {
    let cleaned: String = name
        .chars()
        .map(|ch| {
            if ch.is_ascii_alphanumeric() || matches!(ch, '-' | '_' | '.') {
                ch
            } else {
                '_'
            }
        })
        .collect();
    if cleaned.is_empty() {
        "repo".to_owned()
    } else {
        cleaned
    }
}

pub(crate) fn git_common_slug(root: &Path) -> String {
    let canonical = canonical_or_self(root);
    let common_repo = resolve_git_common_repo(&canonical).unwrap_or(canonical);
    let label = common_repo.file_name().map_or_else(
        || "repo".to_owned(),
        |n| sanitize_slug(&n.to_string_lossy()),
    );
    let hash = sha256_hex(&[common_repo.to_string_lossy().as_bytes()]);
    let short = hash.get(..8).unwrap_or(&hash);
    format!("{label}-{short}")
}

fn resolve_git_common_repo(root: &Path) -> Option<PathBuf> {
    let dot_git = root.join(".git");
    if dot_git.is_dir() {
        return Some(root.to_path_buf());
    }
    let text = fs::read_to_string(&dot_git).ok()?;
    let gitdir_raw = text.lines().next()?.strip_prefix("gitdir:")?.trim();
    let gitdir = canonical_or_self(&root.join(gitdir_raw));
    let common_git = fs::read_to_string(gitdir.join("commondir")).map_or_else(
        |_| {
            gitdir
                .ancestors()
                .find(|anc| anc.file_name().is_some_and(|n| n == ".git"))
                .map_or_else(|| gitdir.clone(), Path::to_path_buf)
        },
        |rel| canonical_or_self(&gitdir.join(rel.trim())),
    );
    common_git.parent().map(Path::to_path_buf)
}

pub(crate) fn normalize_prefix(raw: &str) -> String {
    let trimmed = raw.trim().trim_start_matches("./").trim_matches('/');
    if trimmed.is_empty() || trimmed == "." {
        ".".to_owned()
    } else {
        trimmed.to_owned()
    }
}

fn sort_routes(mut routes: Vec<RouteEntry>) -> Vec<RouteEntry> {
    routes.sort_by(|left, right| {
        let left_root = left.prefix == ".";
        let right_root = right.prefix == ".";
        left_root
            .cmp(&right_root)
            .then_with(|| right.prefix.len().cmp(&left.prefix.len()))
            .then_with(|| left.prefix.cmp(&right.prefix))
            .then_with(|| left.attr.cmp(&right.attr))
    });
    routes.dedup();
    routes
}

pub(crate) fn resolve_attr(root: &Path, cwd: &Path, index: &RouteIndex) -> String {
    let canonical_root = canonical_or_self(root);
    let canonical_cwd = canonical_or_self(cwd);
    let rel = canonical_cwd
        .strip_prefix(&canonical_root)
        .ok()
        .map_or_else(
            || ".".to_owned(),
            |p| normalize_prefix(&p.to_string_lossy()),
        );

    index
        .routes
        .iter()
        .find(|entry| {
            entry.prefix == "."
                || rel == entry.prefix
                || rel
                    .strip_prefix(&entry.prefix)
                    .is_some_and(|rest| rest.starts_with('/'))
        })
        .map_or_else(|| "default".to_owned(), |entry| entry.attr.clone())
}

fn parse_routes_tsv(root: &Path, text: &str) -> Option<RouteIndex> {
    let mut routes = Vec::new();
    let mut route_watches = Vec::new();
    for line in text.lines().filter(|l| !l.trim().is_empty()) {
        let mut parts = line.split('\t');
        match parts.next()? {
            "W" => {
                let rel = parts.next()?;
                let expected = parts.next()?;
                let full = root.join(rel);
                if stat_stamp(&full) != expected {
                    return None;
                }
                route_watches.push(full);
            }
            "R" => {
                let attr = parts.next()?.to_owned();
                let prefix = normalize_prefix(parts.next()?);
                routes.push(RouteEntry { attr, prefix });
            }
            _ => return None,
        }
    }
    Some(RouteIndex {
        routes: sort_routes(routes),
        route_watches,
    })
}

fn format_routes_tsv(root: &Path, index: &RouteIndex) -> String {
    let mut out = String::new();
    for watch in &index.route_watches {
        let rel = watch.strip_prefix(root).unwrap_or(watch);
        let _ = writeln!(out, "W\t{}\t{}", rel.display(), stat_stamp(watch));
    }
    for entry in &index.routes {
        let _ = writeln!(out, "R\t{}\t{}", entry.attr, entry.prefix);
    }
    out
}

pub(crate) fn load_route_index(
    dirs: &StorageDirs,
    nix_bin: &str,
    root: &Path,
    base_hash: &str,
    force_reload: bool,
) -> Result<RouteIndex, RouterError> {
    let routes_dir = dirs.routes_dir();
    ensure_dir_private(&routes_dir)?;
    let slug = git_common_slug(root);
    let short_hash = base_hash.get(..16).unwrap_or(base_hash);
    let cache_path = routes_dir.join(format!("{slug}-{short_hash}.tsv"));
    let try_cached = || {
        (!force_reload)
            .then(|| fs::read_to_string(&cache_path).ok())
            .flatten()
            .and_then(|text| parse_routes_tsv(root, &text))
    };

    if let Some(index) = try_cached() {
        return Ok(index);
    }

    let lock_path = routes_dir.join(format!("{slug}.lock"));
    with_file_lock(&lock_path, || {
        if let Some(index) = try_cached() {
            return Ok(index);
        }
        let index = eval_flake_routes(nix_bin, root)?;
        write_atomic_private(&cache_path, format_routes_tsv(root, &index).as_bytes())?;
        Ok(index)
    })
}

fn eval_flake_routes(nix_bin: &str, root: &Path) -> Result<RouteIndex, RouterError> {
    let output = Command::new(nix_bin)
        .current_dir(root)
        .args([
            "eval",
            "--json",
            "--no-write-lock-file",
            "--option",
            "allow-import-from-derivation",
            "false",
            ".#lib.devEnvRoutes",
        ])
        .output()
        .map_err(|source| RouterError::Spawn {
            program: nix_bin.to_owned(),
            source,
        })?;

    // Negative-cache flakes that omit or emit invalid flake.lib.devEnvRoutes
    let Some(parsed) = output
        .status
        .success()
        .then(|| serde_json::from_slice::<RawDevEnvRoutes>(&output.stdout).ok())
        .flatten()
    else {
        return Ok(RouteIndex::default_only());
    };

    let mut routes: Vec<RouteEntry> = parsed
        .routes
        .into_iter()
        .flat_map(|(attr, prefixes)| {
            prefixes.into_iter().map(move |prefix| RouteEntry {
                attr: attr.clone(),
                prefix: normalize_prefix(&prefix),
            })
        })
        .collect();
    if routes.is_empty() {
        routes = RouteIndex::default_only().routes;
    }

    let mut route_watches: Vec<PathBuf> = parsed
        .route_watches
        .into_iter()
        .map(|rel| root.join(rel))
        .collect();
    route_watches.sort();
    route_watches.dedup();

    Ok(RouteIndex {
        routes: sort_routes(routes),
        route_watches,
    })
}

pub(crate) fn shell_quote(raw: &str) -> String {
    format!("'{}'", raw.replace('\'', "'\\''"))
}

pub(crate) fn join_quoted_strs<'a>(items: impl IntoIterator<Item = &'a str>) -> String {
    items
        .into_iter()
        .map(shell_quote)
        .collect::<Vec<_>>()
        .join(" ")
}

pub(crate) fn join_quoted_paths(paths: &[PathBuf]) -> String {
    paths
        .iter()
        .map(|p| shell_quote(&p.to_string_lossy()))
        .collect::<Vec<_>>()
        .join(" ")
}

pub(crate) fn write_fast_routes(
    dirs: &StorageDirs,
    root: &Path,
    index: &RouteIndex,
) -> Result<PathBuf, RouterError> {
    let fast_dir = dirs.fast_dir();
    ensure_dir_private(&fast_dir)?;
    let enc = encode_path_key(root);
    let path = fast_dir.join(format!("{enc}.routes"));

    let mut watches = vec![root.join("flake.nix"), root.join("flake.lock")];
    watches.extend(index.route_watches.iter().cloned());
    watches.sort();
    watches.dedup();

    let mut script = format!(
        "_df_rw=({})\n_df_rs={}\n_df_route() {{\n  case $1 in\n",
        join_quoted_paths(&watches),
        shell_quote(&combined_stamp(&watches))
    );
    let mut has_default_arm = false;
    for entry in &index.routes {
        if entry.prefix == "." {
            let _ = writeln!(script, "    *) _df_attr={} ;;", shell_quote(&entry.attr));
            has_default_arm = true;
            break;
        }
        let q = shell_quote(&entry.prefix);
        let _ = writeln!(
            script,
            "    {q}|{q}/*) _df_attr={} ;;",
            shell_quote(&entry.attr)
        );
    }
    if !has_default_arm {
        let _ = writeln!(script, "    *) _df_attr='default' ;;");
    }
    let _ = writeln!(script, "  esac\n}}");

    write_atomic_private(&path, script.as_bytes())?;
    Ok(path)
}

pub(crate) fn purge_fast_cache_for_root(
    dirs: &StorageDirs,
    root: &Path,
) -> Result<(), RouterError> {
    let fast_dir = dirs.fast_dir();
    if !fast_dir.is_dir() {
        return Ok(());
    }
    let enc = encode_path_key(root);
    let route_file = format!("{enc}.routes");
    let env_prefix = format!("{enc}@");
    let entries = fs::read_dir(&fast_dir).map_err(io_err(&fast_dir))?;
    for entry in entries.flatten() {
        let name = entry.file_name().to_string_lossy().into_owned();
        if name == route_file
            || (name.starts_with(&env_prefix)
                && Path::new(&name)
                    .extension()
                    .is_some_and(|ext| ext.eq_ignore_ascii_case("env")))
        {
            let _ = fs::remove_file(entry.path());
        }
    }
    Ok(())
}

// --- [TESTS] -----------------------------------------------------------------------------

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn longest_prefix_wins_over_root() {
        let index = RouteIndex {
            routes: sort_routes(vec![
                RouteEntry {
                    attr: "default".to_owned(),
                    prefix: ".".to_owned(),
                },
                RouteEntry {
                    attr: "blender".to_owned(),
                    prefix: "libs/python/blender".to_owned(),
                },
                RouteEntry {
                    attr: "imaging".to_owned(),
                    prefix: "tests/benchmarks/python/imaging".to_owned(),
                },
            ]),
            route_watches: Vec::new(),
        };
        let root = Path::new("/tmp/ws");
        assert_eq!(resolve_attr(root, root, &index), "default");
        assert_eq!(
            resolve_attr(root, &root.join("libs/python/blender"), &index),
            "blender"
        );
        assert_eq!(
            resolve_attr(root, &root.join("libs/python/blender/sub"), &index),
            "blender"
        );
        assert_eq!(
            resolve_attr(root, &root.join("libs/python/blender2"), &index),
            "default"
        );
        assert_eq!(
            resolve_attr(root, &root.join("tests/benchmarks/python/imaging"), &index),
            "imaging"
        );
    }

    #[test]
    fn path_encoding_roundtrips_percent() {
        assert_eq!(
            encode_path_key(Path::new("/Users/a%b/dev")),
            "%Users%a%%b%dev"
        );
    }
}
