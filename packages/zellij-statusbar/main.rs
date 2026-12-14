use std::{
    collections::{BTreeMap, BTreeSet},
    mem,
    time::{Duration, Instant},
};

use zellij_tile::prelude::{
    ClientId, Event, EventContext, EventType, InputMode, Mouse, PaneId, PaneManifest,
    PermissionStatus, PipeMessage, RenderResponse, Slot, SlotId, SlotKind, TabInfo,
    ZellijSharedPlugin, actions::Action, focus_pane_with_id, get_plugin_ids,
    highlight_and_unhighlight_panes, list_clients, rebind_keys, register_shared_plugin,
    request_permission, run_action, set_selectable, set_timeout, subscribe,
};

use crate::{
    attention::Attention,
    bars::{Bar, ClientView},
    config::Config,
    line::{Hit, Line},
};

// --- [CONSTANTS] -----------------------------------------------------------------------

const HOVER_TIMEOUT: Duration = Duration::from_secs(10);

// --- [ERRORS] --------------------------------------------------------------------------

#[derive(Debug, thiserror::Error)]
enum Error {
    #[error("`settings` plugin configuration does not decode: {0}")]
    Settings(#[from] serde_json::Error),
    #[error("slot `role` is neither top nor bottom: {0}")]
    Role(#[from] strum::ParseError),
}

// --- [MODELS] --------------------------------------------------------------------------

enum Effect {
    Unselectable,
    RebindNextKeys,
    ListClients,
    HighlightPanes {
        highlight: Vec<PaneId>,
        unhighlight: Vec<PaneId>,
    },
    Act(Box<Action>),
    FocusPane(PaneId),
    SetTimeout(Duration),
}

#[derive(Default)]
struct Outcome {
    render: RenderResponse,
    effects: Vec<Effect>,
}

impl Outcome {
    fn new(
        renders: impl IntoIterator<Item = RenderResponse>,
        effects: impl IntoIterator<Item = Effect>,
    ) -> Self {
        Self {
            render: merged(renders),
            effects: effects.into_iter().collect(),
        }
    }
}

#[derive(Clone, Copy)]
struct Hover {
    hit: Hit,
    until: Instant,
}

#[derive(Clone, Default, PartialEq)]
struct Mode {
    input: InputMode,
    session: String,
}

#[derive(Default)]
struct Client {
    mode: Mode,
    tabs: Vec<TabInfo>,
    hover: Option<Hover>,
}

#[derive(Default)]
enum RebindState {
    #[default]
    Pending,
    Granted {
        initial_pending: bool,
        clients: BTreeSet<ClientId>,
    },
}

#[derive(Default)]
struct StatusBar {
    slots: BTreeMap<SlotId, Bar>,
    clients: BTreeMap<ClientId, Client>,
    attention: Attention,
    focus: BTreeMap<ClientId, PaneId>,
    hover_timer_pending: bool,
    list_clients_pending: bool,
    highlighted: Option<BTreeSet<PaneId>>,
    rebound: RebindState,
    drawn: BTreeMap<(SlotId, ClientId), Line>,
}

impl StatusBar {
    // --- [LIFECYCLE]

    fn slot_added(&mut self, slot: &Slot) -> Result<Outcome, Error> {
        let bar = slot
            .configuration
            .get("role")
            .map_or("", String::as_str)
            .parse::<Bar>()?;
        self.slots.insert(slot.id, bar);
        Ok(Outcome::new(
            None,
            (slot.kind == SlotKind::Pane).then_some(Effect::Unselectable),
        ))
    }

    fn slot_removed(&mut self, slot_id: SlotId) -> Outcome {
        self.slots.remove(&slot_id);
        self.drawn.retain(|&(slot, _), _| slot != slot_id);
        Outcome::default()
    }

    fn client_disconnected(&mut self, client_id: ClientId) -> Outcome {
        self.clients.remove(&client_id);
        if let RebindState::Granted { clients, .. } = &mut self.rebound {
            clients.remove(&client_id);
        }
        self.drawn.retain(|&(_, client), _| client != client_id);
        let moved = self.focus.remove(&client_id).is_some();
        Outcome::new(
            None,
            (moved && self.highlighted.is_some())
                .then(|| self.highlight())
                .flatten(),
        )
    }

    // --- [EVENTS]

    fn update(&mut self, event: Event, context: EventContext, now: Instant) -> Outcome {
        match event {
            Event::PermissionRequestResult(PermissionStatus::Granted) => {
                self.rebound = RebindState::Granted {
                    initial_pending: self.clients.is_empty(),
                    clients: self.clients.keys().copied().collect(),
                };
                Outcome::new(None, [Effect::RebindNextKeys])
            }
            Event::Timer(_) => self.expire(now),
            Event::ModeUpdate(info) => {
                let mode = Mode {
                    input: info.mode,
                    session: info.session_name.unwrap_or_default(),
                };
                let render = self.refresh(context, |client| &mut client.mode, &mode);
                let rebind = match (&mut self.rebound, context.client_id) {
                    (
                        RebindState::Granted {
                            initial_pending,
                            clients,
                        },
                        Some(client_id),
                    ) => clients.insert(client_id) && !mem::replace(initial_pending, false),
                    _ => false,
                };
                Outcome::new([render], rebind.then_some(Effect::RebindNextKeys))
            }
            Event::TabUpdate(tabs) if tabs.iter().any(|tab| tab.active) => {
                let render = self.refresh(context, |client| &mut client.tabs, &tabs);
                let list = if render == RenderResponse::Nothing {
                    None
                } else {
                    self.request_clients()
                };
                Outcome::new([render], list)
            }
            Event::PaneUpdate(manifest) => self.track_panes(&manifest),
            Event::ListClients(clients) => {
                self.list_clients_pending = false;
                let focus: BTreeMap<_, _> = clients
                    .iter()
                    .map(|client| (client.client_id, client.pane_id))
                    .collect();
                let moved = focus != self.focus;
                self.focus = focus;
                let highlight = (moved && self.highlighted.is_some()).then(|| self.highlight());
                Outcome::new(None, highlight.flatten())
            }
            Event::Mouse(mouse) => self.track_mouse(mouse, context, now),
            _ => Outcome::default(),
        }
    }

    fn pipe(&self, config: &Config, message: &PipeMessage, context: EventContext) -> Outcome {
        // CLI pipes name no client, so a sole attached client is their only reader
        let sole = (self.clients.len() == 1)
            .then(|| self.clients.first_key_value().map(|(&id, _)| id))
            .flatten();
        let client = context
            .client_id
            .or(sole)
            .filter(|_| message.name == config.next.pipe);
        Outcome::new(
            None,
            client.and_then(|client_id| self.click(client_id, Hit::Notice)),
        )
    }

    fn render(
        &mut self,
        config: &Config,
        cols: usize,
        slot_id: SlotId,
        client_id: ClientId,
    ) -> Option<&Line> {
        let bar = self.slots.get(&slot_id).copied()?;
        let client = self.clients.entry(client_id).or_default();
        let view = ClientView {
            mode: client.mode.input,
            session: &client.mode.session,
            tabs: &client.tabs,
            hover: client.hover.map(|hover| hover.hit),
        };
        let line = bar.draw(config, &self.attention, view, cols);
        Some(
            self.drawn
                .entry((slot_id, client_id))
                .insert_entry(line)
                .into_mut(),
        )
    }

    // --- [STATE]

    const fn request_clients(&mut self) -> Option<Effect> {
        if self.list_clients_pending {
            None
        } else {
            self.list_clients_pending = true;
            Some(Effect::ListClients)
        }
    }

    /// Stores `next` in each targeted client's `field`, rendering the clients it changed.
    fn refresh<T: PartialEq + Clone>(
        &mut self,
        context: EventContext,
        field: impl Fn(&mut Client) -> &mut T,
        next: &T,
    ) -> RenderResponse {
        let store = |client_id: ClientId, client: &mut Client| {
            let held = field(client);
            (held != next).then(|| {
                held.clone_from(next);
                RenderResponse::Client(client_id)
            })
        };
        match context.client_id {
            Some(client_id) => merged(store(client_id, self.clients.entry(client_id).or_default())),
            None => merged(
                self.clients
                    .iter_mut()
                    .filter_map(|(&client_id, client)| store(client_id, client)),
            ),
        }
    }

    fn expire(&mut self, now: Instant) -> Outcome {
        let render = merged(self.clients.iter_mut().filter_map(|(&client_id, client)| {
            client
                .hover
                .take_if(|hover| hover.until <= now)
                .map(|_| RenderResponse::Client(client_id))
        }));
        let pending = self
            .clients
            .values()
            .filter_map(|client| client.hover)
            .map(|hover| hover.until.saturating_duration_since(now))
            .min();
        self.hover_timer_pending = pending.is_some();
        Outcome::new([render], pending.map(Effect::SetTimeout))
    }

    fn track_panes(&mut self, manifest: &PaneManifest) -> Outcome {
        let next = self.attention.update(manifest);
        let first = self.highlighted.is_none();
        let terminals_changed = next.terminals != self.attention.terminals;
        let shown = first || terminals_changed || next.items != self.attention.items;
        let refresh_clients = first || terminals_changed || next.focused != self.attention.focused;
        self.attention = next;
        let highlight = shown.then(|| self.highlight()).flatten();
        let list = if refresh_clients {
            self.request_clients()
        } else {
            None
        };
        Outcome::new(
            [RenderResponse::from_bool(shown)],
            highlight.into_iter().chain(list),
        )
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
            None => (want.clone(), &self.attention.terminals - &want),
        };
        self.highlighted = Some(want);
        (!highlight.is_empty() || !unhighlight.is_empty()).then(|| Effect::HighlightPanes {
            highlight: highlight.into_iter().collect(),
            unhighlight: unhighlight.into_iter().collect(),
        })
    }

    // --- [POINTER]

    fn track_mouse(&mut self, mouse: Mouse, context: EventContext, now: Instant) -> Outcome {
        context.slot_id.zip(context.client_id).map_or_else(
            Outcome::default,
            |drawn @ (slot_id, client_id)| {
                let hit = |column| self.drawn.get(&drawn).and_then(|line| line.at(column));
                match (mouse, self.slots.get(&slot_id)) {
                    (Mouse::LeftClick(_, column), _) => {
                        Outcome::new(None, hit(column).and_then(|hit| self.click(client_id, hit)))
                    }
                    (Mouse::Hover(_, column), Some(Bar::Top)) => {
                        let hit = hit(column);
                        let client = self.clients.entry(client_id).or_default();
                        let changed = client.hover.map(|hover| hover.hit) != hit;
                        client.hover = hit.map(|hit| Hover {
                            hit,
                            until: now + HOVER_TIMEOUT,
                        });
                        let schedule = hit.is_some() && !self.hover_timer_pending;
                        self.hover_timer_pending |= schedule;
                        Outcome::new(
                            changed.then_some(RenderResponse::Client(client_id)),
                            schedule.then_some(Effect::SetTimeout(HOVER_TIMEOUT)),
                        )
                    }
                    _ => Outcome::default(),
                }
            },
        )
    }

    fn click(&self, client_id: ClientId, hit: Hit) -> Option<Effect> {
        match hit {
            Hit::Notice => {
                self.cycle_panes(client_id, self.attention.asks().map(|(item, _)| item.id))
            }
            Hit::Count(count) => self.cycle_panes(
                client_id,
                self.attention.counted(count).map(|(item, _)| item.id),
            ),
            Hit::Tab(id) => u64::try_from(id)
                .ok()
                .map(|id| Effect::Act(Box::new(Action::GoToTabById { id }))),
            Hit::Session => Some(Effect::Act(Box::new(Action::ToggleSessionCard))),
        }
    }

    /// Focuses the target after the client's focused one, wrapping to the first.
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

// --- [OPERATIONS] ----------------------------------------------------------------------

fn merged(renders: impl IntoIterator<Item = RenderResponse>) -> RenderResponse {
    renders
        .into_iter()
        .fold(RenderResponse::Nothing, RenderResponse::merge)
}

fn report(error: &Error) {
    eprintln!("statusbar: {error}");
}

fn execute(config: &Config, effects: impl IntoIterator<Item = Effect>) {
    effects.into_iter().for_each(|effect| match effect {
        Effect::Unselectable => set_selectable(false),
        Effect::RebindNextKeys => rebind_keys(
            Vec::new(),
            config.next.rebinds(get_plugin_ids().plugin_id),
            false,
        ),
        Effect::ListClients => list_clients(),
        Effect::HighlightPanes {
            highlight,
            unhighlight,
        } => highlight_and_unhighlight_panes(highlight, unhighlight),
        Effect::Act(action) => run_action(*action, BTreeMap::new()),
        Effect::FocusPane(id) => focus_pane_with_id(id, false, false),
        Effect::SetTimeout(wait) => set_timeout(wait.as_secs_f64()),
    });
}

// --- [COMPOSITION] ---------------------------------------------------------------------

mod attention;
mod bars;
mod config;
mod line;

#[derive(Default)]
struct Plugin(Option<(Config, StatusBar)>);

register_shared_plugin!(Plugin);

impl Plugin {
    fn run(&mut self, step: impl FnOnce(&Config, &mut StatusBar) -> Outcome) -> RenderResponse {
        self.0
            .as_mut()
            .map_or(RenderResponse::Nothing, |(config, bar)| {
                let Outcome { render, effects } = step(config, bar);
                execute(config, effects);
                render
            })
    }
}

impl ZellijSharedPlugin for Plugin {
    fn load(&mut self, configuration: BTreeMap<String, String>) {
        match serde_json::from_str::<Config>(
            configuration.get("settings").map_or("", String::as_str),
        )
        .map_err(Error::from)
        {
            Ok(config) => {
                request_permission(&config.permissions);
                subscribe(&[
                    EventType::ModeUpdate,
                    // InitialKeybinds subscription keeps the full keymap out of every ModeUpdate payload
                    EventType::InitialKeybinds,
                    EventType::TabUpdate,
                    EventType::PaneUpdate,
                    EventType::ListClients,
                    EventType::Mouse,
                    EventType::Timer,
                ]);
                self.0 = Some((config, StatusBar::default()));
            }
            Err(error) => report(&error),
        }
    }

    fn slot_added(&mut self, slot: Slot) {
        _ = self.run(|_, bar| {
            bar.slot_added(&slot).unwrap_or_else(|error| {
                report(&error);
                Outcome::default()
            })
        });
    }

    fn slot_removed(&mut self, slot_id: SlotId) {
        _ = self.run(|_, bar| bar.slot_removed(slot_id));
    }

    fn client_disconnected(&mut self, client_id: ClientId) {
        _ = self.run(|_, bar| bar.client_disconnected(client_id));
    }

    fn update(&mut self, event: Event, context: EventContext) -> RenderResponse {
        self.run(|_, bar| bar.update(event, context, Instant::now()))
    }

    fn pipe(&mut self, message: PipeMessage, context: EventContext) -> RenderResponse {
        self.run(|config, bar| bar.pipe(config, &message, context))
    }

    fn render(&mut self, _rows: usize, cols: usize, slot_id: SlotId, client_id: ClientId) {
        if let Some((config, bar)) = &mut self.0
            && let Some(line) = bar.render(config, cols, slot_id, client_id)
        {
            print!("{}", line.ansi());
        }
    }
}
