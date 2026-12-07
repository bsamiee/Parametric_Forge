use std::{
    collections::{BTreeMap, HashMap},
    time::{Duration, Instant},
};

use anstyle::{Effects, RgbColor, Style};
use proptest::prelude::*;
use rstest::rstest;
use serde_json::json;
use statusbar::{
    Ask, AskQueue, Bar, Census, CensusDiff, Class, ClientView, Color24, ColorError, Count, Data,
    DataError, Effect, HOVER_TIMEOUT, Hit, LABEL_COLS, Line, Outcome, Role, SlotError,
    TerminalPaneId, bold, bottom, classify, compose, label, readout, session_label, shorten, top,
};
use zellij_tile::{
    graphemes,
    prelude::{
        AttentionSource, AttentionStatus, BlockedKind, ClientInfo, Event, EventContext, EventType,
        InputMode, KeyWithModifier, ModeInfo, Mouse, PaneId, PaneInfo, PaneManifest,
        PermissionStatus, PermissionType, PipeMessage, PipeSource, RenderResponse, Slot, SlotId,
        SlotKind, TabInfo, actions::Action,
    },
};

// --- [ERRORS] --------------------------------------------------------------------------

#[derive(Debug, thiserror::Error)]
enum TestFailure {
    #[error(transparent)]
    Data(#[from] DataError),
    #[error(transparent)]
    Slot(#[from] SlotError),
    #[error(transparent)]
    Color(#[from] ColorError),
    #[error(transparent)]
    Json(#[from] serde_json::Error),
    #[error("missing expected hit {0:?} in rendered line: {1:?}")]
    MissingHit(Hit, String),
    #[error("missing expected compose result")]
    ComposeFailed,
    #[error("key parse failed: {0}")]
    KeyParse(String),
}

// --- [FIXTURES] ------------------------------------------------------------------------

const ALL_MODES: [InputMode; 15] = [
    InputMode::Normal,
    InputMode::Locked,
    InputMode::Resize,
    InputMode::Pane,
    InputMode::Tab,
    InputMode::Scroll,
    InputMode::EnterSearch,
    InputMode::Search,
    InputMode::RenameTab,
    InputMode::RenamePane,
    InputMode::Session,
    InputMode::Move,
    InputMode::Prompt,
    InputMode::Tmux,
    InputMode::RenameSession,
];

fn ribbons_json(hyper: &serde_json::Value, super_layer: &serde_json::Value) -> serde_json::Value {
    let simple = |chip: &str, fill: u32, done: bool, note: Option<&str>| {
        json!({
            "chip": chip,
            "fill": fill,
            "label": 0x0022_212C,
            "note": note,
            "groups": [{
                "layer": null,
                "joined": false,
                "hints": [
                    { "key": "h", "word": "focus", "keep": false },
                    { "key": "n", "word": "new", "keep": false }
                ]
            }],
            "done": done
        })
    };
    json!({
        "normal": {
            "chip": "NORMAL",
            "fill": 0x0045_4158,
            "label": 0x00F8_F8F2,
            "note": null,
            "groups": [
                {
                    "layer": hyper,
                    "joined": false,
                    "hints": [
                        { "key": "p", "word": "pane", "keep": false },
                        { "key": "t", "word": "tab", "keep": false },
                        { "key": "/", "word": "sheet", "keep": true }
                    ]
                },
                {
                    "layer": super_layer,
                    "joined": false,
                    "hints": [
                        { "key": "n", "word": "pane", "keep": false },
                        { "key": "f", "word": "float", "keep": false }
                    ]
                }
            ],
            "done": false
        },
        "locked": {
            "chip": "LOCKED",
            "fill": 0x00FF_5555,
            "label": 0x0022_212C,
            "note": null,
            "groups": [{
                "layer": hyper,
                "joined": true,
                "hints": [{ "key": "l", "word": "unlock", "keep": false }]
            }],
            "done": false
        },
        "resize": simple("RESIZE", 0x00FF_B86C, true, None),
        "pane": simple("PANE", 0x0080_FFEA, true, None),
        "tab": simple("TAB", 0x008A_FF80, true, None),
        "scroll": simple("SCROLL", 0x00FF_FF80, true, None),
        "entersearch": simple("FIND", 0x00FF_80BF, false, Some("type query")),
        "search": simple("SEARCH", 0x00FF_80BF, true, None),
        "renametab": simple("RENAME TAB", 0x008A_FF80, false, Some("type name")),
        "renamepane": simple("RENAME PANE", 0x0080_FFEA, false, Some("type name")),
        "session": simple("SESSION", 0x00BD_93F9, true, None),
        "move": simple("MOVE", 0x0095_80FF, true, None),
        "prompt": simple("PROMPT", 0x00FF_CA80, false, None),
        "tmux": simple("TMUX", 0x008B_E9FD, true, None),
        "renamesession": simple("RENAME SESSION", 0x00BD_93F9, false, Some("type name"))
    })
}

fn fixture_json() -> serde_json::Value {
    let hyper = json!({ "mark": "R⌘", "color": 0x00BD_93F9, "name": "hyper" });
    let super_layer = json!({ "mark": "R⌥", "color": 0x008B_E9FD, "name": "super" });
    json!({
        "palette": {
            "surface": 0x0022_212C,
            "fg": 0x00F8_F8F2,
            "muted": 0x0079_70A9,
            "subtle": 0x00B8_B2D6,
            "selected": 0x0045_4158,
            "inverse": 0x0022_212C,
            "focus": 0x0080_FFEA,
            "session": 0x00BD_93F9,
            "run": 0x008A_FF80,
            "idle": 0x008B_E9FD,
            "need": 0x00FF_B86C,
            "fail": 0x00FF_5555
        },
        "legend": [hyper, super_layer],
        "next": {
            "key": "n",
            "pipe": "next",
            "chord": "Super Alt Ctrl Shift n",
            "modes": [
                "normal", "pane", "tab", "resize", "move", "scroll", "search",
                "session", "entersearch", "renametab", "renamepane", "renamesession",
                "prompt", "tmux"
            ],
            "layer": hyper
        },
        "ribbons": ribbons_json(&hyper, &super_layer),
        "asks": {
            "kinds": {
                "Question": "question",
                "Permission": "permission",
                "Auth": "login"
            },
            "sources": {
                "Bell": "bell",
                "Notification": "notice",
                "Watch": "watch"
            },
            "other": "input"
        },
        "permissions": [
            "ReadApplicationState",
            "ChangeApplicationState",
            "RunActionsAsUser",
            "ReadPaneContents",
            "Reconfigure"
        ]
    })
}

fn fixture_data() -> Result<Data, TestFailure> {
    let text = serde_json::to_string(&fixture_json())?;
    Ok(Data::decode(&text)?)
}

fn make_slot(id: SlotId, role: Option<&str>, kind: SlotKind) -> Slot {
    let mut configuration = BTreeMap::new();
    if let Some(value) = role {
        configuration.insert("role".to_owned(), value.to_owned());
    }
    Slot {
        id,
        kind,
        configuration,
    }
}

fn make_tab(position: usize, name: &str, active: bool, needs_you: usize, failed: usize) -> TabInfo {
    let mut tab = TabInfo {
        position,
        tab_id: position,
        name: name.to_owned(),
        active,
        ..TabInfo::default()
    };
    tab.attention.counts.needs_you = needs_you;
    tab.attention.counts.failed = failed;
    tab
}

fn make_pane(id: u32, title: &str) -> PaneInfo {
    PaneInfo {
        id,
        title: title.to_owned(),
        ..PaneInfo::default()
    }
}

fn merge_json(base: &mut serde_json::Value, patch: &serde_json::Value) {
    if let (Some(base_map), Some(patch_map)) = (base.as_object_mut(), patch.as_object()) {
        for (key, val) in patch_map {
            match base_map.get_mut(key) {
                Some(existing) if existing.is_object() && val.is_object() => {
                    merge_json(existing, val);
                }
                _ => {
                    base_map.insert(key.clone(), val.clone());
                }
            }
        }
    }
}

fn pane_with_json(patch: &serde_json::Value) -> Result<PaneInfo, TestFailure> {
    let mut value = serde_json::to_value(PaneInfo::default())?;
    merge_json(&mut value, patch);
    Ok(serde_json::from_value(value)?)
}

fn manifest_of(entries: Vec<(usize, Vec<PaneInfo>)>) -> PaneManifest {
    let mut panes = HashMap::new();
    for (tab, list) in entries {
        panes.insert(tab, list);
    }
    PaneManifest { panes }
}

fn hit_column(line: &Line, target: Hit) -> Result<usize, TestFailure> {
    line.hits()
        .iter()
        .find_map(|(range, hit)| (*hit == target).then_some(range.start))
        .ok_or_else(|| TestFailure::MissingHit(target, line.plain_text()))
}

fn strip_sgr(ansi: &str) -> String {
    let mut out = String::with_capacity(ansi.len());
    let mut chars = ansi.chars().peekable();
    while let Some(ch) = chars.next() {
        if ch == '\x1b' && chars.peek() == Some(&'[') {
            let _ = chars.next();
            for seq in chars.by_ref() {
                if seq == 'm' {
                    break;
                }
            }
        } else {
            out.push(ch);
        }
    }
    out
}

fn unicode_text_strategy() -> impl Strategy<Value = String> {
    prop::collection::vec(
        prop_oneof![
            Just("a".to_owned()),
            Just("Z".to_owned()),
            Just(" ".to_owned()),
            Just("می\u{200C}خواهم".to_owned()),
            Just("ا\u{0654}ب\u{064E}".to_owned()),
            Just("日".to_owned()),
            Just("本".to_owned()),
            Just("👨\u{200D}👩\u{200D}👧".to_owned()),
            Just("❤\u{FE0F}".to_owned()),
            Just("\x1b".to_owned()),
            Just("\x07".to_owned()),
            Just("\u{2028}".to_owned()),
        ],
        0..20,
    )
    .prop_map(|parts| parts.concat())
}

fn clean_segment_strategy() -> impl Strategy<Value = String> {
    prop::collection::vec(
        prop_oneof![
            Just("a".to_owned()),
            Just("x".to_owned()),
            Just(" ".to_owned()),
            Just("می\u{200C}خواهم".to_owned()),
            Just("ا\u{0654}".to_owned()),
            Just("日".to_owned()),
            Just("👨\u{200D}👩\u{200D}👧".to_owned()),
            Just("❤\u{FE0F}".to_owned()),
        ],
        0..10,
    )
    .prop_map(|parts| parts.concat())
}

// --- [7.1]-[LINE_AND_UNICODE] ----------------------------------------------------------

#[rstest]
#[case::ascii_fits("build", 5, "build")]
#[case::ascii_exact_cut("abcdef", 5, "abcd…")]
#[case::cols_zero("abc", 0, "")]
#[case::cols_one("abc", 1, "…")]
#[case::cjk_wide_boundary("日本語", 4, "日…")]
#[case::persian_zwnj_preserved("می\u{200C}خواهم بنویسم", 9, "می\u{200C}خواهم …")]
#[case::persian_diacritics_combining("ا\u{0654}ب\u{064E}پ", 3, "ا\u{0654}ب\u{064E}پ")]
#[case::emoji_zwj_never_split("👨\u{200D}👩\u{200D}👧abc", 3, "👨\u{200D}👩\u{200D}👧…")]
#[case::vs16_emoji_width("❤\u{FE0F}abc", 3, "❤\u{FE0F}…")]
#[case::control_chars_stripped("a\x1b[31m\x07b\u{2028}c", 10, "a[31mbc")]
fn shorten_handles_unicode_persian_emoji_and_controls(
    #[case] input: &str,
    #[case] cols: usize,
    #[case] want: &str,
) {
    let got = shorten(input, cols);
    assert_eq!(got.as_ref(), want, "shorten({input:?}, {cols})");
    assert!(
        graphemes::display_width(&got) <= cols,
        "width exceeded cols={cols} for {input:?} -> {got:?}"
    );
}

#[rstest]
#[case::cols_zero(0, "", 0, None)]
#[case::cols_one(1, "…", 1, None)]
#[case::exact_fit(8, "ab日本語", 8, Some(Hit::Tab(0)))]
#[case::overflow_cuts_second_hit(5, "ab日…", 5, Some(Hit::Tab(0)))]
fn line_clip_respects_width_hits_and_style(
    #[case] cols: usize,
    #[case] want_plain: &str,
    #[case] want_width: usize,
    #[case] want_first_hit: Option<Hit>,
) -> Result<(), TestFailure> {
    let red = Color24::try_from(0x00FF_0000)?.fg();
    let blue = Color24::try_from(0x0000_00FF)?.fg();
    let mut line = Line::default();
    line.hit(Hit::Tab(0), |l| {
        l.push_str(red, "ab");
    })
    .hit(Hit::Notice, |l| {
        l.push_str(blue, "日本語");
    });

    let clipped = line.clip(cols);
    assert_eq!(clipped.plain_text(), want_plain, "cols={cols}");
    assert_eq!(clipped.width(), want_width, "cols={cols}");
    assert_eq!(clipped.at(0), want_first_hit, "cols={cols}");
    if cols == 5 {
        assert_eq!(clipped.at(3), None, "partial hit must be dropped on clip");
        assert_eq!(
            clipped.runs().last().map(|(style, _)| *style),
            Some(blue),
            "ellipsis inherits style of the truncated run"
        );
    }
    Ok(())
}

#[test]
fn line_clip_handles_vs16_emoji_and_persian_zwnj_without_overflow() -> Result<(), TestFailure> {
    let style = Color24::try_from(0x0080_FFEA)?.fg();
    let mut emoji_line = Line::default();
    emoji_line.push_str(style, "❤\u{FE0F}abc");
    let clipped_emoji = emoji_line.clip(3);
    assert_eq!(clipped_emoji.plain_text(), "❤\u{FE0F}…");
    assert_eq!(clipped_emoji.width(), 3);

    let mut persian_line = Line::default();
    persian_line.push_str(style, "می\u{200C}خواهم بنویسم");
    let clipped_persian = persian_line.clip(9);
    assert_eq!(clipped_persian.plain_text(), "می\u{200C}خواهم …");
    assert_eq!(clipped_persian.width(), 9);
    Ok(())
}

#[test]
fn compose_anchors_centers_translates_hits_and_rejects_overflow() -> Result<(), TestFailure> {
    let style = Style::new();
    let mut left = Line::default();
    left.hit(Hit::Tab(0), |l| {
        l.push_str(style, "LEFT");
    });
    let mut center = Line::default();
    center.hit(Hit::Notice, |l| {
        l.push_str(style, "! ask");
    });
    let mut right = Line::default();
    right.hit(Hit::Session, |l| {
        l.push_str(style, "RIGHT");
    });

    // Anchored center fits at column 8
    let anchored = compose(&left, &center, &right, 24, 8).ok_or(TestFailure::ComposeFailed)?;
    assert_eq!(anchored.width(), 24);
    assert_eq!(anchored.at(0), Some(Hit::Tab(0)));
    assert_eq!(anchored.at(8), Some(Hit::Notice));
    assert_eq!(anchored.at(19), Some(Hit::Session));

    // Anchor colliding with left falls back to centered slack
    let centered = compose(&left, &center, &right, 24, 2).ok_or(TestFailure::ComposeFailed)?;
    assert_eq!(centered.at(9), Some(Hit::Notice));

    // Empty center fills gap between left and right; exact fit succeeds, 1-cell overflow is None
    let exact = compose(&left, &Line::default(), &right, 9, 0).ok_or(TestFailure::ComposeFailed)?;
    assert_eq!(exact.plain_text(), "LEFTRIGHT");
    assert_eq!(exact.at(4), Some(Hit::Session));
    assert_eq!(compose(&left, &Line::default(), &right, 8, 0), None);
    Ok(())
}

#[proptest::property_test]
fn shorten_never_exceeds_cols_and_is_valid_grapheme_prefix(
    #[strategy = unicode_text_strategy()] text: String,
    #[strategy = 0_usize..=64] cols: usize,
) {
    let clean = graphemes::strip_control_characters(&text);
    let out = shorten(&text, cols);
    prop_assert!(
        graphemes::display_width(&out) <= cols,
        "width {} > cols {cols} for {text:?} -> {out:?}",
        graphemes::display_width(&out)
    );
    let prefix = out.strip_suffix('…').unwrap_or(&out);
    let clean_clusters: Vec<&str> = graphemes::clusters(&clean).map(|(c, _)| c).collect();
    let out_clusters: Vec<&str> = graphemes::clusters(prefix).map(|(c, _)| c).collect();
    prop_assert!(out_clusters.len() <= clean_clusters.len());
    prop_assert_eq!(
        out_clusters.as_slice(),
        clean_clusters.get(..out_clusters.len()).unwrap_or_default()
    );
}

#[proptest::property_test]
fn line_clip_never_exceeds_cols_and_hits_stay_in_bounds(
    #[strategy = prop::collection::vec(clean_segment_strategy(), 0..6)] segments: Vec<String>,
    #[strategy = 0_usize..=80] cols: usize,
) {
    let mut line = Line::default();
    for (idx, seg) in segments.iter().enumerate() {
        let style = if idx % 2 == 0 {
            Style::new()
        } else {
            bold(Style::new())
        };
        line.hit(Hit::Tab(idx), |l| {
            l.push_str(style, seg);
        });
    }
    let clipped = line.clip(cols);
    prop_assert!(clipped.width() <= cols);
    prop_assert_eq!(
        graphemes::display_width(&clipped.plain_text()),
        clipped.width()
    );
    for (range, _) in clipped.hits() {
        prop_assert!(range.end <= clipped.width());
    }
}

#[proptest::property_test]
fn line_ansi_resets_and_preserves_plain_text(
    #[strategy = prop::collection::vec(clean_segment_strategy(), 0..6)] segments: Vec<String>,
) {
    let mut line = Line::default();
    for (idx, seg) in segments.iter().enumerate() {
        let style = if idx % 2 == 0 {
            Style::new()
        } else {
            bold(Style::new())
        };
        line.push_str(style, seg);
    }
    let rendered = line.ansi().to_string();
    prop_assert!(rendered.ends_with("\x1b[0m"));
    prop_assert_eq!(strip_sgr(&rendered), line.plain_text());
}

// --- [7.2]-[SCHEMA_AND_CONFIG] ---------------------------------------------------------

#[rstest]
#[case::black(0x0000_0000, Ok(RgbColor(0x00, 0x00, 0x00)))]
#[case::white(0x00FF_FFFF, Ok(RgbColor(0xFF, 0xFF, 0xFF)))]
#[case::cyan(0x0080_FFEA, Ok(RgbColor(0x80, 0xFF, 0xEA)))]
#[case::overflow_one(0x0100_0000, Err(ColorError::OutOfRange(0x0100_0000)))]
#[case::overflow_max(u32::MAX, Err(ColorError::OutOfRange(u32::MAX)))]
fn color24_enforces_24_bit_bounds(#[case] raw: u32, #[case] want: Result<RgbColor, ColorError>) {
    let got = Color24::try_from(raw).map(Color24::rgb);
    assert_eq!(got, want, "raw=0x{raw:08x}");
}

#[test]
fn data_decode_validates_all_15_ribbons_and_live_env_data() -> Result<(), TestFailure> {
    let data = fixture_data()?;
    for mode in ALL_MODES {
        assert_ne!(data.ribbons.get(mode).chip, "", "mode={mode:?}");
    }
    assert_eq!(data.ribbons.get(InputMode::Move).chip, "MOVE");
    assert_eq!(
        data.ribbons.get(InputMode::RenameSession).chip,
        "RENAME SESSION"
    );

    if let Some(live) = option_env!("STATUSBAR_DATA")
        && let Ok(text) = std::fs::read_to_string(live)
    {
        let trimmed = text.trim();
        if !trimmed.is_empty() && trimmed != "{}" {
            let decoded = Data::decode(trimmed)?;
            for mode in ALL_MODES {
                assert_ne!(decoded.ribbons.get(mode).chip, "");
            }
        }
    }
    Ok(())
}

#[rstest]
#[case::missing_ribbon("missing_ribbon")]
#[case::unknown_field("unknown_field")]
#[case::invalid_key("invalid_key")]
#[case::invalid_color("invalid_color")]
fn data_decode_rejects_malformed_configs(#[case] mutation: &str) -> Result<(), TestFailure> {
    let mut doc = fixture_json();
    match mutation {
        "missing_ribbon" => {
            if let Some(ribbons) = doc
                .get_mut("ribbons")
                .and_then(serde_json::Value::as_object_mut)
            {
                ribbons.remove("renamesession");
            }
        }
        "unknown_field" => {
            if let Some(root) = doc.as_object_mut() {
                root.insert("unexpected".to_owned(), json!(true));
            }
        }
        "invalid_key" => {
            if let Some(next) = doc
                .get_mut("next")
                .and_then(serde_json::Value::as_object_mut)
            {
                next.insert("chord".to_owned(), json!("NotARealModifier z"));
            }
        }
        "invalid_color" => {
            if let Some(palette) = doc
                .get_mut("palette")
                .and_then(serde_json::Value::as_object_mut)
            {
                palette.insert("fg".to_owned(), json!(0x0100_0000_u32));
            }
        }
        _ => {}
    }
    let text = serde_json::to_string(&doc)?;
    assert!(
        matches!(Data::decode(&text), Err(DataError::Decode(_))),
        "mutation={mutation} must fail decode"
    );
    Ok(())
}

#[rstest]
#[case::top(Some("top"), Ok(Role::Top))]
#[case::bottom(Some("bottom"), Ok(Role::Bottom))]
#[case::missing(None, Err(SlotError::MissingRole))]
#[case::invalid(Some("left"), Err(SlotError::InvalidRole { found: "left".to_owned() }))]
fn role_from_slot_config_parses_or_refuses(
    #[case] role: Option<&str>,
    #[case] want: Result<Role, SlotError>,
) {
    let slot = make_slot(1, role, SlotKind::Pane);
    assert_eq!(Role::from_slot_config(&slot.configuration), want);
}

#[rstest]
#[case::kind_wins(Some(BlockedKind::Auth), Some(AttentionSource::Bell), "login")]
#[case::source_fallback(None, Some(AttentionSource::Watch), "watch")]
#[case::other_fallback(None, Some(AttentionSource::ShellCommand), "input")]
#[case::none_fallback(None, None, "input")]
fn asks_word_precedence(
    #[case] kind: Option<BlockedKind>,
    #[case] source: Option<AttentionSource>,
    #[case] want: &str,
) -> Result<(), TestFailure> {
    let data = fixture_data()?;
    assert_eq!(data.asks.word(kind, source), want);
    Ok(())
}

#[test]
fn next_rebinds_binds_all_modes_plus_session_key() -> Result<(), TestFailure> {
    let data = fixture_data()?;
    let rebinds = data.next.rebinds(42);
    assert_eq!(rebinds.len(), data.next.modes.len() + 1);

    let expected_pipe = Action::KeybindPipe {
        name: Some("next".to_owned()),
        payload: None,
        args: None,
        plugin: None,
        plugin_id: Some(42),
        configuration: None,
        launch_new: false,
        skip_cache: false,
        floating: None,
        in_place: None,
        cwd: None,
        pane_title: None,
    };

    let chord: KeyWithModifier = "Super Alt Ctrl Shift n"
        .parse()
        .map_err(|err| TestFailure::KeyParse(format!("{err}")))?;
    let key: KeyWithModifier = "n"
        .parse()
        .map_err(|err| TestFailure::KeyParse(format!("{err}")))?;

    for (mode, bind_key, actions) in rebinds.iter().take(data.next.modes.len()) {
        assert!(data.next.modes.contains(mode));
        assert_eq!(bind_key, &chord);
        assert_eq!(actions, std::slice::from_ref(&expected_pipe));
    }
    assert_eq!(
        rebinds.last(),
        Some(&(
            InputMode::Session,
            key,
            vec![
                expected_pipe,
                Action::SwitchToMode {
                    input_mode: InputMode::Normal,
                },
            ],
        ))
    );
    Ok(())
}

// --- [7.3]-[CLASSIFY_CENSUS_ASK_QUEUE] -------------------------------------------------

#[rstest]
#[case::plugin_ignored(
    json!({
        "is_plugin": true,
        "attention": { "status": "NeedsYou", "source": "Bell" }
    }),
    None
)]
#[case::muted_pane_ignored(
    json!({
        "attention": { "status": "NeedsYou", "muted": "Pane" }
    }),
    None
)]
#[case::muted_tab_ignored(
    json!({
        "attention": { "status": "Failed", "muted": "Tab" }
    }),
    None
)]
#[case::muted_session_ignored(
    json!({
        "attention": { "status": "Failed", "muted": "Session" }
    }),
    None
)]
#[case::needs_you_captures_kind_and_source(
    json!({
        "attention": {
            "status": "NeedsYou",
            "source": "Notification",
            "detail": { "kind": "Question" }
        }
    }),
    Some(Class::Ask(Ask {
        kind: Some(BlockedKind::Question),
        source: Some(AttentionSource::Notification),
    }))
)]
#[case::failed_maps_to_failed(
    json!({
        "attention": { "status": "Failed" }
    }),
    Some(Class::Tally(Count::Failed))
)]
#[case::working_root_agent(
    json!({
        "attention": { "status": "Working", "source": "ProgramStatus" },
        "program_status": [{ "id": null, "state": "Working", "updated_ms": 1 }]
    }),
    Some(Class::Tally(Count::Working))
)]
#[case::working_nested_session_ignored(
    json!({
        "nested_session_name": "inner",
        "attention": { "status": "Working", "source": "ProgramStatus" },
        "program_status": [{ "id": null, "state": "Working", "updated_ms": 1 }]
    }),
    None
)]
#[case::working_non_root_program_ignored(
    json!({
        "attention": { "status": "Working", "source": "ProgramStatus" },
        "program_status": [{ "id": "subtask", "state": "Working", "updated_ms": 1 }]
    }),
    None
)]
#[case::working_shell_command(
    json!({
        "attention": { "status": "Working", "source": "ShellCommand" }
    }),
    Some(Class::Tally(Count::Command))
)]
#[case::working_foreground_process(
    json!({
        "attention": { "status": "Working", "source": "ForegroundProcess" }
    }),
    Some(Class::Tally(Count::Command))
)]
#[case::working_command_pane(
    json!({
        "attention": { "status": "Working", "source": "CommandPane" }
    }),
    Some(Class::Tally(Count::Command))
)]
#[case::working_bell_ignored(
    json!({
        "attention": { "status": "Working", "source": "Bell" }
    }),
    None
)]
#[case::idle_root_agent(
    json!({
        "attention": { "status": "Idle" },
        "program_status": [{ "id": null, "state": "Idle", "updated_ms": 1 }]
    }),
    Some(Class::Tally(Count::Idle))
)]
#[case::idle_non_agent_ignored(
    json!({
        "attention": { "status": "Idle" }
    }),
    None
)]
fn classify_partitions(
    #[case] patch: serde_json::Value,
    #[case] want: Option<Class>,
) -> Result<(), TestFailure> {
    let pane = pane_with_json(&patch)?;
    assert_eq!(classify(&pane), want);
    Ok(())
}

