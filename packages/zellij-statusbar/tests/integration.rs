use std::time::{Duration, Instant};

use anstyle::{Effects, RgbColor, Style};
use proptest::prelude::*;
use rstest::rstest;
use serde_json::{Value, json};
use statusbar::{
    Ask, Attention, Bar, ClientView, Color24, ColorError, Config, Count, Counted, Effect, Hit,
    Line, Outcome, SlotError, Status, StatusBar, shorten,
};
use strum::IntoEnumIterator;
use zellij_tile::{
    graphemes,
    prelude::{
        AttentionSource, AttentionStatus, BlockedKind, ClientInfo, Event, EventContext, EventType,
        InputMode, KeyWithModifier, ModeInfo, Mouse, PaneId, PaneInfo, PaneManifest,
        PermissionStatus, PermissionType, PipeMessage, PipeSource, PluginCommand, RenderResponse,
        Slot, SlotId, SlotKind, TabInfo, actions::Action,
    },
    shim::{DecodeError, Message, plugin_api::plugin_command::ProtobufPluginCommand},
};

// --- [CONSTANTS] -----------------------------------------------------------------------

const FIXTURE: &str = include_str!("fixture.json");

// --- [ERRORS] --------------------------------------------------------------------------

#[derive(Debug, thiserror::Error)]
enum Failure {
    #[error(transparent)]
    Json(#[from] serde_json::Error),
    #[error(transparent)]
    Slot(#[from] SlotError),
    #[error(transparent)]
    Color(#[from] ColorError),
    #[error("no {hit:?} in {line:?}")]
    MissingHit { hit: Hit, line: String },
    #[error("compose refused {cols} columns")]
    Compose { cols: usize },
    #[error("slot {slot} drew nothing")]
    Undrawn { slot: SlotId },
    #[error("{text:?} is no key: {reason}")]
    Key { text: &'static str, reason: String },
    #[error("failed to encode or decode Zellij command: {0}")]
    Protocol(&'static str),
    #[error(transparent)]
    Decode(#[from] DecodeError),
}

// --- [OPERATIONS] ----------------------------------------------------------------------

// --- [FIXTURES]

fn fixture_json() -> Result<Value, serde_json::Error> {
    serde_json::from_str(FIXTURE)
}

fn fixture() -> Result<Config, serde_json::Error> {
    serde_json::from_str(FIXTURE)
}

fn slot(id: SlotId, role: Option<&str>, kind: SlotKind) -> Slot {
    Slot {
        id,
        kind,
        configuration: role
            .map(|role| ("role".to_owned(), role.to_owned()))
            .into_iter()
            .collect(),
    }
}

fn tab(position: usize, name: &str, active: bool, needs_you: usize, failed: usize) -> TabInfo {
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

fn quiet(id: u32, is_focused: bool) -> PaneInfo {
    PaneInfo {
        id,
        title: "shell".to_owned(),
        is_focused,
        ..PaneInfo::default()
    }
}

fn merge(base: &mut Value, patch: &Value) {
    if let (Some(base), Some(patch)) = (base.as_object_mut(), patch.as_object()) {
        for (key, value) in patch {
            match base.get_mut(key) {
                Some(existing) if existing.is_object() && value.is_object() => {
                    merge(existing, value);
                }
                _ => {
                    base.insert(key.clone(), value.clone());
                }
            }
        }
    }
}

fn pane(patch: &Value) -> Result<PaneInfo, serde_json::Error> {
    let mut value = serde_json::to_value(PaneInfo::default())?;
    merge(&mut value, patch);
    serde_json::from_value(value)
}

fn asking(id: u32) -> Result<PaneInfo, serde_json::Error> {
    pane(&json!({ "id": id, "attention": { "status": "NeedsYou", "source": "Bell" } }))
}

fn manifest(tabs: Vec<(usize, Vec<PaneInfo>)>) -> PaneManifest {
    PaneManifest {
        panes: tabs.into_iter().collect(),
    }
}

fn mode(mode: InputMode) -> Event {
    Event::ModeUpdate(ModeInfo {
        mode,
        session_name: Some("dev".to_owned()),
        ..ModeInfo::default()
    })
}

const fn at(slot_id: Option<SlotId>, client_id: Option<u32>) -> EventContext {
    EventContext { slot_id, client_id }
}

fn key(text: &'static str) -> Result<KeyWithModifier, Failure> {
    text.parse()
        .map_err(|error: Box<dyn std::error::Error>| Failure::Key {
            text,
            reason: error.to_string(),
        })
}

fn plain(line: &Line) -> String {
    line.runs().map(|(_, text)| text).collect()
}

fn hit_column(line: &Line, hit: Hit) -> Result<usize, Failure> {
    line.hits()
        .find_map(|(range, found)| (found == hit).then_some(range.start))
        .ok_or_else(|| Failure::MissingHit {
            hit,
            line: plain(line),
        })
}

fn hit_text(line: &Line, hit: Hit) -> Option<String> {
    let (cells, _) = line.hits().find(|(_, found)| *found == hit)?;
    let text = plain(line);
    let mut column = 0;
    Some(
        graphemes::clusters(&text)
            .filter_map(|(cluster, width)| {
                let start = column;
                column += width;
                cells.contains(&start).then_some(cluster)
            })
            .collect(),
    )
}

fn strip_sgr(ansi: &str) -> String {
    let mut out = String::with_capacity(ansi.len());
    let mut chars = ansi.chars().peekable();
    while let Some(ch) = chars.next() {
        if ch == '\x1b' && chars.peek() == Some(&'[') {
            let _ = chars.by_ref().find(|seq| *seq == 'm');
        } else {
            out.push(ch);
        }
    }
    out
}

fn unicode_text() -> impl Strategy<Value = String> {
    prop::collection::vec(
        prop::sample::select(vec![
            "a",
            "Z",
            " ",
            "می\u{200C}خواهم",
            "ا\u{0654}ب\u{064E}",
            "日",
            "本",
            "👨\u{200D}👩\u{200D}👧",
            "❤\u{FE0F}",
            "\x1b",
            "\x07",
            "\u{2028}",
        ]),
        0..20,
    )
    .prop_map(|parts| parts.concat())
}

fn clean_segment() -> impl Strategy<Value = String> {
    prop::collection::vec(
        prop::sample::select(vec![
            "a",
            "x",
            " ",
            "می\u{200C}خواهم",
            "ا\u{0654}",
            "日",
            "👨\u{200D}👩\u{200D}👧",
            "❤\u{FE0F}",
        ]),
        0..10,
    )
    .prop_map(|parts| parts.concat())
}

fn alert_state() -> Result<(Config, [TabInfo; 2], Attention), Failure> {
    let asking = pane(&json!({
        "id": 10,
        "attention": { "status": "NeedsYou", "detail": { "kind": "Permission" } }
    }))?;
    let failed = pane(&json!({
        "id": 11,
        "title": "zsh",
        "attention": { "status": "Failed" },
        "command_state": {
            "last": { "result": "Failed", "ended_ms": 1, "command": { "text": "cargo check", "source": "Shell" } }
        }
    }))?;
    Ok((
        fixture()?,
        [tab(0, "Tab #1", true, 0, 0), tab(1, "build", false, 1, 1)],
        Attention::default().update(&manifest(vec![(1, vec![asking, failed])])),
    ))
}

// --- [LINES]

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
fn shorten_cuts_whole_graphemes_and_strips_controls(
    #[case] text: &str,
    #[case] cols: usize,
    #[case] want: &str,
) {
    assert_eq!(shorten(text, cols), want, "shorten({text:?}, {cols})");
}

fn two_hits() -> Result<(Line, Style), ColorError> {
    let red = Color24::try_from(0x00FF_0000)?.fg();
    let blue = Color24::try_from(0x0000_00FF)?.fg();
    let mut line = Line::default();
    line.hit(Hit::Tab(0), |line| {
        line.push(red, "ab");
    })
    .hit(Hit::Notice, |line| {
        line.push(blue, "日本語");
    });
    Ok((line, blue))
}

#[rstest]
#[case::cols_zero(0, "", 0, None)]
#[case::cols_one(1, "…", 1, None)]
#[case::exact_fit(8, "ab日本語", 8, Some(Hit::Tab(0)))]
#[case::overflow_cuts_second_hit(5, "ab日…", 5, Some(Hit::Tab(0)))]
fn line_clip_keeps_width_and_whole_hits(
    #[case] cols: usize,
    #[case] want: &str,
    #[case] width: usize,
    #[case] first: Option<Hit>,
) -> Result<(), Failure> {
    let (line, _) = two_hits()?;
    let clipped = line.clip(cols);
    assert_eq!(
        (plain(&clipped).as_str(), clipped.width(), clipped.at(0)),
        (want, width, first),
        "cols={cols}"
    );
    Ok(())
}

#[test]
fn line_clip_drops_cut_hit_and_styles_ellipsis_as_cut_run() -> Result<(), Failure> {
    let (line, blue) = two_hits()?;
    let clipped = line.clip(5);
    assert_eq!(
        (clipped.at(3), clipped.runs().last().map(|(style, _)| style)),
        (None, Some(blue)),
        "notice hit cut at column 4 of 5"
    );
    Ok(())
}

#[rstest]
#[case::vs16_emoji("❤\u{FE0F}abc", 3, "❤\u{FE0F}…")]
#[case::persian_zwnj("می\u{200C}خواهم بنویسم", 9, "می\u{200C}خواهم …")]
fn line_clip_keeps_grapheme_clusters_whole(
    #[case] text: &str,
    #[case] cols: usize,
    #[case] want: &str,
) {
    let mut line = Line::default();
    line.push(Style::new(), text);
    let clipped = line.clip(cols);
    assert_eq!(
        (plain(&clipped).as_str(), clipped.width()),
        (want, cols),
        "clip({text:?}, {cols})"
    );
}

#[rstest]
#[case::variation_selector("❤", "\u{FE0F}", "❤\u{FE0F}")]
#[case::joined_emoji("👨\u{200D}", "👩", "👨\u{200D}👩")]
fn line_counts_a_grapheme_split_across_pushes(
    #[case] first: &str,
    #[case] second: &str,
    #[case] cluster: &str,
) {
    let mut line = Line::default();
    let style = Style::new();
    line.hit(Hit::Notice, |line| {
        line.push(style, first).push(style, second);
    })
    .hit(Hit::Session, |line| {
        line.push(style, "x");
    });
    assert_eq!(
        (plain(&line), line.width(), line.at(1), line.at(2)),
        (
            format!("{cluster}x"),
            3,
            Some(Hit::Notice),
            Some(Hit::Session),
        )
    );
    assert_eq!(plain(&line.clip(2)), "…");
}

#[rstest]
#[case::variation_selector("❤", "\u{FE0F}", "❤\u{FE0F}", Style::new())]
#[case::joined_emoji("👨\u{200D}", "👩", "👨\u{200D}👩", Style::new())]
#[case::flag("🇺", "🇸", "🇺🇸", Style::new())]
#[case::different_styles("👨\u{200D}", "👩", "👨\u{200D}👩", Style::new().bold())]
fn appending_lines_gives_a_merged_grapheme_to_its_first_hit(
    #[case] first: &str,
    #[case] second: &str,
    #[case] cluster: &str,
    #[case] style: Style,
) {
    let mut line = Line::default();
    line.hit(Hit::Tab(41), |line| {
        line.push(Style::new(), first);
    });
    let mut suffix = Line::default();
    suffix
        .hit(Hit::Notice, |line| {
            line.push(style, second);
        })
        .hit(Hit::Session, |line| {
            line.push(style, "xy");
        });
    line.append(&suffix);
    assert_eq!(
        (plain(&line), line.width(), line.hits().collect::<Vec<_>>()),
        (
            format!("{cluster}xy"),
            4,
            vec![(0..2, Hit::Tab(41)), (2..4, Hit::Session)]
        )
    );
    assert_eq!(
        [line.at(0), line.at(1), line.at(2), line.at(3), line.at(4)],
        [
            Some(Hit::Tab(41)),
            Some(Hit::Tab(41)),
            Some(Hit::Session),
            Some(Hit::Session),
            None
        ]
    );
    let clipped = line.clip(3);
    assert_eq!(
        (
            plain(&clipped),
            clipped.width(),
            clipped.at(1),
            clipped.at(2)
        ),
        (format!("{cluster}…"), 3, Some(Hit::Tab(41)), None)
    );
}

#[test]
fn line_text_strips_controls_that_would_break_single_row_geometry() {
    let mut line = Line::default();
    line.hit(Hit::Session, |line| {
        line.push(Style::new(), "dev\n\x07\u{2028}session");
    })
    .hit(Hit::Notice, |line| {
        line.push(Style::new(), "!");
    });
    assert_eq!(
        (plain(&line), line.width(), line.at(10)),
        ("devsession!".to_owned(), 11, Some(Hit::Notice))
    );
}

#[test]
fn compose_anchors_centers_translates_hits_and_refuses_overflow() -> Result<(), Failure> {
    let empty = Line::default();
    let mut left = Line::default();
    left.hit(Hit::Tab(0), |line| {
        line.push(Style::new(), "LEFT");
    });
    let mut center = Line::default();
    center.hit(Hit::Notice, |line| {
        line.push(Style::new(), "! ask");
    });
    let mut right = Line::default();
    right.hit(Hit::Session, |line| {
        line.push(Style::new(), "RIGHT");
    });
    let anchored =
        Line::compose(&left, &center, &right, 24, 8).ok_or(Failure::Compose { cols: 24 })?;
    assert_eq!(
        (
            anchored.width(),
            anchored.at(0),
            anchored.at(8),
            anchored.at(19)
        ),
        (24, Some(Hit::Tab(0)), Some(Hit::Notice), Some(Hit::Session)),
        "center starts at anchor column 8"
    );
    let centered =
        Line::compose(&left, &center, &right, 24, 2).ok_or(Failure::Compose { cols: 24 })?;
    assert_eq!(
        centered.at(9),
        Some(Hit::Notice),
        "anchor inside the left part centers in the slack"
    );
    let exact = Line::compose(&left, &empty, &right, 9, 0).ok_or(Failure::Compose { cols: 9 })?;
    assert_eq!(
        (plain(&exact).as_str(), exact.at(4)),
        ("LEFTRIGHT", Some(Hit::Session)),
        "empty center fills the gap exactly"
    );
    assert_eq!(
        Line::compose(&left, &empty, &right, 8, 0),
        None,
        "one column short refuses"
    );
    Ok(())
}

#[test]
fn compose_refuses_overflow_when_adjacent_components_form_a_wider_grapheme() {
    let mut left = Line::default();
    left.push(Style::new(), "❤");
    let mut right = Line::default();
    right.push(Style::new(), "\u{FE0F}");
    assert_eq!(Line::compose(&left, &Line::default(), &right, 1, 0), None);
}

#[proptest::property_test]
fn shorten_never_exceeds_cols_and_is_valid_grapheme_prefix(
    #[strategy = unicode_text()] text: String,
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
    prop_assert_eq!(
        Some(out_clusters.as_slice()),
        clean_clusters.get(..out_clusters.len()),
        "{:?} -> {:?}",
        text,
        out
    );
}

#[proptest::property_test]
fn line_clip_never_exceeds_cols_and_hits_stay_in_bounds(
    #[strategy = prop::collection::vec(clean_segment(), 0..6)] segments: Vec<String>,
    #[strategy = 0_usize..=80] cols: usize,
) {
    let mut line = Line::default();
    for (index, segment) in segments.iter().enumerate() {
        let style = if index % 2 == 0 {
            Style::new()
        } else {
            Style::new().bold()
        };
        line.hit(Hit::Tab(index), |line| {
            line.push(style, segment);
        });
    }
    let clipped = line.clip(cols);
    prop_assert!(clipped.width() <= cols, "{segments:?} at {cols}");
    prop_assert_eq!(
        graphemes::display_width(&plain(&clipped)),
        clipped.width(),
        "{:?} at {}",
        segments,
        cols
    );
    prop_assert!(
        clipped
            .hits()
            .all(|(range, _)| range.end <= clipped.width()),
        "{segments:?} at {cols}"
    );
}

#[proptest::property_test]
fn line_ansi_resets_and_preserves_plain_text(
    #[strategy = prop::collection::vec(clean_segment(), 0..6)] segments: Vec<String>,
) {
    let mut line = Line::default();
    for (index, segment) in segments.iter().enumerate() {
        let style = if index % 2 == 0 {
            Style::new()
        } else {
            Style::new().bold()
        };
        line.push(style, segment);
    }
    let rendered = line.ansi().to_string();
    prop_assert!(rendered.ends_with("\x1b[0m"), "{rendered:?}");
    prop_assert_eq!(strip_sgr(&rendered), plain(&line));
}

// --- [CONFIG]

#[rstest]
#[case::black(0x0000_0000, Ok(RgbColor(0x00, 0x00, 0x00)))]
#[case::white(0x00FF_FFFF, Ok(RgbColor(0xFF, 0xFF, 0xFF)))]
#[case::cyan(0x0080_FFEA, Ok(RgbColor(0x80, 0xFF, 0xEA)))]
#[case::overflow_one(0x0100_0000, Err(ColorError::OutOfRange(0x0100_0000)))]
#[case::overflow_max(u32::MAX, Err(ColorError::OutOfRange(u32::MAX)))]
fn color24_accepts_24_bit_values_alone(
    #[case] hex: u32,
    #[case] want: Result<RgbColor, ColorError>,
) {
    assert_eq!(
        Color24::try_from(hex).map(Color24::fg),
        want.map(|rgb| Style::new().fg_color(Some(rgb.into()))),
        "hex=0x{hex:08x}"
    );
}

#[rstest]
#[case::normal(InputMode::Normal, "NORMAL")]
#[case::locked(InputMode::Locked, "LOCKED")]
#[case::resize(InputMode::Resize, "RESIZE")]
#[case::pane(InputMode::Pane, "PANE")]
#[case::tab(InputMode::Tab, "TAB")]
#[case::scroll(InputMode::Scroll, "SCROLL")]
#[case::enter_search(InputMode::EnterSearch, "FIND")]
#[case::search(InputMode::Search, "SEARCH")]
#[case::rename_tab(InputMode::RenameTab, "RENAME TAB")]
#[case::rename_pane(InputMode::RenamePane, "RENAME PANE")]
#[case::session(InputMode::Session, "SESSION")]
#[case::move_mode(InputMode::Move, "MOVE")]
#[case::prompt(InputMode::Prompt, "PROMPT")]
#[case::tmux(InputMode::Tmux, "TMUX")]
#[case::rename_session(InputMode::RenameSession, "RENAME SESSION")]
fn ribbons_pair_each_mode_with_its_ribbon(
    #[case] mode: InputMode,
    #[case] chip: &str,
) -> Result<(), Failure> {
    assert_eq!(fixture()?.ribbons.get(mode).chip, chip, "mode={mode:?}");
    Ok(())
}

#[rstest]
#[case::missing_ribbon(
    "/ribbons",
    "renamesession",
    None,
    "missing field `renamesession`".to_owned()
)]
#[case::unknown_field(
    "",
    "unexpected",
    Some(json!(true)),
    "unknown field `unexpected`, expected one of `palette`, `legend`, `next`, `done`, `ribbons`, `asks`, `permissions`".to_owned()
)]
#[case::invalid_key(
    "/next",
    "chord",
    Some(json!("NotARealModifier z")),
    "\"NotARealModifier z\" is no Zellij key: unsupported modifier".to_owned()
)]
#[case::invalid_color(
    "/palette",
    "fg",
    Some(json!(0x0100_0000_u32)),
    ColorError::OutOfRange(0x0100_0000).to_string()
)]
fn config_refuses_malformed_documents(
    #[case] parent: &str,
    #[case] field: &str,
    #[case] value: Option<Value>,
    #[case] want: String,
) -> Result<(), Failure> {
    let mut document = fixture_json()?;
    if let Some(object) = document.pointer_mut(parent).and_then(Value::as_object_mut) {
        let _ = match value {
            Some(value) => object.insert(field.to_owned(), value),
            None => object.remove(field),
        };
    }
    assert_eq!(
        serde_json::from_value::<Config>(document)
            .map_err(|error| error.to_string())
            .err(),
        Some(want),
        "{parent}/{field}"
    );
    Ok(())
}

