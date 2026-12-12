use std::{
    sync::LazyLock,
    time::{Duration, Instant},
};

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
        AttentionCounts, AttentionSource, AttentionStatus, BlockedKind, ClientId, ClientInfo,
        Event, EventContext, EventType, InputMode, KeyWithModifier, ModeInfo, Mouse, MuteScope,
        PaneAttention, PaneId, PaneInfo, PaneManifest, PermissionStatus, PermissionType,
        PipeMessage, PipeSource, PluginCommand, RenderResponse, Slot, SlotId, SlotKind,
        TabAttention, TabInfo, actions::Action,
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
    #[error("settings fixture has no object at {0:?}")]
    FixturePath(String),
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
    Config::from_json(FIXTURE)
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
    TabInfo {
        position,
        tab_id: position,
        name: name.to_owned(),
        active,
        attention: TabAttention {
            counts: AttentionCounts {
                needs_you,
                failed,
                ..AttentionCounts::default()
            },
            ..TabAttention::default()
        },
        ..TabInfo::default()
    }
}

fn quiet(id: u32, is_focused: bool) -> PaneInfo {
    PaneInfo {
        id,
        title: "shell".to_owned(),
        is_focused,
        ..PaneInfo::default()
    }
}

fn with_status(status: AttentionStatus, source: Option<AttentionSource>) -> PaneInfo {
    PaneInfo {
        attention: PaneAttention {
            status,
            source,
            ..PaneAttention::default()
        },
        ..PaneInfo::default()
    }
}

fn needs_you(id: u32, kind: BlockedKind, source: Option<AttentionSource>) -> PaneInfo {
    let mut pane = PaneInfo {
        id,
        ..with_status(AttentionStatus::NeedsYou, source)
    };
    pane.attention.detail.kind = Some(kind);
    pane
}

fn asking(id: u32) -> PaneInfo {
    PaneInfo {
        id,
        ..with_status(AttentionStatus::NeedsYou, Some(AttentionSource::Bell))
    }
}

fn agent(status: AttentionStatus, child: Option<&str>) -> PaneInfo {
    let mut pane = with_status(status, Some(AttentionSource::ProgramStatus));
    pane.program_status.resize_with(1, Default::default);
    if let Some(record) = pane.program_status.first_mut() {
        record.id = child.map(str::to_owned);
    }
    pane
}

fn muted(status: AttentionStatus, scope: MuteScope) -> PaneInfo {
    PaneInfo {
        attention: PaneAttention {
            status,
            muted: Some(scope),
            ..PaneAttention::default()
        },
        ..PaneInfo::default()
    }
}

fn manifest(tabs: Vec<(usize, Vec<PaneInfo>)>) -> PaneManifest {
    PaneManifest {
        panes: tabs.into_iter().collect(),
    }
}

fn pane_update(panes: Vec<PaneInfo>) -> Event {
    Event::PaneUpdate(manifest(vec![(0, panes)]))
}

fn client_focus(client: ClientId, pane: PaneId) -> Event {
    Event::ListClients(vec![ClientInfo::new(client, pane, String::new(), true)])
}

fn mode(mode: InputMode) -> Event {
    Event::ModeUpdate(ModeInfo {
        mode,
        session_name: Some("dev".to_owned()),
        ..ModeInfo::default()
    })
}

const fn at(slot_id: Option<SlotId>, client_id: Option<ClientId>) -> EventContext {
    EventContext { slot_id, client_id }
}

fn timeline(bar: &mut StatusBar) -> impl FnMut(u64, EventContext, Event) -> Outcome + '_ {
    let start = Instant::now();
    move |seconds, context, event| bar.update(event, context, start + Duration::from_secs(seconds))
}

fn outcome<const N: usize>(render: RenderResponse, effects: [Effect; N]) -> Outcome {
    Outcome {
        render,
        effects: Vec::from(effects),
    }
}

fn highlight_panes(highlight: &[u32], unhighlight: &[u32]) -> Effect {
    let terminals = |ids: &[u32]| ids.iter().copied().map(PaneId::Terminal).collect();
    Effect::HighlightPanes {
        highlight: terminals(highlight),
        unhighlight: terminals(unhighlight),
    }
}