#[rstest]
#[case::running_wins(
    json!({
        "title": "shell",
        "command_state": {
            "running": { "command": { "text": "cargo test", "source": "Shell" }, "started_ms": 1 },
            "last": { "result": "Failed", "ended_ms": 1, "command": { "text": "old cmd", "source": "Shell" } }
        }
    }),
    "cargo test"
)]
#[case::last_over_title(
    json!({
        "title": "shell",
        "command_state": {
            "last": { "result": "Failed", "ended_ms": 1, "command": { "text": "nix build", "source": "Shell" } }
        }
    }),
    "nix build"
)]
#[case::title_fallback_and_truncate(
    json!({
        "title": "012345678901234567890123456789"
    }),
    "01234567890123456789012…"
)]
fn label_precedence_and_truncation(
    #[case] patch: serde_json::Value,
    #[case] want: &str,
) -> Result<(), TestFailure> {
    let pane = pane_with_json(&patch)?;
    let got = label(&pane);
    assert_eq!(got, want);
    assert!(graphemes::display_width(&got) <= LABEL_COLS);
    Ok(())
}

#[test]
fn ask_queue_preserves_fifo_and_appends_simultaneous_by_tab_and_id() -> Result<(), TestFailure> {
    let ask_pane = |id: u32| -> Result<PaneInfo, TestFailure> {
        pane_with_json(&json!({
            "id": id,
            "attention": { "status": "NeedsYou", "source": "Bell" }
        }))
    };
    let mut queue = AskQueue::new();

    // Pane 10 asks first on tab 1
    let c1 = Census::from(&manifest_of(vec![(1, vec![ask_pane(10)?])]));
    queue.reconcile(c1.rows());
    assert_eq!(queue.ids(), &[TerminalPaneId(10)]);

    // Pane 2 asks second on tab 0 -> order remains [10, 2]
    let c2 = Census::from(&manifest_of(vec![
        (0, vec![ask_pane(2)?]),
        (1, vec![ask_pane(10)?]),
    ]));
    queue.reconcile(c2.rows());
    assert_eq!(queue.ids(), &[TerminalPaneId(10), TerminalPaneId(2)]);

    // Pane 10 clears -> [2]
    let c3 = Census::from(&manifest_of(vec![(0, vec![ask_pane(2)?])]));
    queue.reconcile(c3.rows());
    assert_eq!(queue.ids(), &[TerminalPaneId(2)]);

    // Panes 5 (tab 1) and 3 (tab 0) ask simultaneously -> appended in (tab, id) order [2, 3, 5]
    let c4 = Census::from(&manifest_of(vec![
        (0, vec![ask_pane(2)?, ask_pane(3)?]),
        (1, vec![ask_pane(5)?]),
    ]));
    queue.reconcile(c4.rows());
    assert_eq!(
        queue.ids(),
        &[TerminalPaneId(2), TerminalPaneId(3), TerminalPaneId(5)]
    );
    Ok(())
}

