use std::collections::BTreeSet;

use zellij_tile::prelude::{
    AttentionSource, AttentionStatus, BlockedKind, PaneId, PaneInfo, PaneManifest,
};

use crate::line::{Count, shorten};

// --- [CONSTANTS] -----------------------------------------------------------------------

pub const LABEL_COLS: usize = 24;

// --- [TYPES] ---------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct TerminalPaneId(pub u32);

impl From<TerminalPaneId> for PaneId {
    fn from(id: TerminalPaneId) -> Self {
        Self::Terminal(id.0)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Ask {
    pub kind: Option<BlockedKind>,
    pub source: Option<AttentionSource>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Class {
    Tally(Count),
    Ask(Ask),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Row {
    pub id: TerminalPaneId,
    pub tab: usize,
    pub label: String,
    pub class: Class,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CensusDiff {
    Unchanged,
    FocusOnly,
    VisibleChanged,
}

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Census {
    rows: Vec<Row>,
    terminals: Vec<TerminalPaneId>,
    focused: Vec<TerminalPaneId>,
}

impl From<&PaneManifest> for Census {
    fn from(manifest: &PaneManifest) -> Self {
        let mut rows = Vec::new();
        let mut terminals = Vec::new();
        let mut focused = Vec::new();
        for (&tab, panes) in &manifest.panes {
            for pane in panes.iter().filter(|pane| !pane.is_plugin) {
                let id = TerminalPaneId(pane.id);
                terminals.push(id);
                if pane.is_focused {
                    focused.push(id);
                }
                if let Some(class) = classify(pane) {
                    rows.push(Row {
                        id,
                        tab,
                        label: label(pane),
                        class,
                    });
                }
            }
        }
        rows.sort_by_key(|row| (row.tab, row.id));
        terminals.sort_unstable();
        focused.sort_unstable();
        Self {
            rows,
            terminals,
            focused,
        }
    }
}

impl Census {
    #[must_use]
    pub const fn new_empty() -> Self {
        Self {
            rows: Vec::new(),
            terminals: Vec::new(),
            focused: Vec::new(),
        }
    }

    #[must_use]
    pub fn rows(&self) -> &[Row] {
        &self.rows
    }

    #[must_use]
    pub fn terminals(&self) -> &[TerminalPaneId] {
        &self.terminals
    }

    #[must_use]
    pub fn focused(&self) -> &[TerminalPaneId] {
        &self.focused
    }

    pub fn of(&self, count: Count) -> impl Iterator<Item = &Row> {
        self.rows
            .iter()
            .filter(move |row| row.class == Class::Tally(count))
    }

    #[must_use]
    pub fn find(&self, id: TerminalPaneId) -> Option<&Row> {
        self.rows.iter().find(|row| row.id == id)
    }

    #[must_use]
    pub fn diff(&self, next: &Self) -> CensusDiff {
        if self.rows != next.rows || self.terminals != next.terminals {
            CensusDiff::VisibleChanged
        } else if self.focused != next.focused {
            CensusDiff::FocusOnly
        } else {
            CensusDiff::Unchanged
        }
    }
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct AskQueue {
    ids: Vec<TerminalPaneId>,
}

impl AskQueue {
    #[must_use]
    pub const fn new() -> Self {
        Self { ids: Vec::new() }
    }

    pub fn reconcile(&mut self, rows: &[Row]) {
        let asking: BTreeSet<TerminalPaneId> = rows
            .iter()
            .filter(|row| matches!(row.class, Class::Ask(_)))
            .map(|row| row.id)
            .collect();
        self.ids.retain(|id| asking.contains(id));
        for row in rows {
            if matches!(row.class, Class::Ask(_)) && !self.ids.contains(&row.id) {
                self.ids.push(row.id);
            }
        }
    }

    #[must_use]
    pub fn ids(&self) -> &[TerminalPaneId] {
        &self.ids
    }

    #[must_use]
    pub fn first(&self) -> Option<TerminalPaneId> {
        self.ids.first().copied()
    }

    #[must_use]
    pub const fn is_empty(&self) -> bool {
        self.ids.is_empty()
    }
}

// --- [OPERATIONS] ----------------------------------------------------------------------

#[must_use]
pub fn classify(pane: &PaneInfo) -> Option<Class> {
    if pane.is_plugin {
        return None;
    }
    let attention = &pane.attention;
    #[expect(
        clippy::redundant_closure_for_method_calls,
        reason = "ProgramStatusRecord is not re-exported by zellij_tile::prelude"
    )]
    let agent = pane.nested_session_name.is_none()
        && pane.program_status.iter().any(|record| record.is_root());
    match (attention.is_muted(), attention.status, attention.source) {
        (true, ..) => None,
        (_, AttentionStatus::NeedsYou, source) => Some(Class::Ask(Ask {
            kind: attention.detail.kind,
            source,
        })),
        (_, AttentionStatus::Failed, _) => Some(Class::Tally(Count::Failed)),
        (_, AttentionStatus::Working, Some(AttentionSource::ProgramStatus)) if agent => {
            Some(Class::Tally(Count::Working))
        }
        (
            _,
            AttentionStatus::Working,
            Some(
                AttentionSource::ShellCommand
                | AttentionSource::ForegroundProcess
                | AttentionSource::CommandPane,
            ),
        ) => Some(Class::Tally(Count::Command)),
        (_, AttentionStatus::Idle, _) if agent => Some(Class::Tally(Count::Idle)),
        _ => None,
    }
}

#[must_use]
pub fn label(pane: &PaneInfo) -> String {
    let state = &pane.command_state;
    let command = state
        .running
        .as_ref()
        .and_then(|running| running.command.as_ref())
        .or_else(|| state.last.as_ref().and_then(|last| last.command.as_ref()));
    shorten(
        command.map_or(pane.title.as_str(), |command| command.text.as_str()),
        LABEL_COLS,
    )
    .into_owned()
}
