use std::borrow::Cow;

use anstyle::{Effects, Style};
use strum::VariantArray as _;
use zellij_tile::prelude::{InputMode, TabInfo};

use crate::{
    census::{AskQueue, Census, Class, LABEL_COLS, Row, TerminalPaneId},
    config::Data,
    line::{Count, Hit, Line, bold, compose, shorten, underline_if, with},
};

// --- [CONSTANTS] -----------------------------------------------------------------------

const SESSION_COLS: usize = 12;
const SHORT_SESSION_COLS: usize = 3;
const NOTICE_LEAD: usize = 6;

const TOP_FITS: [TopFit; 4] = [
    TopFit {
        fold_tabs: false,
        notice_word: true,
        short_session: false,
    },
    TopFit {
        fold_tabs: false,
        notice_word: false,
        short_session: false,
    },
    TopFit {
        fold_tabs: false,
        notice_word: false,
        short_session: true,
    },
    TopFit {
        fold_tabs: true,
        notice_word: false,
        short_session: true,
    },
];

const BOTTOM_FITS: [BottomFit; 4] = [
    BottomFit {
        labels: true,
        legend: true,
        next_word: true,
    },
    BottomFit {
        labels: true,
        legend: false,
        next_word: true,
    },
    BottomFit {
        labels: false,
        legend: false,
        next_word: true,
    },
    BottomFit {
        labels: false,
        legend: false,
        next_word: false,
    },
];

// --- [TYPES] ---------------------------------------------------------------------------

#[derive(Debug, Clone, Copy)]
pub struct ClientView<'a> {
    pub mode: InputMode,
    pub session: &'a str,
    pub tabs: &'a [TabInfo],
    pub hover: Option<Hit>,
}

#[derive(Debug, Clone, Copy)]
struct TopFit {
    fold_tabs: bool,
    notice_word: bool,
    short_session: bool,
}

#[derive(Debug, Clone, Copy)]
struct BottomFit {
    labels: bool,
    legend: bool,
    next_word: bool,
}

// --- [OPERATIONS] ----------------------------------------------------------------------

#[must_use]
pub fn session_label(session: &str, mode: InputMode, short: bool) -> Cow<'_, str> {
    if mode == InputMode::RenameSession {
        return Cow::Borrowed(if session.is_empty() { "_" } else { session });
    }
    let limit = if short {
        SHORT_SESSION_COLS
    } else {
        SESSION_COLS
    };
    Cow::Owned(shorten(&session.to_uppercase(), limit).into_owned())
}

#[must_use]
pub fn readout(
    data: &Data,
    census: &Census,
    asks: &AskQueue,
    client: ClientView<'_>,
    hit: Hit,
) -> Line {
    let p = data.palette;
    let mut line = Line::default();
    match hit {
        Hit::Notice => {
            for (index, (row, kind)) in asks
                .ids()
                .iter()
                .filter_map(|&id| ask_entry(data, census, id))
                .enumerate()
            {
                line.gap(if index == 0 { 0 } else { 3 })
                    .push_str(bold(p.need.fg()), kind)
                    .push_str(p.subtle.fg(), " ·")
                    .push_fmt(bold(p.fg.fg()), format_args!(" tab {}", row.tab + 1));
            }
        }
        Hit::Count(count) => {
            let face = p.face(count);
            line.push_str(bold(face.tone.fg()), face.word);
            let mut any = false;
            for row in census.of(count) {
                any = true;
                line.push_str(p.subtle.fg(), " ·");
                if matches!(count, Count::Failed | Count::Command) {
                    line.push_fmt(p.subtle.fg(), format_args!(" {}", row.label));
                }
                line.push_fmt(bold(p.fg.fg()), format_args!(" tab {}", row.tab + 1));
            }
            if !any {
                line.push_str(p.subtle.fg(), " · none");
            }
        }
        Hit::Tab(position) => {
            line.push_fmt(bold(p.fg.fg()), format_args!("tab {}", position + 1));
            if let Some(tab) = client.tabs.get(position).filter(|tab| {
                !tab.name.is_empty()
                    && tab
                        .name
                        .strip_prefix("Tab #")
                        .and_then(|rest| rest.parse::<usize>().ok())
                        != Some(tab.tab_id + 1)
            }) {
                line.push_fmt(
                    p.subtle.fg(),
                    format_args!(" · {}", shorten(&tab.name, LABEL_COLS)),
                );
            }
            for row in census.rows().iter().filter(|row| row.tab == position) {
                match row.class {
                    Class::Ask(ask) => {
                        line.push_str(p.subtle.fg(), " · ")
                            .push_str(bold(p.need.fg()), data.asks.word(ask.kind, ask.source));
                    }
                    Class::Tally(Count::Failed) => {
                        line.push_str(p.subtle.fg(), " · ")
                            .push_str(bold(p.fail.fg()), "failed");
                    }
                    Class::Tally(_) => {}
                }
            }
        }
        Hit::Session => {
            line.push_fmt(bold(p.fg.fg()), format_args!("session {}", client.session))
                .push_fmt(
                    p.subtle.fg(),
                    format_args!(
                        " · {} tabs · {} panes",
                        client.tabs.len(),
                        census.terminals().len()
                    ),
                );
        }
    }
    line
}

