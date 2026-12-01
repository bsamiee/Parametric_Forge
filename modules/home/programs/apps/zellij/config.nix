{
  lib,
  pkgs,
  theme,
  chords,
  host,
  ...
}: let
  inherit (theme) roles;

  pH = chords.zellij.prefix.hyper;
  inherit (chords) modes layers;
  inherit (chords.zellij) normal;

  # --- [MODE_INTERIOR_ROW_TABLE]
  bind = keys: actions: {inherit keys actions;};
  hintOf = h:
    if builtins.length h == 3
    then {
      k = builtins.elemAt h 0;
      l = builtins.elemAt h 1;
      rank = builtins.elemAt h 2;
    }
    else if builtins.length h == 2
    then {
      l = builtins.elemAt h 0;
      rank = builtins.elemAt h 1;
    }
    else throw "zellij hint tuple wants [l rank] or [k l rank]: ${builtins.toJSON h}";
  bindH = keys: actions: h: {
    inherit keys actions;
    hint = hintOf h;
  };
  hintRow = k: l: rank: {hint = {inherit k l rank;};};
  mkExit = key: bind ["${pH} ${key}"] [normal];
  launchRow = key: plugin: l: rank:
    bindH [key] [
      {
        LaunchOrFocusPlugin = {
          _args = [plugin];
          floating = true;
          move_to_focused_tab = true;
        };
      }
      normal
    ] [l rank];
  navRows = [
    (bind ["j" "Down"] [{ScrollDown = {};}])
    (bind ["k" "Up"] [{ScrollUp = {};}])
    (bind ["l" "Right"] [{PageScrollDown = {};}])
    (bind ["h" "Left"] [{PageScrollUp = {};}])
    (bind ["d"] [{HalfPageScrollDown = {};}])
    (bind ["u"] [{HalfPageScrollUp = {};}])
    (bindH ["["] [{ScrollToPreviousPrompt = {};}] ["[ ]" "prompt" 70])
    (bind ["]"] [{ScrollToNextPrompt = {};}])
    (bindH ["m"] [{SelectCommandAtScrollPosition = {};}] ["select" 80])
  ];
  modeTable = {
    locked = {
      chip = "LOCKED";
      tail = "none";
      rows = [(bindH ["${pH} ${modes.locked.exitKey}"] [normal] ["${layers.hyper.chip}${modes.locked.exitKey}" "unlock" 10])];
    };
    tab = {
      chip = "TAB";
      rows =
        [
          (mkExit modes.tab.key)
          (bindH ["[" "Left"] [{GoToPreviousTab = {};}] ["[ ]" "switch" 10])
          (bind ["]" "Right"] [{GoToNextTab = {};}])
          (bindH [";"] [{MoveTab = "Left";}] ["; '" "move" 20])
          (bind ["'"] [{MoveTab = "Right";}])
          (bindH ["r"] [{SwitchToMode = "RenameTab";} {TabNameInput = 0;}] ["rename" 50])
          (bindH ["n"] [{NewTab = {};}] ["new" 30])
          (bindH ["x"] [{CloseTab = {};}] ["close" 40])
          (bindH ["u"] [{MuteTab = {};} normal] ["mute" 80])
        ]
        ++ map (i:
          if i == 1
          then bindH ["1"] [{GoToTab = 1;}] ["1-9" "jump" 60]
          else bind [(toString i)] [{GoToTab = i;}]) (lib.range 1 9)
        ++ [(bindH ["Tab"] [{ToggleTab = {};}] ["⇥" "toggle" 70])];
    };
    pane = {
      chip = "PANE";
      rows = [
        (mkExit modes.pane.key)
        (bindH ["h" "Left"] [{MoveFocus = "Left";}] ["hjkl" "focus" 10])
        (bind ["l" "Right"] [{MoveFocus = "Right";}])
        (bind ["j" "Down"] [{MoveFocus = "Down";}])
        (bind ["k" "Up"] [{MoveFocus = "Up";}])
        (bind ["b"] [{BreakPane = {};}])
        (bind ["]"] [{BreakPaneRight = {};}])
        (bind ["["] [{BreakPaneLeft = {};}])
        (bind ["p"] [{SwitchFocus = {};}])
        (bindH ["n"] [{NewPane = {};} normal] ["new" 20])
        (bindH ["d"] [{NewPane = "Down";} normal] ["down" 30])
        (bindH ["r"] [{NewPane = "Right";} normal] ["right" 40])
        (bindH ["s"] [{NewPane = "stacked";} normal] ["stack" 50])
        (bindH ["x"] [{CloseFocus = {};} normal] ["close" 60])
        (bindH ["f"] [{ToggleFocusFullscreen = {};} normal] ["full" 70])
        (bindH ["z"] [{TogglePaneFrames = {};} normal] ["frames" 120])
        (bindH ["w"] [{ToggleFloatingPanes = {};} normal] ["float all" 90])
        (bindH ["e"] [{TogglePaneEmbedOrFloating = {};} normal] ["float" 80])
        (bindH ["c"] [{SwitchToMode = "RenamePane";} {PaneNameInput = 0;}] ["rename" 100])
        (bindH ["i"] [{TogglePanePinned = {};} normal] ["pin" 110])
        (bindH ["v"] [{WatchPane = {};} normal] ["watch" 130])
        (bindH ["u"] [{MutePane = {};} normal] ["mute" 140])
        (bind ["g"] [{IgnorePaneOutput = {};} normal])
        (bind [";"] [{FocusLastPane = {};}])
        (bindH ["a"] [{NewFloatingPane = {};} normal] ["new float" 85])
        (bind ["Shift f"] [{ToggleFocusNoUiFullscreen = {};} normal])
        (bind ["Shift z"] [{ToggleBars = {};} normal])
      ];
    };
    move = {
      chip = "MOVE";
      rows = [
        (mkExit modes.move.key)
        (bindH ["m" "Tab"] [{MovePane = {};}] ["next" 20])
        (bindH ["p"] [{MovePaneBackwards = {};}] ["prev" 30])
        (bindH ["h" "Left"] [{MovePane = "Left";}] ["hjkl" "move" 10])
        (bind ["j" "Down"] [{MovePane = "Down";}])
        (bind ["k" "Up"] [{MovePane = "Up";}])
        (bind ["l" "Right"] [{MovePane = "Right";}])
      ];
    };
    resize = {
      chip = "RESIZE";
      rows = [
        (mkExit modes.resize.key)
        (bindH ["h" "Left"] [{Resize = "Increase Left";}] ["hjkl" "grow" 10])
        (bind ["j" "Down"] [{Resize = "Increase Down";}])
        (bind ["k" "Up"] [{Resize = "Increase Up";}])
        (bind ["l" "Right"] [{Resize = "Increase Right";}])
        (bindH ["H"] [{Resize = "Decrease Left";}] ["HJKL" "shrink" 20])
        (bind ["J"] [{Resize = "Decrease Down";}])
        (bind ["K"] [{Resize = "Decrease Up";}])
        (bind ["L"] [{Resize = "Decrease Right";}])
        (bindH ["=" "+"] [{Resize = "Increase";}] ["= -" "all" 30])
        (bind ["-"] [{Resize = "Decrease";}])
      ];
    };
    scroll = {
      chip = "SCROLL";
      rows =
        [
          (mkExit modes.scroll.key)
          (bindH ["e"] [{EditScrollback = {};} normal] ["edit" 40])
          (bindH ["s"] [{SwitchToMode = "EnterSearch";} {SearchInput = 0;}] ["search" 50])
          (bindH ["Ctrl c"] [{ScrollToBottom = {};} normal] ["⌃c" "bottom" 60])
          (bindH ["c"] [{CopyLastCommandOutput = {};} normal] ["copy output" 65])
        ]
        ++ navRows
        ++ [
          (hintRow "jk" "line" 10)
          (hintRow "hl" "page" 20)
          (hintRow "du" "half" 30)
        ];
    };
    search = {
      chip = "SEARCH";
      rows =
        [
          (mkExit modes.scroll.key)
          (bind ["Ctrl c"] [{ScrollToBottom = {};} normal])
          (bindH ["c"] [{SearchToggleOption = "CaseSensitivity";}] ["case" 20])
          (bindH ["w"] [{SearchToggleOption = "Wrap";}] ["wrap" 30])
          (bindH ["o"] [{SearchToggleOption = "WholeWord";}] ["word" 40])
          (bindH ["n"] [{Search = "down";}] ["n p" "next prev" 10])
          (bind ["p"] [{Search = "up";}])
        ]
        ++ navRows
        ++ [(hintRow "jk" "scroll" 50)];
    };
    session = {
      chip = "SESSION";
      rows = [
        (mkExit modes.session.key)
        (bindH ["d"] [{Detach = {};}] ["detach" 20])
        (bindH ["i"] [{ToggleSessionCard = {};} normal] ["inbox" 3])
        (bindH [chords.zellij.next.key] (chords.zellij.next.actions ++ [normal]) ["next" 5])
        (bindH ["u"] [{MuteSession = {};} normal] ["mute" 7])
        (bindH ["Tab"] [{ToggleSession = {};} normal] ["⇥" "last" 8])
        (bindH ["Left"] [{GoToPreviousSession = {};} normal] ["← →" "history" 9])
        (bind ["Right"] [{GoToNextSession = {};} normal])
        (launchRow "s" "session-manager" "manager" 10)
        (launchRow "l" "zellij:layout-manager" "layouts" 25)
        (launchRow "c" "configuration" "config" 30)
        (launchRow "p" "plugin-manager" "plugins" 40)
        (launchRow "a" "zellij:about" "about" 50)
      ];
    };
    entersearch = {
      chip = "FIND";
      note = "type query";
      tail = "none";
      rows = [
        (bindH ["Ctrl c" "Esc"] [{SwitchToMode = "Scroll";}] ["esc" "back" 20])
        (bindH ["Enter"] [{SwitchToMode = "Search";}] ["⏎" "search" 10])
      ];
    };
    renametab = {
      chip = "RENAME TAB";
      note = "type name";
      tail = "none";
      rows = [
        (bind ["Ctrl c"] [normal])
        (bindH ["Esc"] [{UndoRenameTab = {};} {SwitchToMode = "Tab";}] ["esc" "undo" 20])
        (hintRow "⏎" "done" 10)
      ];
    };
    renamepane = {
      chip = "RENAME PANE";
      note = "type name";
      tail = "none";
      rows = [
        (bind ["Ctrl c"] [normal])
        (bindH ["Esc"] [{UndoRenamePane = {};} {SwitchToMode = "Pane";}] ["esc" "undo" 20])
        (hintRow "⏎" "done" 10)
      ];
    };
    prompt = {
      chip = "PROMPT";
      tail = "none";
      rows = [];
    };
    tmux = {
      chip = "TMUX";
      rows = [
        (bind ["${pH} ${modes.tmux.key}"] [{Write = 2;} normal])
        (bind ["["] [{SwitchToMode = "Scroll";}])
        (bindH ["\""] [{NewPane = "Down";} normal] ["\" %" "split" 10])
        (bind ["%"] [{NewPane = "Right";} normal])
        (bindH ["z"] [{ToggleFocusFullscreen = {};} normal] ["zoom" 30])
        (bindH ["c"] [{NewTab = {};} normal] ["tab" 20])
        (bind [","] [{SwitchToMode = "RenameTab";}])
        (bind ["p"] [{GoToPreviousTab = {};} normal])
        (bindH ["n"] [{GoToNextTab = {};} normal] ["n p" "tab ±" 40])
        (bind ["Left"] [{MoveFocus = "Left";} normal])
        (bind ["Right"] [{MoveFocus = "Right";} normal])
        (bind ["Down"] [{MoveFocus = "Down";} normal])
        (bind ["Up"] [{MoveFocus = "Up";} normal])
        (bindH ["h"] [{MoveFocus = "Left";} normal] ["hjkl" "focus" 50])
        (bind ["l"] [{MoveFocus = "Right";} normal])
        (bind ["j"] [{MoveFocus = "Down";} normal])
        (bind ["k"] [{MoveFocus = "Up";} normal])
        (bind ["o"] [{FocusNextPane = {};}])
        (bindH ["d"] [{Detach = {};}] ["detach" 60])
        (bind ["x"] [{CloseFocus = {};} normal])
      ];
    };
  };

  # --- [KEYBINDINGS]
  modeBinds = lib.concatLists (lib.mapAttrsToList (name: m: let
    binds = lib.filter (r: r ? keys) m.rows;
  in
    lib.optional (binds != []) {${name}._children = map (r: chords.zellij.bind r.keys r.actions) binds;})
  modeTable);
  keybinds = {
    _props.clear-defaults = true;
    _children =
      [
        {normal._children = chords.zellij.normalBinds;}
        {
          shared_except = {
            _args = ["locked"];
            _children = chords.zellij.hyperBinds ++ chords.zellij.superBinds;
          };
        }
        {
          shared_except = {
            _args = ["normal" "locked"];
            _children = [(chords.zellij.bind ["Enter" "Esc"] [normal])];
          };
        }
      ]
      ++ chords.zellij.entryBinds
      ++ modeBinds;
  };

  # --- [STATUSBAR_DATA]
  rsStr = builtins.toJSON;
  rsHex = color: "0x${lib.removePrefix "#" color.hex}";
  variants = {
    normal = "Normal";
    locked = "Locked";
    resize = "Resize";
    pane = "Pane";
    tab = "Tab";
    scroll = "Scroll";
    entersearch = "EnterSearch";
    search = "Search";
    renametab = "RenameTab";
    renamepane = "RenamePane";
    renamesession = "RenameSession";
    session = "Session";
    move = "Move";
    prompt = "Prompt";
    tmux = "Tmux";
  };
  barLayers = {
    hyper = roles.accent.secondary;
    super = roles.accent.structural;
  };
  layerRs = n: "pub const ${lib.toUpper n}: Layer = Layer { mark: ${rsStr layers.${n}.chip}, color: ${rsHex barLayers.${n}}, name: ${rsStr (lib.toLower layers.${n}.name)} };";
  hintRs = h: "(${rsStr h.k}, ${rsStr h.l}, ${lib.boolToString (h.k == chords.zellij.sheetKey)})";
  groupRs = g: "Group { layer: ${g.layer or "None"}, joined: ${lib.boolToString (g.joined or false)}, hints: &[${lib.concatMapStringsSep ", " hintRs g.hints}] }";
  groupsOf = name: m:
    if name == "normal"
    then [
      {
        layer = "Some(&HYPER)";
        hints = chords.zellij.ribbon.hyperGroup;
      }
      {
        layer = "Some(&SUPER)";
        hints = chords.zellij.ribbon.superGroup;
      }
    ]
    else if name == "locked"
    then [
      {
        layer = "Some(&HYPER)";
        joined = true;
        hints = [
          {
            k = modes.locked.exitKey;
            l = "unlock";
          }
        ];
      }
    ]
    else [
      {
        hints = map (x: {
          k = x.hint.k or (builtins.head x.keys);
          inherit (x.hint) l;
        }) (lib.sort (a: b: a.hint.rank < b.hint.rank) (lib.filter (x: x ? hint) (m.rows or [])));
      }
    ];
  ribbonRs = name: m: let
    fill = roles.mode.${name};
    label =
      if fill.hex == roles.surface.selected.hex
      then roles.text.primary
      else roles.text.inverse;
  in "        InputMode::${variants.${name}} => Ribbon { chip: ${rsStr m.chip}, fill: ${rsHex fill}, label: ${rsHex label}, note: ${rsStr (m.note or "")}, groups: &[${lib.concatMapStringsSep ", " groupRs (groupsOf name m)}], done: ${lib.boolToString ((m.tail or "done") == "done")} },";
  ribbonModes =
    modeTable
    // {
      normal = {
        chip = "NORMAL";
        tail = "none";
      };
      renamesession = {
        chip = "RENAME SESSION";
        note = "type name";
        tail = "none";
      };
    };
  statusbarData = pkgs.writeText "statusbar-data.rs" ''
    pub const PALETTE: Palette = Palette {
        surface: ${rsHex roles.surface.surface},
        fg: ${rsHex roles.text.primary},
        muted: ${rsHex roles.text.muted},
        subtle: ${rsHex roles.text.subtle},
        selected: ${rsHex roles.surface.selected},
        inverse: ${rsHex roles.text.inverse},
        focus: ${rsHex roles.accent.primary},
        session: ${rsHex roles.accent.secondary},
        run: ${rsHex roles.inbox.working},
        idle: ${rsHex roles.state.info},
        need: ${rsHex roles.inbox.needs_you},
        fail: ${rsHex roles.inbox.failed},
    };
    ${layerRs "hyper"}
    ${layerRs "super"}
    pub const NEXT_KEY: &str = ${rsStr chords.zellij.next.key};
    pub const NEXT_CHORD: &str = ${rsStr "${pH} ${chords.zellij.next.key}"};
    pub const NEXT_MODES: &[InputMode] = &[${lib.concatMapStringsSep ", " (v: "InputMode::${v}") (lib.attrValues (removeAttrs variants ["locked"]))}];
    pub const fn ribbon(mode: InputMode) -> Ribbon {
        match mode {
    ${lib.concatStringsSep "\n" (lib.mapAttrsToList ribbonRs ribbonModes)}
        }
    }
  '';
