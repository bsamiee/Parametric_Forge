use std::{borrow::Cow, cell::LazyCell};

use anstyle::Effects;
use strum::EnumString;
use thiserror::Error;
use zellij_tile::prelude::{InputMode, Slot, TabInfo};

use crate::{
    attention::{Attention, Count, Counted, Item, Status},
    config::{Config, Hint, Palette},
    line::{Hit, Line, shorten},
};

// --- [TYPES] ---------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, PartialEq, Eq, EnumString)]
#[strum(serialize_all = "lowercase")]
pub enum Bar {
    Top,
    Bottom,
}

impl TryFrom<&Slot> for Bar {
    type Error = SlotError;

    fn try_from(slot: &Slot) -> Result<Self, Self::Error> {
        let role = slot
            .configuration
            .get("role")
            .ok_or(SlotError::MissingRole)?;
        role.parse().map_err(
            |strum::ParseError::VariantNotFound| SlotError::InvalidRole {
                found: role.clone(),
            },
        )
    }
}

impl Bar {
    #[must_use]
    pub fn draw(
        self,
        config: &Config,
        attention: &Attention,
        client: ClientView<'_>,
        cols: usize,
    ) -> Line {
        match self {
            Self::Top => top(config, attention, client, cols),
            Self::Bottom => bottom(config, attention, client, cols),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum TabFold {
    All,
    FoldQuiet,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum NoticeDetail {
    IconOnly,
    WithWord,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum HintWords {
    All,
    KeptOnly,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum LayerLegend {
    Show,
    Hide,
}

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug, Clone, Copy)]
pub struct ClientView<'a> {
    pub mode: InputMode,
    pub session: &'a str,
    pub tabs: &'a [TabInfo],
    pub hover: Option<Hit>,
}

impl ClientView<'_> {
    fn underline(self, hit: Hit) -> Effects {
        Effects::new().set(Effects::DOTTED_UNDERLINE, self.hover == Some(hit))
    }
}

// --- [ERRORS] --------------------------------------------------------------------------

#[derive(Debug, Clone, PartialEq, Eq, Error)]
pub enum SlotError {
    #[error("statusbar slot configuration is missing `role`")]
    MissingRole,
    #[error("statusbar slot `role` {found:?} must be \"top\" or \"bottom\"")]
    InvalidRole { found: String },
}

// --- [OPERATIONS] ----------------------------------------------------------------------

fn top(config: &Config, attention: &Attention, client: ClientView<'_>, cols: usize) -> Line {
    let anchor = (cols / 2).saturating_sub(6);
    let full_tabs = LazyCell::new(|| tabs(config, client, TabFold::All));
    let fold_tabs = LazyCell::new(|| tabs(config, client, TabFold::FoldQuiet));
    let word_alert = LazyCell::new(|| notice(config, attention, client, NoticeDetail::WithWord));
    let icon_alert = LazyCell::new(|| notice(config, attention, client, NoticeDetail::IconOnly));
    let full_counts = counts(config, attention, client);
    let chips = |cols| with_session(config, client, full_counts.clone(), cols);
    let full_chips = LazyCell::new(|| chips(12));
    let tight_chips = LazyCell::new(|| chips(3));
    Line::compose(&full_tabs, &word_alert, &full_chips, cols, anchor)
        .or_else(|| Line::compose(&full_tabs, &icon_alert, &full_chips, cols, anchor))
        .or_else(|| Line::compose(&full_tabs, &icon_alert, &tight_chips, cols, anchor))
        .or_else(|| Line::compose(&fold_tabs, &icon_alert, &tight_chips, cols, anchor))
        .unwrap_or_else(|| {
            let mut strip = (*fold_tabs).clone();
            strip.gap(1).append(&icon_alert).gap(1).append(&tight_chips);
            strip
        })
        .clip(cols)
}

fn bottom(config: &Config, attention: &Attention, client: ClientView<'_>, cols: usize) -> Line {
    let palette = &config.palette;
    let inner = cols.saturating_sub(2);
    let empty = Line::default();
    let fit = |left: &Line, layers: LayerLegend, next_word: HintWords| {
        let room = inner.saturating_sub(left.width() + 2);
        let legend = legend(config, attention, client, room, layers, next_word);
        let mut right = Line::default();
        if legend.width() > 0 {
            // One blank column parts a shown legend from the hints and one from the band's edge
            right.gap(1).append(&legend).gap(1);
        }
        Line::compose(left, &empty, &right, inner, 0)
    };
    let full_left = LazyCell::new(|| hints(config, client.mode, HintWords::All));
    let compact_left = LazyCell::new(|| hints(config, client.mode, HintWords::KeptOnly));
    let band = fit(&full_left, LayerLegend::Show, HintWords::All)
        .or_else(|| fit(&full_left, LayerLegend::Hide, HintWords::All))
        .or_else(|| fit(&compact_left, LayerLegend::Hide, HintWords::All))
        .or_else(|| fit(&compact_left, LayerLegend::Hide, HintWords::KeptOnly))
        .or_else(|| Line::compose(&compact_left, &empty, &empty, inner, 0))
        .unwrap_or_else(|| (*compact_left).clone())
        .clip(inner)
        .background(palette.surface);
    let mut line = Line::default();
    line.push(config.ribbons.get(client.mode).fill.fg(), "▐")
        .append(&band)
        .push(palette.surface.fg(), "▌");
    line.clip(cols)
}

const fn tab_mark(tab: &TabInfo) -> Option<(&'static str, Effects)> {
    match (tab.attention.counts.needs_you, tab.attention.counts.failed) {
        (1.., _) => Some(("!", Effects::BLINK)),
        (0, 1..) => Some(("x", Effects::new())),
        (0, 0) => None,
    }
}

fn tabs(config: &Config, client: ClientView<'_>, fold: TabFold) -> Line {
    let palette = &config.palette;
    let fill = palette.focus.bg_on(palette.inverse.fg());
    let dim = palette.focus.bg_on(palette.selected.fg());
    let mut line = Line::default();
    line.push(palette.focus.fg(), "▐").push(fill.bold(), " TAB");
    let quiet = |tab: &TabInfo| !tab.active && tab_mark(tab).is_none();
    for chunk in client
        .tabs
        .chunk_by(|a, b| fold == TabFold::FoldQuiet && quiet(a) && quiet(b))
    {
        if let [tab] = chunk
            && (fold == TabFold::All || !quiet(tab))
        {
            let mark = tab_mark(tab);
            let hit = Hit::Tab(tab.tab_id);
            let hover = client.underline(hit);
            let number = tab.position + 1;
            line.push(fill, " ")
                .hit(hit, |line| match (tab.active, mark) {
                    (true, _) if client.mode == InputMode::RenameTab => {
                        let name = if tab.name.is_empty() { "_" } else { &tab.name };
                        line.push(fill.bold() | hover, format_args!("[{number} "))
                            .push(fill | hover, name)
                            .push(fill.bold() | hover, "]");
                    }
                    (true, _) => {
                        line.push(fill.bold() | hover, format_args!("[{number}]"));
                    }
                    (false, Some((glyph, effect))) => {
                        line.push(fill.bold() | hover, format_args!(" {number}"))
                            .push(fill.bold() | hover | effect, glyph);
                    }
                    (false, None) => {
                        line.push(dim | hover, format_args!(" {number} "));
                    }
                });
        } else {
            line.push(dim, " …");
        }
    }
    line.push(fill, " ").push(palette.focus.fg(), "▌");
    line
}

fn notice(
    config: &Config,
    attention: &Attention,
    client: ClientView<'_>,
    detail: NoticeDetail,
) -> Line {
    let mut line = Line::default();
    if let Some((_, ask)) = attention.asks().next() {
        let style = config.palette.need.fg().bold() | client.underline(Hit::Notice);
        line.hit(Hit::Notice, |line| {
            line.push(style.blink(), "!");
            if detail == NoticeDetail::WithWord {
                line.push(style, format_args!(" {}", config.asks.word(ask)));
            }
        });
    }
    line
}

fn counts(config: &Config, attention: &Attention, client: ClientView<'_>) -> Line {
    let palette = &config.palette;
    let mut line = Line::default();
    let mut totals = attention.totals().peekable();
    let has_counts = totals.peek().is_some();
    for (count, total) in totals {
        let tone = palette.tone(count);
        let style = tone.fg() | client.underline(Hit::Count(count));
        let glyph = match count {
            Count::Failed | Count::Command => style.bold(),
            Count::Working | Count::Idle => style,
        };
        line.hit(Hit::Count(count), |line| {
            line.push(glyph, count.glyph())
                .push(tone.fg(), format_args!(" {total}"));
        })
        .gap(2);
    }
    if has_counts {
        line.gap(2);
    }
    line
}

fn with_session(config: &Config, client: ClientView<'_>, mut line: Line, cols: usize) -> Line {
    let palette = &config.palette;
    let name = match (client.mode, client.session) {
        (InputMode::RenameSession, "") => Cow::Borrowed("_"),
        (InputMode::RenameSession, session) => Cow::Borrowed(session),
        (_, session) => Cow::Owned(shorten(&session.to_uppercase(), cols).into_owned()),
    };
    let chip = palette.session.bg_on(palette.inverse.fg()).bold() | client.underline(Hit::Session);
    line.push(palette.session.fg(), "▐")
        .hit(Hit::Session, |line| {
            line.push(chip, format_args!(" {name} "));
        })
        .push(palette.session.fg(), "▌");
    line
}

fn hints(config: &Config, mode: InputMode, words: HintWords) -> Line {
    let palette = &config.palette;
    let ribbon = config.ribbons.get(mode);
    let mut line = Line::default();
    line.push(
        ribbon.fill.bg_on(ribbon.label.fg()).bold(),
        format_args!(" {} ", ribbon.chip),
    )
    .push(ribbon.fill.fg(), "▌")
    .gap(2);
    if let Some(note) = &ribbon.note {
        line.push(palette.muted.fg(), note).gap(4);
    }
    for (index, group) in ribbon.groups.iter().enumerate() {
        line.gap(if index == 0 { 0 } else { 4 });
        if let Some(layer) = &group.layer {
            line.push(layer.color.fg().bold(), &layer.mark)
                .gap(if group.joined { 0 } else { 2 });
        }
        for (at, entry) in group.hints.iter().enumerate() {
            line.gap(if at == 0 { 0 } else { 2 });
            hint(&mut line, palette, entry, words);
        }
    }
    line
}

fn hint(line: &mut Line, palette: &Palette, entry: &Hint, words: HintWords) {
    line.push(palette.fg.fg().bold(), &entry.key);
    if words == HintWords::All || entry.keep {
        line.push(palette.muted.fg(), format_args!(" {}", entry.word));
    }
}

fn legend(
    config: &Config,
    attention: &Attention,
    client: ClientView<'_>,
    room: usize,
    layers: LayerLegend,
    next_word: HintWords,
) -> Line {
    let palette = &config.palette;
    let next = &config.next;
    let mut line = Line::default();
    if config.ribbons.get(client.mode).done {
        hint(&mut line, palette, &config.done, next_word);
    }
    if client.mode == InputMode::Normal && attention.asks().next().is_some() {
        line.gap(if line.width() == 0 { 0 } else { 4 })
            .push(next.layer.color.fg().bold(), &next.layer.mark)
            .push(palette.need.fg().bold(), format_args!(" {}", next.key));
        if next_word == HintWords::All {
            line.push(palette.muted.fg(), format_args!(" {}", next.word));
        }
    }
    let lead = if line.width() == 0 { 0 } else { 4 };
    let tail = match (client.hover, layers, client.mode) {
        (Some(hit), LayerLegend::Show, InputMode::Normal) => {
            readout(config, attention, client, hit).clip(room.saturating_sub(line.width() + lead))
        }
        (_, LayerLegend::Show, InputMode::Normal | InputMode::Locked) => {
            let mut marks = Line::default();
            for (index, layer) in config.legend.iter().enumerate() {
                if index > 0 {
                    marks.push(palette.muted.fg(), " · ");
                }
                marks
                    .push(layer.color.fg().bold(), &layer.mark)
                    .push(palette.muted.fg(), format_args!(" {}", layer.name));
            }
            marks
        }
        _ => Line::default(),
    };
    if tail.width() > 0 {
        line.gap(lead).append(&tail);
    }
    line
}

fn readout(config: &Config, attention: &Attention, client: ClientView<'_>, hit: Hit) -> Line {
    let palette = &config.palette;
    let mut line = Line::default();
    match hit {
        Hit::Notice => {
            for (index, (item, ask)) in attention.asks().enumerate() {
                line.gap(if index == 0 { 0 } else { 3 })
                    .push(palette.need.fg().bold(), config.asks.word(ask))
                    .push(palette.subtle.fg(), " ·")
                    .push(
                        palette.fg.fg().bold(),
                        format_args!(" tab {}", item.tab + 1),
                    );
            }
        }
        Hit::Count(count) => {
            line.push(palette.tone(count).fg().bold(), count);
            let mut items = attention.counted(count).peekable();
            if items.peek().is_none() {
                line.push(palette.subtle.fg(), " · none");
            }
            for item in items {
                line.push(palette.subtle.fg(), " ·");
                if let Status::Counted(Counted::Failed { label } | Counted::Command { label }) =
                    &item.status
                {
                    line.push(palette.subtle.fg(), format_args!(" {label}"));
                }
                line.push(
                    palette.fg.fg().bold(),
                    format_args!(" tab {}", item.tab + 1),
                );
            }
        }
        Hit::Tab(id) => {
            let Some(tab) = client.tabs.iter().find(|tab| tab.tab_id == id) else {
                return line;
            };
            let position = tab.position;
            line.push(palette.fg.fg().bold(), format_args!("tab {}", position + 1));
            if !tab.name.is_empty()
                && tab
                    .name
                    .strip_prefix("Tab #")
                    .and_then(|number| number.parse::<usize>().ok())
                    != Some(tab.tab_id + 1)
            {
                line.push(
                    palette.subtle.fg(),
                    format_args!(" · {}", shorten(&tab.name, Item::LABEL_COLS)),
                );
            }
            for item in attention.items().iter().filter(|item| item.tab == position) {
                match &item.status {
                    Status::Asking(ask) => {
                        line.push(palette.subtle.fg(), " · ")
                            .push(palette.need.fg().bold(), config.asks.word(*ask));
                    }
                    Status::Counted(failed @ Counted::Failed { .. }) => {
                        let count = Count::from(failed);
                        line.push(palette.subtle.fg(), " · ")
                            .push(palette.tone(count).fg().bold(), count);
                    }
                    Status::Counted(Counted::Working | Counted::Idle | Counted::Command { .. }) => {
                    }
                }
            }
        }
        Hit::Session => {
            line.push(
                palette.fg.fg().bold(),
                format_args!("session {}", client.session),
            )
            .push(
                palette.subtle.fg(),
                format_args!(
                    " · {} tabs · {} panes",
                    client.tabs.len(),
                    attention.terminals().len()
                ),
            );
        }
    }
    line
}
