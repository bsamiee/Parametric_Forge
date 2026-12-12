#![deny(clippy::print_stdout, clippy::print_stderr)]

use std::{
    collections::{BTreeMap, BTreeSet},
    time::{Duration, Instant},
};

use zellij_tile::prelude::{
    ClientId, Event, EventContext, EventType, InputMode, Mouse, PaneId, PaneManifest,
    PermissionStatus, PermissionType, PipeMessage, RenderResponse, Slot, SlotId, SlotKind, TabInfo,
};

// --- [CONSTANTS] -----------------------------------------------------------------------

const HOVER_TIMEOUT: Duration = Duration::from_secs(10);

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Effect {
    RequestPermissions(Vec<PermissionType>),
    Subscribe(Vec<EventType>),
    Unselectable,
    RebindNextKeys,
    ListClients,
    HighlightPanes {
        highlight: Vec<PaneId>,
        unhighlight: Vec<PaneId>,
    },
    SwitchTab(u64),
    ToggleSessionCard,
    FocusPane(PaneId),
    SetTimeout(Duration),
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Outcome {
    pub render: RenderResponse,
    pub effects: Vec<Effect>,
}

#[derive(Debug, Clone, Copy)]
struct Hover {
    hit: Hit,
    until: Instant,
}

#[derive(Debug, Default)]
struct Client {
    mode: InputMode,
    session: String,
    tabs: Vec<TabInfo>,
    hover: Option<Hover>,
}

#[derive(Debug)]
pub struct StatusBar {
    config: Config,
    slots: BTreeMap<SlotId, Bar>,
    clients: BTreeMap<ClientId, Client>,
    attention: Attention,
    focus: BTreeMap<ClientId, PaneId>,
    hover_timer_pending: bool,
    highlighted: Option<BTreeSet<PaneId>>,
    rebound: Option<BTreeSet<ClientId>>,
    drawn: BTreeMap<(SlotId, ClientId), Line>,
}

impl StatusBar {
    // --- [LIFECYCLE]

    #[must_use]
    pub fn new(config: Config) -> Self {
        Self {
            config,
            slots: BTreeMap::new(),
            clients: BTreeMap::new(),
            attention: Attention::default(),
            focus: BTreeMap::new(),
            hover_timer_pending: false,
            highlighted: None,
            rebound: None,
            drawn: BTreeMap::new(),
        }
    }

    #[must_use]
    pub const fn config(&self) -> &Config {
        &self.config
    }

    #[must_use]
    pub fn load(&self) -> Vec<Effect> {
        vec![
            Effect::RequestPermissions(self.config.permissions.clone()),
            Effect::Subscribe(vec![
                EventType::ModeUpdate,
                // Subscribing keeps the full keymap out of every ModeUpdate payload.
                EventType::InitialKeybinds,
                EventType::TabUpdate,
                EventType::PaneUpdate,
                EventType::ListClients,
                EventType::Mouse,
                EventType::Timer,
            ]),
        ]
    }

    /// Registers a slot by the bar its `role` configuration names.
    ///
    /// # Errors
    ///
    /// Returns [`SlotError`] when the slot configuration lacks a valid `role`.
    pub fn slot_added(&mut self, slot: &Slot) -> Result<Option<Effect>, SlotError> {
        self.slots.insert(slot.id, Bar::try_from(slot)?);
        Ok((slot.kind == SlotKind::Pane).then_some(Effect::Unselectable))
    }

    pub fn slot_removed(&mut self, slot_id: SlotId) {
        self.slots.remove(&slot_id);
        self.drawn.retain(|&(slot, _), _| slot != slot_id);
    }

    #[must_use]
    pub fn client_disconnected(&mut self, client_id: ClientId) -> Option<Effect> {
        self.clients.remove(&client_id);
        if let Some(rebound) = &mut self.rebound {
            rebound.remove(&client_id);
        }
        self.drawn.retain(|&(_, client), _| client != client_id);
        let moved = self.focus.remove(&client_id).is_some();
        (moved && self.highlighted.is_some())
            .then(|| self.highlight())
            .flatten()
    }

    // --- [EVENTS]

    #[must_use]
    pub fn update(&mut self, event: Event, context: EventContext, now: Instant) -> Outcome {
        match event {
            Event::PermissionRequestResult(PermissionStatus::Granted) => {
                self.rebound = Some(BTreeSet::new());
                Outcome {
                    render: RenderResponse::Nothing,
                    effects: vec![Effect::RebindNextKeys],
                }
            }
            Event::Timer(_) => self.expire(now),
            Event::ModeUpdate(info) => {
                let session = info.session_name.as_deref().unwrap_or_default();
                let render = self.refresh(context, |client| {
                    let changed = client.mode != info.mode || client.session != session;
                    if changed {
                        client.mode = info.mode;
                        client.session.replace_range(.., session);
                    }
                    changed
                });
                let rebind = context
                    .client_id
                    .zip(self.rebound.as_mut())
                    .is_some_and(|(client_id, rebound)| rebound.insert(client_id));
                Outcome {
                    render,
                    effects: rebind
                        .then_some(Effect::RebindNextKeys)
                        .into_iter()
                        .collect(),
                }
            }
            Event::TabUpdate(tabs) if tabs.iter().any(|tab| tab.active) => {
                let render = self.refresh(context, |client| {
                    let changed = client.tabs != tabs;
                    if changed {
                        client.tabs.clone_from(&tabs);
                    }
                    changed
                });
                let effects = (render != RenderResponse::Nothing)
                    .then_some(Effect::ListClients)
                    .into_iter()
                    .collect();
                Outcome { render, effects }
            }
            Event::PaneUpdate(manifest) => self.track_panes(&manifest),
            Event::ListClients(clients) => {
                let focus: BTreeMap<ClientId, PaneId> = clients
                    .iter()
                    .map(|client| (client.client_id, client.pane_id))
                    .collect();
                let moved = focus != self.focus;
                self.focus = focus;
                Outcome {
                    render: RenderResponse::Nothing,
                    effects: (moved && self.highlighted.is_some())
                        .then(|| self.highlight())
                        .flatten()
                        .into_iter()
                        .collect(),
                }
            }
            Event::Mouse(mouse) => self.track_mouse(mouse, context, now),
            _ => Outcome::default(),
        }
    }

    #[must_use]
    pub fn pipe(&self, message: &PipeMessage, context: EventContext) -> Outcome {
        let sole = (self.clients.len() == 1)
            .then(|| self.clients.first_key_value().map(|(&id, _)| id))
            .flatten();
        let client = context
            .client_id
            .or(sole)
            .filter(|_| message.name == self.config.next.pipe);
        Outcome {
            render: RenderResponse::Nothing,
            effects: client
                .and_then(|client_id| self.click(client_id, Hit::Notice))
                .into_iter()
                .collect(),
        }
    }

    #[must_use]
    pub fn render(&mut self, cols: usize, slot_id: SlotId, client_id: ClientId) -> Option<&Line> {
        let bar = self.slots.get(&slot_id).copied()?;
        let client = self.clients.entry(client_id).or_default();
        let view = ClientView {
            mode: client.mode,
            session: &client.session,
            tabs: &client.tabs,
            hover: client.hover.map(|hover| hover.hit),
        };
        let line = bar.draw(&self.config, &self.attention, view, cols);
        Some(
            self.drawn
                .entry((slot_id, client_id))
                .insert_entry(line)
                .into_mut(),
        )
    }

    // --- [STATE]

    fn refresh(
        &mut self,
        context: EventContext,
        mut change: impl FnMut(&mut Client) -> bool,
    ) -> RenderResponse {
        match context.client_id {
            Some(client_id) => {
                if change(self.clients.entry(client_id).or_default()) {
                    RenderResponse::Client(client_id)
                } else {
                    RenderResponse::Nothing
                }
            }
            None => self
                .clients
                .iter_mut()
                .filter_map(|(&client_id, client)| {
                    change(client).then_some(RenderResponse::Client(client_id))
                })
                .fold(RenderResponse::Nothing, RenderResponse::merge),
        }
    }

    fn expire(&mut self, now: Instant) -> Outcome {
        let render = self
            .clients
            .iter_mut()
            .filter_map(|(&client_id, client)| {
                client
                    .hover
                    .take_if(|hover| hover.until <= now)
                    .map(|_| RenderResponse::Client(client_id))
            })
            .fold(RenderResponse::Nothing, RenderResponse::merge);
        let pending = self
            .clients
            .values()
            .filter_map(|client| client.hover)
            .map(|hover| hover.until.saturating_duration_since(now))
            .min();
        self.hover_timer_pending = pending.is_some();
        Outcome {
            render,
            effects: pending.map(Effect::SetTimeout).into_iter().collect(),
        }
    }

    fn track_panes(&mut self, manifest: &PaneManifest) -> Outcome {
        let next = self.attention.update(manifest);
        let shown = self.highlighted.is_none()
            || next.items() != self.attention.items()
            || next.terminals() != self.attention.terminals();
        let focused = next.focused() != self.attention.focused();
        self.attention = next;
        match (shown, focused) {
            (false, false) => Outcome::default(),
            (false, true) => Outcome {
                render: RenderResponse::Nothing,
                effects: vec![Effect::ListClients],
            },
            (true, _) => Outcome {
                render: RenderResponse::All,
                effects: self
                    .highlight()
                    .into_iter()
                    .chain([Effect::ListClients])
                    .collect(),
            },
        }
    }

    fn highlight(&mut self) -> Option<Effect> {
        let want: BTreeSet<PaneId> = self
            .attention
            .asks()
            .map(|(item, _)| item.id)
            .filter(|id| !self.focus.values().any(|focused| focused == id))
            .collect();
        let (highlight, unhighlight) = match &self.highlighted {
            Some(lit) => (&want - lit, lit - &want),
            None => (want.clone(), self.attention.terminals() - &want),
        };
        self.highlighted = Some(want);
        (!highlight.is_empty() || !unhighlight.is_empty()).then(|| Effect::HighlightPanes {
            highlight: highlight.into_iter().collect(),
            unhighlight: unhighlight.into_iter().collect(),
        })
    }

    // --- [POINTER]

    fn track_mouse(&mut self, mouse: Mouse, context: EventContext, now: Instant) -> Outcome {
        #[derive(Clone, Copy)]
        enum PointerAction {
            Click,
            Hover,
        }

        let (Some(slot_id), Some(client_id)) = (context.slot_id, context.client_id) else {
            return Outcome::default();
        };
        let (action, column) = match mouse {
            Mouse::LeftClick(_, column) => (PointerAction::Click, column),
            Mouse::Hover(_, column) => (PointerAction::Hover, column),
            Mouse::RightClick(..)
            | Mouse::DoubleClick(..)
            | Mouse::Hold(..)
            | Mouse::Release(..)
            | Mouse::ScrollUp(..)
            | Mouse::ScrollDown(..)
            | Mouse::ScrollLeft(..)
            | Mouse::ScrollRight(..) => return Outcome::default(),
        };
        let hit = self
            .drawn
            .get(&(slot_id, client_id))
            .and_then(|line| line.at(column));
        match (action, self.slots.get(&slot_id).copied()) {
            (PointerAction::Click, Some(Bar::Top | Bar::Bottom) | None) => Outcome {
                render: RenderResponse::Nothing,
                effects: hit
                    .and_then(|hit| self.click(client_id, hit))
                    .into_iter()
                    .collect(),
            },
            (PointerAction::Hover, Some(Bar::Top)) => {
                let client = self.clients.entry(client_id).or_default();
                let changed = client.hover.map(|hover| hover.hit) != hit;
                client.hover = hit.map(|hit| Hover {
                    hit,
                    until: now + HOVER_TIMEOUT,
                });
                let schedule = hit.is_some() && !self.hover_timer_pending;
                self.hover_timer_pending |= schedule;
                Outcome {
                    render: if changed {
                        RenderResponse::Client(client_id)
                    } else {
                        RenderResponse::Nothing
                    },
                    effects: schedule
                        .then_some(Effect::SetTimeout(HOVER_TIMEOUT))
                        .into_iter()
                        .collect(),
                }
            }
            (PointerAction::Hover, Some(Bar::Bottom) | None) => Outcome::default(),
        }
    }

    fn click(&self, client_id: ClientId, hit: Hit) -> Option<Effect> {
        match hit {
            Hit::Notice => {
                self.cycle_panes(client_id, self.attention.asks().map(|(item, _)| item.id))
            }
            Hit::Count(count) => {
                self.cycle_panes(client_id, self.attention.counted(count).map(|item| item.id))
            }
            Hit::Tab(id) => u64::try_from(id).ok().map(Effect::SwitchTab),
            Hit::Session => Some(Effect::ToggleSessionCard),
        }
    }

    fn cycle_panes(
        &self,
        client_id: ClientId,
        mut targets: impl Iterator<Item = PaneId>,
    ) -> Option<Effect> {
        let first = targets.next()?;
        let next = self
            .focus
            .get(&client_id)
            .filter(|&&here| here == first || targets.any(|id| id == here))
            .and_then(|_| targets.next());
        Some(Effect::FocusPane(next.unwrap_or(first)))
    }
}

// --- [COMPOSITION] ---------------------------------------------------------------------

mod attention;
mod bars;
mod config;
mod line;

// --- [EXPORTS] -------------------------------------------------------------------------

pub use crate::{
    attention::{Ask, Attention, Count, Counted, Item, Status},
    bars::{Bar, ClientView, SlotError},
    config::{AskWords, Config, Group, Hint, Layer, NextAsk, Palette, Ribbon, Ribbons},
    line::{Color24, ColorError, Hit, Line, shorten},
};
