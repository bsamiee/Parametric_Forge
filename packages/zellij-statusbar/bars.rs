use std::{borrow::Cow, cell::LazyCell, iter};

use anstyle::Effects;
use strum::EnumString;
use zellij_tile::prelude::{InputMode, TabInfo};

use crate::{
    attention::{Attention, Count, Counted, LABEL_COLS, Status},
    config::{Config, Hint, Palette},
    line::{Hit, Line, shorten, typed},
};

// --- [TYPES] ---------------------------------------------------------------------------

#[derive(Clone, Copy, EnumString)]
#[strum(serialize_all = "lowercase")]
pub enum Bar {
    Top,
    Bottom,
}

impl Bar {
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

#[derive(Clone, Copy, PartialEq, Eq)]
enum TabFold {
    All,
    FoldQuiet,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum NoticeDetail {
    IconOnly,
    WithWord,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum HintWords {
    All,
    KeptOnly,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum LayerLegend {
    Show,
    Hide,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum TabMark {
    NeedsYou,
    Failed,
}

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Clone, Copy)]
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

// --- [OPERATIONS] ----------------------------------------------------------------------

fn top(config: &Config, attention: &Attention, client: ClientView<'_>, cols: usize) -> Line {
    let anchor = (cols / 2).saturating_sub(6);
    let full_tabs = LazyCell::new(|| tabs(config, client, TabFold::All));
    let fold_tabs = LazyCell::new(|| tabs(config, client, TabFold::FoldQuiet));
    let word_alert = LazyCell::new(|| notice(config, attention, client, NoticeDetail::WithWord));
    let icon_alert = LazyCell::new(|| notice(config, attention, client, NoticeDetail::IconOnly));
    let counts = counts(config, attention, client);
    let full_chips =
        LazyCell::new(|| Line::joined(4, [counts.clone(), session(config, client, 12)]));
    let tight_chips =
        LazyCell::new(|| Line::joined(4, [counts.clone(), session(config, client, 3)]));
    Line::compose(&full_tabs, &word_alert, &full_chips, cols, anchor)
        .or_else(|| Line::compose(&full_tabs, &icon_alert, &full_chips, cols, anchor))
        .or_else(|| Line::compose(&full_tabs, &icon_alert, &tight_chips, cols, anchor))
        .or_else(|| Line::compose(&fold_tabs, &icon_alert, &tight_chips, cols, anchor))
        .unwrap_or_else(|| {
            Line::joined(
                1,
                [
                    (*fold_tabs).clone(),
                    (*icon_alert).clone(),
                    (*tight_chips).clone(),
                ],
            )
        })
        .clip(cols)
}

fn bottom(config: &Config, attention: &Attention, client: ClientView<'_>, cols: usize) -> Line {
    let palette = &config.palette;
    let inner = cols.saturating_sub(2);
    let empty = Line::default();
    let fit = |left: &Line, layers: LayerLegend, next_word: HintWords| {
        let legend = legend(
            config,
            attention,
            client,
            inner.saturating_sub(left.width() + 2),
            layers,
            next_word,
        );
        let right = match legend.width() {
            0 => Line::default(),
            _ => Line::default().gap(1).append(&legend).gap(1),
        };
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
    Line::default()
        .push_raw(config.ribbons.get(client.mode).fill.fg(), "▐")
        .append(&band)
        .push_raw(palette.surface.fg(), "▌")
        .clip(cols)
}

const fn tab_mark(tab: &TabInfo) -> Option<TabMark> {
    match (tab.attention.counts.needs_you, tab.attention.counts.failed) {
        (1.., _) => Some(TabMark::NeedsYou),
        (0, 1..) => Some(TabMark::Failed),
        (0, 0) => None,
    }
}

fn tabs(config: &Config, client: ClientView<'_>, fold: TabFold) -> Line {
    let palette = &config.palette;
    let fill = palette.focus.bg_on(palette.inverse.fg());
    let dim = palette.focus.bg_on(palette.selected.fg());
    let need_badge = palette.need.bg_on(palette.inverse.fg()).bold();
    let quiet = |tab: &TabInfo| !tab.active && tab_mark(tab).is_none();
    client
        .tabs
        .chunk_by(|a, b| fold == TabFold::FoldQuiet && quiet(a) && quiet(b))
        .fold(
            Line::default()
                .push_raw(palette.focus.fg(), "▐")
                .push_raw(fill.bold(), " TAB"),
            |line, chunk| match chunk {
                [tab] if fold == TabFold::All || !quiet(tab) => {
                    let hit = Hit::Tab(tab.tab_id);
                    let underline = client.underline(hit);
                    let bold = fill.bold() | underline;
                    let number = tab.position + 1;
                    line.push_raw(fill, " ").hit(hit, |line| {
                        match (tab.active, client.mode, tab_mark(tab)) {
                            (true, InputMode::RenameTab, _) => line
                                .push(bold, format_args!("[{number} "))
                                .push(fill | underline, typed(&tab.name))
                                .push_raw(bold, "]"),
                            (true, ..) => line.push(bold, format_args!("[{number}]")),
                            (false, _, Some(TabMark::NeedsYou)) => line
                                .push(bold, format_args!(" {number}"))
                                .push_raw(need_badge | underline, "!"),
                            (false, _, Some(TabMark::Failed)) => line
                                .push(bold, format_args!(" {number}"))
                                .push_raw(bold, "x"),
                            (false, _, None) => {
                                line.push(dim | underline, format_args!(" {number} "))
                            }
                        }
                    })
                }
                _ => line.push_raw(dim, " …"),
            },
        )
        .push_raw(fill, " ")
        .push_raw(palette.focus.fg(), "▌")
}

fn notice(
    config: &Config,
    attention: &Attention,
    client: ClientView<'_>,
    detail: NoticeDetail,
) -> Line {
    attention
        .asks()
        .next()
        .map_or_else(Line::default, |(_, ask)| {
            let underline = client.underline(Hit::Notice);
            let badge = config
                .palette
                .need
                .bg_on(config.palette.inverse.fg())
                .bold()
                | underline;
            let style = config.palette.need.fg().bold() | underline;
            Line::default().hit(Hit::Notice, |line| {
                let line = line.push_raw(badge, "!");
                match detail {
                    NoticeDetail::IconOnly => line,
                    NoticeDetail::WithWord => {
                        line.push(style, format_args!(" {}", config.asks.word(ask)))
                    }
                }
            })
        })
}

fn counts(config: &Config, attention: &Attention, client: ClientView<'_>) -> Line {
    Line::joined(
        2,
        attention.totals().map(|(count, total)| {
            let tone = config.palette.tone(count);
            let style = tone.fg() | client.underline(Hit::Count(count));
            let glyph = match count {
                Count::Failed | Count::Command => style.bold(),
                Count::Working | Count::Idle => style,
            };
            Line::default().hit(Hit::Count(count), |line| {
                line.push_raw(glyph, count.glyph())
                    .push(tone.fg(), format_args!(" {total}"))
            })
        }),
    )
}

fn session(config: &Config, client: ClientView<'_>, cols: usize) -> Line {
    let palette = &config.palette;
    let name = match client.mode {
        InputMode::RenameSession => Cow::Borrowed(typed(client.session)),
        _ => Cow::Owned(shorten(&client.session.to_uppercase(), cols)),
    };
    let chip = palette.session.bg_on(palette.inverse.fg()).bold() | client.underline(Hit::Session);
    Line::default()
        .push_raw(palette.session.fg(), "▐")
        .hit(Hit::Session, |line| {
            line.push(chip, format_args!(" {name} "))
        })
        .push_raw(palette.session.fg(), "▌")
}

fn hints(config: &Config, mode: InputMode, words: HintWords) -> Line {
    let palette = &config.palette;
    let ribbon = config.ribbons.get(mode);
    let note = ribbon
        .note
        .as_ref()
        .map(|note| Line::default().push(palette.muted.fg(), note));
    let groups = ribbon.groups.iter().map(|group| {
        let mark = group
            .layer
            .as_ref()
            .map(|layer| Line::default().push(layer.color.fg().bold(), &layer.mark));
        let entries = Line::joined(
            2,
            group.hints.iter().map(|entry| hint(palette, words, entry)),
        );
        Line::joined(
            2 * usize::from(!group.joined),
            mark.into_iter().chain([entries]),
        )
    });
    Line::default()
        .push(
            ribbon.fill.bg_on(ribbon.label.fg()).bold(),
            format_args!(" {} ", ribbon.chip),
        )
        .push_raw(ribbon.fill.fg(), "▌")
        .gap(2)
        .append(&Line::joined(4, note.into_iter().chain(groups)))
}

fn hint(palette: &Palette, words: HintWords, entry: &Hint) -> Line {
    let key = Line::default().push(palette.fg.fg().bold(), &entry.key);
    match (words, entry.keep) {
        (HintWords::KeptOnly, false) => key,
        (HintWords::All, _) | (HintWords::KeptOnly, true) => {
            key.push(palette.muted.fg(), format_args!(" {}", entry.word))
        }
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
    let (palette, next) = (&config.palette, &config.next);
    let done = config
        .ribbons
        .get(client.mode)
        .done
        .then(|| hint(palette, next_word, &config.done));
    let ask = (client.mode == InputMode::Normal && attention.asks().next().is_some()).then(|| {
        let key = Line::default()
            .push(next.layer.color.fg().bold(), &next.layer.mark)
            .push(palette.need.fg().bold(), format_args!(" {}", next.key));
        match next_word {
            HintWords::All => key.push(palette.muted.fg(), format_args!(" {}", next.word)),
            HintWords::KeptOnly => key,
        }
    });
    let head = Line::joined(4, done.into_iter().chain(ask));
    let tail = match (client.hover, layers, client.mode) {
        (Some(hit), LayerLegend::Show, InputMode::Normal) => {
            readout(config, attention, client, hit)
                .clip(room.saturating_sub(head.width() + 4 * usize::from(head.width() > 0)))
        }
        (_, LayerLegend::Show, InputMode::Normal | InputMode::Locked) => config
            .legend
            .iter()
            .zip(iter::once("").chain(iter::repeat(" · ")))
            .fold(Line::default(), |line, (layer, separator)| {
                line.push_raw(palette.muted.fg(), separator)
                    .push(layer.color.fg().bold(), &layer.mark)
                    .push(palette.muted.fg(), format_args!(" {}", layer.name))
            }),
        _ => Line::default(),
    };
    Line::joined(4, [head, tail])
}

fn readout(config: &Config, attention: &Attention, client: ClientView<'_>, hit: Hit) -> Line {
    let palette = &config.palette;
    let (subtle, strong, need) = (
        palette.subtle.fg(),
        palette.fg.fg().bold(),
        palette.need.fg().bold(),
    );
    match hit {
        Hit::Notice => Line::joined(
            3,
            attention.asks().map(|(item, ask)| {
                Line::default()
                    .push(need, config.asks.word(ask))
                    .push_raw(subtle, " ·")
                    .push(strong, format_args!(" tab {}", item.tab + 1))
            }),
        ),
        Hit::Count(count) => {
            let items = attention
                .counted(count)
                .fold(Line::default(), |line, (item, counted)| {
                    counted
                        .label()
                        .into_iter()
                        .fold(line.push_raw(subtle, " ·"), |line, label| {
                            line.push(subtle, format_args!(" {label}"))
                        })
                        .push(strong, format_args!(" tab {}", item.tab + 1))
                });
            let items = match items.width() {
                0 => Line::default().push_raw(subtle, " · none"),
                _ => items,
            };
            Line::default()
                .push(palette.tone(count).fg().bold(), count)
                .append(&items)
        }
        Hit::Tab(id) => {
            client
                .tabs
                .iter()
                .find(|tab| tab.tab_id == id)
                .map_or_else(Line::default, |tab| {
                    // Zellij's default names restate the tab number, a chosen name adds to it
                    let named = (!tab.name.is_empty()
                        && tab
                            .name
                            .strip_prefix("Tab #")
                            .and_then(|number| number.parse().ok())
                            != Some(tab.tab_id + 1))
                    .then(|| shorten(&tab.name, LABEL_COLS));
                    let marks = attention
                        .items
                        .iter()
                        .filter(|item| item.tab == tab.position)
                        .filter_map(|item| match &item.status {
                            Status::Asking(ask) => {
                                Some(Line::default().push(need, config.asks.word(*ask)))
                            }
                            Status::Counted(failed @ Counted::Failed { .. }) => {
                                let count = Count::from(failed);
                                Some(Line::default().push(palette.tone(count).fg().bold(), count))
                            }
                            Status::Counted(
                                Counted::Working | Counted::Idle | Counted::Command { .. },
                            ) => None,
                        });
                    iter::once(
                        Line::default().push(strong, format_args!("tab {}", tab.position + 1)),
                    )
                    .chain(named.map(|name| Line::default().push(subtle, name)))
                    .chain(marks)
                    .fold(Line::default(), |line, part| match line.width() {
                        0 => part,
                        _ => line.push_raw(subtle, " · ").append(&part),
                    })
                })
        }
        Hit::Session => Line::default()
            .push(strong, format_args!("session {}", client.session))
            .push(
                subtle,
                format_args!(
                    " · {} tabs · {} panes",
                    client.tabs.len(),
                    attention.terminals.len()
                ),
            ),
    }
}