in {
  imports = [../chords.nix];
  _module.args.statusbarData = statusbarData;

  programs.zellij.settings = {
    theme = "dracula";
    default_shell = host.user.shell;
    post_command_discovery_hook = "set -- $RESURRECT_COMMAND; case $1:$2:$# in claude:attach:3|claude:--resume:3) echo zellij-claude $2 $3 ;; *) echo ${host.user.shell} ;; esac";
    show_startup_tips = false;
    show_release_notes = false;
    show_setup_screen = false;
    simplified_ui = true;
    auto_layout = false;
    visual_bell = false;
    mouse_hover_tips = false;
    pane_frame_style = "full";
    stacked_pane_list = false;
    serialize_pane_viewport = true;
    scrollback_lines_to_serialize = 5000;
    scroll_buffer_size = 100000;
    host_notification_protocol = "off";
    env = {
      TERM = "xterm-256color";
      COLORTERM = "truecolor";
    };
    attention = {
      host_status = false;
      track_commands = true;
      tray_badge_colors = lib.mapAttrs (_: c: c.hex) roles.inbox;
    };
    plugins = {
      zellij-forgot._props.location = "file:~/.config/zellij/plugins/zellij_forgot.wasm";
      statusbar-top = {
        _props.location = "file:~/.config/zellij/plugins/statusbar.wasm";
        role = "top";
      };
      statusbar-bottom = {
        _props.location = "file:~/.config/zellij/plugins/statusbar.wasm";
        role = "bottom";
      };
    };
    inherit keybinds;
  };
}
