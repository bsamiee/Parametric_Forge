// --- [IMPORTS] -------------------------------------------------------------------------

use std::fs;
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};

use crate::{Error, canonical, digest, removed, write_atomic};

// --- [TYPES] ---------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Verdict {
    Allowed,
    Denied,
}

// --- [MODELS] --------------------------------------------------------------------------

// Allow markers bind to the flake and lock they saw, and deny markers to the checkout alone
#[derive(Debug)]
pub(crate) struct Trust {
    markers: PathBuf,
    prefixes: Vec<PathBuf>,
}

// --- [OPERATIONS] ----------------------------------------------------------------------

impl Verdict {
    const fn extension(self) -> &'static str {
        match self {
            Self::Allowed => "allow",
            Self::Denied => "deny",
        }
    }

    const fn opposite(self) -> Self {
        match self {
            Self::Allowed => Self::Denied,
            Self::Denied => Self::Allowed,
        }
    }
}

impl Trust {
    pub(crate) fn new(state: &Path, prefixes: &str) -> Self {
        Self {
            markers: state.join("allow"),
            prefixes: prefixes
                .split(':')
                .filter(|prefix| !prefix.is_empty())
                .map(|prefix| canonical(Path::new(prefix)))
                .collect(),
        }
    }

    fn marker(&self, root: &Path, verdict: Verdict) -> PathBuf {
        self.markers
            .join(digest(&[root.as_os_str().as_bytes()]))
            .with_extension(verdict.extension())
    }

    fn inputs(root: &Path) -> Option<String> {
        let read = |name| fs::read(root.join(name)).ok();
        Some(digest(&[&read("flake.nix")?, &read("flake.lock")?]))
    }

    pub(crate) fn of(&self, root: &Path) -> Option<Verdict> {
        let allowed = || {
            self.prefixes.iter().any(|prefix| root.starts_with(prefix))
                || fs::read_to_string(self.marker(root, Verdict::Allowed)).is_ok_and(|text| {
                    text.lines()
                        .next()
                        .zip(Self::inputs(root))
                        .is_some_and(|(stated, hash)| stated == hash)
                })
        };
        self.marker(root, Verdict::Denied)
            .is_file()
            .then_some(Verdict::Denied)
            .or_else(|| allowed().then_some(Verdict::Allowed))
    }

    pub(crate) fn admit(&self, root: &Path) -> Result<(), Error> {
        (self.of(root) == Some(Verdict::Allowed))
            .then_some(())
            .ok_or_else(|| Error::Blocked(root.to_path_buf()))
    }

    pub(crate) fn mark(&self, root: &Path, verdict: Verdict) -> Result<(), Error> {
        write_atomic(
            &self.marker(root, verdict),
            format!(
                "{}\n{}\n",
                Self::inputs(root).unwrap_or_default(),
                root.display()
            )
            .as_bytes(),
        )?;
        removed(&self.marker(root, verdict.opposite()))
    }
}
