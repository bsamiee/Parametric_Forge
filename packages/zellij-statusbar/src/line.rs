use std::{
    borrow::Cow,
    fmt::{self, Write as _},
    iter,
    ops::Range,
};

use anstyle::{Color, Effects, Reset, RgbColor, Style};
use serde::Deserialize;
use strum::VariantArray;
use thiserror::Error;
use zellij_tile::graphemes;

// --- [ERRORS] --------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, PartialEq, Eq, Error)]
pub enum ColorError {
    #[error("color 0x{0:08x} exceeds 24-bit RGB range")]
    OutOfRange(u32),
}

// --- [TYPES] ---------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(try_from = "u32")]
pub struct Color24(RgbColor);

impl TryFrom<u32> for Color24 {
    type Error = ColorError;

    fn try_from(hex: u32) -> Result<Self, Self::Error> {
        if hex > 0x00FF_FFFF {
            return Err(ColorError::OutOfRange(hex));
        }
        let [_, red, green, blue] = hex.to_be_bytes();
        Ok(Self(RgbColor(red, green, blue)))
    }
}

impl Color24 {
    #[must_use]
    pub const fn into_color(self) -> Color {
        Color::Rgb(self.0)
    }

    #[must_use]
    pub const fn fg(self) -> Style {
        Style::new().fg_color(Some(self.into_color()))
    }

    #[must_use]
    pub const fn bg_on(self, style: Style) -> Style {
        style.bg_color(Some(self.into_color()))
    }

    #[must_use]
    pub const fn rgb(self) -> RgbColor {
        self.0
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, VariantArray)]
pub enum Count {
    Failed,
    Working,
    Idle,
    Command,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Hit {
    Tab(usize),
    Notice,
    Count(Count),
    Session,
}

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Line {
    runs: Vec<(Style, String)>,
    width: usize,
    hits: Vec<(Range<usize>, Hit)>,
}

impl Line {
    pub fn push_str(&mut self, style: Style, text: &str) -> &mut Self {
        if text.is_empty() {
            return self;
        }
        self.width += graphemes::display_width(text);
        match self.runs.last_mut() {
            Some((last, run)) if *last == style => run.push_str(text),
            Some(_) | None => self.runs.push((style, text.to_owned())),
        }
        self
    }

    pub fn push_char(&mut self, style: Style, glyph: char) -> &mut Self {
        let mut buf = [0_u8; 4];
        self.push_str(style, glyph.encode_utf8(&mut buf))
    }

    pub fn push_fmt(&mut self, style: Style, args: fmt::Arguments<'_>) -> &mut Self {
        if let Some((last, run)) = self.runs.last_mut()
            && *last == style
        {
            let before = run.len();
            let _ = run.write_fmt(args);
            if let Some(added) = run.get(before..) {
                self.width += graphemes::display_width(added);
            }
            return self;
        }
        let mut text = String::new();
        let _ = text.write_fmt(args);
        if !text.is_empty() {
            self.width += graphemes::display_width(&text);
            self.runs.push((style, text));
        }
        self
    }

    pub fn gap(&mut self, cells: usize) -> &mut Self {
        if cells == 0 {
            return self;
        }
        self.width += cells;
        let style = Style::new();
        match self.runs.last_mut() {
            Some((last, run)) if *last == style => run.extend(iter::repeat_n(' ', cells)),
            Some(_) | None => self
                .runs
                .push((style, iter::repeat_n(' ', cells).collect())),
        }
        self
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
            self.push_str(*style, text);
        }
        self
    }

    #[must_use]
    pub fn ground(mut self, color: Color24) -> Self {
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
        let mut out = Self {
            hits: self
                .hits
                .into_iter()
                .filter(|(range, _)| range.end <= room)
                .collect(),
            ..Self::default()
        };
        let mut last = Style::new();
        for (style, text) in &self.runs {
            let (kept, _) = graphemes::prefix_within(text, room.saturating_sub(out.width));
            last = *style;
            let full = kept.len() == text.len();
            out.push_str(*style, kept);
            if !full {
                break;
            }
        }
        out.push_char(last, '…');
        out
    }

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
    pub fn plain_text(&self) -> String {
        let mut out = String::new();
        for (_, text) in &self.runs {
            out.push_str(text);
        }
        out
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

// --- [OPERATIONS] ----------------------------------------------------------------------

#[must_use]
pub const fn with(style: Style, effects: Effects) -> Style {
    style.effects(style.get_effects().insert(effects))
}

#[must_use]
pub const fn bold(style: Style) -> Style {
    with(style, Effects::BOLD)
}

#[must_use]
pub const fn underline_if(style: Style, on: bool) -> Style {
    if on {
        with(style, Effects::DOTTED_UNDERLINE)
    } else {
        style
    }
}

#[must_use]
pub fn shorten(text: &str, cols: usize) -> Cow<'_, str> {
    match graphemes::strip_control_characters(text) {
        Cow::Borrowed(clean) => graphemes::truncate_end(clean, cols, "…"),
        Cow::Owned(clean) => Cow::Owned(graphemes::truncate_end(&clean, cols, "…").into_owned()),
    }
}

#[must_use]
pub fn compose(
    left: &Line,
    center: &Line,
    right: &Line,
    cols: usize,
    anchor: usize,
) -> Option<Line> {
    let free = cols.checked_sub(left.width.checked_add(right.width)?)?;
    let lead = if center.width == 0 {
        free
    } else {
        let slack = free.checked_sub(center.width.checked_add(2)?)?;
        let anchored = anchor
            .checked_sub(left.width)
            .filter(|lead| *lead >= 1 && lead + center.width < free);
        anchored.unwrap_or(slack / 2 + 1)
    };
    let mut out = left.clone();
    out.gap(lead)
        .append(center)
        .gap(free - lead - center.width)
        .append(right);
    Some(out)
}