#[test]
fn census_diff_distinguishes_unchanged_focus_only_and_visible_changed() {
    let mut p1 = make_pane(1, "shell");
    p1.is_focused = true;
    let mut p2 = make_pane(2, "shell");
    p2.is_focused = false;
    let base = Census::from(&manifest_of(vec![(0, vec![p1.clone(), p2.clone()])]));
    let same = Census::from(&manifest_of(vec![(0, vec![p1.clone(), p2.clone()])]));
    assert_eq!(base.diff(&same), CensusDiff::Unchanged);

    p1.is_focused = false;
    p2.is_focused = true;
    let focus_moved = Census::from(&manifest_of(vec![(0, vec![p1.clone(), p2.clone()])]));
    assert_eq!(base.diff(&focus_moved), CensusDiff::FocusOnly);

    p2.attention.status = AttentionStatus::Failed;
    let visible = Census::from(&manifest_of(vec![(0, vec![p1, p2])]));
    assert_eq!(base.diff(&visible), CensusDiff::VisibleChanged);
}

// --- [7.4]-[RENDERING] -----------------------------------------------------------------

#[rstest]
#[case::rename_session_verbatim(
    "my-very-long-session-name",
    InputMode::RenameSession,
    true,
    "my-very-long-session-name"
)]
#[case::rename_session_empty("", InputMode::RenameSession, false, "_")]
#[case::normal_full("my-very-long-session-name", InputMode::Normal, false, "MY-VERY-LON…")]
#[case::normal_short("my-very-long-session-name", InputMode::Normal, true, "MY…")]
fn session_label_modes(
    #[case] session: &str,
    #[case] mode: InputMode,
    #[case] short: bool,
    #[case] want: &str,
) {
    assert_eq!(session_label(session, mode, short).as_ref(), want);
}