#[must_use]
pub fn top(
    data: &Data,
    census: &Census,
    asks: &AskQueue,
    client: ClientView<'_>,
    cols: usize,
) -> Line {
    let anchor = (cols / 2).saturating_sub(NOTICE_LEAD);
    let mut tabs_full: Option<Line> = None;
    let mut tabs_fold: Option<Line> = None;
    let mut notice_full: Option<Line> = None;
    let mut notice_short: Option<Line> = None;
    let mut counts_full: Option<Line> = None;
    let mut counts_short: Option<Line> = None;
    TOP_FITS
        .into_iter()
        .find_map(|fit| {
            let tabs = if fit.fold_tabs {
                tabs_fold.get_or_insert_with(|| render_tabs(data, client, true))
            } else {
                tabs_full.get_or_insert_with(|| render_tabs(data, client, false))
            };
            let notice = if fit.notice_word {
                notice_full
                    .get_or_insert_with(|| render_notice(data, census, asks, client.hover, true))
            } else {
                notice_short
                    .get_or_insert_with(|| render_notice(data, census, asks, client.hover, false))
            };
            let counts = if fit.short_session {
                counts_short.get_or_insert_with(|| render_counts(data, census, client, true))
            } else {
                counts_full.get_or_insert_with(|| render_counts(data, census, client, false))
            };
            compose(tabs, notice, counts, cols, anchor)
        })
        .unwrap_or_else(|| {
            let mut line = tabs_fold.unwrap_or_else(|| render_tabs(data, client, true));
            let notice = notice_short
                .unwrap_or_else(|| render_notice(data, census, asks, client.hover, false));
            let counts = counts_short.unwrap_or_else(|| render_counts(data, census, client, true));
            line.gap(1).append(&notice).gap(1).append(&counts);
            line
        })
        .clip(cols)
}

