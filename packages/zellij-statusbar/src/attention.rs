use std::collections::BTreeSet;

use strum::{Display, EnumDiscriminants, VariantArray};
use zellij_tile::prelude::{
    AttentionSource, AttentionStatus, BlockedKind, PaneId, PaneInfo, PaneManifest,
};

use crate::line::shorten;

// --- [TYPES] ---------------------------------------------------------------------------

#[derive(Debug, Clone, PartialEq, Eq, EnumDiscriminants)]
#[strum_discriminants(
    name(Count),
    derive(PartialOrd, Ord, Display, VariantArray),
    strum(serialize_all = "lowercase")
)]
pub enum Counted {
    Failed { label: String },
    Working,
    Idle,
    Command { label: String },
}

impl Count {
    #[must_use]
    pub const fn glyph(self) -> &'static str {
        match self {
            Self::Failed => "x",
            Self::Working => "●",
            Self::Idle => "○",
            Self::Command => "›",
        }
    }
}

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Ask {
    pub kind: Option<BlockedKind>,
    pub source: Option<AttentionSource>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Status {
    Asking(Ask),
    Counted(Counted),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Item {
    pub id: PaneId,
    pub tab: usize,
    pub status: Status,
}

impl Item {
    pub const LABEL_COLS: usize = 24;
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Attention {
    items: Vec<Item>,
    asking: Vec<PaneId>,
    terminals: BTreeSet<PaneId>,
    focused: BTreeSet<PaneId>,
}

impl Attention {
    // --- [UPDATE]

    #[must_use]
    pub fn update(&self, manifest: &PaneManifest) -> Self {
        let mut items = Vec::new();
        let mut terminals = BTreeSet::new();
        let mut focused = BTreeSet::new();
        let panes = manifest
            .panes
            .iter()
            .flat_map(|(&tab, panes)| panes.iter().map(move |pane| (tab, pane)))
            .filter(|(_, pane)| !pane.is_plugin);
        for (tab, pane) in panes {
            let id = PaneId::Terminal(pane.id);
            terminals.insert(id);
            if pane.is_focused {
                focused.insert(id);
            }
            items.extend(status(pane).map(|status| Item { id, tab, status }));
        }
        items.sort_by_key(|item| (item.tab, item.id));
        let waiting: Vec<PaneId> = items
            .iter()
            .filter(|item| matches!(item.status, Status::Asking(_)))
            .map(|item| item.id)
            .collect();
        let asking = self
            .asking
            .iter()
            .filter(|id| waiting.contains(id))
            .chain(waiting.iter().filter(|id| !self.asking.contains(id)))
            .copied()
            .collect();
        Self {
            items,
            asking,
            terminals,
            focused,
        }
    }

    // --- [READ]

    #[must_use]
    pub fn items(&self) -> &[Item] {
        &self.items
    }

    #[must_use]
    pub const fn terminals(&self) -> &BTreeSet<PaneId> {
        &self.terminals
    }

    #[must_use]
    pub const fn focused(&self) -> &BTreeSet<PaneId> {
        &self.focused
    }

    pub fn asks(&self) -> impl Iterator<Item = (&Item, Ask)> {
        self.asking.iter().filter_map(|id| {
            self.items.iter().find_map(|item| match item.status {
                Status::Asking(ask) if item.id == *id => Some((item, ask)),
                Status::Asking(_) | Status::Counted(_) => None,
            })
        })
    }

    pub fn counted(&self, count: Count) -> impl Iterator<Item = &Item> {
        self.items.iter().filter(move |item| {
            matches!(&item.status, Status::Counted(counted) if Count::from(counted) == count)
        })
    }
}

// --- [OPERATIONS] ----------------------------------------------------------------------

fn status(pane: &PaneInfo) -> Option<Status> {
    let attention = &pane.attention;
    #[expect(
        clippy::redundant_closure_for_method_calls,
        reason = "ProgramStatusRecord is not re-exported by zellij_tile::prelude"
    )]
    let agent = pane.nested_session_name.is_none()
        && pane.program_status.iter().any(|record| record.is_root());
    match (attention.is_muted(), attention.status, attention.source) {
        (true, ..) => None,
        (_, AttentionStatus::NeedsYou, source) => Some(Status::Asking(Ask {
            kind: attention.detail.kind,
            source,
        })),
        (_, AttentionStatus::Failed, _) => {
            Some(Status::Counted(Counted::Failed { label: label(pane) }))
        }
        (_, AttentionStatus::Working, Some(AttentionSource::ProgramStatus)) if agent => {
            Some(Status::Counted(Counted::Working))
        }
        (
            _,
            AttentionStatus::Working,
            Some(
                AttentionSource::ShellCommand
                | AttentionSource::ForegroundProcess
                | AttentionSource::CommandPane,
            ),
        ) => Some(Status::Counted(Counted::Command { label: label(pane) })),
        (_, AttentionStatus::Idle, _) if agent => Some(Status::Counted(Counted::Idle)),
        _ => None,
    }
}

fn label(pane: &PaneInfo) -> String {
    let state = &pane.command_state;
    let command = state
        .running
        .as_ref()
        .and_then(|running| running.command.as_ref())
        .or_else(|| state.last.as_ref().and_then(|last| last.command.as_ref()));
    shorten(
        command.map_or(pane.title.as_str(), |command| command.text.as_str()),
        Item::LABEL_COLS,
    )
    .into_owned()
}