#[rstest]
#[case::rename_tab_named(InputMode::RenameTab, "custom", "[1 custom]")]
#[case::rename_tab_empty(InputMode::RenameTab, "", "[1 _]")]
#[case::normal_tab(InputMode::Normal, "custom", "[1]")]
fn top_bar_renders_rename_tab_inline(
    #[case] mode: InputMode,
    #[case] name: &str,
    #[case] want_token: &str,
) -> Result<(), TestFailure> {
    let data = fixture_data()?;
    let tabs = [make_tab(0, name, true, 0, 0)];
    let line = top(
        &data,
        &Census::new_empty(),
        &AskQueue::new(),
        ClientView {
            mode,
            session: "main",
            tabs: &tabs,
            hover: None,
        },
        80,
    );
    assert!(
        line.plain_text().contains(want_token),
        "rendered={:?}",
        line.plain_text()
    );
    Ok(())
}

#[rstest]
#[case::wide(140, "! question", "MY-LONG-SES…", false)]
#[case::medium_drop_word(46, "!", "MY-LONG-SES…", false)]
#[case::narrow_short_session(35, "!", "MY…", false)]
#[case::tight_fold_tabs(30, "!", "MY…", true)]
#[case::extreme_clip(12, "", "", true)]
fn top_bar_density_cascade(
    #[case] cols: usize,
    #[case] want_notice: &str,
    #[case] want_session: &str,
    #[case] expect_fold_or_clip: bool,
) -> Result<(), TestFailure> {
    let data = fixture_data()?;
    let tabs = [
        make_tab(0, "t1", true, 0, 0),
        make_tab(1, "t2", false, 0, 0),
        make_tab(2, "t3", false, 0, 0),
        make_tab(3, "t4", false, 1, 0),
    ];
    let ask = pane_with_json(&json!({
        "id": 7,
        "attention": {
            "status": "NeedsYou",
            "detail": { "kind": "Question" }
        }
    }))?;
    let census = Census::from(&manifest_of(vec![(3, vec![ask])]));
    let mut asks = AskQueue::new();
    asks.reconcile(census.rows());

    let line = top(
        &data,
        &census,
        &asks,
        ClientView {
            mode: InputMode::Normal,
            session: "my-long-session",
            tabs: &tabs,
            hover: None,
        },
        cols,
    );
    assert!(line.width() <= cols, "width {} > {cols}", line.width());
    let plain = line.plain_text();
    if !want_notice.is_empty() {
        assert!(plain.contains(want_notice), "cols={cols} plain={plain:?}");
    }
    if !want_session.is_empty() {
        assert!(plain.contains(want_session), "cols={cols} plain={plain:?}");
    }
    if expect_fold_or_clip {
        assert!(plain.contains('…'), "cols={cols} plain={plain:?}");
    }
    Ok(())
}