#[must_use]
pub fn bottom(
    data: &Data,
    census: &Census,
    asks: &AskQueue,
    client: ClientView<'_>,
    cols: usize,
) -> Line {
    let p = data.palette;
    let current = data.ribbons.get(client.mode);
    let inner = cols.saturating_sub(2);
    let empty = Line::default();
    let mut left_labeled: Option<Line> = None;
    let mut left_bare: Option<Line> = None;
    let band = BOTTOM_FITS
        .into_iter()
        .find_map(|fit| {
            let left = if fit.labels {
                left_labeled.get_or_insert_with(|| render_bottom_left(data, client.mode, true))
            } else {
                left_bare.get_or_insert_with(|| render_bottom_left(data, client.mode, false))
            };
            let right = render_bottom_right(
                data,
                census,
                asks,
                client,
                inner,
                left.width(),
                fit.legend,
                fit.next_word,
            );
            compose(left, &empty, &right, inner, 0)
        })
        .or_else(|| {
            let left =
                left_bare.get_or_insert_with(|| render_bottom_left(data, client.mode, false));
            compose(left, &empty, &empty, inner, 0)
        })
        .unwrap_or_else(|| {
            left_bare.unwrap_or_else(|| render_bottom_left(data, client.mode, false))
        })
        .clip(inner)
        .ground(p.surface);
    let mut line = Line::default();
    line.push_char(current.fill.fg(), '▐')
        .append(&band)
        .push_char(p.surface.fg(), '▌');
    line.clip(cols)
}

// --- [HELPERS] -------------------------------------------------------------------------

fn ask_entry<'a>(
    data: &'a Data,
    census: &'a Census,
    id: TerminalPaneId,
) -> Option<(&'a Row, &'a str)> {
    let row = census.find(id)?;
    match row.class {
        Class::Ask(ask) => Some((row, data.asks.word(ask.kind, ask.source))),
        Class::Tally(_) => None,
    }
}

fn render_tabs(data: &Data, client: ClientView<'_>, fold: bool) -> Line {
    let p = data.palette;
    let fill = p.focus.bg_on(p.inverse.fg());
    let mut line = Line::default();
    line.push_char(p.focus.fg(), '▐')
        .push_str(bold(fill), " TAB");
    let mut folded = false;
    for tab in client.tabs {
        let mark = match (tab.attention.counts.needs_you, tab.attention.counts.failed) {
            (1.., _) => Some(('!', Effects::BLINK)),
            (0, 1..) => Some(('x', Effects::new())),
            (0, 0) => None,
        };
        if fold && !tab.active && mark.is_none() {
            if !folded {
                line.push_str(p.focus.bg_on(p.selected.fg()), " …");
                folded = true;
            }
            continue;
        }
        line.push_char(fill, ' ');
        let hit = Hit::Tab(tab.position);
        let hovered = client.hover == Some(hit);
        line.hit(hit, |line| {
            let look = |style: Style| underline_if(style, hovered);
            let number = tab.position + 1;
            match (tab.active, mark) {
                (true, _) if client.mode == InputMode::RenameTab => {
                    let name = if tab.name.is_empty() {
                        "_"
                    } else {
                        tab.name.as_str()
                    };
                    line.push_fmt(look(bold(fill)), format_args!("[{number} "))
                        .push_str(look(fill), name)
                        .push_char(look(bold(fill)), ']');
                }
                (true, _) => {
                    line.push_fmt(look(bold(fill)), format_args!("[{number}]"));
                }
                (false, Some((glyph, effect))) => {
                    line.push_fmt(look(bold(fill)), format_args!(" {number}"))
                        .push_char(with(look(bold(fill)), effect), glyph);
                }
                (false, None) => {
                    line.push_fmt(
                        look(p.focus.bg_on(p.selected.fg())),
                        format_args!(" {number} "),
                    );
                }
            }
        });
    }
    line.push_char(fill, ' ').push_char(p.focus.fg(), '▌');
    line
}

fn render_notice(
    data: &Data,
    census: &Census,
    asks: &AskQueue,
    hover: Option<Hit>,
    word: bool,
) -> Line {
    let mut line = Line::default();
    if let Some((_, kind)) = asks.first().and_then(|id| ask_entry(data, census, id)) {
        let style = underline_if(bold(data.palette.need.fg()), hover == Some(Hit::Notice));
        line.hit(Hit::Notice, |line| {
            line.push_char(with(style, Effects::BLINK), '!');
            if word {
                line.push_fmt(style, format_args!(" {kind}"));
            }
        });
    }
    line
}

