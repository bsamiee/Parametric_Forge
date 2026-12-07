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
    runs: Vec<(Style, String)>,
    width: usize,
    hits: Vec<(Range<usize>, Hit)>,
}

impl Line {
    // --- [BUILD]

    pub fn push(&mut self, style: Style, text: impl fmt::Display) -> &mut Self {
        if self.runs.last().is_none_or(|(last, _)| *last != style) {
            self.runs.push((style, String::new()));
        }
        if let Some((_, run)) = self.runs.last_mut() {
            let start = run.len();
            let _ = write!(run, "{text}");
            self.width += graphemes::display_width(run.get(start..).unwrap_or_default());
        }
        self.runs.pop_if(|(_, run)| run.is_empty());
        self
    }

    pub fn gap(&mut self, cells: usize) -> &mut Self {
        self.push(Style::new(), format_args!("{:cells$}", ""))
    }

    pub fn hit(&mut self, hit: Hit, draw: impl FnOnce(&mut Self)) -> &mut Self {
        let start = self.width;
        draw(self);
        self.hits.push((start..self.width, hit));
        self
    }

    pub fn append(&mut self, other: &Self) -> &mut Self {
        let offset = self.width;
        self.hits.extend(
            other
                .hits
                .iter()
                .map(|(range, hit)| (range.start + offset..range.end + offset, *hit)),
        );
        for (style, text) in &other.runs {
            self.push(*style, text);
        }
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
        let free = cols.checked_sub(left.width.checked_add(right.width)?)?;
        let lead = if center.width == 0 {
            free
        } else {
            let slack = free.checked_sub(center.width.checked_add(2)?)?;
            anchor
                .checked_sub(left.width)
                .filter(|lead| *lead >= 1 && lead + center.width < free)
                .unwrap_or(slack / 2 + 1)
        };
        let mut line = left.clone();
        line.gap(lead)
            .append(center)
            .gap(free - lead - center.width)
            .append(right);
        Some(line)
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
    pub fn clip(self, cols: usize) -> Self {
        if self.width <= cols {
            return self;
        }
        let Some(room) = cols.checked_sub(1) else {
            return Self::default();
        };
        let mut line = Self {
            hits: self
                .hits
                .into_iter()
                .filter(|(range, _)| range.end <= room)
                .collect(),
            ..Self::default()
        };
        let mut last = Style::new();
        for (style, text) in &self.runs {
            let (kept, _) = graphemes::prefix_within(text, room.saturating_sub(line.width));
            last = *style;
            line.push(*style, kept);
            if kept.len() < text.len() {
                break;
            }
        }
        line.push(last, '…');
        line
    }

    // --- [READ]

    #[must_use]
    pub const fn width(&self) -> usize {
        self.width
    }

    #[must_use]
    pub fn runs(&self) -> &[(Style, String)] {
        &self.runs
    }

    #[must_use]
    pub fn hits(&self) -> &[(Range<usize>, Hit)] {
        &self.hits
    }

    #[must_use]
    pub fn at(&self, column: usize) -> Option<Hit> {
        self.hits
            .iter()
            .find_map(|(range, hit)| range.contains(&column).then_some(*hit))
    }

    #[must_use]
    pub fn ansi(&self) -> impl fmt::Display + '_ {
        fmt::from_fn(|out| {
            for (style, run) in &self.runs {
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
        Cow::Owned(clean) => Cow::Owned(graphemes::truncate_end(&clean, cols, "…").into_owned()),
    }
}