#[test]
fn top_bar_tab_attention_markers_and_single_fold_ellipsis() -> Result<(), TestFailure> {
    let data = fixture_data()?;
    let tabs = [
        make_tab(0, "a", true, 0, 0),
        make_tab(1, "b", false, 0, 0),
        make_tab(2, "c", false, 0, 0),
        make_tab(3, "d", false, 1, 1), // needs_you beats failed -> blinking !
        make_tab(4, "e", false, 0, 1), // failed only -> non-blinking x
    ];
    let wide = top(
        &data,
        &Census::new_empty(),
        &AskQueue::new(),
        ClientView {
            mode: InputMode::Normal,
            session: "work",
            tabs: &tabs,
            hover: None,
        },
        100,
    );
    assert!(wide.plain_text().contains("4!"));
    assert!(wide.plain_text().contains("5x"));
    let has_blink_bang = wide
        .runs()
        .iter()
        .any(|(style, text)| text.contains('!') && style.get_effects().contains(Effects::BLINK));
    let has_non_blink_x = wide
        .runs()
        .iter()
        .any(|(style, text)| text.contains('x') && !style.get_effects().contains(Effects::BLINK));
    assert!(has_blink_bang, "needs_you marker must blink");
    assert!(has_non_blink_x, "failed marker must not blink");

    // Force folding: keeps [1], 4!, 5x and collapses tabs 2 & 3 into a single '…'
    let folded = top(
        &data,
        &Census::new_empty(),
        &AskQueue::new(),
        ClientView {
            mode: InputMode::Normal,
            session: "long-session-name",
            tabs: &tabs,
            hover: None,
        },
        30,
    );
    let plain = folded.plain_text();
    assert!(plain.contains("[1]"), "plain={plain:?}");
    assert!(plain.contains("4!"), "plain={plain:?}");
    assert!(plain.contains("5x"), "plain={plain:?}");
    assert_eq!(plain.matches(" …").count(), 1, "plain={plain:?}");
    Ok(())
}

