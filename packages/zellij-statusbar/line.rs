use std::{borrow::Cow, fmt, iter, ops::Range};

use anstyle::{Color, Reset, RgbColor, Style};
use serde::Deserialize;
use zellij_tile::graphemes;

use crate::attention::Count;

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Clone, Copy, Deserialize)]
#[serde(from = "u32")]
pub struct Color24(RgbColor);

impl From<u32> for Color24 {
    fn from(hex: u32) -> Self {
        let [_, red, green, blue] = hex.to_be_bytes();
        Self(RgbColor(red, green, blue))
    }
}

impl Color24 {
    pub const fn fg(self) -> Style {
        Style::new().fg_color(Some(Color::Rgb(self.0)))
    }

    pub const fn bg_on(self, style: Style) -> Style {
        style.bg_color(Some(Color::Rgb(self.0)))
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Hit {
    Tab(usize),
    Notice,
    Count(Count),
    Session,
}

#[derive(Clone, Default)]
pub struct Line {
    text: String,
    width: usize,
    runs: Vec<(Style, Range<usize>)>,
    hits: Vec<(Range<usize>, Hit)>,
}

impl Line {
    // --- [BUILD]

    /// Appends trusted control-character-free text with zero intermediate allocation.
    pub fn push_raw(mut self, style: Style, text: &str) -> Self {
        let start = self.text.len();
        self.text.push_str(text);
        self.width += if text.is_ascii() {
            text.len()
        } else {
            graphemes::display_width(text)
        };
        let end = self.text.len();
        self.run(style, start..end)
    }

    pub fn push(mut self, style: Style, text: impl fmt::Display) -> Self {
        let start = self.text.len();
        _ = fmt::write(&mut self.text, format_args!("{text}"));
        let added = self.text.get(start..).unwrap_or_default();
        if added.bytes().all(|byte| matches!(byte, 0x20..=0x7e)) {
            self.width += added.len();
        } else {
            let cleaned = graphemes::strip_control_characters(added);
            let added_width = graphemes::display_width(&cleaned);
            if let Cow::Owned(clean) = cleaned {
                self.text.truncate(start);
                self.text.push_str(&clean);
            }
            self.width += added_width;
        }
        let end = self.text.len();
        self.run(style, start..end)
    }

    fn run(mut self, style: Style, span: Range<usize>) -> Self {
        match self.runs.last_mut() {
            _ if span.is_empty() => {}
            Some((last, range)) if *last == style => range.end = span.end,
            _ => self.runs.push((style, span)),
        }
        self
    }

    pub fn gap(mut self, cells: usize) -> Self {
        let start = self.text.len();
        self.text.reserve(cells);
        self.text.extend(iter::repeat_n(' ', cells));
        self.width += cells;
        let end = self.text.len();
        self.run(Style::new(), start..end)
    }

    pub fn hit(self, hit: Hit, draw: impl FnOnce(Self) -> Self) -> Self {
        let start = self.text.len();
        let mut line = draw(self);
        let end = line.text.len();
        line.hits.push((start..end, hit));
        line
    }

    pub fn append(mut self, other: &Self) -> Self {
        let offset = self.text.len();
        let shift = |range: &Range<usize>| range.start + offset..range.end + offset;
        self.text.push_str(&other.text);
        self.width += other.width;
        self.hits
            .extend(other.hits.iter().map(|(range, hit)| (shift(range), *hit)));
        other
            .runs
            .iter()
            .fold(self, |line, (style, range)| line.run(*style, shift(range)))
    }

    /// Joins the visible parts with `gap` blank cells between neighbours.
    pub fn joined(gap: usize, parts: impl IntoIterator<Item = Self>) -> Self {
        parts
            .into_iter()
            .filter(|part| part.width() > 0)
            .fold(Self::default(), |line, part| {
                let lead = gap * usize::from(line.width() > 0);
                line.gap(lead).append(&part)
            })
    }

    pub fn compose(
        left: &Self,
        center: &Self,
        right: &Self,
        cols: usize,
        anchor: usize,
    ) -> Option<Self> {
        let (left_width, center_width) = (left.width(), center.width());
        let free = cols.checked_sub(left_width.checked_add(right.width())?)?;
        let lead = match center_width {
            0 => free,
            width => {
                let slack = free.checked_sub(width.checked_add(2)?)?;
                anchor
                    .checked_sub(left_width)
                    .filter(|lead| (1..=slack + 1).contains(lead))
                    .unwrap_or(slack / 2 + 1)
            }
        };
        let line = left
            .clone()
            .gap(lead)
            .append(center)
            .gap(free - lead - center_width)
            .append(right);
        (line.width() == cols).then_some(line)
    }

    // --- [FIT]

    pub fn background(self, color: Color24) -> Self {
        Self {
            runs: self
                .runs
                .into_iter()
                .map(|(style, range)| {
                    (
                        style
                            .get_bg_color()
                            .map_or_else(|| color.bg_on(style), |_| style),
                        range,
                    )
                })
                .collect(),
            ..self
        }
    }

    pub fn clip(mut self, cols: usize) -> Self {
        match (self.width > cols, cols.checked_sub(1)) {
            (false, _) => self,
            (true, None) => Self::default(),
            (true, Some(room)) => {
                let end = graphemes::prefix_within(&self.text, room).0.len();
                let style = self
                    .runs
                    .iter()
                    .find(|(_, range)| range.contains(&end))
                    .map_or_else(Style::new, |(style, _)| *style);
                self.text.truncate(end);
                self.width = graphemes::display_width(&self.text);
                self.runs.retain_mut(|(_, range)| {
                    range.end = range.end.min(end);
                    range.start < range.end
                });
                self.hits.retain_mut(|(range, _)| {
                    range.end = range.end.min(end);
                    range.start < range.end
                });
                self.push_raw(style, "…")
            }
        }
    }

    // --- [READ]

    pub const fn width(&self) -> usize {
        self.width
    }

    pub fn at(&self, column: usize) -> Option<Hit> {
        // Graphemes belong to the span containing their first byte
        let (offset, _) = graphemes::clusters(&self.text)
            .scan((0, 0), |(offset, col), (cluster, width)| {
                let start = *offset;
                *offset += cluster.len();
                *col += width;
                Some((start, *col))
            })
            .find(|&(_, end)| column < end)?;
        self.hits
            .iter()
            .find_map(|(range, hit)| range.contains(&offset).then_some(*hit))
    }

    pub fn ansi(&self) -> impl fmt::Display {
        fmt::from_fn(|out| {
            self.runs.iter().try_for_each(|(style, range)| {
                write!(
                    out,
                    "{}{}{}",
                    Reset.render(),
                    style.render(),
                    self.text.get(range.clone()).unwrap_or_default()
                )
            })?;
            write!(out, "{}", Reset.render())
        })
    }
}

// --- [OPERATIONS] ----------------------------------------------------------------------

pub fn shorten(text: &str, cols: usize) -> String {
    graphemes::truncate_end(&graphemes::strip_control_characters(text), cols, "…").into_owned()
}

pub fn typed(name: &str) -> &str {
    match name {
        "" => "_",
        name => name,
    }
}
