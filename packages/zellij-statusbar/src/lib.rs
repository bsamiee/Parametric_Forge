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
    SwitchTab(u32),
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
    cursors: BTreeMap<Hit, usize>,
}

#[derive(Debug)]
pub struct StatusBar {
    config: Config,
    slots: BTreeMap<SlotId, Bar>,
    clients: BTreeMap<ClientId, Client>,
    attention: Attention,
    focus: BTreeMap<ClientId, PaneId>,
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
                EventType::InitialKeybinds,
                EventType::TabUpdate,
                EventType::PaneUpdate,
                EventType::ListClients,
                EventType::Mouse,
                EventType::Timer,
                EventType::PermissionRequestResult,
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
                    client.mode = info.mode;
                    client.session.replace_range(.., session);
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
    pub fn pipe(&mut self, message: &PipeMessage, context: EventContext) -> Outcome {
        let mut clients = self.clients.keys();
        let sole = clients.next().copied().filter(|_| clients.next().is_none());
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
    pub fn render(&mut self, cols: usize, slot_id: SlotId, client_id: ClientId) -> &Line {
        let client = self.clients.entry(client_id).or_default();
        let view = ClientView {
            mode: client.mode,
            session: &client.session,
            tabs: &client.tabs,
            hover: client.hover.map(|hover| hover.hit),
        };
        let bar = self.slots.get(&slot_id).copied().unwrap_or(Bar::Top);
        let line = bar.draw(&self.config, &self.attention, view, cols);
        self.drawn
            .entry((slot_id, client_id))
            .insert_entry(line)
            .into_mut()
    }

    // --- [STATE]

    fn refresh(
        &mut self,
        context: EventContext,
        mut change: impl FnMut(&mut Client) -> bool,
    ) -> RenderResponse {
        let targets: Vec<ClientId> = context.client_id.map_or_else(
            || self.clients.keys().copied().collect(),
            |client_id| vec![client_id],
        );
        targets
            .into_iter()
            .fold(RenderResponse::Nothing, |render, client_id| {
                if change(self.clients.entry(client_id).or_default()) {
                    render.merge(RenderResponse::Client(client_id))
                } else {
                    render
                }
            })
    }

    fn expire(&mut self, now: Instant) -> Outcome {
        let render = self.clients.iter_mut().fold(
            RenderResponse::Nothing,
            |render, (&client_id, client)| {
                if client.hover.take_if(|hover| hover.until <= now).is_some() {
                    render.merge(RenderResponse::Client(client_id))
                } else {
                    render
                }
            },
        );
        let pending = self
            .clients
            .values()
            .filter_map(|client| client.hover)
            .map(|hover| hover.until.saturating_duration_since(now))
            .min();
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
        let (Some(slot_id), Some(client_id), Mouse::LeftClick(_, column) | Mouse::Hover(_, column)) =
            (context.slot_id, context.client_id, mouse)
        else {
            return Outcome::default();
        };
        let hit = self
            .drawn
            .get(&(slot_id, client_id))
            .and_then(|line| line.at(column));
        match (mouse, self.slots.get(&slot_id).copied()) {
            (Mouse::LeftClick(..), _) => Outcome {
                render: RenderResponse::Nothing,
                effects: hit
                    .and_then(|hit| self.click(client_id, hit))
                    .into_iter()
                    .collect(),
            },
            (Mouse::Hover(..), Some(Bar::Top)) => {
                let client = self.clients.entry(client_id).or_default();
                let changed = client.hover.map(|hover| hover.hit) != hit;
                let resting = client.hover.is_none();
                client.hover = hit.map(|hit| Hover {
                    hit,
                    until: now + HOVER_TIMEOUT,
                });
                Outcome {
                    render: if changed {
                        RenderResponse::Client(client_id)
                    } else {
                        RenderResponse::Nothing
                    },
                    effects: (resting && hit.is_some())
                        .then_some(Effect::SetTimeout(HOVER_TIMEOUT))
                        .into_iter()
                        .collect(),
                }
            }
            _ => Outcome::default(),
        }
    }

    fn click(&mut self, client_id: ClientId, hit: Hit) -> Option<Effect> {
        let targets: Vec<PaneId> = match hit {
            Hit::Notice => self.attention.asks().map(|(item, _)| item.id).collect(),
            Hit::Count(count) => self.attention.counted(count).map(|item| item.id).collect(),
            Hit::Tab(position) => return u32::try_from(position + 1).ok().map(Effect::SwitchTab),
            Hit::Session => return Some(Effect::ToggleSessionCard),
        };
        let here = self.focus.get(&client_id);
        let away: Vec<PaneId> = targets
            .iter()
            .copied()
            .filter(|id| Some(id) != here)
            .collect();
        let targets = if away.is_empty() { targets } else { away };
        if targets.is_empty() {
            return None;
        }
        let cursor = self
            .clients
            .entry(client_id)
            .or_default()
            .cursors
            .entry(hit)
            .or_default();
        let id = targets.get(*cursor % targets.len()).copied();
        *cursor = cursor.wrapping_add(1);
        id.map(Effect::FocusPane)
    }
}

// --- [COMPOSITION] ---------------------------------------------------------------------

mod attention;
mod bars;
mod config;
mod line;

// --- [EXPORTS] -------------------------------------------------------------------------

pub use crate::{
    attention::{Ask, Attention, Count, Item, Status},
    bars::{Bar, ClientView, SlotError},
    config::{AskWords, Config, Group, Hint, Layer, NextAsk, Palette, Ribbon, Ribbons},
    line::{Color24, ColorError, Hit, Line, shorten},
};