#[rstest]
#[case::top(Some("top"), Ok(Bar::Top))]
#[case::bottom(Some("bottom"), Ok(Bar::Bottom))]
#[case::missing(None, Err(SlotError::MissingRole))]
#[case::invalid(Some("left"), Err(SlotError::InvalidRole { found: "left".to_owned() }))]
fn bar_reads_its_slot_role(#[case] role: Option<&str>, #[case] want: Result<Bar, SlotError>) {
    assert_eq!(
        Bar::try_from(&slot(1, role, SlotKind::Pane)),
        want,
        "role={role:?}"
    );
}

#[rstest]
#[case::kind_wins(Some(BlockedKind::Auth), Some(AttentionSource::Bell), "login")]
#[case::source_fallback(None, Some(AttentionSource::Watch), "watch")]
#[case::other_fallback(None, Some(AttentionSource::ShellCommand), "input")]
#[case::none_fallback(None, None, "input")]
fn ask_word_prefers_kind_then_source_then_other(
    #[case] kind: Option<BlockedKind>,
    #[case] source: Option<AttentionSource>,
    #[case] want: &str,
) -> Result<(), Failure> {
    assert_eq!(
        fixture()?.asks.word(Ask { kind, source }),
        want,
        "kind={kind:?} source={source:?}"
    );
    Ok(())
}

