#![deny(clippy::print_stdout, clippy::print_stderr)]

// --- [MODULES] -------------------------------------------------------------------------

mod census;
mod config;
mod line;
mod render;
mod state;

// --- [EXPORTS] -------------------------------------------------------------------------

pub use crate::{
    census::{
        Ask, AskQueue, Census, CensusDiff, Class, LABEL_COLS, Row, TerminalPaneId, classify, label,
    },
    config::{
        Asks, Data, DataError, Face, Group, Hint, Layer, Next, Palette, Ribbon, Ribbons, Role,
        SlotError,
    },
    line::{Color24, ColorError, Count, Hit, Line, bold, compose, shorten, underline_if, with},
    render::{ClientView, bottom, readout, session_label, top},
    state::{Bar, Effect, HOVER_TIMEOUT, Outcome},
};
