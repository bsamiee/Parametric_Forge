use std::{
    borrow::Cow,
    fmt::{self, Write as _},
    ops::Range,
};

use anstyle::{Color, Reset, RgbColor, Style};
use serde::Deserialize;
use thiserror::Error;
use zellij_tile::graphemes;

use crate::attention::Count;

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(try_from = "u32")]
pub struct Color24(RgbColor);

impl TryFrom<u32> for Color24 {
    type Error = ColorError;

    fn try_from(hex: u32) -> Result<Self, Self::Error> {
        let [high, red, green, blue] = hex.to_be_bytes();
        (high == 0)
            .then_some(Self(RgbColor(red, green, blue)))
            .ok_or(ColorError::OutOfRange(hex))
    }
}

impl Color24 {
    #[must_use]
    pub const fn fg(self) -> Style {
        Style::new().fg_color(Some(Color::Rgb(self.0)))
    }

    #[must_use]
    pub const fn bg_on(self, style: Style) -> Style {
        style.bg_color(Some(Color::Rgb(self.0)))
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Hit {
    Tab(usize),
    Notice,
    Count(Count),
    Session,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Line {
    text: String,
    runs: Vec<(Style, Range<usize>)>,
    hits: Vec<(Range<usize>, Hit)>,
}

impl Line {
    // --- [BUILD]

    pub fn push(&mut self, style: Style, text: impl fmt::Display) -> &mut Self {
        let start = self.text.len();
        let _ = write!(self.text, "{text}");
        let (_, written) = self.text.split_at(start);
        if let Cow::Owned(clean) = graphemes::strip_control_characters(written) {
            self.text.replace_range(start.., &clean);
        }
        let end = self.text.len();
        self.extend_run(style, start..end);
        self
    }

    fn extend_run(&mut self, style: Style, span: Range<usize>) {
        if span.is_empty() {
            return;
        }
        if let Some((_, range)) = self.runs.last_mut().filter(|(last, _)| *last == style) {
            range.end = span.end;
        } else {
            self.runs.push((style, span));
        }
    }

    pub fn gap(&mut self, cells: usize) -> &mut Self {
        self.push(Style::new(), format_args!("{:cells$}", ""))
    }

    pub fn hit(&mut self, hit: Hit, draw: impl FnOnce(&mut Self)) -> &mut Self {
        let start = self.text.len();
        draw(self);
        self.hits.push((start..self.text.len(), hit));
        self
    }

    pub fn append(&mut self, other: &Self) -> &mut Self {
        let offset = self.text.len();
        self.text.push_str(&other.text);
        for (style, range) in &other.runs {
            self.extend_run(*style, range.start + offset..range.end + offset);
        }
        self.hits.extend(
            other
                .hits
                .iter()
                .map(|(range, hit)| (range.start + offset..range.end + offset, *hit)),
        );
        self
    }

    #[must_use]
    pub fn compose(
        left: &Self,
        center: &Self,
        right: &Self,
        cols: usize,
        anchor: usize,
    ) -> Option<Self> {
        let left_width = left.width();
        let center_width = center.width();
        let free = cols.checked_sub(left_width.checked_add(right.width())?)?;
        let lead = if center_width == 0 {
            free
        } else {
            let slack = free.checked_sub(center_width.checked_add(2)?)?;
            anchor
                .checked_sub(left_width)
                .filter(|lead| *lead >= 1 && lead + center_width < free)
                .unwrap_or(slack / 2 + 1)
        };
        let mut line = left.clone();
        line.gap(lead)
            .append(center)
            .gap(free - lead - center_width)
            .append(right);
        (line.width() == cols).then_some(line)
    }

    // --- [FIT]

    #[must_use]
    pub fn background(mut self, color: Color24) -> Self {
        for (style, _) in &mut self.runs {
            if style.get_bg_color().is_none() {
                *style = color.bg_on(*style);
            }
        }
        self
    }

    #[must_use]
    pub fn clip(mut self, cols: usize) -> Self {
        if self.width() <= cols {
            return self;
        }
        let Some(room) = cols.checked_sub(1) else {
            return Self::default();
        };
        let (kept, _) = graphemes::prefix_within(&self.text, room);
        let end = kept.len();
        let style = self
            .runs
            .iter()
            .find(|(_, range)| range.contains(&end))
            .map_or_else(Style::new, |(style, _)| *style);
        self.text.truncate(end);
        self.runs.retain_mut(|(_, range)| {
            range.end = range.end.min(end);
            range.start < range.end
        });
        self.hits.retain(|(range, _)| range.end <= end);
        self.push(style, '…');
        self
    }

    // --- [READ]

    #[must_use]
    pub fn width(&self) -> usize {
        graphemes::display_width(&self.text)
    }

    pub fn runs(&self) -> impl DoubleEndedIterator<Item = (Style, &str)> {
        self.runs
            .iter()
            .filter_map(|(style, range)| self.text.get(range.clone()).map(|text| (*style, text)))
    }

    pub fn hits(&self) -> impl Iterator<Item = (Range<usize>, Hit)> + '_ {
        self.hits.iter().filter_map(|(range, hit)| {
            // A grapheme belongs to the span containing its first byte.
            let cells = self.column_at_or_after(range.start)..self.column_at_or_after(range.end);
            (!cells.is_empty()).then_some((cells, *hit))
        })
    }

    #[must_use]
    pub fn at(&self, column: usize) -> Option<Hit> {
        self.spans()
            .find(|&(_, end_col)| column < end_col)
            .and_then(|(offset, _)| {
                self.hits
                    .iter()
                    .find_map(|(range, hit)| range.contains(&offset).then_some(*hit))
            })
    }

    fn spans(&self) -> impl Iterator<Item = (usize, usize)> + '_ {
        graphemes::clusters(&self.text).scan((0usize, 0usize), |(offset, col), (cluster, width)| {
            let start_offset = *offset;
            *offset += cluster.len();
            *col += width;
            Some((start_offset, *col))
        })
    }

    fn column_at_or_after(&self, byte: usize) -> usize {
        self.spans()
            .take_while(|&(offset, _)| offset < byte)
            .last()
            .map_or(0, |(_, end_col)| end_col)
    }

    #[must_use]
    pub fn ansi(&self) -> impl fmt::Display + '_ {
        fmt::from_fn(|out| {
            for (style, run) in self.runs() {
                write!(out, "{}{}{run}", Reset.render(), style.render())?;
            }
            write!(out, "{}", Reset.render())
        })
    }
}

// --- [ERRORS] --------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, PartialEq, Eq, Error)]
pub enum ColorError {
    #[error("color 0x{0:08x} exceeds 24-bit RGB range")]
    OutOfRange(u32),
}

// --- [OPERATIONS] ----------------------------------------------------------------------

#[must_use]
pub fn shorten(text: &str, cols: usize) -> Cow<'_, str> {
    match graphemes::strip_control_characters(text) {
        Cow::Borrowed(clean) => graphemes::truncate_end(clean, cols, "…"),
        Cow::Owned(mut clean) => {
            let kept = match graphemes::truncate_end(&clean, cols, "…") {
                Cow::Borrowed(kept) => kept.len(),
                Cow::Owned(cut) => return Cow::Owned(cut),
            };
            clean.truncate(kept);
            Cow::Owned(clean)
        }
    }
}