fn key(text: &'static str) -> Result<KeyWithModifier, Failure> {
    text.parse()
        .map_err(|error: Box<dyn std::error::Error>| Failure::Key {
            text,
            reason: error.to_string(),
        })
}

const fn view(tabs: &[TabInfo], mode: InputMode) -> ClientView<'_> {
    ClientView {
        mode,
        session: "dev",
        tabs,
        hover: None,
    }
}

fn styled(style: Style, value: &str) -> Line {
    let mut line = Line::default();
    line.push(style, value);
    line
}

fn hit_line(hit: Hit, style: Style, value: &str) -> Line {
    let mut line = Line::default();
    line.hit(hit, |line| {
        line.push(style, value);
    });
    line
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

fn text_generated(controls: bool, max_parts: usize) -> impl Strategy<Value = String> {
    let glyphs = [
        "a",
        "Z",
        " ",
        "می\u{200C}خواهم",
        "ا\u{0654}ب\u{064E}",
        "日",
        "本",
        "👨\u{200D}👩\u{200D}👧",
        "❤\u{FE0F}",
    ];
    let alphabet: Vec<_> = glyphs
        .into_iter()
        .chain(
            ["\x1b", "\x07", "\u{2028}"]
                .into_iter()
                .filter(move |_| controls),
        )
        .collect();
    prop::collection::vec(prop::sample::select(alphabet), 0..max_parts)
        .prop_map(|parts| parts.concat())
}

fn styled_segments(segments: &[String]) -> Line {
    let mut line = Line::default();
    for (index, segment) in segments.iter().enumerate() {
        let style = Style::new() | Effects::new().set(Effects::BOLD, !index.is_multiple_of(2));
        line.hit(Hit::Tab(index), |line| {
            line.push(style, segment);
        });
    }
    line
}

fn alert_state() -> Result<([TabInfo; 2], Attention), Failure> {
    let failed = PaneInfo {
        id: 11,
        title: "zsh".to_owned(),
        command_state: serde_json::from_value(json!({
            "phase": "Finished",
            "last": { "result": "Failed", "ended_ms": 1, "command": { "text": "cargo check", "source": "Shell" } },
            "reports_markers": false
        }))?,
        ..with_status(AttentionStatus::Failed, None)
    };
    Ok((
        [tab(0, "Tab #1", true, 0, 0), tab(1, "build", false, 1, 1)],
        Attention::default().update(&manifest(vec![(
            1,
            vec![needs_you(10, BlockedKind::Permission, None), failed],
        )])),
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
    let mut line = hit_line(Hit::Tab(0), red, "ab");
    line.append(&hit_line(Hit::Notice, blue, "日本語"));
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
    let clipped = styled(Style::new(), text).clip(cols);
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
    let mut line = hit_line(Hit::Tab(41), Style::new(), first);
    let mut suffix = hit_line(Hit::Notice, style, second);
    suffix.append(&hit_line(Hit::Session, style, "xy"));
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
    let mut line = hit_line(Hit::Session, Style::new(), "dev\n\x07\u{2028}session");
    line.append(&hit_line(Hit::Notice, Style::new(), "!"));
    assert_eq!(
        (plain(&line), line.width(), line.at(10)),
        ("devsession!".to_owned(), 11, Some(Hit::Notice))
    );
}

#[test]
fn compose_anchors_centers_translates_hits_and_refuses_overflow() -> Result<(), Failure> {
    let empty = Line::default();
    let left = hit_line(Hit::Tab(0), Style::new(), "LEFT");
    let center = hit_line(Hit::Notice, Style::new(), "! ask");
    let right = hit_line(Hit::Session, Style::new(), "RIGHT");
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
    for anchor in [2, usize::MAX] {
        let centered = Line::compose(&left, &center, &right, 24, anchor)
            .ok_or(Failure::Compose { cols: 24 })?;
        assert_eq!(
            centered.at(9),
            Some(Hit::Notice),
            "out-of-range anchor {anchor}"
        );
    }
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
    let left = styled(Style::new(), "❤");
    let right = styled(Style::new(), "\u{FE0F}");
    assert_eq!(Line::compose(&left, &Line::default(), &right, 1, 0), None);
}

#[proptest::property_test]
fn shorten_never_exceeds_cols_and_is_valid_grapheme_prefix(
    #[strategy = text_generated(true, 20)] text: String,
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
    #[strategy = prop::collection::vec(text_generated(false, 10), 0..6)] segments: Vec<String>,
    #[strategy = 0_usize..=80] cols: usize,
) {
    let clipped = styled_segments(&segments).clip(cols);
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
    #[strategy = prop::collection::vec(text_generated(false, 10), 0..6)] segments: Vec<String>,
) {
    let line = styled_segments(&segments);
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
    let object = document
        .pointer_mut(parent)
        .and_then(Value::as_object_mut)
        .ok_or_else(|| Failure::FixturePath(parent.to_owned()))?;
    let _ = match value {
        Some(value) => object.insert(field.to_owned(), value),
        None => object.remove(field),
    };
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
#[case::plugin(PaneInfo { is_plugin: true, ..asking(0) }, None)]
#[case::muted_pane(muted(AttentionStatus::NeedsYou, MuteScope::Pane), None)]
#[case::muted_tab(muted(AttentionStatus::Failed, MuteScope::Tab), None)]
#[case::muted_session(muted(AttentionStatus::Failed, MuteScope::Session), None)]
#[case::needs_you(
    needs_you(0, BlockedKind::Question, Some(AttentionSource::Notification)),
    Some(Status::Asking(Ask { kind: Some(BlockedKind::Question), source: Some(AttentionSource::Notification) }))
)]
#[case::failed(with_status(AttentionStatus::Failed, None), Some(Status::Counted(Counted::Failed { label: String::new() })))]
#[case::working_root_agent(
    agent(AttentionStatus::Working, None),
    Some(Status::Counted(Counted::Working))
)]
#[case::working_nested_session(
    PaneInfo { nested_session_name: Some("inner".to_owned()), ..agent(AttentionStatus::Working, None) },
    None
)]
#[case::working_non_root_program(agent(AttentionStatus::Working, Some("subtask")), None)]
#[case::working_shell_command(
    with_status(AttentionStatus::Working, Some(AttentionSource::ShellCommand)),
    Some(Status::Counted(Counted::Command { label: String::new() }))
)]
#[case::working_foreground_process(
    with_status(AttentionStatus::Working, Some(AttentionSource::ForegroundProcess)),
    Some(Status::Counted(Counted::Command { label: String::new() }))
)]
#[case::working_command_pane(
    with_status(AttentionStatus::Working, Some(AttentionSource::CommandPane)),
    Some(Status::Counted(Counted::Command { label: String::new() }))
)]
#[case::working_bell(
    with_status(AttentionStatus::Working, Some(AttentionSource::Bell)),
    None
)]
#[case::idle_root_agent(
    agent(AttentionStatus::Idle, None),
    Some(Status::Counted(Counted::Idle))
)]
#[case::idle_non_agent(with_status(AttentionStatus::Idle, None), None)]
fn pane_status_partitions(#[case] pane: PaneInfo, #[case] want: Option<Status>) {
    let attention = Attention::default().update(&manifest(vec![(0, vec![pane])]));
    assert_eq!(
        attention.items().first().map(|item| &item.status),
        want.as_ref()
    );
}