#[test]
fn next_rebinds_chord_in_each_mode_and_key_in_session() -> Result<(), Failure> {
    let config = fixture()?;
    let pipe = Action::KeybindPipe {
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
    let chord = key("Super Alt Ctrl Shift n")?;
    let leave = Action::SwitchToMode {
        input_mode: InputMode::Normal,
    };
    let session = (InputMode::Session, key("n")?, vec![pipe.clone(), leave]);
    let want: Vec<_> = config
        .next
        .modes
        .iter()
        .map(|mode| (*mode, chord.clone(), vec![pipe.clone()]))
        .chain([session])
        .collect();
    assert_eq!(config.next.rebinds(42), want, "plugin 42");
    Ok(())
}

// --- [ATTENTION]

#[rstest]
#[case::plugin_ignored(
    json!({ "is_plugin": true, "attention": { "status": "NeedsYou", "source": "Bell" } }),
    None
)]
#[case::muted_pane_ignored(
    json!({ "attention": { "status": "NeedsYou", "muted": "Pane" } }),
    None
)]
#[case::muted_tab_ignored(json!({ "attention": { "status": "Failed", "muted": "Tab" } }), None)]
#[case::muted_session_ignored(
    json!({ "attention": { "status": "Failed", "muted": "Session" } }),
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
    Some(Status::Asking(Ask {
        kind: Some(BlockedKind::Question),
        source: Some(AttentionSource::Notification),
    }))
)]
#[case::failed(json!({ "attention": { "status": "Failed" } }), Some(Status::Counted(Counted::Failed { label: String::new() })))]
#[case::working_root_agent(
    json!({
        "attention": { "status": "Working", "source": "ProgramStatus" },
        "program_status": [{ "id": null, "state": "Working", "updated_ms": 1 }]
    }),
    Some(Status::Counted(Counted::Working))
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
    json!({ "attention": { "status": "Working", "source": "ShellCommand" } }),
    Some(Status::Counted(Counted::Command { label: String::new() }))
)]
#[case::working_foreground_process(
    json!({ "attention": { "status": "Working", "source": "ForegroundProcess" } }),
    Some(Status::Counted(Counted::Command { label: String::new() }))
)]
#[case::working_command_pane(
    json!({ "attention": { "status": "Working", "source": "CommandPane" } }),
    Some(Status::Counted(Counted::Command { label: String::new() }))
)]
#[case::working_bell_ignored(
    json!({ "attention": { "status": "Working", "source": "Bell" } }),
    None
)]
#[case::idle_root_agent(
    json!({
        "attention": { "status": "Idle" },
        "program_status": [{ "id": null, "state": "Idle", "updated_ms": 1 }]
    }),
    Some(Status::Counted(Counted::Idle))
)]
#[case::idle_non_agent_ignored(json!({ "attention": { "status": "Idle" } }), None)]
fn pane_status_partitions(
    #[case] patch: Value,
    #[case] want: Option<Status>,
) -> Result<(), Failure> {
    let attention = Attention::default().update(&manifest(vec![(0, vec![pane(&patch)?])]));
    assert_eq!(
        attention.items().first().map(|item| &item.status),
        want.as_ref(),
        "{patch}"
    );
    Ok(())
}

