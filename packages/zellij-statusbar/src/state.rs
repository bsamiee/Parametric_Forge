use std::{
    collections::{BTreeMap, BTreeSet},
    time::{Duration, Instant},
};

use zellij_tile::prelude::{
    ClientId, Event, EventContext, EventType, InputMode, Mouse, PaneId, PaneManifest,
    PermissionStatus, PermissionType, PipeMessage, RenderResponse, Slot, SlotId, SlotKind, TabInfo,
    actions::Action,
};

use crate::{
    census::{AskQueue, Census, CensusDiff, TerminalPaneId},
    config::{Data, Role, SlotError},
    line::{Hit, Line},
    render::{self, ClientView},
};

// --- [CONSTANTS] -----------------------------------------------------------------------

pub const HOVER_TIMEOUT: Duration = Duration::from_secs(10);

// --- [TYPES] ---------------------------------------------------------------------------

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Effect {
    RequestPermissions(Vec<PermissionType>),
    Subscribe(Vec<EventType>),
    SetSelectable(bool),
    RebindNextKeys,
    ListClients,
    HighlightPanes {
        highlight: Vec<PaneId>,
        unhighlight: Vec<PaneId>,
    },
    SwitchTab(u32),
    RunAction(Box<Action>),
    FocusTerminalPane(TerminalPaneId),
    SetTimeout(Duration),
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Outcome {
    pub render: RenderResponse,
    pub effects: Vec<Effect>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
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

impl Client {
    const fn hovering(&self) -> Option<Hit> {
        match self.hover {
            Some(hover) => Some(hover.hit),
            None => None,
        }
    }

    fn view(&self) -> ClientView<'_> {
        ClientView {
            mode: self.mode,
            session: &self.session,
            tabs: &self.tabs,
            hover: self.hovering(),
        }
    }
}

#[derive(Debug, Default)]
enum KeybindState {
    #[default]
    AwaitingPermission,
    Granted(BTreeSet<ClientId>),
}

#[derive(Debug, Default)]
enum HighlightState {
    #[default]
    Unsynced,
    Synced(BTreeSet<TerminalPaneId>),
}

// --- [SERVICES] ------------------------------------------------------------------------

#[derive(Debug)]
pub struct Bar {
    data: Data,
    slots: BTreeMap<SlotId, Role>,
    clients: BTreeMap<ClientId, Client>,
    census: Census,
    asks: AskQueue,
    focus: BTreeMap<ClientId, TerminalPaneId>,
    highlights: HighlightState,
    keybinds: KeybindState,
    drawn: BTreeMap<(SlotId, ClientId), Line>,
}

impl Bar {
    #[must_use]
    pub const fn new(data: Data) -> Self {
        Self {
            data,
            slots: BTreeMap::new(),
            clients: BTreeMap::new(),
            census: Census::new_empty(),
            asks: AskQueue::new(),
            focus: BTreeMap::new(),
            highlights: HighlightState::Unsynced,
            keybinds: KeybindState::AwaitingPermission,
            drawn: BTreeMap::new(),
        }
    }

    #[must_use]
    pub const fn data(&self) -> &Data {
        &self.data
    }

    #[must_use]
    pub fn init_effects(&self) -> Vec<Effect> {
        vec![
            Effect::RequestPermissions(self.data.permissions.clone()),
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

    /// Registers a newly attached plugin slot and returns any resulting host effects.
    ///
    /// # Errors
    ///
    /// Returns [`SlotError`] when the slot configuration lacks a valid `"role"`.
    pub fn slot_added(&mut self, slot: &Slot) -> Result<Vec<Effect>, SlotError> {
        let role = Role::from_slot_config(&slot.configuration)?;
        self.slots.insert(slot.id, role);
        let effects = if slot.kind == SlotKind::Pane {
            vec![Effect::SetSelectable(false)]
        } else {
            Vec::new()
        };
        Ok(effects)
    }

    pub fn slot_removed(&mut self, slot_id: SlotId) {
        self.slots.remove(&slot_id);
        self.drawn.retain(|(slot, _), _| *slot != slot_id);
    }

    #[must_use]
    pub fn client_disconnected(&mut self, client_id: ClientId) -> Vec<Effect> {
        self.clients.remove(&client_id);
        if let KeybindState::Granted(bound) = &mut self.keybinds {
            bound.remove(&client_id);
        }
        self.drawn.retain(|(_, client), _| *client != client_id);
        if self.focus.remove(&client_id).is_some()
            && matches!(self.highlights, HighlightState::Synced(_))
        {
            self.reconcile_highlights().into_iter().collect()
        } else {
            Vec::new()
        }
    }

    #[must_use]
    pub fn update(&mut self, event: Event, context: EventContext, now: Instant) -> Outcome {
        let targets: Vec<ClientId> = context.client_id.map_or_else(
            || self.clients.keys().copied().collect(),
            |client_id| vec![client_id],
        );
        match event {
            Event::PermissionRequestResult(PermissionStatus::Granted) => {
                self.keybinds = KeybindState::Granted(BTreeSet::new());
                Outcome {
                    render: RenderResponse::Nothing,
                    effects: vec![Effect::RebindNextKeys],
                }
            }
            Event::Timer(_) => self.timer(now),
            Event::ModeUpdate(info) => {
                let mut render = RenderResponse::Nothing;
                let session = info.session_name.as_deref().unwrap_or("");
                for client_id in targets {
                    let client = self.clients.entry(client_id).or_default();
                    if client.mode != info.mode || client.session != session {
                        client.mode = info.mode;
                        if client.session != session {
                            client.session.clear();
                            client.session.push_str(session);
                        }
                        render = render.merge(RenderResponse::Client(client_id));
                    }
                }
                let mut effects = Vec::new();
                if let (KeybindState::Granted(bound), Some(client_id)) =
                    (&mut self.keybinds, context.client_id)
                    && bound.insert(client_id)
                {
                    effects.push(Effect::RebindNextKeys);
                }
                Outcome { render, effects }
            }
            Event::TabUpdate(tabs) if tabs.iter().any(|tab| tab.active) => {
                let mut render = RenderResponse::Nothing;
                for client_id in targets {
                    let client = self.clients.entry(client_id).or_default();
                    if client.tabs != tabs {
                        client.tabs.clone_from(&tabs);
                        render = render.merge(RenderResponse::Client(client_id));
                    }
                }
                let effects = if render == RenderResponse::Nothing {
                    Vec::new()
                } else {
                    vec![Effect::ListClients]
                };
                Outcome { render, effects }
            }
            Event::PaneUpdate(manifest) => self.panes(&manifest),
            Event::ListClients(clients) => {
                let focus: BTreeMap<ClientId, TerminalPaneId> = clients
                    .iter()
                    .filter_map(|client| match client.pane_id {
                        PaneId::Terminal(id) => Some((client.client_id, TerminalPaneId(id))),
                        PaneId::Plugin(_) => None,
                    })
                    .collect();
                let mut effects = Vec::new();
                if focus != self.focus {
                    self.focus = focus;
                    if matches!(self.highlights, HighlightState::Synced(_))
                        && let Some(effect) = self.reconcile_highlights()
                    {
                        effects.push(effect);
                    }
                }
                Outcome {
                    render: RenderResponse::Nothing,
                    effects,
                }
            }
            Event::Mouse(mouse) => self.mouse(&mouse, context, now),
            _ => Outcome::default(),
        }
    }

    #[must_use]
    pub fn pipe(&mut self, message: &PipeMessage, context: EventContext) -> Outcome {
        let only = (self.clients.len() == 1)
            .then(|| self.clients.keys().next().copied())
            .flatten();
        let effects = if message.name == self.data.next.pipe
            && let Some(client_id) = context.client_id.or(only)
        {
            self.click(client_id, Hit::Notice).into_iter().collect()
        } else {
            Vec::new()
        };
        Outcome {
            render: RenderResponse::Nothing,
            effects,
        }
    }

    #[must_use]
    pub fn render(&mut self, cols: usize, slot_id: SlotId, client_id: ClientId) -> &Line {
        let client = self.clients.entry(client_id).or_default();
        let view = client.view();
        let line = match self.slots.get(&slot_id) {
            Some(Role::Bottom) => render::bottom(&self.data, &self.census, &self.asks, view, cols),
            Some(Role::Top) | None => render::top(&self.data, &self.census, &self.asks, view, cols),
        };
        self.drawn
            .entry((slot_id, client_id))
            .insert_entry(line)
            .into_mut()
    }

    // --- [HELPERS]

    fn timer(&mut self, now: Instant) -> Outcome {
        let mut render = RenderResponse::Nothing;
        let mut pending: Option<Duration> = None;
        for (&client_id, client) in &mut self.clients {
            match client.hover {
                Some(hover) if hover.until <= now => {
                    client.hover = None;
                    render = render.merge(RenderResponse::Client(client_id));
                }
                Some(hover) => {
                    let left = hover.until.saturating_duration_since(now);
                    pending = Some(pending.map_or(left, |held| held.min(left)));
                }
                None => {}
            }
        }
        Outcome {
            render,
            effects: pending.into_iter().map(Effect::SetTimeout).collect(),
        }
    }

    fn panes(&mut self, manifest: &PaneManifest) -> Outcome {
        let next = Census::from(manifest);
        let diff = self.census.diff(&next);
        let synced = matches!(self.highlights, HighlightState::Synced(_));
        if diff == CensusDiff::Unchanged && synced {
            return Outcome::default();
        }
        self.census = next;
        let mut effects = Vec::new();
        if diff != CensusDiff::FocusOnly || !synced {
            self.asks.reconcile(self.census.rows());
            if let Some(effect) = self.reconcile_highlights() {
                effects.push(effect);
            }
        }
        effects.push(Effect::ListClients);
        let render = if diff == CensusDiff::FocusOnly && synced {
            RenderResponse::Nothing
        } else {
            RenderResponse::All
        };
        Outcome { render, effects }
    }

    fn reconcile_highlights(&mut self) -> Option<Effect> {
        let want: BTreeSet<TerminalPaneId> = self
            .asks
            .ids()
            .iter()
            .copied()
            .filter(|id| !self.focus.values().any(|focused| focused == id))
            .collect();
        let stale: Vec<PaneId> = match &self.highlights {
            HighlightState::Synced(lit) => (lit - &want).into_iter().map(PaneId::from).collect(),
            HighlightState::Unsynced => self
                .census
                .terminals()
                .iter()
                .filter(|id| !want.contains(id))
                .copied()
                .map(PaneId::from)
                .collect(),
        };
        let fresh: Vec<PaneId> = match &self.highlights {
            HighlightState::Synced(lit) => (&want - lit).into_iter().map(PaneId::from).collect(),
            HighlightState::Unsynced => want.iter().copied().map(PaneId::from).collect(),
        };
        self.highlights = HighlightState::Synced(want);
        (!fresh.is_empty() || !stale.is_empty()).then_some(Effect::HighlightPanes {
            highlight: fresh,
            unhighlight: stale,
        })
    }

    fn click(&mut self, client_id: ClientId, hit: Hit) -> Option<Effect> {
        let targets: Vec<TerminalPaneId> = match hit {
            Hit::Notice => self.asks.ids().to_vec(),
            Hit::Count(count) => self.census.of(count).map(|row| row.id).collect(),
            Hit::Tab(position) => {
                return u32::try_from(position + 1).ok().map(Effect::SwitchTab);
            }
            Hit::Session => {
                return Some(Effect::RunAction(Box::new(Action::ToggleSessionCard)));
            }
        };
        let here = self.focus.get(&client_id).copied();
        let away: Vec<TerminalPaneId> = targets
            .iter()
            .copied()
            .filter(|&id| Some(id) != here)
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
        let id = targets.get(*cursor % targets.len()).copied()?;
        *cursor = cursor.wrapping_add(1);
        Some(Effect::FocusTerminalPane(id))
    }

    fn mouse(&mut self, mouse: &Mouse, context: EventContext, now: Instant) -> Outcome {
        let (Some(slot), Some(client_id)) = (context.slot_id, context.client_id) else {
            return Outcome::default();
        };
        match mouse {
            Mouse::LeftClick(_, column) => {
                let hit = self
                    .drawn
                    .get(&(slot, client_id))
                    .and_then(|line| line.at(*column));
                Outcome {
                    render: RenderResponse::Nothing,
                    effects: hit
                        .and_then(|hit| self.click(client_id, hit))
                        .into_iter()
                        .collect(),
                }
            }
            Mouse::Hover(_, column) => {
                if self.slots.get(&slot) != Some(&Role::Top) {
                    return Outcome::default();
                }
                let hover = self
                    .drawn
                    .get(&(slot, client_id))
                    .and_then(|line| line.at(*column));
                let client = self.clients.entry(client_id).or_default();
                let changed = client.hovering() != hover;
                let resting = client.hover.is_none();
                client.hover = hover.map(|hit| Hover {
                    hit,
                    until: now + HOVER_TIMEOUT,
                });
                Outcome {
                    render: if changed {
                        RenderResponse::Client(client_id)
                    } else {
                        RenderResponse::Nothing
                    },
                    effects: if resting && hover.is_some() {
                        vec![Effect::SetTimeout(HOVER_TIMEOUT)]
                    } else {
                        Vec::new()
                    },
                }
            }
            _ => Outcome::default(),
        }
    }
}
