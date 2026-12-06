use std::{
    collections::{BTreeMap, BTreeSet, HashMap},
    time::{Duration, Instant},
};

use anstyle::{Effects, Style};
use serde::{
    Deserialize, Deserializer,
    de::{self, IntoDeserializer},
};
use strum::IntoEnumIterator;
use unicode_width::{UnicodeWidthChar, UnicodeWidthStr};
use zellij_tile::prelude::{actions::Action, *};

use crate::view::{Count, Hit, Line, bold, compose, ink, on, underline_if, with};

// --- [TYPES] ---------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "lowercase")]
enum Role {
    Top,
    Bottom,
}

// --- [CONSTANTS] -----------------------------------------------------------------------

const DATA: &str = include_str!(env!("STATUSBAR_DATA"));
const HOVER: Duration = Duration::from_secs(10);
const LABEL_COLS: usize = 24;
const SESSION_COLS: usize = 12;
const NOTICE_LEAD: usize = 6;
const COUNTS: [Count; 4] = [Count::Failed, Count::Working, Count::Idle, Count::Command];

// --- [MODELS] --------------------------------------------------------------------------

// --- [DATA]

#[derive(Debug, Clone, Copy, Deserialize)]
#[serde(deny_unknown_fields)]
struct Palette {
    surface: u32,
    fg: u32,
    muted: u32,
    subtle: u32,
    selected: u32,
    inverse: u32,
    focus: u32,
    session: u32,
    run: u32,
    idle: u32,
    need: u32,
    fail: u32,
}