fn render_counts(data: &Data, census: &Census, client: ClientView<'_>, short: bool) -> Line {
    let p = data.palette;
    let mut line = Line::default();
    for &count in Count::VARIANTS {
        let n = census.of(count).count();
        if n == 0 {
            continue;
        }
        let face = p.face(count);
        let hovered = client.hover == Some(Hit::Count(count));
        line.hit(Hit::Count(count), |line| {
            let style = underline_if(face.tone.fg(), hovered);
            let glyph_style = if matches!(count, Count::Failed | Count::Command) {
                bold(style)
            } else {
                style
            };
            line.push_str(glyph_style, face.glyph)
                .push_fmt(face.tone.fg(), format_args!(" {n}"));
        });
        line.gap(2);
    }
    if line.width() > 0 {
        line.gap(2);
    }
    let name = session_label(client.session, client.mode, short);
    let session_style = underline_if(
        bold(p.session.bg_on(p.inverse.fg())),
        client.hover == Some(Hit::Session),
    );
    line.push_char(p.session.fg(), '▐')
        .hit(Hit::Session, |line| {
            line.push_fmt(session_style, format_args!(" {name} "));
        })
        .push_char(p.session.fg(), '▌');
    line
}

fn render_bottom_left(data: &Data, mode: InputMode, labels: bool) -> Line {
    let p = data.palette;
    let current = data.ribbons.get(mode);
    let mut line = Line::default();
    line.push_fmt(
        bold(current.fill.bg_on(current.label.fg())),
        format_args!(" {} ", current.chip),
    )
    .push_char(current.fill.fg(), '▌')
    .gap(2);
    if let Some(note) = &current.note {
        line.push_str(p.muted.fg(), note).gap(4);
    }
    for (index, group) in current.groups.iter().enumerate() {
        line.gap(if index == 0 { 0 } else { 4 });
        if let Some(layer) = &group.layer {
            line.push_str(bold(layer.color.fg()), &layer.mark)
                .gap(if group.joined { 0 } else { 2 });
        }
        for (at, hint) in group.hints.iter().enumerate() {
            line.gap(if at == 0 { 0 } else { 2 })
                .push_str(bold(p.fg.fg()), &hint.key);
            if labels || hint.keep {
                line.push_fmt(p.muted.fg(), format_args!(" {}", hint.word));
            }
        }
    }
    line
}

#[expect(
    clippy::too_many_arguments,
    reason = "pure bottom-right renderer receives explicit read-only inputs and layout budget"
)]
fn render_bottom_right(
    data: &Data,
    census: &Census,
    asks: &AskQueue,
    client: ClientView<'_>,
    inner: usize,
    left_width: usize,
    legend: bool,
    next_word: bool,
) -> Line {
    let p = data.palette;
    let next = &data.next;
    let current = data.ribbons.get(client.mode);
    let normal = client.mode == InputMode::Normal;
    let mut line = Line::default();
    if current.done {
        line.push_char(bold(p.fg.fg()), '⏎')
            .push_str(p.muted.fg(), " done");
    }
    if normal && !asks.is_empty() {
        line.push_str(bold(next.layer.color.fg()), &next.layer.mark)
            .push_fmt(bold(p.need.fg()), format_args!(" {}", next.key));
        if next_word {
            line.push_str(p.muted.fg(), " next");
        }
        line.gap(4);
    }
    match client.hover.filter(|_| normal && legend) {
        Some(hit) => {
            let room = inner.saturating_sub(left_width + line.width() + 2);
            line.append(&readout(data, census, asks, client, hit).clip(room));
        }
        None if legend && (normal || client.mode == InputMode::Locked) => {
            for (index, layer) in data.legend.iter().enumerate() {
                if index > 0 {
                    line.push_str(p.muted.fg(), " · ");
                }
                line.push_str(bold(layer.color.fg()), &layer.mark)
                    .push_fmt(p.muted.fg(), format_args!(" {}", layer.name));
            }
        }
        None => {}
    }
    line.gap(1);
    line
}