#[rstest]
#[case::running_wins(
    json!({
        "title": "shell",
        "attention": { "status": "Failed" },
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
        "attention": { "status": "Failed" },
        "command_state": {
            "last": { "result": "Failed", "ended_ms": 1, "command": { "text": "nix build", "source": "Shell" } }
        }
    }),
    "nix build"
)]
#[case::title_fallback_and_truncate(
    json!({ "title": "012345678901234567890123456789", "attention": { "status": "Failed" } }),
    "01234567890123456789012…"
)]
fn failed_label_prefers_running_then_last_command_then_title(
    #[case] patch: Value,
    #[case] want: &str,
) -> Result<(), Failure> {
    let attention = Attention::default().update(&manifest(vec![(0, vec![pane(&patch)?])]));
    assert_eq!(
        attention.items().first().map(|item| &item.status),
        Some(&Status::Counted(Counted::Failed {
            label: want.to_owned()
        })),
        "{patch}"
    );
    Ok(())
}

#[test]
fn asks_keep_arrival_order_and_append_simultaneous_asks_by_tab_and_pane() -> Result<(), Failure> {
    let order = |attention: &Attention| -> Vec<PaneId> {
        attention.asks().map(|(item, _)| item.id).collect()
    };
    let first = Attention::default().update(&manifest(vec![(1, vec![asking(10)?])]));
    let second = first.update(&manifest(vec![
        (0, vec![asking(2)?]),
        (1, vec![asking(10)?]),
    ]));
    let third = second.update(&manifest(vec![(0, vec![asking(2)?])]));
    let fourth = third.update(&manifest(vec![
        (0, vec![asking(2)?, asking(3)?]),
        (1, vec![asking(5)?]),
    ]));
    assert_eq!(
        [order(&first), order(&second), order(&third), order(&fourth)],
        [
            vec![PaneId::Terminal(10)],
            vec![PaneId::Terminal(10), PaneId::Terminal(2)],
            vec![PaneId::Terminal(2)],
            vec![
                PaneId::Terminal(2),
                PaneId::Terminal(3),
                PaneId::Terminal(5)
            ],
        ],
        "10 asks, 2 asks on an earlier tab, 10 clears, 5 and 3 ask at once"
    );
    Ok(())
}

// --- [BARS]

#[rstest]
#[case::rename_session_verbatim(
    "my-very-long-session-name",
    InputMode::RenameSession,
    80,
    " my-very-long-session-name ▌"
)]
#[case::rename_session_empty("", InputMode::RenameSession, 80, " _ ▌")]
#[case::normal_full("my-very-long-session-name", InputMode::Normal, 80, " MY-VERY-LON… ▌")]
#[case::normal_short("my-very-long-session-name", InputMode::Normal, 20, " MY… ▌")]
fn top_bar_session_chip(
    #[case] session: &str,
    #[case] mode: InputMode,
    #[case] cols: usize,
    #[case] want: &str,
) -> Result<(), Failure> {
    let tabs = [tab(0, "main", true, 0, 0)];
    let view = ClientView {
        mode,
        session,
        tabs: &tabs,
        hover: None,
    };
    let line = Bar::Top.draw(&fixture()?, &Attention::default(), view, cols);
    assert_eq!(
        plain(&line)
            .rsplit_once('▐')
            .map(|(_, chip)| chip.to_owned()),
        Some(want.to_owned()),
        "{session:?} in {mode:?} at {cols}"
    );
    Ok(())
}

#[rstest]
#[case::rename_tab_named(InputMode::RenameTab, "custom", "▐ TAB [1 custom] ")]
#[case::rename_tab_empty(InputMode::RenameTab, "", "▐ TAB [1 _] ")]
#[case::normal_tab(InputMode::Normal, "custom", "▐ TAB [1] ")]
fn top_bar_renames_active_tab_inline(
    #[case] mode: InputMode,
    #[case] name: &str,
    #[case] want: &str,
) -> Result<(), Failure> {
    let tabs = [tab(0, name, true, 0, 0)];
    let view = ClientView {
        mode,
        session: "main",
        tabs: &tabs,
        hover: None,
    };
    let line = Bar::Top.draw(&fixture()?, &Attention::default(), view, 80);
    assert_eq!(
        plain(&line)
            .split_once('▌')
            .map(|(strip, _)| strip.to_owned()),
        Some(want.to_owned()),
        "{name:?} in {mode:?}"
    );
    Ok(())
}