fn sample_alert_state() -> Result<(Data, [TabInfo; 2], Census, AskQueue), TestFailure> {
    let data = fixture_data()?;
    let tabs = [
        make_tab(0, "Tab #1", true, 0, 0),
        make_tab(1, "build", false, 1, 1),
    ];
    let ask_pane = pane_with_json(&json!({
        "id": 10,
        "attention": { "status": "NeedsYou", "detail": { "kind": "Permission" } }
    }))?;
    let fail_pane = pane_with_json(&json!({
        "id": 11,
        "title": "zsh",
        "attention": { "status": "Failed" },
        "command_state": {
            "last": { "result": "Failed", "ended_ms": 1, "command": { "text": "cargo check", "source": "Shell" } }
        }
    }))?;
    let census = Census::from(&manifest_of(vec![(1, vec![ask_pane, fail_pane])]));
    let mut asks = AskQueue::new();
    asks.reconcile(census.rows());
    Ok((data, tabs, census, asks))
}

#[test]
fn readout_renders_tab_count_and_session_details() -> Result<(), TestFailure> {
    let (data, tabs, census, asks) = sample_alert_state()?;
    let view = |hover| ClientView {
        mode: InputMode::Normal,
        session: "dev",
        tabs: &tabs,
        hover: Some(hover),
    };

    assert_eq!(
        readout(&data, &census, &asks, view(Hit::Tab(0)), Hit::Tab(0)).plain_text(),
        "tab 1"
    );
    assert_eq!(
        readout(&data, &census, &asks, view(Hit::Tab(1)), Hit::Tab(1)).plain_text(),
        "tab 2 · build · permission · failed"
    );
    assert_eq!(
        readout(
            &data,
            &census,
            &asks,
            view(Hit::Count(Count::Failed)),
            Hit::Count(Count::Failed)
        )
        .plain_text(),
        "failed · cargo check tab 2"
    );
    assert_eq!(
        readout(
            &data,
            &census,
            &asks,
            view(Hit::Count(Count::Working)),
            Hit::Count(Count::Working)
        )
        .plain_text(),
        "working · none"
    );
    assert_eq!(
        readout(&data, &census, &asks, view(Hit::Session), Hit::Session).plain_text(),
        "session dev · 2 tabs · 2 panes"
    );
    Ok(())
}

#[test]
fn bottom_bar_renders_normal_locked_submodes_and_hover_override() -> Result<(), TestFailure> {
    let (data, tabs, census, asks) = sample_alert_state()?;
    let draw = |mode, hover, cols| {
        bottom(
            &data,
            &census,
            &asks,
            ClientView {
                mode,
                session: "dev",
                tabs: &tabs,
                hover,
            },
            cols,
        )
        .plain_text()
    };

    let normal_plain = draw(InputMode::Normal, None, 140);
    assert!(normal_plain.contains("R⌘ n next"), "plain={normal_plain:?}");
    assert!(
        normal_plain.contains("R⌘ hyper · R⌥ super"),
        "plain={normal_plain:?}"
    );

    let hovered_normal = draw(InputMode::Normal, Some(Hit::Notice), 140);
    assert!(hovered_normal.contains("permission · tab 2"));
    assert!(!hovered_normal.contains("R⌘ hyper"));

    let locked = draw(InputMode::Locked, Some(Hit::Notice), 140);
    assert!(locked.contains("R⌘l unlock"));
    assert!(locked.contains("R⌘ hyper · R⌥ super"));
    assert!(!locked.contains("R⌘ n"));
    assert!(!locked.contains("permission"));

    assert!(draw(InputMode::Pane, None, 100).contains("⏎ done"));

    let rename_mode = draw(InputMode::RenameSession, None, 100);
    assert!(rename_mode.contains("type name"));
    assert!(!rename_mode.contains("⏎ done"));

    let narrow_normal = draw(InputMode::Normal, None, 45);
    assert!(
        narrow_normal.contains("/ sheet"),
        "narrow={narrow_normal:?}"
    );
    Ok(())
}

#[proptest::property_test]
fn render_top_and_bottom_never_exceed_cols_for_all_modes(
    #[strategy = 0_usize..ALL_MODES.len()] mode_idx: usize,
    #[strategy = 0_usize..=200] cols: usize,
    #[strategy = clean_segment_strategy()] session: String,
    #[strategy = any::<bool>()] has_hover: bool,
) {
    let Ok(data) = fixture_data() else {
        prop_assert!(false, "fixture_data decode failed");
        return Ok(());
    };
    let mode = ALL_MODES
        .get(mode_idx)
        .copied()
        .unwrap_or(InputMode::Normal);
    let tabs = [
        make_tab(0, "main", true, 0, 0),
        make_tab(1, "می\u{200C}خواهم", false, 1, 0),
        make_tab(2, "tests", false, 0, 1),
    ];
    let Ok(ask_pane) = pane_with_json(&json!({
        "id": 9,
        "attention": { "status": "NeedsYou", "detail": { "kind": "Question" } }
    })) else {
        prop_assert!(false, "pane_with_json failed");
        return Ok(());
    };
    let census = Census::from(&manifest_of(vec![(1, vec![ask_pane])]));
    let mut asks = AskQueue::new();
    asks.reconcile(census.rows());
    let view = ClientView {
        mode,
        session: &session,
        tabs: &tabs,
        hover: has_hover.then_some(Hit::Notice),
    };

    let t = top(&data, &census, &asks, view, cols);
    let b = bottom(&data, &census, &asks, view, cols);
    prop_assert!(
        t.width() <= cols,
        "top width {} > {cols} in {mode:?}",
        t.width()
    );
    prop_assert!(
        b.width() <= cols,
        "bottom width {} > {cols} in {mode:?}",
        b.width()
    );
}

