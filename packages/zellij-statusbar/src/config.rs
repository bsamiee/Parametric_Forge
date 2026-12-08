use std::collections::HashMap;

use serde::{Deserialize, Deserializer, de};
use zellij_tile::prelude::{
    AttentionSource, BlockedKind, InputMode, KeyWithModifier, PermissionType, actions::Action,
};

use crate::{
    attention::{Ask, Count},
    line::Color24,
};

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug, Deserialize)]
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
    pub const fn tone(&self, count: Count) -> Color24 {
        match count {
            Count::Failed => self.fail,
            Count::Working => self.run,
            Count::Idle => self.idle,
            Count::Command => self.subtle,
        }
    }
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Layer {
    pub mark: String,
    pub color: Color24,
    pub name: String,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Hint {
    pub key: String,
    pub word: String,
    pub keep: bool,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Group {
    pub layer: Option<Layer>,
    pub joined: bool,
    pub hints: Vec<Hint>,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Ribbon {
    pub chip: String,
    pub fill: Color24,
    pub label: Color24,
    pub note: Option<String>,
    pub groups: Vec<Group>,
    pub done: bool,
}

macro_rules! ribbons {
    ($($field:ident => $mode:ident),+ $(,)?) => {
        #[derive(Debug, Deserialize)]
        #[serde(deny_unknown_fields)]
        pub struct Ribbons {
            $($field: Ribbon,)+
        }

        impl Ribbons {
            #[must_use]
            pub const fn get(&self, mode: InputMode) -> &Ribbon {
                match mode {
                    $(InputMode::$mode => &self.$field,)+
                }
            }
        }
    };
}

ribbons! {
    normal => Normal,
    locked => Locked,
    resize => Resize,
    pane => Pane,
    tab => Tab,
    scroll => Scroll,
    entersearch => EnterSearch,
    search => Search,
    renametab => RenameTab,
    renamepane => RenamePane,
    session => Session,
    r#move => Move,
    prompt => Prompt,
    tmux => Tmux,
    renamesession => RenameSession,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct NextAsk {
    #[serde(deserialize_with = "key")]
    pub key: KeyWithModifier,
    pub word: String,
    pub pipe: String,
    #[serde(deserialize_with = "key")]
    pub chord: KeyWithModifier,
    pub modes: Vec<InputMode>,
    pub layer: Layer,
}

impl NextAsk {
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
        let normal = Action::SwitchToMode {
            input_mode: InputMode::Normal,
        };
        self.modes
            .iter()
            .map(|mode| (*mode, self.chord.clone(), vec![pipe.clone()]))
            .chain([(
                InputMode::Session,
                self.key.clone(),
                vec![pipe.clone(), normal],
            )])
            .collect()
    }
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct AskWords {
    pub kinds: HashMap<BlockedKind, String>,
    pub sources: HashMap<AttentionSource, String>,
    pub other: String,
}

impl AskWords {
    #[must_use]
    pub fn word(&self, ask: Ask) -> &str {
        ask.kind
            .and_then(|kind| self.kinds.get(&kind))
            .or_else(|| ask.source.and_then(|source| self.sources.get(&source)))
            .unwrap_or(&self.other)
    }
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Config {
    pub palette: Palette,
    pub legend: Vec<Layer>,
    pub next: NextAsk,
    pub done: Hint,
    pub ribbons: Ribbons,
    pub asks: AskWords,
    pub permissions: Vec<PermissionType>,
}

impl Config {
    /// Decodes the settings document the build embeds from `STATUSBAR_CONFIG`.
    ///
    /// # Errors
    ///
    /// Returns [`serde_json::Error`] when the document does not match [`Config`].
    pub fn embedded() -> Result<Self, serde_json::Error> {
        serde_json::from_str(include_str!(env!("STATUSBAR_CONFIG")))
    }
}

// --- [OPERATIONS] ----------------------------------------------------------------------

fn key<'de, D: Deserializer<'de>>(deserializer: D) -> Result<KeyWithModifier, D::Error> {
    let text = String::deserialize(deserializer)?;
    text.parse()
        .map_err(|error| de::Error::custom(format!("{text:?} is no Zellij key: {error}")))
}