#[rstest]
#[case::wide(140, Some("! question"), Some(" MY-LONG-SES… "), false)]
#[case::medium_drop_word(46, Some("!"), Some(" MY-LONG-SES… "), false)]
#[case::narrow_short_session(35, Some("!"), Some(" MY… "), false)]
#[case::tight_fold_tabs(30, Some("!"), Some(" MY… "), true)]
#[case::extreme_clip(12, None, None, true)]
fn top_bar_drops_detail_as_columns_shrink(
    #[case] cols: usize,
    #[case] notice: Option<&str>,
    #[case] session: Option<&str>,
    #[case] folded: bool,
) -> Result<(), Failure> {
    let tabs = [
        tab(0, "t1", true, 0, 0),
        tab(1, "t2", false, 0, 0),
        tab(2, "t3", false, 0, 0),
        tab(3, "t4", false, 1, 0),
    ];
    let question = pane(&json!({
        "id": 7,
        "attention": { "status": "NeedsYou", "detail": { "kind": "Question" } }
    }))?;
    let attention = Attention::default().update(&manifest(vec![(3, vec![question])]));
    let view = ClientView {
        mode: InputMode::Normal,
        session: "my-long-session",
        tabs: &tabs,
        hover: None,
    };
    let line = Bar::Top.draw(&fixture()?, &attention, view, cols);
    let text = plain(&line);
    assert_eq!(
        (
            line.width() <= cols,
            hit_text(&line, Hit::Notice),
            hit_text(&line, Hit::Session),
            text.contains("[1] …")
        ),
        (
            true,
            notice.map(str::to_owned),
            session.map(str::to_owned),
            folded
        ),
        "cols={cols} line={text:?}"
    );
    Ok(())
}

#[test]
fn top_bar_marks_alerting_tabs_and_folds_quiet_ones_once() -> Result<(), Failure> {
    let config = fixture()?;
    let tabs = [
        tab(0, "a", true, 0, 0),
        tab(1, "b", false, 0, 0),
        tab(2, "c", false, 0, 0),
        tab(3, "d", false, 1, 1),
        tab(4, "e", false, 0, 1),
    ];
    let view = |session| ClientView {
        mode: InputMode::Normal,
        session,
        tabs: &tabs,
        hover: None,
    };
    let wide = Bar::Top.draw(&config, &Attention::default(), view("work"), 100);
    let blinking = |glyph: &str| {
        wide.runs()
            .find(|(_, text)| text.ends_with(glyph))
            .map(|(style, _)| style.get_effects().contains(Effects::BLINK))
    };
    assert_eq!(
        (blinking("!"), blinking("x")),
        (Some(true), Some(false)),
        "asking tab 4 blinks, failed tab 5 does not"
    );
    let folded = plain(&Bar::Top.draw(
        &config,
        &Attention::default(),
        view("long-session-name"),
        30,
    ));
    assert_eq!(
        (
            folded.contains("[1]"),
            folded.contains("4!"),
            folded.contains("5x"),
            folded.matches(" …").count()
        ),
        (true, true, true, 1),
        "quiet tabs 2 and 3 fold into one ellipsis: {folded:?}"
    );
    Ok(())
}

#[rstest]
#[case::default_tab_name(Hit::Tab(0), "tab 1")]
#[case::named_tab(Hit::Tab(1), "tab 2 · build · permission · failed")]
#[case::failed_count(Hit::Count(Count::Failed), "failed · cargo check tab 2")]
#[case::empty_count(Hit::Count(Count::Working), "working · none")]
#[case::session(Hit::Session, "session dev · 2 tabs · 2 panes")]
#[case::notice(Hit::Notice, "permission · tab 2")]
fn bottom_bar_reads_out_hovered_hit(#[case] hit: Hit, #[case] want: &str) -> Result<(), Failure> {
    let (config, tabs, attention) = alert_state()?;
    let view = ClientView {
        mode: InputMode::Normal,
        session: "dev",
        tabs: &tabs,
        hover: Some(hit),
    };
    let text = plain(&Bar::Bottom.draw(&config, &attention, view, 140));
    assert!(
        text.ends_with(&format!("{want} ▌")),
        "hover={hit:?} line={text:?}"
    );
    Ok(())
}

#[test]
fn bottom_bar_shows_legend_next_key_and_done_by_mode() -> Result<(), Failure> {
    let (config, tabs, attention) = alert_state()?;
    let draw = |mode, hover, cols| {
        let view = ClientView {
            mode,
            session: "dev",
            tabs: &tabs,
            hover,
        };
        plain(&Bar::Bottom.draw(&config, &attention, view, cols))
    };
    let normal = draw(InputMode::Normal, None, 140);
    let locked = draw(InputMode::Locked, Some(Hit::Notice), 140);
    let rename = draw(InputMode::RenameSession, None, 100);
    assert_eq!(
        (
            normal.contains("R⌘ n next"),
            normal.contains("R⌘ hyper · R⌥ super")
        ),
        (true, true),
        "normal mode: {normal:?}"
    );
    assert_eq!(
        (
            locked.contains("R⌘l unlock"),
            locked.contains("R⌘ hyper · R⌥ super"),
            locked.contains("R⌘ n"),
            locked.contains("permission")
        ),
        (true, true, false, false),
        "locked mode ignores hover and the next key: {locked:?}"
    );
    assert_eq!(
        (
            draw(InputMode::Pane, None, 100).contains("⏎ done"),
            rename.contains("type name"),
            rename.contains("⏎ done"),
            draw(InputMode::Normal, None, 45).contains("/ sheet")
        ),
        (true, true, false, true),
        "pane mode shows done, rename shows its note, narrow normal keeps kept words"
    );
    Ok(())
}

#[test]
fn bottom_bar_reads_done_and_next_words_from_settings() -> Result<(), Failure> {
    let (_, tabs, attention) = alert_state()?;
    let mut document = fixture_json()?;
    merge(
        &mut document,
        &json!({ "next": { "word": "jump" }, "done": { "key": "↵", "word": "ok" } }),
    );
    let config: Config = serde_json::from_value(document)?;
    let draw = |mode| {
        let view = ClientView {
            mode,
            session: "dev",
            tabs: &tabs,
            hover: None,
        };
        plain(&Bar::Bottom.draw(&config, &attention, view, 140))
    };
    let (normal, pane) = (draw(InputMode::Normal), draw(InputMode::Pane));
    assert_eq!(
        (
            normal.contains("R⌘ n jump"),
            pane.contains("↵ ok"),
            pane.contains('⏎')
        ),
        (true, true, false),
        "normal={normal:?} pane={pane:?}"
    );
    Ok(())
}

#[rstest]
#[case::kept(true, false)]
#[case::dropped(false, true)]
fn bottom_bar_drops_the_done_word_only_when_not_kept(
    #[case] keep: bool,
    #[case] bare: bool,
) -> Result<(), Failure> {
    let mut document = fixture_json()?;
    merge(&mut document, &json!({ "done": { "keep": keep } }));
    let config: Config = serde_json::from_value(document)?;
    let tabs = [tab(0, "main", true, 0, 0)];
    let view = ClientView {
        mode: InputMode::Pane,
        session: "dev",
        tabs: &tabs,
        hover: None,
    };
    let lines: Vec<String> = (0..=60)
        .map(|cols| plain(&Bar::Bottom.draw(&config, &Attention::default(), view, cols)))
        .collect();
    assert_eq!(
        lines
            .iter()
            .any(|line| line.contains('⏎') && !line.contains("⏎ done")),
        bare,
        "keep={keep}: {lines:?}"
    );
    Ok(())
}

