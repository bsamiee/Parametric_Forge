use std::collections::{BTreeMap, HashMap};

use serde::{Deserialize, Deserializer, de};
use strum::EnumString;
use thiserror::Error;
use zellij_tile::prelude::{
    AttentionSource, BlockedKind, InputMode, KeyWithModifier, PermissionType, actions::Action,
};

use crate::line::{Color24, Count};

// --- [ERRORS] --------------------------------------------------------------------------

#[derive(Debug, Error)]
pub enum DataError {
    #[error(transparent)]
    Decode(#[from] serde_json::Error),
}

#[derive(Debug, Clone, PartialEq, Eq, Error)]
pub enum SlotError {
    #[error("statusbar slot configuration is missing `role`")]
    MissingRole,
    #[error("statusbar slot `role` {found:?} must be \"top\" or \"bottom\"")]
    InvalidRole { found: String },
}

// --- [TYPES] ---------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, PartialEq, Eq, EnumString)]
#[strum(serialize_all = "lowercase")]
pub enum Role {
    Top,
    Bottom,
}

impl Role {
    /// Parses the bar role (`top` or `bottom`) from a Zellij slot configuration map.
    ///
    /// # Errors
    ///
    /// Returns [`SlotError::MissingRole`] when `"role"` is absent or
    /// [`SlotError::InvalidRole`] when its value is neither `"top"` nor `"bottom"`.
    pub fn from_slot_config(config: &BTreeMap<String, String>) -> Result<Self, SlotError> {
        let raw = config.get("role").ok_or(SlotError::MissingRole)?;
        raw.parse()
            .map_err(|_| SlotError::InvalidRole { found: raw.clone() })
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Face {
    pub glyph: &'static str,
    pub word: &'static str,
    pub tone: Color24,
}

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Palette {
    pub surface: Color24,
    pub fg: Color24,
    pub muted: Color24,
    pub subtle: Color24,
    pub selected: Color24,
    pub inverse: Color24,
    pub focus: Color24,
    pub session: Color24,
    pub run: Color24,
    pub idle: Color24,
    pub need: Color24,
    pub fail: Color24,
}

impl Palette {
    #[must_use]
    pub const fn face(self, count: Count) -> Face {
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

#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Layer {
    pub mark: String,
    pub color: Color24,
    pub name: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Hint {
    pub key: String,
    pub word: String,
    pub keep: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Group {
    pub layer: Option<Layer>,
    pub joined: bool,
    pub hints: Vec<Hint>,
}

#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Ribbon {
    pub chip: String,
    pub fill: Color24,
    pub label: Color24,
    pub note: Option<String>,
    pub groups: Vec<Group>,
    pub done: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Ribbons {
    pub normal: Ribbon,
    pub locked: Ribbon,
    pub resize: Ribbon,
    pub pane: Ribbon,
    pub tab: Ribbon,
    pub scroll: Ribbon,
    pub entersearch: Ribbon,
    pub search: Ribbon,
    pub renametab: Ribbon,
    pub renamepane: Ribbon,
    pub session: Ribbon,
    pub r#move: Ribbon,
    pub prompt: Ribbon,
    pub tmux: Ribbon,
    pub renamesession: Ribbon,
}

impl Ribbons {
    #[must_use]
    pub const fn get(&self, mode: InputMode) -> &Ribbon {
        match mode {
            InputMode::Normal => &self.normal,
            InputMode::Locked => &self.locked,
            InputMode::Resize => &self.resize,
            InputMode::Pane => &self.pane,
            InputMode::Tab => &self.tab,
            InputMode::Scroll => &self.scroll,
            InputMode::EnterSearch => &self.entersearch,
            InputMode::Search => &self.search,
            InputMode::RenameTab => &self.renametab,
            InputMode::RenamePane => &self.renamepane,
            InputMode::Session => &self.session,
            InputMode::Move => &self.r#move,
            InputMode::Prompt => &self.prompt,
            InputMode::Tmux => &self.tmux,
            InputMode::RenameSession => &self.renamesession,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Next {
    #[serde(deserialize_with = "deserialize_key")]
    pub key: KeyWithModifier,
    pub pipe: String,
    #[serde(deserialize_with = "deserialize_key")]
    pub chord: KeyWithModifier,
    pub modes: Vec<InputMode>,
    pub layer: Layer,
}

impl Next {
    #[must_use]
    pub fn rebinds(&self, plugin_id: u32) -> Vec<(InputMode, KeyWithModifier, Vec<Action>)> {
        let pipe = Action::KeybindPipe {
            name: Some(self.pipe.clone()),
            payload: None,
            args: None,
            plugin: None,
            plugin_id: Some(plugin_id),
            configuration: None,
            launch_new: false,
            skip_cache: false,
            floating: None,
            in_place: None,
            cwd: None,
            pane_title: None,
        };
        self.modes
            .iter()
            .map(|mode| (*mode, self.chord.clone(), vec![pipe.clone()]))
            .chain([(
                InputMode::Session,
                self.key.clone(),
                vec![
                    pipe.clone(),
                    Action::SwitchToMode {
                        input_mode: InputMode::Normal,
                    },
                ],
            )])
            .collect()
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Asks {
    pub kinds: HashMap<BlockedKind, String>,
    pub sources: HashMap<AttentionSource, String>,
    pub other: String,
}

impl Asks {
    #[must_use]
    pub fn word(&self, kind: Option<BlockedKind>, source: Option<AttentionSource>) -> &str {
        kind.and_then(|kind| self.kinds.get(&kind))
            .or_else(|| source.and_then(|source| self.sources.get(&source)))
            .map_or(self.other.as_str(), String::as_str)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Data {
    pub palette: Palette,
    pub legend: Vec<Layer>,
    pub next: Next,
    pub ribbons: Ribbons,
    pub asks: Asks,
    pub permissions: Vec<PermissionType>,
}

impl Data {
    /// Decodes the embedded JSON statusbar configuration.
    ///
    /// # Errors
    ///
    /// Returns [`DataError::Decode`] if the JSON is malformed, missing a required
    /// field (including any of the 15 mode ribbons), or contains an out-of-range color
    /// or invalid Zellij key specification.
    pub fn decode(text: &str) -> Result<Self, DataError> {
        Ok(serde_json::from_str(text)?)
    }
}

// --- [OPERATIONS] ----------------------------------------------------------------------

fn deserialize_key<'de, D: Deserializer<'de>>(
    deserializer: D,
) -> Result<KeyWithModifier, D::Error> {
    let text = String::deserialize(deserializer)?;
    text.parse()
        .map_err(|error| de::Error::custom(format!("{text:?} is no Zellij key: {error}")))
}
