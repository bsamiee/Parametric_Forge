use std::collections::{BTreeMap, BTreeSet, HashMap};

use strum::{Display, EnumDiscriminants};
use zellij_tile::prelude::{
    AttentionSource, AttentionStatus, BlockedKind, PaneId, PaneInfo, PaneManifest,
};

use crate::line::shorten;

// --- [CONSTANTS] -----------------------------------------------------------------------

pub const LABEL_COLS: usize = 24;

// --- [TYPES] ---------------------------------------------------------------------------

#[derive(PartialEq, Eq, EnumDiscriminants)]
#[strum_discriminants(name(Count), derive(Display), strum(serialize_all = "lowercase"))]
pub enum Counted {
    Failed { label: String },
    Working,
    Idle,
    Command { label: String },
}

impl Counted {
    pub fn label(&self) -> Option<&str> {
        match self {
            Self::Failed { label } | Self::Command { label } => Some(label),
            Self::Working | Self::Idle => None,
        }
    }
}

impl Count {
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

#[derive(Clone, Copy, PartialEq, Eq)]
pub struct Ask {
    pub kind: Option<BlockedKind>,
    pub source: Option<AttentionSource>,
}

#[derive(PartialEq, Eq)]
pub enum Status {
    Asking(Ask),
    Counted(Counted),
}

#[derive(PartialEq, Eq)]
pub struct Item {
    pub id: PaneId,
    pub tab: usize,
    pub status: Status,
}

#[derive(Default)]
pub struct Attention {
    pub items: Vec<Item>,
    pub asking: Vec<usize>,
    pub terminals: BTreeSet<PaneId>,
    pub focused: BTreeSet<PaneId>,
}

impl Attention {
    pub fn update(&self, manifest: &PaneManifest) -> Self {
        let panes: BTreeMap<_, _> = manifest
            .panes
            .iter()
            .flat_map(|(&tab, panes)| {
                panes
                    .iter()
                    .filter(|pane| !pane.is_plugin)
                    .map(move |pane| ((tab, PaneId::Terminal(pane.id)), pane))
            })
            .collect();
        let items: Vec<_> = panes
            .iter()
            .filter_map(|(&(tab, id), pane)| status(pane).map(|status| Item { id, tab, status }))
            .collect();
        // Asks keep the order they were first seen in, newcomers following in pane order
        let ranks: HashMap<_, _> = self
            .asks()
            .enumerate()
            .map(|(rank, (item, _))| (item.id, rank))
            .collect();
        let mut asking: Vec<usize> = items
            .iter()
            .enumerate()
            .filter_map(|(index, item)| matches!(item.status, Status::Asking(_)).then_some(index))
            .collect();
        asking.sort_by_key(|&index| {
            items
                .get(index)
                .and_then(|item| ranks.get(&item.id).copied())
                .unwrap_or(usize::MAX)
        });
        Self {
            asking,
            items,
            terminals: panes.keys().map(|&(_, id)| id).collect(),
            focused: panes
                .iter()
                .filter(|(_, pane)| pane.is_focused)
                .map(|(&(_, id), _)| id)
                .collect(),
        }
    }

    pub fn asks(&self) -> impl Iterator<Item = (&Item, Ask)> {
        self.asking
            .iter()
            .filter_map(|&index| match self.items.get(index)? {
                item @ Item {
                    status: Status::Asking(ask),
                    ..
                } => Some((item, *ask)),
                Item {
                    status: Status::Counted(_),
                    ..
                } => None,
            })
    }

    pub fn counted(&self, count: Count) -> impl Iterator<Item = (&Item, &Counted)> {
        self.items
            .iter()
            .filter_map(move |item| match &item.status {
                Status::Counted(counted) => {
                    (Count::from(counted) == count).then_some((item, counted))
                }
                Status::Asking(_) => None,
            })
    }

    pub fn totals(&self) -> impl Iterator<Item = (Count, usize)> {
        let [failed, working, idle, command] =
            self.items
                .iter()
                .fold(
                    [0_usize; 4],
                    |[failed, working, idle, command], item| match &item.status {
                        Status::Counted(counted) => match Count::from(counted) {
                            Count::Failed => [failed + 1, working, idle, command],
                            Count::Working => [failed, working + 1, idle, command],
                            Count::Idle => [failed, working, idle + 1, command],
                            Count::Command => [failed, working, idle, command + 1],
                        },
                        Status::Asking(_) => [failed, working, idle, command],
                    },
                );
        [
            (Count::Failed, failed),
            (Count::Working, working),
            (Count::Idle, idle),
            (Count::Command, command),
        ]
        .into_iter()
        .filter(|&(_, total)| total != 0)
    }
}

// --- [OPERATIONS] ----------------------------------------------------------------------

fn status(pane: &PaneInfo) -> Option<Status> {
    let attention = &pane.attention;
    #[expect(
        clippy::redundant_closure_for_method_calls,
        reason = "ProgramStatusRecord is not re-exported by zellij_tile::prelude"
    )]
    let agent = || {
        pane.nested_session_name.is_none()
            && pane.program_status.iter().any(|record| record.is_root())
    };
    let label = || {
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
    };
    match (attention.is_muted(), attention.status, attention.source) {
        (true, ..) => None,
        (_, AttentionStatus::NeedsYou, source) => Some(Status::Asking(Ask {
            kind: attention.detail.kind,
            source,
        })),
        (_, AttentionStatus::Failed, _) => {
            Some(Status::Counted(Counted::Failed { label: label() }))
        }
        (_, AttentionStatus::Working, Some(AttentionSource::ProgramStatus)) if agent() => {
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
        ) => Some(Status::Counted(Counted::Command { label: label() })),
        (_, AttentionStatus::Idle, _) if agent() => Some(Status::Counted(Counted::Idle)),
        _ => None,
    }
}