#[rstest]
#[case::layer_legend(InputMode::Normal, false, "R⌘ hyper")]
#[case::next_ask(InputMode::Normal, true, "R⌘ n")]
#[case::done_key(InputMode::Pane, false, "⏎")]
fn bottom_bar_sets_a_shown_legend_one_column_off_the_hints_and_the_edge(
    #[case] mode: InputMode,
    #[case] asks: bool,
    #[case] head: &str,
) -> Result<(), Failure> {
    let (config, tabs, alerts) = alert_state()?;
    let attention = if asks { alerts } else { Attention::default() };
    let view = ClientView {
        mode,
        session: "dev",
        tabs: &tabs,
        hover: None,
    };
    let crowded: Vec<(usize, String)> = (0..=140)
        .map(|cols| {
            let text = plain(&Bar::Bottom.draw(&config, &attention, view, cols));
            (cols, text)
        })
        .filter(|(_, text)| {
            text.split_once(head).is_some_and(|(hints, legend)| {
                !hints.ends_with(' ') || !legend.ends_with(" ▌") || legend.ends_with("  ▌")
            })
        })
        .collect();
    assert_eq!(crowded, Vec::new(), "{mode:?} asks={asks}");
    Ok(())
}

#[rstest]
#[case::prompt_without_legend(InputMode::Prompt, "new")]
#[case::locked_without_room_for_its_legend(InputMode::Locked, "unlock")]
fn bottom_bar_reserves_no_column_for_an_absent_legend(
    #[case] mode: InputMode,
    #[case] last: &str,
) -> Result<(), Failure> {
    let config = fixture()?;
    let tabs = [tab(0, "main", true, 0, 0)];
    let view = ClientView {
        mode,
        session: "dev",
        tabs: &tabs,
        hover: None,
    };
    let narrowest = (0..=140)
        .map(|cols| plain(&Bar::Bottom.draw(&config, &Attention::default(), view, cols)))
        .find(|text| text.contains(last))
        .unwrap_or_default();
    assert_eq!(
        narrowest.rsplit_once(last).map(|(_, edge)| edge),
        Some("▌"),
        "{mode:?} at the narrowest width keeping {last:?}: {narrowest:?}"
    );
    Ok(())
}

#[proptest::property_test]
fn bars_never_exceed_cols_in_any_mode(
    #[strategy = prop::sample::select(InputMode::iter().collect::<Vec<_>>())] mode: InputMode,
    #[strategy = 0_usize..=200] cols: usize,
    #[strategy = clean_segment()] session: String,
    #[strategy = any::<bool>()] hovered: bool,
) {
    let config = fixture().map_err(|error| TestCaseError::fail(error.to_string()))?;
    let question = pane(&json!({
        "id": 9,
        "attention": { "status": "NeedsYou", "detail": { "kind": "Question" } }
    }))
    .map_err(|error| TestCaseError::fail(error.to_string()))?;
    let attention = Attention::default().update(&manifest(vec![(1, vec![question])]));
    let tabs = [
        tab(0, "main", true, 0, 0),
        tab(1, "می\u{200C}خواهم", false, 1, 0),
        tab(2, "tests", false, 0, 1),
    ];
    let view = ClientView {
        mode,
        session: &session,
        tabs: &tabs,
        hover: hovered.then_some(Hit::Notice),
    };
    let widths =
        [Bar::Top, Bar::Bottom].map(|bar| bar.draw(&config, &attention, view, cols).width());
    prop_assert!(
        widths.iter().all(|width| *width <= cols),
        "widths {widths:?} > {cols} in {mode:?}"
    );
}

// --- [LIFECYCLE]

#[test]
fn load_requests_permissions_and_subscribes() -> Result<(), Failure> {
    assert_eq!(
        StatusBar::new(fixture()?).load(),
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
            ]),
        ],
        "fixture permissions"
    );
    Ok(())
}

#[test]
fn slots_without_a_valid_role_draw_nothing() -> Result<(), Failure> {
    let mut bar = StatusBar::new(fixture()?);
    let refused = bar.slot_added(&slot(1, Some("left"), SlotKind::Pane));
    let _ = bar.update(
        Event::TabUpdate(vec![tab(0, "main", true, 0, 0)]),
        at(None, Some(1)),
        Instant::now(),
    );
    assert_eq!(
        (refused, bar.render(100, 1, 1)),
        (
            Err(SlotError::InvalidRole {
                found: "left".to_owned()
            }),
            None
        ),
        "slot 1 names role left"
    );
    Ok(())
}

#[rstest]
#[case::working_agent(
    json!({
        "attention": { "status": "Working", "source": "ProgramStatus" },
        "program_status": [{ "id": null, "state": "Working", "updated_ms": 1 }]
    }),
    Outcome::default()
)]
#[case::asking(json!({ "attention": { "status": "NeedsYou", "source": "Bell" } }), Outcome::default())]
#[case::failed(
    json!({ "attention": { "status": "Failed" } }),
    Outcome { render: RenderResponse::All, effects: vec![Effect::ListClients] }
)]
fn pane_retitles_redraw_only_where_a_readout_shows_the_label(
    #[case] patch: Value,
    #[case] want: Outcome,
) -> Result<(), Failure> {
    let mut bar = StatusBar::new(fixture()?);
    let t0 = Instant::now();
    let titled = |title: &str| -> Result<PaneManifest, serde_json::Error> {
        let mut retitled = pane(&patch)?;
        retitled.title = title.to_owned();
        Ok(manifest(vec![(0, vec![retitled])]))
    };
    let _ = bar.update(Event::PaneUpdate(titled("first")?), at(None, None), t0);
    assert_eq!(
        bar.update(Event::PaneUpdate(titled("second")?), at(None, None), t0),
        want,
        "{patch}"
    );
    Ok(())
}

#[test]
fn pane_updates_redraw_on_attention_changes_and_list_clients_on_focus_moves() -> Result<(), Failure>
{
    let mut bar = StatusBar::new(fixture()?);
    let t0 = Instant::now();
    let mut failed = quiet(2, false);
    failed.attention.status = AttentionStatus::Failed;
    let mut update = |panes| {
        bar.update(
            Event::PaneUpdate(manifest(vec![(0, panes)])),
            at(None, None),
            t0,
        )
    };
    let outcomes = [
        update(vec![quiet(1, true), quiet(2, false)]),
        update(vec![quiet(1, true), quiet(2, false)]),
        update(vec![quiet(1, false), quiet(2, true)]),
        update(vec![quiet(1, false), failed]),
    ];
    assert_eq!(
        outcomes,
        [
            Outcome {
                render: RenderResponse::All,
                effects: vec![
                    Effect::HighlightPanes {
                        highlight: Vec::new(),
                        unhighlight: vec![PaneId::Terminal(1), PaneId::Terminal(2)],
                    },
                    Effect::ListClients,
                ],
            },
            Outcome::default(),
            Outcome {
                render: RenderResponse::Nothing,
                effects: vec![Effect::ListClients],
            },
            Outcome {
                render: RenderResponse::All,
                effects: vec![Effect::ListClients],
            },
        ],
        "first update, same panes, focus move, pane 2 fails"
    );
    Ok(())
}