// --- [7.5]-[STATE_MACHINE_AND_LIFECYCLE] -----------------------------------------------

#[test]
fn init_effects_subscribes_to_initial_keybinds_and_requests_permissions() -> Result<(), TestFailure>
{
    let data = fixture_data()?;
    let bar = Bar::new(data);
    let effects = bar.init_effects();
    assert_eq!(
        effects,
        vec![
            Effect::RequestPermissions(vec![
                PermissionType::ReadApplicationState,
                PermissionType::ChangeApplicationState,
                PermissionType::RunActionsAsUser,
                PermissionType::ReadPaneContents,
                PermissionType::Reconfigure,
            ]),
            Effect::Subscribe(vec![
                EventType::ModeUpdate,
                EventType::InitialKeybinds,
                EventType::TabUpdate,
                EventType::PaneUpdate,
                EventType::ListClients,
                EventType::Mouse,
                EventType::Timer,
                EventType::PermissionRequestResult,
            ]),
        ]
    );
    Ok(())
}

#[test]
fn pipe_protocol_explicit_sole_client_multi_client_and_unknown_pipe() -> Result<(), TestFailure> {
    let data = fixture_data()?;
    let mut bar = Bar::new(data);
    let t0 = Instant::now();
    let ask = pane_with_json(&json!({
        "id": 10,
        "attention": { "status": "NeedsYou", "source": "Bell" }
    }))?;
    let _ = bar.update(
        Event::PaneUpdate(manifest_of(vec![(0, vec![ask])])),
        EventContext::default(),
        t0,
    );
    // Attach client 1
    let _ = bar.update(
        Event::ModeUpdate(ModeInfo {
            mode: InputMode::Normal,
            session_name: Some("dev".to_owned()),
            ..ModeInfo::default()
        }),
        EventContext {
            slot_id: None,
            client_id: Some(1),
        },
        t0,
    );

    let next_msg = PipeMessage::new(PipeSource::Keybind, "next", &None, &None, false);
    let other_msg = PipeMessage::new(PipeSource::Keybind, "other", &None, &None, false);

    // Non-matching pipe emits zero effects
    assert_eq!(
        bar.pipe(
            &other_msg,
            EventContext {
                slot_id: None,
                client_id: Some(1)
            }
        ),
        Outcome::default()
    );

    // Explicit client_id focuses asking pane
    assert_eq!(
        bar.pipe(
            &next_msg,
            EventContext {
                slot_id: None,
                client_id: Some(1)
            }
        ),
        Outcome {
            render: RenderResponse::Nothing,
            effects: vec![Effect::FocusTerminalPane(TerminalPaneId(10))],
        }
    );

    // Broadcast (client_id: None) resolves sole client
    assert_eq!(
        bar.pipe(&next_msg, EventContext::default()),
        Outcome {
            render: RenderResponse::Nothing,
            effects: vec![Effect::FocusTerminalPane(TerminalPaneId(10))],
        }
    );

    // Attach client 2 -> broadcast is now ambiguous and does nothing
    let _ = bar.update(
        Event::ModeUpdate(ModeInfo {
            mode: InputMode::Normal,
            session_name: Some("dev".to_owned()),
            ..ModeInfo::default()
        }),
        EventContext {
            slot_id: None,
            client_id: Some(2),
        },
        t0,
    );
    assert_eq!(
        bar.pipe(&next_msg, EventContext::default()),
        Outcome::default()
    );
    Ok(())
}

#[test]
fn click_cycles_away_from_focused_and_dispatches_tab_and_session() -> Result<(), TestFailure> {
    let data = fixture_data()?;
    let mut bar = Bar::new(data);
    let t0 = Instant::now();
    let slot_effects = bar.slot_added(&make_slot(1, Some("top"), SlotKind::Pane))?;
    assert_eq!(slot_effects, vec![Effect::SetSelectable(false)]);

    let ask10 = pane_with_json(&json!({
        "id": 10,
        "attention": { "status": "NeedsYou", "source": "Bell" }
    }))?;
    let ask20 = pane_with_json(&json!({
        "id": 20,
        "attention": { "status": "NeedsYou", "source": "Bell" }
    }))?;
    let _ = bar.update(
        Event::PaneUpdate(manifest_of(vec![(0, vec![ask10.clone(), ask20])])),
        EventContext::default(),
        t0,
    );
    let _ = bar.update(
        Event::TabUpdate(vec![make_tab(0, "one", true, 2, 0)]),
        EventContext {
            slot_id: None,
            client_id: Some(1),
        },
        t0,
    );
    let _ = bar.update(
        Event::ListClients(vec![ClientInfo::new(
            1,
            PaneId::Terminal(10),
            String::new(),
            true,
        )]),
        EventContext::default(),
        t0,
    );

    let line = bar.render(100, 1, 1).clone();
    let notice_col = hit_column(&line, Hit::Notice)?;
    let tab_col = hit_column(&line, Hit::Tab(0))?;
    let session_col = hit_column(&line, Hit::Session)?;
    let ctx = EventContext {
        slot_id: Some(1),
        client_id: Some(1),
    };

    // Focused on 10, asks are [10, 20] -> skips 10, focuses 20
    assert_eq!(
        bar.update(Event::Mouse(Mouse::LeftClick(0, notice_col)), ctx, t0),
        Outcome {
            render: RenderResponse::Nothing,
            effects: vec![Effect::FocusTerminalPane(TerminalPaneId(20))],
        }
    );

    // Only [10] asks while focused on 10 -> still focuses 10
    let _ = bar.update(
        Event::PaneUpdate(manifest_of(vec![(0, vec![ask10])])),
        EventContext::default(),
        t0,
    );
    assert_eq!(
        bar.update(Event::Mouse(Mouse::LeftClick(0, notice_col)), ctx, t0),
        Outcome {
            render: RenderResponse::Nothing,
            effects: vec![Effect::FocusTerminalPane(TerminalPaneId(10))],
        }
    );

    // Tab click -> SwitchTab(1); Session click -> ToggleSessionCard
    assert_eq!(
        bar.update(Event::Mouse(Mouse::LeftClick(0, tab_col)), ctx, t0),
        Outcome {
            render: RenderResponse::Nothing,
            effects: vec![Effect::SwitchTab(1)],
        }
    );
    assert_eq!(
        bar.update(Event::Mouse(Mouse::LeftClick(0, session_col)), ctx, t0),
        Outcome {
            render: RenderResponse::Nothing,
            effects: vec![Effect::RunAction(Box::new(Action::ToggleSessionCard))],
        }
    );
    Ok(())
}