#[rstest]
#[case::running_wins(
    json!({ "command": { "text": "cargo test", "source": "Shell" }, "started_ms": 1 }),
    json!({ "result": "Failed", "ended_ms": 1, "command": { "text": "old command", "source": "Shell" } }),
    "cargo test"
)]
#[case::last_over_title(
    Value::Null,
    json!({ "result": "Failed", "ended_ms": 1, "command": { "text": "nix build", "source": "Shell" } }),
    "nix build"
)]
#[case::title_fallback_and_truncate(Value::Null, Value::Null, "01234567890123456789012…")]
fn failed_label_prefers_running_then_last_command_then_title(
    #[case] running: Value,
    #[case] last: Value,
    #[case] want: &str,
) -> Result<(), Failure> {
    let failed = PaneInfo {
        title: "012345678901234567890123456789".to_owned(),
        command_state: serde_json::from_value(json!({
            "phase": "Unknown", "running": running, "last": last, "reports_markers": false
        }))?,
        ..with_status(AttentionStatus::Failed, None)
    };
    let attention = Attention::default().update(&manifest(vec![(0, vec![failed])]));
    assert_eq!(
        attention.items().first().map(|item| &item.status),
        Some(&Status::Counted(Counted::Failed {
            label: want.to_owned()
        }))
    );
    Ok(())
}