#[test]
fn pipe_focuses_next_ask_for_named_or_sole_client() -> Result<(), Failure> {
    let mut bar = StatusBar::new(fixture()?);
    let t0 = Instant::now();
    let _ = bar.update(
        Event::PaneUpdate(manifest(vec![(0, vec![asking(10)?])])),
        at(None, None),
        t0,
    );
    let _ = bar.update(mode(InputMode::Normal), at(None, Some(1)), t0);
    let next = PipeMessage::new(PipeSource::Keybind, "next", &None, &None, false);
    let other = PipeMessage::new(PipeSource::Keybind, "other", &None, &None, false);
    let focus = Outcome {
        render: RenderResponse::Nothing,
        effects: vec![Effect::FocusPane(PaneId::Terminal(10))],
    };
    assert_eq!(
        [
            bar.pipe(&other, at(None, Some(1))),
            bar.pipe(&next, at(None, Some(1))),
            bar.pipe(&next, at(None, None)),
        ],
        [Outcome::default(), focus.clone(), focus],
        "unknown pipe, named client, sole client"
    );
    let _ = bar.update(mode(InputMode::Normal), at(None, Some(2)), t0);
    assert_eq!(
        bar.pipe(&next, at(None, None)),
        Outcome::default(),
        "unnamed client among two"
    );
    Ok(())
}

#[test]
fn click_cycles_away_from_focused_and_dispatches_tab_and_session() -> Result<(), Failure> {
    let mut bar = StatusBar::new(fixture()?);
    let t0 = Instant::now();
    assert_eq!(
        bar.slot_added(&slot(1, Some("top"), SlotKind::Pane))?,
        Some(Effect::Unselectable),
        "pane slots turn unselectable"
    );
    let _ = bar.update(
        Event::PaneUpdate(manifest(vec![(0, vec![asking(10)?, asking(20)?])])),
        at(None, None),
        t0,
    );
    let _ = bar.update(
        Event::TabUpdate(vec![tab(0, "one", true, 2, 0)]),
        at(None, Some(1)),
        t0,
    );
    let _ = bar.update(
        Event::ListClients(vec![ClientInfo::new(
            1,
            PaneId::Terminal(10),
            String::new(),
            true,
        )]),
        at(None, None),
        t0,
    );
    let line = bar
        .render(100, 1, 1)
        .cloned()
        .ok_or(Failure::Undrawn { slot: 1 })?;
    let mut click = |hit| -> Result<Outcome, Failure> {
        let column = hit_column(&line, hit)?;
        Ok(bar.update(
            Event::Mouse(Mouse::LeftClick(0, column)),
            at(Some(1), Some(1)),
            t0,
        ))
    };
    let away = click(Hit::Notice)?;
    let _ = bar.update(
        Event::PaneUpdate(manifest(vec![(0, vec![asking(10)?])])),
        at(None, None),
        t0,
    );
    let mut click = |hit| -> Result<Vec<Effect>, Failure> {
        let column = hit_column(&line, hit)?;
        Ok(bar
            .update(
                Event::Mouse(Mouse::LeftClick(0, column)),
                at(Some(1), Some(1)),
                t0,
            )
            .effects)
    };
    assert_eq!(
        (
            away.effects,
            click(Hit::Notice)?,
            click(Hit::Tab(0))?,
            click(Hit::Session)?
        ),
        (
            vec![Effect::FocusPane(PaneId::Terminal(20))],
            vec![Effect::FocusPane(PaneId::Terminal(10))],
            vec![Effect::SwitchTab(0)],
            vec![Effect::ToggleSessionCard],
        ),
        "focused on 10 asking with 20 skips to 20, alone it stays on 10, tab and session dispatch"
    );
    Ok(())
}

#[rstest]
#[case::needs_you(Hit::Notice, AttentionStatus::NeedsYou)]
#[case::failed(Hit::Count(Count::Failed), AttentionStatus::Failed)]
fn click_cycles_through_every_target_in_focus_order(
    #[case] hit: Hit,
    #[case] status: AttentionStatus,
) -> Result<(), Failure> {
    let mut bar = StatusBar::new(fixture()?);
    let t0 = Instant::now();
    let _ = bar.slot_added(&slot(1, Some("top"), SlotKind::Pane))?;
    let panes = [10, 20, 30]
        .into_iter()
        .map(|id| {
            let mut pane = quiet(id, false);
            pane.attention.status = status;
            pane
        })
        .collect();
    let _ = bar.update(
        Event::PaneUpdate(manifest(vec![(0, panes)])),
        at(None, None),
        t0,
    );
    let column = hit_column(
        bar.render(100, 1, 1).ok_or(Failure::Undrawn { slot: 1 })?,
        hit,
    )?;
    for id in [10, 20, 30, 10, 20, 30] {
        let outcome = bar.update(
            Event::Mouse(Mouse::LeftClick(0, column)),
            at(Some(1), Some(1)),
            t0,
        );
        let focus = PaneId::Terminal(id);
        assert_eq!(outcome.effects, [Effect::FocusPane(focus)], "{hit:?}");
        let _ = bar.update(
            Event::ListClients(vec![ClientInfo::new(1, focus, String::new(), true)]),
            at(None, None),
            t0,
        );
    }
    Ok(())
}

#[test]
fn rendered_tab_hit_keeps_its_id_after_reorder() -> Result<(), Failure> {
    let mut bar = StatusBar::new(fixture()?);
    let t0 = Instant::now();
    let _ = bar.slot_added(&slot(1, Some("top"), SlotKind::Pane))?;
    let _ = bar.slot_added(&slot(2, Some("bottom"), SlotKind::Pane))?;
    let mut first = TabInfo {
        tab_id: 41,
        ..tab(0, "first", true, 0, 0)
    };
    let mut second = TabInfo {
        tab_id: 55,
        ..tab(1, "second", false, 0, 0)
    };
    let _ = bar.update(
        Event::TabUpdate(vec![first.clone(), second.clone()]),
        at(None, Some(1)),
        t0,
    );
    let column = hit_column(
        bar.render(100, 1, 1).ok_or(Failure::Undrawn { slot: 1 })?,
        Hit::Tab(41),
    )?;
    let _ = bar.update(
        Event::Mouse(Mouse::Hover(0, column)),
        at(Some(1), Some(1)),
        t0,
    );
    first.position = 1;
    second.position = 0;
    let _ = bar.update(Event::TabUpdate(vec![second, first]), at(None, Some(1)), t0);
    let click = bar.update(
        Event::Mouse(Mouse::LeftClick(0, column)),
        at(Some(1), Some(1)),
        t0,
    );
    assert_eq!(click.effects, [Effect::SwitchTab(41)]);
    let bottom = plain(bar.render(140, 2, 1).ok_or(Failure::Undrawn { slot: 2 })?);
    assert!(bottom.contains("tab 2 · first"), "{bottom}");
    Ok(())
}

#[test]
fn stable_tab_switch_uses_the_native_plugin_command_contract() -> Result<(), Failure> {
    let id = u64::from(u32::MAX) + 41;
    let command = ProtobufPluginCommand::try_from(PluginCommand::SwitchTabToId(id))
        .map_err(Failure::Protocol)?;
    let decoded = ProtobufPluginCommand::decode(command.encode_to_vec().as_slice())?;
    let command = PluginCommand::try_from(decoded).map_err(Failure::Protocol)?;
    assert!(matches!(command, PluginCommand::SwitchTabToId(found) if found == id));
    Ok(())
}