#[test]
fn highlight_diffing_focus_only_no_redraw_and_disconnect_rehighlights() -> Result<(), TestFailure> {
    let data = fixture_data()?;
    let mut bar = Bar::new(data);
    let t0 = Instant::now();

    let mut quiet = make_pane(1, "shell");
    quiet.is_focused = true;
    let mut asking = pane_with_json(&json!({
        "id": 2,
        "attention": { "status": "NeedsYou", "source": "Bell" }
    }))?;
    asking.is_focused = false;

    // Initial PaneUpdate unhighlights quiet pane 1, highlights asking pane 2
    let first = bar.update(
        Event::PaneUpdate(manifest_of(vec![(0, vec![quiet.clone(), asking.clone()])])),
        EventContext::default(),
        t0,
    );
    assert_eq!(
        first,
        Outcome {
            render: RenderResponse::All,
            effects: vec![
                Effect::HighlightPanes {
                    highlight: vec![PaneId::Terminal(2)],
                    unhighlight: vec![PaneId::Terminal(1)],
                },
                Effect::ListClients,
            ],
        }
    );

    // Focus-only PaneUpdate does NOT redraw, only requests ListClients
    quiet.is_focused = false;
    asking.is_focused = true;
    let focus_only = bar.update(
        Event::PaneUpdate(manifest_of(vec![(0, vec![quiet, asking])])),
        EventContext::default(),
        t0,
    );
    assert_eq!(
        focus_only,
        Outcome {
            render: RenderResponse::Nothing,
            effects: vec![Effect::ListClients],
        }
    );

    // ListClients reports client 7 focused on asking pane 2 -> unhighlights pane 2
    let focused = bar.update(
        Event::ListClients(vec![ClientInfo::new(
            7,
            PaneId::Terminal(2),
            String::new(),
            true,
        )]),
        EventContext::default(),
        t0,
    );
    assert_eq!(
        focused,
        Outcome {
            render: RenderResponse::Nothing,
            effects: vec![Effect::HighlightPanes {
                highlight: Vec::new(),
                unhighlight: vec![PaneId::Terminal(2)],
            }],
        }
    );

    // Client 7 disconnects -> removes focus[7] and immediately re-highlights pane 2!
    let disconnected = bar.client_disconnected(7);
    assert_eq!(
        disconnected,
        vec![Effect::HighlightPanes {
            highlight: vec![PaneId::Terminal(2)],
            unhighlight: Vec::new(),
        }]
    );
    Ok(())
}

#[test]
fn hover_timers_are_deterministic_and_scoped_per_client() -> Result<(), TestFailure> {
    let data = fixture_data()?;
    let mut bar = Bar::new(data);
    let t0 = Instant::now();
    let _ = bar.slot_added(&make_slot(1, Some("top"), SlotKind::Pane))?;
    let _ = bar.slot_added(&make_slot(2, Some("bottom"), SlotKind::Pane))?;

    for cid in [1_u32, 2_u32] {
        let _ = bar.update(
            Event::TabUpdate(vec![make_tab(0, "main", true, 0, 0)]),
            EventContext {
                slot_id: None,
                client_id: Some(cid),
            },
            t0,
        );
    }

    let line1 = bar.render(100, 1, 1).clone();
    let line2 = bar.render(100, 1, 2).clone();
    let _ = bar.render(100, 2, 1);
    let col1 = hit_column(&line1, Hit::Tab(0))?;
    let col2 = hit_column(&line2, Hit::Tab(0))?;

    // Hover on Role::Top at t0 -> Client(1) + SetTimeout(10s)
    assert_eq!(
        bar.update(
            Event::Mouse(Mouse::Hover(0, col1)),
            EventContext {
                slot_id: Some(1),
                client_id: Some(1)
            },
            t0,
        ),
        Outcome {
            render: RenderResponse::Client(1),
            effects: vec![Effect::SetTimeout(HOVER_TIMEOUT)],
        }
    );

    // Hover on Role::Bottom -> ignored (Nothing, no timer)
    assert_eq!(
        bar.update(
            Event::Mouse(Mouse::Hover(0, col1)),
            EventContext {
                slot_id: Some(2),
                client_id: Some(1)
            },
            t0 + Duration::from_secs(1),
        ),
        Outcome::default()
    );

    // Client 2 hovers at t0 + 4s
    assert_eq!(
        bar.update(
            Event::Mouse(Mouse::Hover(0, col2)),
            EventContext {
                slot_id: Some(1),
                client_id: Some(2)
            },
            t0 + Duration::from_secs(4),
        ),
        Outcome {
            render: RenderResponse::Client(2),
            effects: vec![Effect::SetTimeout(HOVER_TIMEOUT)],
        }
    );

    // Timer at t0 + 10s expires client 1 only and reschedules remaining 4s for client 2
    assert_eq!(
        bar.update(
            Event::Timer(10.0),
            EventContext::default(),
            t0 + Duration::from_secs(10),
        ),
        Outcome {
            render: RenderResponse::Client(1),
            effects: vec![Effect::SetTimeout(Duration::from_secs(4))],
        }
    );

    // Timer at t0 + 14s expires client 2 with no further timer
    assert_eq!(
        bar.update(
            Event::Timer(4.0),
            EventContext::default(),
            t0 + Duration::from_secs(14),
        ),
        Outcome {
            render: RenderResponse::Client(2),
            effects: Vec::new(),
        }
    );
    Ok(())
}

#[test]
fn permission_grant_and_per_client_rebind_lifecycle() -> Result<(), TestFailure> {
    let data = fixture_data()?;
    let mut bar = Bar::new(data);
    let t0 = Instant::now();
    let mode_ctx = EventContext {
        slot_id: None,
        client_id: Some(1),
    };
    let normal = Event::ModeUpdate(ModeInfo {
        mode: InputMode::Normal,
        session_name: Some("dev".to_owned()),
        ..ModeInfo::default()
    });

    // ModeUpdate before permission granted does not rebind, scopes render to Client(1)
    assert_eq!(
        bar.update(normal.clone(), mode_ctx, t0),
        Outcome {
            render: RenderResponse::Client(1),
            effects: Vec::new(),
        }
    );

    // Permission granted emits RebindNextKeys
    assert_eq!(
        bar.update(
            Event::PermissionRequestResult(PermissionStatus::Granted),
            EventContext::default(),
            t0,
        ),
        Outcome {
            render: RenderResponse::Nothing,
            effects: vec![Effect::RebindNextKeys],
        }
    );

    // First ModeUpdate after grant for client 1 rebinds once; second does not
    assert_eq!(
        bar.update(normal.clone(), mode_ctx, t0),
        Outcome {
            render: RenderResponse::Nothing,
            effects: vec![Effect::RebindNextKeys],
        }
    );
    assert_eq!(bar.update(normal.clone(), mode_ctx, t0), Outcome::default());

    // After disconnect + reconnect, client 1 rebinds again
    let _ = bar.client_disconnected(1);
    assert_eq!(
        bar.update(normal, mode_ctx, t0),
        Outcome {
            render: RenderResponse::Client(1),
            effects: vec![Effect::RebindNextKeys],
        }
    );
    Ok(())
}