impl Palette {
    const fn face(self, count: Count) -> Face {
        match count {
            Count::Failed => Face {
                glyph: "x",
                word: "failed",
                tone: self.fail,
            },
            Count::Working => Face {
                glyph: "●",
                word: "working",
                tone: self.run,
            },
            Count::Idle => Face {
                glyph: "○",
                word: "idle",
                tone: self.idle,
            },
            Count::Command => Face {
                glyph: "›",
                word: "command",
                tone: self.subtle,
            },
        }
    }
}

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
struct Layer {
    mark: String,
    color: u32,
    name: String,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
struct Hint {
    key: String,
    word: String,
    keep: bool,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
struct Group {
    layer: Option<Layer>,
    joined: bool,
    hints: Vec<Hint>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
struct Ribbon {
    chip: String,
    fill: u32,
    label: u32,
    note: Option<String>,
    groups: Vec<Group>,
    done: bool,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
struct Next {
    #[serde(deserialize_with = "key")]
    key: KeyWithModifier,
    pipe: String,
    #[serde(deserialize_with = "key")]
    chord: KeyWithModifier,
    modes: Vec<InputMode>,
    layer: Layer,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct Asks {
    kinds: HashMap<BlockedKind, String>,
    sources: HashMap<AttentionSource, String>,
    other: String,
}

impl Asks {
    fn word(&self, ask: Ask) -> &str {
        ask.kind
            .and_then(|kind| self.kinds.get(&kind))
            .or_else(|| ask.source.and_then(|source| self.sources.get(&source)))
            .map_or(self.other.as_str(), String::as_str)
    }
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct Data {
    palette: Palette,
    legend: Vec<Layer>,
    next: Next,
    ribbons: BTreeMap<InputMode, Ribbon>,
    asks: Asks,
    permissions: Vec<PermissionType>,
}

impl Data {
    fn decode(text: &str) -> Result<Self, DataError> {
        let data: Self = serde_json::from_str(text)?;
        let missing = InputMode::iter().find(|mode| !data.ribbons.contains_key(mode));
        missing.map_or(Ok(data), |mode| Err(DataError::Ribbon(mode)))
    }
}

// --- [STATE]

#[derive(Debug, Clone, Copy)]
struct Face {
    glyph: &'static str,
    word: &'static str,
    tone: u32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct Ask {
    kind: Option<BlockedKind>,
    source: Option<AttentionSource>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Class {
    Tally(Count),
    Ask(Ask),
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct Row {
    id: u32,
    tab: usize,
    label: String,
    class: Class,
}

#[derive(Debug, Default, PartialEq, Eq)]
struct Census {
    rows: Vec<Row>,
    terminals: Vec<u32>,
    focused: Vec<u32>,
}

impl From<&PaneManifest> for Census {
    fn from(manifest: &PaneManifest) -> Self {
        let terminals = manifest.panes.iter().flat_map(|(tab, panes)| {
            panes
                .iter()
                .filter(|pane| !pane.is_plugin)
                .map(move |pane| (*tab, pane))
        });
        let mut rows: Vec<Row> = terminals
            .clone()
            .filter_map(|(tab, pane)| {
                classify(pane).map(|class| Row {
                    id: pane.id,
                    tab,
                    label: label(pane),
                    class,
                })
            })
            .collect();
        rows.sort_by_key(|row| (row.tab, row.id));
        Self {
            rows,
            focused: terminals
                .clone()
                .filter(|(_, pane)| pane.is_focused)
                .map(|(_, pane)| pane.id)
                .collect(),
            terminals: terminals.map(|(_, pane)| pane.id).collect(),
        }
    }
}

impl Census {
    fn of(&self, count: Count) -> impl Iterator<Item = &Row> {
        self.rows
            .iter()
            .filter(move |row| row.class == Class::Tally(count))
    }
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
    fn hovering(&self) -> Option<Hit> {
        self.hover.map(|hover| hover.hit)
    }
}

// --- [ERRORS] --------------------------------------------------------------------------

#[derive(Debug, thiserror::Error)]
enum DataError {
    #[error(transparent)]
    Decode(#[from] serde_json::Error),
    #[error("statusbar data holds no ribbon for {0:?}")]
    Ribbon(InputMode),
}

// --- [SERVICES] ------------------------------------------------------------------------

struct Bar {
    data: Data,
    slots: BTreeMap<SlotId, Role>,
    clients: BTreeMap<ClientId, Client>,
    census: Census,
    asks: Vec<u32>,
    focus: BTreeMap<ClientId, u32>,
    lit: Option<BTreeSet<u32>>,
    bound: Option<BTreeSet<ClientId>>,
    drawn: BTreeMap<(SlotId, ClientId), Line>,
}

impl Bar {
    // --- [STATE]

    fn new(data: Data) -> Self {
        Self {
            data,
            slots: BTreeMap::new(),
            clients: BTreeMap::new(),
            census: Census::default(),
            asks: Vec::new(),
            focus: BTreeMap::new(),
            lit: None,
            bound: None,
            drawn: BTreeMap::new(),
        }
    }

    fn ask(&self, id: u32) -> Option<(&Row, &str)> {
        self.census
            .rows
            .iter()
            .find(|row| row.id == id)
            .and_then(|row| match row.class {
                Class::Ask(ask) => Some((row, self.data.asks.word(ask))),
                Class::Tally(_) => None,
            })
    }

    fn timer(&mut self) -> RenderResponse {
        let now = Instant::now();
        let (expired, pending) = self.clients.values_mut().fold(
            (false, None::<Duration>),
            |(expired, pending), client| match client.hover {
                Some(hover) if hover.until <= now => {
                    client.hover = None;
                    (true, pending)
                }
                Some(hover) => (
                    expired,
                    Some(pending.map_or(hover.until - now, |held| held.min(hover.until - now))),
                ),
                None => (expired, pending),
            },
        );
        if let Some(wait) = pending {
            set_timeout(wait.as_secs_f64());
        }
        if expired {
            RenderResponse::All
        } else {
            RenderResponse::Nothing
        }
    }

    fn panes(&mut self, manifest: &PaneManifest) -> bool {
        let census = Census::from(manifest);
        if census == self.census && self.lit.is_some() {
            return false;
        }
        self.census = census;
        let asking: Vec<u32> = self
            .census
            .rows
            .iter()
            .filter(|row| matches!(row.class, Class::Ask(_)))
            .map(|row| row.id)
            .collect();
        self.asks.retain(|id| asking.contains(id));
        asking.into_iter().for_each(|id| {
            if !self.asks.contains(&id) {
                self.asks.push(id);
            }
        });
        self.light();
        true
    }

    fn light(&mut self) {
        let want: BTreeSet<u32> = self
            .asks
            .iter()
            .copied()
            .filter(|id| !self.focus.values().any(|focused| focused == id))
            .collect();
        let stale: Vec<u32> = match &self.lit {
            Some(lit) => (lit - &want).into_iter().collect(),
            None => self
                .census
                .terminals
                .iter()
                .filter(|id| !want.contains(id))
                .copied()
                .collect(),
        };
        let fresh: Vec<u32> = self.lit.as_ref().map_or_else(
            || want.iter().copied().collect(),
            |lit| (&want - lit).into_iter().collect(),
        );
        if !fresh.is_empty() || !stale.is_empty() {
            highlight_and_unhighlight_panes(
                fresh.into_iter().map(PaneId::Terminal).collect(),
                stale.into_iter().map(PaneId::Terminal).collect(),
            );
        }
        self.lit = Some(want);
    }

    fn bind(&self) {
        let next = &self.data.next;
        let pipe = Action::KeybindPipe {
            name: Some(next.pipe.clone()),
            payload: None,
            args: None,
            plugin: None,
            plugin_id: Some(get_plugin_ids().plugin_id),
            configuration: None,
            launch_new: false,
            skip_cache: false,
            floating: None,
            in_place: None,
            cwd: None,
            pane_title: None,
        };
        let rebinds = next
            .modes
            .iter()
            .map(|mode| (*mode, next.chord.clone(), vec![pipe.clone()]))
            .chain([(
                InputMode::Session,
                next.key.clone(),
                vec![
                    pipe.clone(),
                    Action::SwitchToMode {
                        input_mode: InputMode::Normal,
                    },
                ],
            )])
            .collect();
        rebind_keys(Vec::new(), rebinds, false);
    }

    // --- [RENDER]

    fn readout(&self, client: &Client, hit: Hit) -> Line {
        let p = self.data.palette;
        let mut line = Line::default();
        let at = |line: &mut Line, tab: usize| {
            line.push(bold(ink(p.fg)), format_args!(" tab {}", tab + 1));
        };
        match hit {
            Hit::Notice => self
                .asks
                .iter()
                .filter_map(|id| self.ask(*id))
                .enumerate()
                .for_each(|(index, (row, kind))| {
                    line.gap(if index == 0 { 0 } else { 3 })
                        .push(bold(ink(p.need)), kind)
                        .push(ink(p.subtle), " ·");
                    at(&mut line, row.tab);
                }),
            Hit::Count(count) => {
                let face = p.face(count);
                line.push(bold(ink(face.tone)), face.word);
                let rows: Vec<&Row> = self.census.of(count).collect();
                if rows.is_empty() {
                    line.push(ink(p.subtle), " · none");
                }
                rows.iter().for_each(|row| {
                    line.push(ink(p.subtle), " ·");
                    if matches!(count, Count::Failed | Count::Command) {
                        line.push(ink(p.subtle), format_args!(" {}", row.label));
                    }
                    at(&mut line, row.tab);
                });
            }
            Hit::Tab(position) => {
                line.push(bold(ink(p.fg)), format_args!("tab {}", position + 1));
                if let Some(tab) = client.tabs.get(position).filter(|tab| {
                    !tab.name.is_empty() && tab.name != format!("Tab #{}", tab.tab_id + 1)
                }) {
                    line.push(
                        ink(p.subtle),
                        format_args!(" · {}", shorten(&tab.name, LABEL_COLS)),
                    );
                }
                self.census
                    .rows
                    .iter()
                    .filter(|row| row.tab == position)
                    .for_each(|row| match row.class {
                        Class::Ask(ask) => {
                            line.push(ink(p.subtle), " · ")
                                .push(bold(ink(p.need)), self.data.asks.word(ask));
                        }
                        Class::Tally(Count::Failed) => {
                            line.push(ink(p.subtle), " · ")
                                .push(bold(ink(p.fail)), "failed");
                        }
                        Class::Tally(_) => {}
                    });
            }
            Hit::Session => {
                line.push(bold(ink(p.fg)), format_args!("session {}", client.session))
                    .push(
                        ink(p.subtle),
                        format_args!(
                            " · {} tabs · {} panes",
                            client.tabs.len(),
                            self.census.terminals.len()
                        ),
                    );
            }
        }
        line
    }

    fn top(&self, client: &Client, cols: usize) -> Line {
        let p = self.data.palette;
        let hovered = |hit: Hit| client.hovering() == Some(hit);
        let fill = on(ink(p.inverse), p.focus);
        let tabs = |fold: bool| {
            let mut line = Line::default();
            line.push(ink(p.focus), '▐').push(bold(fill), " TAB");
            let mut folded = false;
            client.tabs.iter().for_each(|tab| {
                let mark = match (tab.attention.counts.needs_you, tab.attention.counts.failed) {
                    (1.., _) => Some(('!', Effects::BLINK)),
                    (0, 1..) => Some(('x', Effects::new())),
                    (0, 0) => None,
                };
                if fold && !tab.active && mark.is_none() {
                    if !folded {
                        line.push(on(ink(p.selected), p.focus), " …");
                    }
                    folded = true;
                    return;
                }
                line.push(fill, ' ');
                line.hit(Hit::Tab(tab.position), |line| {
                    let look = |style: Style| underline_if(style, hovered(Hit::Tab(tab.position)));
                    let number = tab.position + 1;
                    match (tab.active, mark) {
                        (true, _) if client.mode == InputMode::RenameTab => {
                            let name = if tab.name.is_empty() {
                                "_"
                            } else {
                                tab.name.as_str()
                            };
                            line.push(look(bold(fill)), format_args!("[{number} "))
                                .push(look(fill), name)
                                .push(look(bold(fill)), ']');
                        }
                        (true, _) => {
                            line.push(look(bold(fill)), format_args!("[{number}]"));
                        }
                        (false, Some((mark, effect))) => {
                            line.push(look(bold(fill)), format_args!(" {number}"))
                                .push(with(look(bold(fill)), effect), mark);
                        }
                        (false, None) => {
                            line.push(
                                look(on(ink(p.selected), p.focus)),
                                format_args!(" {number} "),
                            );
                        }
                    }
                });
            });
            line.push(fill, ' ').push(ink(p.focus), '▌');
            line
        };
        let notice = |word: bool| {
            let mut line = Line::default();
            if let Some((_, kind)) = self.asks.first().and_then(|id| self.ask(*id)) {
                line.hit(Hit::Notice, |line| {
                    let style = underline_if(bold(ink(p.need)), hovered(Hit::Notice));
                    line.push(with(style, Effects::BLINK), '!');
                    if word {
                        line.push(style, format_args!(" {kind}"));
                    }
                });
            }
            line
        };
        let counts = |short: bool| {
            let mut line = Line::default();
            COUNTS.into_iter().for_each(|count| {
                let face = p.face(count);
                let n = self.census.of(count).count();
                if n == 0 {
                    return;
                }
                line.hit(Hit::Count(count), |line| {
                    let style = underline_if(ink(face.tone), hovered(Hit::Count(count)));
                    let style = if matches!(count, Count::Failed | Count::Command) {
                        bold(style)
                    } else {
                        style
                    };
                    line.push(style, face.glyph)
                        .push(ink(face.tone), format_args!(" {n}"));
                });
                line.gap(2);
            });
            if line.width() > 0 {
                line.gap(2);
            }
            let shortened;
            let name = if client.mode == InputMode::RenameSession {
                if client.session.is_empty() {
                    "_"
                } else {
                    client.session.as_str()
                }
            } else {
                shortened = shorten(
                    &client.session.to_uppercase(),
                    if short { 3 } else { SESSION_COLS },
                );
                shortened.as_str()
            };
            line.push(ink(p.session), '▐').hit(Hit::Session, |line| {
                line.push(
                    underline_if(bold(on(ink(p.inverse), p.session)), hovered(Hit::Session)),
                    format_args!(" {name} "),
                );
            });
            line.push(ink(p.session), '▌');
            line
        };
        let anchor = (cols / 2).saturating_sub(NOTICE_LEAD);
        (0..=3)
            .find_map(|level| {
                compose(
                    &tabs(level >= 3),
                    &notice(level < 1),
                    &counts(level >= 2),
                    cols,
                    anchor,
                )
            })
            .unwrap_or_else(|| {
                let mut line = tabs(true);
                line.gap(1)
                    .append(&notice(false))
                    .gap(1)
                    .append(&counts(true));
                line
            })
            .clip(cols)
    }

    fn bottom(&self, client: &Client, cols: usize) -> Line {
        let p = self.data.palette;
        let next = &self.data.next;
        let current = &self.data.ribbons[&client.mode];
        let normal = client.mode == InputMode::Normal;
        let inner = cols.saturating_sub(2);
        let left = |labels: bool| {
            let mut line = Line::default();
            line.push(
                bold(on(ink(current.label), current.fill)),
                format_args!(" {} ", current.chip),
            )
            .push(ink(current.fill), '▌')
            .gap(2);
            if let Some(note) = &current.note {
                line.push(ink(p.muted), note).gap(4);
            }
            current
                .groups
                .iter()
                .enumerate()
                .for_each(|(index, group)| {
                    line.gap(if index == 0 { 0 } else { 4 });
                    if let Some(layer) = &group.layer {
                        line.push(bold(ink(layer.color)), &layer.mark)
                            .gap(if group.joined { 0 } else { 2 });
                    }
                    group.hints.iter().enumerate().for_each(|(at, hint)| {
                        line.gap(if at == 0 { 0 } else { 2 })
                            .push(bold(ink(p.fg)), &hint.key);
                        if labels || hint.keep {
                            line.push(ink(p.muted), format_args!(" {}", hint.word));
                        }
                    });
                });
            line
        };
        let right = |left_width: usize, legend: bool, word: bool| {
            let mut line = Line::default();
            if current.done {
                line.push(bold(ink(p.fg)), '⏎').push(ink(p.muted), " done");
            }
            if normal && !self.asks.is_empty() {
                line.push(bold(ink(next.layer.color)), &next.layer.mark)
                    .push(bold(ink(p.need)), format_args!(" {}", next.key));
                if word {
                    line.push(ink(p.muted), " next");
                }
                line.gap(4);
            }
            match client.hovering().filter(|_| normal && legend) {
                Some(hit) => {
                    let room = inner.saturating_sub(left_width + line.width() + 2);
                    line.append(&self.readout(client, hit).clip(room));
                }
                None if legend && (normal || client.mode == InputMode::Locked) => {
                    self.data
                        .legend
                        .iter()
                        .enumerate()
                        .for_each(|(index, layer)| {
                            line.push(ink(p.muted), if index == 0 { "" } else { " · " })
                                .push(bold(ink(layer.color)), &layer.mark)
                                .push(ink(p.muted), format_args!(" {}", layer.name));
                        });
                }
                None => {}
            }
            line.gap(1);
            line
        };
        let band = (0..=3)
            .find_map(|level| {
                let left = left(level < 2);
                compose(
                    &left,
                    &Line::default(),
                    &right(left.width(), level < 1, level < 3),
                    inner,
                    0,
                )
            })
            .or_else(|| compose(&left(false), &Line::default(), &Line::default(), inner, 0))
            .unwrap_or_else(|| left(false))
            .clip(inner)
            .ground(p.surface);
        let mut line = Line::default();
        line.push(ink(current.fill), '▐')
            .append(&band)
            .push(ink(p.surface), '▌');
        line
    }

    // --- [INPUT]

    fn click(&mut self, client_id: ClientId, hit: Hit) {
        let targets: Vec<u32> = match hit {
            Hit::Notice => self.asks.clone(),
            Hit::Count(count) => self.census.of(count).map(|row| row.id).collect(),
            Hit::Tab(position) => {
                if let Ok(index) = u32::try_from(position + 1) {
                    switch_tab_to(index);
                }
                Vec::new()
            }
            Hit::Session => {
                run_action(Action::ToggleSessionCard, BTreeMap::new());
                Vec::new()
            }
        };
        let here = self.focus.get(&client_id);
        let away: Vec<u32> = targets
            .iter()
            .copied()
            .filter(|id| Some(id) != here)
            .collect();
        let targets = if away.is_empty() { targets } else { away };
        if targets.is_empty() {
            return;
        }
        let cursor = self
            .clients
            .entry(client_id)
            .or_default()
            .cursors
            .entry(hit)
            .or_default();
        let id = targets[*cursor % targets.len()];
        *cursor = cursor.wrapping_add(1);
        focus_terminal_pane(id, false, false);
    }

    fn mouse(&mut self, mouse: &Mouse, context: EventContext) -> bool {
        let (Some(slot), Some(client_id)) = (context.slot_id, context.client_id) else {
            return false;
        };
        let at = |column: usize| {
            self.drawn
                .get(&(slot, client_id))
                .and_then(|line| line.at(column))
        };
        match mouse {
            Mouse::LeftClick(_, column) => {
                if let Some(hit) = at(*column) {
                    self.click(client_id, hit);
                }
                false
            }
            Mouse::Hover(_, column) => {
                let hover = at(*column).filter(|_| self.slots.get(&slot) == Some(&Role::Top));
                let client = self.clients.entry(client_id).or_default();
                let (changed, resting) = (client.hovering() != hover, client.hover.is_none());
                client.hover = hover.map(|hit| Hover {
                    hit,
                    until: Instant::now() + HOVER,
                });
                if resting && hover.is_some() {
                    set_timeout(HOVER.as_secs_f64());
                }
                changed
            }
            _ => false,
        }
    }

    // --- [EVENTS]

    fn slot_added(&mut self, slot: Slot) {
        let role = slot
            .configuration
            .get("role")
            .map_or("", String::as_str)
            .into_deserializer();
        let role = Role::deserialize(role)
            .unwrap_or_else(|error: de::value::Error| panic!("statusbar slot role: {error}"));
        if slot.kind == SlotKind::Pane {
            set_selectable(false);
        }
        self.slots.insert(slot.id, role);
    }

    fn slot_removed(&mut self, slot_id: SlotId) {
        self.slots.remove(&slot_id);
        self.drawn.retain(|(slot, _), _| *slot != slot_id);
    }

    fn client_disconnected(&mut self, client_id: ClientId) {
        self.clients.remove(&client_id);
        if let Some(bound) = &mut self.bound {
            bound.remove(&client_id);
        }
        self.drawn.retain(|(_, client), _| *client != client_id);
    }

    fn update(&mut self, event: Event, context: EventContext) -> RenderResponse {
        let targets: Vec<ClientId> = context.client_id.map_or_else(
            || self.clients.keys().copied().collect(),
            |client_id| vec![client_id],
        );
        match event {
            Event::PermissionRequestResult(PermissionStatus::Granted) => {
                self.bound = Some(BTreeSet::new());
                self.bind();
                RenderResponse::Nothing
            }
            Event::Timer(_) => self.timer(),
            Event::ModeUpdate(info) => {
                let changed = targets.iter().fold(false, |changed, client_id| {
                    let client = self.clients.entry(*client_id).or_default();
                    let session = info.session_name.clone().unwrap_or_default();
                    let moved = client.mode != info.mode || client.session != session;
                    client.mode = info.mode;
                    client.session = session;
                    changed | moved
                });
                let unbound = match (&mut self.bound, context.client_id) {
                    (Some(bound), Some(client_id)) => bound.insert(client_id),
                    (Some(_) | None, _) => false,
                };
                if unbound {
                    self.bind();
                }
                if changed {
                    RenderResponse::All
                } else {
                    RenderResponse::Nothing
                }
            }
            Event::TabUpdate(tabs) if tabs.iter().any(|tab| tab.active) => {
                let changed = targets.iter().fold(false, |changed, client_id| {
                    let client = self.clients.entry(*client_id).or_default();
                    let moved = client.tabs != tabs;
                    client.tabs = tabs.clone();
                    changed | moved
                });
                if changed {
                    list_clients();
                    RenderResponse::All
                } else {
                    RenderResponse::Nothing
                }
            }
            Event::PaneUpdate(manifest) => {
                if self.panes(&manifest) {
                    list_clients();
                    RenderResponse::All
                } else {
                    RenderResponse::Nothing
                }
            }
            Event::ListClients(clients) => {
                let focus: BTreeMap<ClientId, u32> = clients
                    .iter()
                    .filter_map(|client| match client.pane_id {
                        PaneId::Terminal(id) => Some((client.client_id, id)),
                        PaneId::Plugin(_) => None,
                    })
                    .collect();
                if focus != self.focus {
                    self.focus = focus;
                    self.light();
                }
                RenderResponse::Nothing
            }
            Event::Mouse(mouse) => {
                if self.mouse(&mouse, context) {
                    RenderResponse::All
                } else {
                    RenderResponse::Nothing
                }
            }
            _ => RenderResponse::Nothing,
        }
    }

    fn pipe(&mut self, message: PipeMessage, context: EventContext) -> RenderResponse {
        let only = (self.clients.len() == 1)
            .then(|| self.clients.keys().next().copied())
            .flatten();
        if let (true, Some(client_id)) = (
            message.name == self.data.next.pipe,
            context.client_id.or(only),
        ) {
            self.click(client_id, Hit::Notice);
        }
        RenderResponse::Nothing
    }

    fn render(&mut self, cols: usize, slot_id: SlotId, client_id: ClientId) {
        self.clients.entry(client_id).or_default();
        let Some(client) = self.clients.get(&client_id) else {
            return;
        };
        let line = match self.slots.get(&slot_id) {
            Some(Role::Bottom) => self.bottom(client, cols),
            Some(Role::Top) | None => self.top(client, cols),
        };
        print!("{}", line.ansi());
        self.drawn.insert((slot_id, client_id), line);
    }
}

// --- [OPERATIONS] ----------------------------------------------------------------------

fn key<'de, D: Deserializer<'de>>(deserializer: D) -> Result<KeyWithModifier, D::Error> {
    let text = String::deserialize(deserializer)?;
    text.parse()
        .map_err(|error| de::Error::custom(format!("{text:?} is no Zellij key: {error}")))
}

fn classify(pane: &PaneInfo) -> Option<Class> {
    let attention = &pane.attention;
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

fn shorten(text: &str, cols: usize) -> String {
    if text.width() <= cols {
        return text.to_owned();
    }
    let kept: String = text
        .chars()
        .scan(0, |used, glyph| {
            *used += glyph.width().unwrap_or(0);
            (*used < cols).then_some(glyph)
        })
        .collect();
    format!("{kept}…")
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
        LABEL_COLS,
    )
}

// --- [COMPOSITION] ---------------------------------------------------------------------

mod view;

#[derive(Default)]
struct State(Option<Bar>);

register_shared_plugin!(State);

impl ZellijSharedPlugin for State {
    fn load(&mut self, _configuration: BTreeMap<String, String>) {
        let data = Data::decode(DATA).unwrap_or_else(|error| panic!("{error}"));
        request_permission(&data.permissions);
        subscribe(&[
            EventType::ModeUpdate,
            EventType::TabUpdate,
            EventType::PaneUpdate,
            EventType::ListClients,
            EventType::Mouse,
            EventType::Timer,
            EventType::PermissionRequestResult,
        ]);
        self.0 = Some(Bar::new(data));
    }

    fn slot_added(&mut self, slot: Slot) {
        if let Some(bar) = &mut self.0 {
            bar.slot_added(slot);
        }
    }

    fn slot_removed(&mut self, slot_id: SlotId) {
        if let Some(bar) = &mut self.0 {
            bar.slot_removed(slot_id);
        }
    }

    fn client_disconnected(&mut self, client_id: ClientId) {
        if let Some(bar) = &mut self.0 {
            bar.client_disconnected(client_id);
        }
    }

    fn update(&mut self, event: Event, context: EventContext) -> RenderResponse {
        self.0
            .as_mut()
            .map(|bar| bar.update(event, context))
            .unwrap_or_default()
    }

    fn pipe(&mut self, message: PipeMessage, context: EventContext) -> RenderResponse {
        self.0
            .as_mut()
            .map(|bar| bar.pipe(message, context))
            .unwrap_or_default()
    }

    fn render(&mut self, _rows: usize, cols: usize, slot_id: SlotId, client_id: ClientId) {
        if let Some(bar) = &mut self.0 {
            bar.render(cols, slot_id, client_id);
        }
    }
}