#[test]
fn asks_keep_arrival_order_and_append_simultaneous_asks_by_tab_and_pane() {
    let order = |attention: &Attention| -> Vec<PaneId> {
        attention.asks().map(|(item, _)| item.id).collect()
    };
    let first = Attention::default().update(&manifest(vec![(1, vec![asking(10)])]));
    let second = first.update(&manifest(vec![(0, vec![asking(2)]), (1, vec![asking(10)])]));
    let third = second.update(&manifest(vec![(0, vec![asking(2)])]));
    let fourth = third.update(&manifest(vec![
        (0, vec![asking(2), asking(3)]),
        (1, vec![asking(5)]),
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
        session,
        ..view(&tabs, mode)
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
    let view = view(&tabs, mode);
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
    let attention = Attention::default().update(&manifest(vec![(
        3,
        vec![needs_you(7, BlockedKind::Question, None)],
    )]));
    let view = ClientView {
        session: "my-long-session",
        ..view(&tabs, InputMode::Normal)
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
        session,
        ..view(&tabs, InputMode::Normal)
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
    let (tabs, attention) = alert_state()?;
    let config = fixture()?;
    let view = ClientView {
        hover: Some(hit),
        ..view(&tabs, InputMode::Normal)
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
    let (tabs, attention) = alert_state()?;
    let config = fixture()?;
    let draw = |mode, hover, cols| {
        let view = ClientView {
            hover,
            ..view(&tabs, mode)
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
    let (tabs, attention) = alert_state()?;
    let mut config = fixture()?;
    config.next.word = "jump".to_owned();
    config.done.key = "↵".to_owned();
    config.done.word = "ok".to_owned();
    let draw = |mode| {
        let view = view(&tabs, mode);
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
    let mut config = fixture()?;
    config.done.keep = keep;
    let tabs = [tab(0, "main", true, 0, 0)];
    let view = view(&tabs, InputMode::Pane);
    let observed = (0..=60)
        .map(|cols| plain(&Bar::Bottom.draw(&config, &Attention::default(), view, cols)))
        .find(|line| line.contains('⏎') && !line.contains("⏎ done"));
    assert_eq!(observed.is_some(), bare, "keep={keep}: {observed:?}");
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
    let (tabs, alerts) = alert_state()?;
    let config = fixture()?;
    let attention = if asks { alerts } else { Attention::default() };
    let view = view(&tabs, mode);
    let draw = |cols| plain(&Bar::Bottom.draw(&config, &attention, view, cols));
    let wide = draw(140);
    assert!(wide.contains(head), "{mode:?}: {wide}");
    assert_eq!(
        (0..=140).map(|cols| (cols, draw(cols))).find(|(_, text)| {
            text.split_once(head).is_some_and(|(hints, legend)| {
                !hints.ends_with(' ') || !legend.ends_with(" ▌") || legend.ends_with("  ▌")
            })
        }),
        None,
        "{mode:?} asks={asks}"
    );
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
    let view = view(&tabs, mode);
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
    #[strategy = text_generated(false, 10)] session: String,
    #[strategy = any::<bool>()] hovered: bool,
) {
    static CONFIG: LazyLock<Result<Config, serde_json::Error>> = LazyLock::new(fixture);
    let config = CONFIG
        .as_ref()
        .map_err(|error| TestCaseError::fail(error.to_string()))?;
    let attention = Attention::default().update(&manifest(vec![(
        1,
        vec![needs_you(9, BlockedKind::Question, None)],
    )]));
    let tabs = [
        tab(0, "main", true, 0, 0),
        tab(1, "می\u{200C}خواهم", false, 1, 0),
        tab(2, "tests", false, 0, 1),
    ];
    let view = ClientView {
        session: &session,
        hover: hovered.then_some(Hit::Notice),
        ..view(&tabs, mode)
    };
    let widths =
        [Bar::Top, Bar::Bottom].map(|bar| bar.draw(config, &attention, view, cols).width());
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
#[case::agent(agent(AttentionStatus::Working, None), Outcome::default())]
#[case::asking(asking(0), Outcome::default())]
#[case::failed(with_status(AttentionStatus::Failed, None), outcome(RenderResponse::All, [Effect::ListClients]))]
fn pane_retitles_redraw_only_where_a_readout_shows_the_label(
    #[case] pane: PaneInfo,
    #[case] want: Outcome,
) -> Result<(), Failure> {
    let mut bar = StatusBar::new(fixture()?);
    let mut send = timeline(&mut bar);
    let _ = send(0, at(None, None), pane_update(vec![pane.clone()]));
    let renamed = PaneInfo {
        title: "second".to_owned(),
        ..pane
    };
    assert_eq!(send(1, at(None, None), pane_update(vec![renamed])), want);
    Ok(())
}

#[test]
fn pane_updates_redraw_on_attention_changes_and_list_clients_on_focus_moves() -> Result<(), Failure>
{
    let mut bar = StatusBar::new(fixture()?);
    let t0 = Instant::now();
    let mut failed = quiet(2, false);
    failed.attention.status = AttentionStatus::Failed;
    let mut update = |panes| bar.update(pane_update(panes), at(None, None), t0);
    let outcomes = [
        update(vec![quiet(1, true), quiet(2, false)]),
        update(vec![quiet(1, true), quiet(2, false)]),
        update(vec![quiet(1, false), quiet(2, true)]),
        update(vec![quiet(1, false), failed]),
    ];
    assert_eq!(
        outcomes,
        [
            outcome(
                RenderResponse::All,
                [highlight_panes(&[], &[1, 2]), Effect::ListClients]
            ),
            Outcome::default(),
            outcome(RenderResponse::Nothing, [Effect::ListClients]),
            outcome(RenderResponse::All, [Effect::ListClients]),
        ],
        "first update, same panes, focus move, pane 2 fails"
    );
    Ok(())
}

#[test]
fn pipe_focuses_next_ask_for_named_or_sole_client() -> Result<(), Failure> {
    let mut bar = StatusBar::new(fixture()?);
    let t0 = Instant::now();
    let _ = bar.update(pane_update(vec![asking(10)]), at(None, None), t0);
    let _ = bar.update(mode(InputMode::Normal), at(None, Some(1)), t0);
    let next = PipeMessage::new(PipeSource::Keybind, "next", &None, &None, false);
    let other = PipeMessage::new(PipeSource::Keybind, "other", &None, &None, false);
    let focus = outcome(
        RenderResponse::Nothing,
        [Effect::FocusPane(PaneId::Terminal(10))],
    );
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
        pane_update(vec![asking(10), asking(20)]),
        at(None, None),
        t0,
    );
    let _ = bar.update(
        Event::TabUpdate(vec![tab(0, "one", true, 2, 0)]),
        at(None, Some(1)),
        t0,
    );
    let _ = bar.update(client_focus(1, PaneId::Terminal(10)), at(None, None), t0);
    let line = bar
        .render(100, 1, 1)
        .cloned()
        .ok_or(Failure::Undrawn { slot: 1 })?;
    let click = |bar: &mut StatusBar, hit| -> Result<Vec<Effect>, Failure> {
        let column = hit_column(&line, hit)?;
        Ok(bar
            .update(
                Event::Mouse(Mouse::LeftClick(0, column)),
                at(Some(1), Some(1)),
                t0,
            )
            .effects)
    };
    let away = click(&mut bar, Hit::Notice)?;
    let _ = bar.update(pane_update(vec![asking(10)]), at(None, None), t0);
    assert_eq!(
        (
            away,
            click(&mut bar, Hit::Notice)?,
            click(&mut bar, Hit::Tab(0))?,
            click(&mut bar, Hit::Session)?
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
        .map(|id| PaneInfo {
            id,
            ..with_status(status, None)
        })
        .collect();
    let _ = bar.update(pane_update(panes), at(None, None), t0);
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
        let _ = bar.update(client_focus(1, focus), at(None, None), t0);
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
    let mut asks = asking(2);
    let first = bar.update(
        pane_update(vec![quiet(1, true), asks.clone()]),
        at(None, None),
        t0,
    );
    asks.is_focused = true;
    let moved = bar.update(pane_update(vec![quiet(1, false), asks]), at(None, None), t0);
    let focused = bar.update(client_focus(7, PaneId::Terminal(2)), at(None, None), t0);
    assert_eq!(
        [first, moved, focused],
        [
            outcome(
                RenderResponse::All,
                [highlight_panes(&[2], &[1]), Effect::ListClients]
            ),
            outcome(RenderResponse::Nothing, [Effect::ListClients]),
            outcome(RenderResponse::Nothing, [highlight_panes(&[], &[2])]),
        ],
        "asking pane 2 lights up, focus moves without redraw, client 7 focusing it unlights it"
    );
    assert_eq!(
        bar.client_disconnected(7),
        Some(highlight_panes(&[2], &[])),
        "client 7 leaving lights pane 2 again"
    );
    Ok(())
}

#[test]
fn hover_timers_expire_per_client() -> Result<(), Failure> {
    let mut bar = StatusBar::new(fixture()?);
    let _ = bar.slot_added(&slot(1, Some("top"), SlotKind::Pane))?;
    let _ = bar.slot_added(&slot(2, Some("bottom"), SlotKind::Pane))?;
    for client in [1, 2] {
        let _ = bar.update(
            Event::TabUpdate(vec![tab(0, "main", true, 0, 0)]),
            at(None, Some(client)),
            Instant::now(),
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
    let hover = |column| Event::Mouse(Mouse::Hover(0, column));
    let global = at(None, None);
    let mut send = timeline(&mut bar);
    let outcomes = [
        send(0, at(Some(1), Some(1)), hover(first)),
        send(1, at(Some(2), Some(1)), hover(first)),
        send(4, at(Some(1), Some(2)), hover(second)),
        send(10, global, Event::Timer(10.0)),
        send(14, global, Event::Timer(4.0)),
    ];
    assert_eq!(
        outcomes,
        [
            outcome(
                RenderResponse::Client(1),
                [Effect::SetTimeout(Duration::from_secs(10))]
            ),
            Outcome::default(),
            outcome(RenderResponse::Client(2), []),
            outcome(
                RenderResponse::Client(1),
                [Effect::SetTimeout(Duration::from_secs(4))]
            ),
            outcome(RenderResponse::Client(2), []),
        ],
        "top hover at 0s, bottom hover ignored, client 2 at 4s, expiries at 10s and 14s"
    );
    Ok(())
}

#[test]
fn clearing_and_reentering_hover_reuses_the_pending_timer() -> Result<(), Failure> {
    let mut bar = StatusBar::new(fixture()?);
    let _ = bar.slot_added(&slot(1, Some("top"), SlotKind::Pane))?;
    let _ = bar.update(
        Event::TabUpdate(vec![tab(0, "main", true, 0, 0)]),
        at(None, Some(1)),
        Instant::now(),
    );
    let column = hit_column(
        bar.render(100, 1, 1).ok_or(Failure::Undrawn { slot: 1 })?,
        Hit::Tab(0),
    )?;
    let hover = |column| Event::Mouse(Mouse::Hover(0, column));
    let top = at(Some(1), Some(1));
    let global = at(None, None);
    let mut send = timeline(&mut bar);
    let outcomes = [
        send(0, top, hover(column)),
        send(1, top, hover(0)),
        send(2, top, hover(column)),
        send(10, global, Event::Timer(10.0)),
        send(12, global, Event::Timer(2.0)),
        send(13, top, hover(column)),
    ];
    assert_eq!(
        outcomes,
        [
            outcome(
                RenderResponse::Client(1),
                [Effect::SetTimeout(Duration::from_secs(10))]
            ),
            outcome(RenderResponse::Client(1), []),
            outcome(RenderResponse::Client(1), []),
            outcome(
                RenderResponse::Nothing,
                [Effect::SetTimeout(Duration::from_secs(2))]
            ),
            outcome(RenderResponse::Client(1), []),
            outcome(
                RenderResponse::Client(1),
                [Effect::SetTimeout(Duration::from_secs(10))]
            ),
        ]
    );
    Ok(())
}

#[test]
fn keys_rebind_once_per_client_after_permission() -> Result<(), Failure> {
    let mut bar = StatusBar::new(fixture()?);
    let t0 = Instant::now();
    let rebind = |render| outcome(render, [Effect::RebindNextKeys]);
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
            outcome(RenderResponse::Client(1), []),
            rebind(RenderResponse::Nothing),
            rebind(RenderResponse::Nothing),
            Outcome::default(),
            rebind(RenderResponse::Client(1)),
        ],
        "before grant, grant, first mode after grant, repeat, reconnect"
    );
    Ok(())
}