#[test]
fn highlights_follow_focus_and_return_on_disconnect() -> Result<(), Failure> {
    let mut bar = StatusBar::new(fixture()?);
    let t0 = Instant::now();
    let mut asks = asking(2)?;
    let first = bar.update(
        Event::PaneUpdate(manifest(vec![(0, vec![quiet(1, true), asks.clone()])])),
        at(None, None),
        t0,
    );
    asks.is_focused = true;
    let moved = bar.update(
        Event::PaneUpdate(manifest(vec![(0, vec![quiet(1, false), asks])])),
        at(None, None),
        t0,
    );
    let focused = bar.update(
        Event::ListClients(vec![ClientInfo::new(
            7,
            PaneId::Terminal(2),
            String::new(),
            true,
        )]),
        at(None, None),
        t0,
    );
    assert_eq!(
        [first, moved, focused],
        [
            Outcome {
                render: RenderResponse::All,
                effects: vec![
                    Effect::HighlightPanes {
                        highlight: vec![PaneId::Terminal(2)],
                        unhighlight: vec![PaneId::Terminal(1)],
                    },
                    Effect::ListClients,
                ],
            },
            Outcome {
                render: RenderResponse::Nothing,
                effects: vec![Effect::ListClients],
            },
            Outcome {
                render: RenderResponse::Nothing,
                effects: vec![Effect::HighlightPanes {
                    highlight: Vec::new(),
                    unhighlight: vec![PaneId::Terminal(2)],
                }],
            },
        ],
        "asking pane 2 lights up, focus moves without redraw, client 7 focusing it unlights it"
    );
    assert_eq!(
        bar.client_disconnected(7),
        Some(Effect::HighlightPanes {
            highlight: vec![PaneId::Terminal(2)],
            unhighlight: Vec::new(),
        }),
        "client 7 leaving lights pane 2 again"
    );
    Ok(())
}

#[test]
fn hover_timers_expire_per_client() -> Result<(), Failure> {
    let mut bar = StatusBar::new(fixture()?);
    let t0 = Instant::now();
    let _ = bar.slot_added(&slot(1, Some("top"), SlotKind::Pane))?;
    let _ = bar.slot_added(&slot(2, Some("bottom"), SlotKind::Pane))?;
    for client in [1, 2] {
        let _ = bar.update(
            Event::TabUpdate(vec![tab(0, "main", true, 0, 0)]),
            at(None, Some(client)),
            t0,
        );
    }
    let first = hit_column(
        bar.render(100, 1, 1).ok_or(Failure::Undrawn { slot: 1 })?,
        Hit::Tab(0),
    )?;
    let second = hit_column(
        bar.render(100, 1, 2).ok_or(Failure::Undrawn { slot: 1 })?,
        Hit::Tab(0),
    )?;
    let _ = bar.render(100, 2, 1);
    let outcomes = [
        bar.update(
            Event::Mouse(Mouse::Hover(0, first)),
            at(Some(1), Some(1)),
            t0,
        ),
        bar.update(
            Event::Mouse(Mouse::Hover(0, first)),
            at(Some(2), Some(1)),
            t0 + Duration::from_secs(1),
        ),
        bar.update(
            Event::Mouse(Mouse::Hover(0, second)),
            at(Some(1), Some(2)),
            t0 + Duration::from_secs(4),
        ),
        bar.update(
            Event::Timer(10.0),
            at(None, None),
            t0 + Duration::from_secs(10),
        ),
        bar.update(
            Event::Timer(4.0),
            at(None, None),
            t0 + Duration::from_secs(14),
        ),
    ];
    assert_eq!(
        outcomes,
        [
            Outcome {
                render: RenderResponse::Client(1),
                effects: vec![Effect::SetTimeout(Duration::from_secs(10))],
            },
            Outcome::default(),
            Outcome {
                render: RenderResponse::Client(2),
                effects: Vec::new(),
            },
            Outcome {
                render: RenderResponse::Client(1),
                effects: vec![Effect::SetTimeout(Duration::from_secs(4))],
            },
            Outcome {
                render: RenderResponse::Client(2),
                effects: Vec::new(),
            },
        ],
        "top hover at 0s, bottom hover ignored, client 2 at 4s, expiries at 10s and 14s"
    );
    Ok(())
}

#[test]
fn clearing_and_reentering_hover_reuses_the_pending_timer() -> Result<(), Failure> {
    let mut bar = StatusBar::new(fixture()?);
    let t0 = Instant::now();
    let _ = bar.slot_added(&slot(1, Some("top"), SlotKind::Pane))?;
    let _ = bar.update(
        Event::TabUpdate(vec![tab(0, "main", true, 0, 0)]),
        at(None, Some(1)),
        t0,
    );
    let column = hit_column(
        bar.render(100, 1, 1).ok_or(Failure::Undrawn { slot: 1 })?,
        Hit::Tab(0),
    )?;
    let outcomes = [
        bar.update(
            Event::Mouse(Mouse::Hover(0, column)),
            at(Some(1), Some(1)),
            t0,
        ),
        bar.update(
            Event::Mouse(Mouse::Hover(0, 0)),
            at(Some(1), Some(1)),
            t0 + Duration::from_secs(1),
        ),
        bar.update(
            Event::Mouse(Mouse::Hover(0, column)),
            at(Some(1), Some(1)),
            t0 + Duration::from_secs(2),
        ),
        bar.update(
            Event::Timer(10.0),
            at(None, None),
            t0 + Duration::from_secs(10),
        ),
        bar.update(
            Event::Timer(2.0),
            at(None, None),
            t0 + Duration::from_secs(12),
        ),
        bar.update(
            Event::Mouse(Mouse::Hover(0, column)),
            at(Some(1), Some(1)),
            t0 + Duration::from_secs(13),
        ),
    ];
    assert_eq!(
        outcomes,
        [
            Outcome {
                render: RenderResponse::Client(1),
                effects: vec![Effect::SetTimeout(Duration::from_secs(10))],
            },
            Outcome {
                render: RenderResponse::Client(1),
                effects: Vec::new(),
            },
            Outcome {
                render: RenderResponse::Client(1),
                effects: Vec::new(),
            },
            Outcome {
                render: RenderResponse::Nothing,
                effects: vec![Effect::SetTimeout(Duration::from_secs(2))],
            },
            Outcome {
                render: RenderResponse::Client(1),
                effects: Vec::new(),
            },
            Outcome {
                render: RenderResponse::Client(1),
                effects: vec![Effect::SetTimeout(Duration::from_secs(10))],
            },
        ]
    );
    Ok(())
}

#[test]
fn keys_rebind_once_per_client_after_permission() -> Result<(), Failure> {
    let mut bar = StatusBar::new(fixture()?);
    let t0 = Instant::now();
    let rebind = |render| Outcome {
        render,
        effects: vec![Effect::RebindNextKeys],
    };
    let before = bar.update(mode(InputMode::Normal), at(None, Some(1)), t0);
    let granted = bar.update(
        Event::PermissionRequestResult(PermissionStatus::Granted),
        at(None, None),
        t0,
    );
    let first = bar.update(mode(InputMode::Normal), at(None, Some(1)), t0);
    let again = bar.update(mode(InputMode::Normal), at(None, Some(1)), t0);
    let _ = bar.client_disconnected(1);
    let returned = bar.update(mode(InputMode::Normal), at(None, Some(1)), t0);
    assert_eq!(
        [before, granted, first, again, returned],
        [
            Outcome {
                render: RenderResponse::Client(1),
                effects: Vec::new(),
            },
            rebind(RenderResponse::Nothing),
            rebind(RenderResponse::Nothing),
            Outcome::default(),
            rebind(RenderResponse::Client(1)),
        ],
        "before grant, grant, first mode after grant, repeat, reconnect"
    );
    Ok(())
}
