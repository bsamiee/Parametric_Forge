{
  lib,
  theme,
  chords,
  host,
  zellijPlugins,
  ...
}:
let
  inherit (theme) roles;

  pH = chords.zellij.prefix.hyper;
  inherit (chords) modes layers;
  inherit (chords.zellij) aliases next normal;

  # --- [MODE_TABLE]
  bind = keys: actions: { inherit keys actions; };
  bindN =
    keys: action:
    bind keys [
      action
      normal
    ];
  hintFields = {
    "2" = [
      "l"
      "rank"
    ];
    "3" = [
      "k"
      "l"
      "rank"
    ];
  };
  hintOf =
    h:
    let
      fields =
        hintFields.${toString (builtins.length h)}
        or (throw "zellij hint tuple wants [l rank] or [k l rank]: ${builtins.toJSON h}");
    in
    lib.zipListsWith lib.nameValuePair fields h |> lib.listToAttrs;
  bindH = keys: actions: h: {
    inherit keys actions;
    hint = hintOf h;
  };
  bindNH =
    keys: action: h:
    bindH keys [ action normal ] h;
  hintRow = k: l: rank: { hint = { inherit k l rank; }; };
  mkExit = key: bind [ "${pH} ${key}" ] [ normal ];
  launchRow =
    key: plugin: l: rank:
    bindNH [ key ]
      {
        LaunchOrFocusPlugin = {
          _args = [ plugin ];
          floating = true;
          move_to_focused_tab = true;
        };
      }
      [
        l
        rank
      ];
  renameMode = chip: undo: back: {
    inherit chip;
    note = "type name";
    done = false;
    rows = [
      (bind [ "Ctrl c" ] [ normal ])
      (bindH [ "Esc" ]
        [
          { ${undo} = { }; }
          { SwitchToMode = back; }
        ]
        [ "esc" "undo" 20 ]
      )
      (hintRow "⏎" "done" 10)
    ];
  };
  navRows = [
    (bind [ "j" "Down" ] [ { ScrollDown = { }; } ])
    (bind [ "k" "Up" ] [ { ScrollUp = { }; } ])
    (bind [ "l" "Right" ] [ { PageScrollDown = { }; } ])
    (bind [ "h" "Left" ] [ { PageScrollUp = { }; } ])
    (bind [ "d" ] [ { HalfPageScrollDown = { }; } ])
    (bind [ "u" ] [ { HalfPageScrollUp = { }; } ])
    (bindH [ "[" ] [ { ScrollToPreviousPrompt = { }; } ] [ "[ ]" "prompt" 70 ])
    (bind [ "]" ] [ { ScrollToNextPrompt = { }; } ])
    (bindH [ "m" ] [ { SelectCommandAtScrollPosition = { }; } ] [ "select" 80 ])
  ];
  modeTable = {
    locked = {
      chip = "LOCKED";
      done = false;
      rows = [
        (bindH [
          "${pH} ${modes.locked.exitKey}"
        ] [ normal ] [ "${layers.hyper.chip}${modes.locked.exitKey}" "unlock" 10 ])
      ];
    };
    tab = {
      chip = "TAB";
      rows = [
        (mkExit modes.tab.key)
        (bindH [ "[" "Left" ] [ { GoToPreviousTab = { }; } ] [ "[ ]" "switch" 10 ])
        (bind [ "]" "Right" ] [ { GoToNextTab = { }; } ])
        (bindH [ ";" ] [ { MoveTab = "Left"; } ] [ "; '" "move" 20 ])
        (bind [ "'" ] [ { MoveTab = "Right"; } ])
        (bindH [ "r" ]
          [
            { SwitchToMode = "RenameTab"; }
            { TabNameInput = 0; }
          ]
          [ "rename" 50 ]
        )
        (bindH [ "n" ] [ { NewTab = { }; } ] [ "new" 30 ])
        (bindH [ "x" ] [ { CloseTab = { }; } ] [ "close" 40 ])
        (bindNH [ "u" ] { MuteTab = { }; } [
          "mute"
          80
        ])
        (bindH [ "1" ] [ { GoToTab = 1; } ] [ "1-9" "jump" 60 ])
      ]
      ++ map (i: bind [ (toString i) ] [ { GoToTab = i; } ]) (lib.range 2 9)
      ++ [ (bindH [ "Tab" ] [ { ToggleTab = { }; } ] [ "⇥" "toggle" 70 ]) ];
    };
    pane = {
      chip = "PANE";
      rows = [
        (mkExit modes.pane.key)
        (bindH [ "h" "Left" ] [ { MoveFocus = "Left"; } ] [ "hjkl" "focus" 10 ])
        (bind [ "l" "Right" ] [ { MoveFocus = "Right"; } ])
        (bind [ "j" "Down" ] [ { MoveFocus = "Down"; } ])
        (bind [ "k" "Up" ] [ { MoveFocus = "Up"; } ])
        (bind [ "b" ] [ { BreakPane = { }; } ])
        (bind [ "]" ] [ { BreakPaneRight = { }; } ])
        (bind [ "[" ] [ { BreakPaneLeft = { }; } ])
        (bind [ "p" ] [ { SwitchFocus = { }; } ])
        (bindNH [ "n" ] { NewPane = { }; } [
          "new"
          20
        ])
        (bindNH [ "d" ] { NewPane = "Down"; } [
          "down"
          30
        ])
        (bindNH [ "r" ] { NewPane = "Right"; } [
          "right"
          40
        ])
        (bindNH [ "s" ] { NewPane = "stacked"; } [
          "stack"
          50
        ])
        (bindNH [ "x" ] { CloseFocus = { }; } [
          "close"
          60
        ])
        (bindNH [ "f" ] { ToggleFocusFullscreen = { }; } [
          "full"
          70
        ])
        (bindNH [ "z" ] { TogglePaneFrames = { }; } [
          "frames"
          120
        ])
        (bindNH [ "w" ] { ToggleFloatingPanes = { }; } [
          "float all"
          90
        ])
        (bindNH [ "e" ] { TogglePaneEmbedOrFloating = { }; } [
          "float"
          80
        ])
        (bindH [ "c" ]
          [
            { SwitchToMode = "RenamePane"; }
            { PaneNameInput = 0; }
          ]
          [ "rename" 100 ]
        )
        (bindNH [ "i" ] { TogglePanePinned = { }; } [
          "pin"
          110
        ])
        (bindNH [ "v" ] { WatchPane = { }; } [
          "watch"
          130
        ])
        (bindNH [ "u" ] { MutePane = { }; } [
          "mute"
          140
        ])
        (bindN [ "g" ] { IgnorePaneOutput = { }; })
        (bind [ ";" ] [ { FocusLastPane = { }; } ])
        (bindNH [ "a" ] { NewFloatingPane = { }; } [
          "new float"
          85
        ])
        (bindN [ "Shift f" ] { ToggleFocusNoUiFullscreen = { }; })
        (bindN [ "Shift z" ] { ToggleBars = { }; })
      ];
    };
    move = {
      chip = "MOVE";
      rows = [
        (mkExit modes.move.key)
        (bindH [ "m" "Tab" ] [ { MovePane = { }; } ] [ "next" 20 ])
        (bindH [ "p" ] [ { MovePaneBackwards = { }; } ] [ "prev" 30 ])
        (bindH [ "h" "Left" ] [ { MovePane = "Left"; } ] [ "hjkl" "move" 10 ])
        (bind [ "j" "Down" ] [ { MovePane = "Down"; } ])
        (bind [ "k" "Up" ] [ { MovePane = "Up"; } ])
        (bind [ "l" "Right" ] [ { MovePane = "Right"; } ])
      ];
    };
    resize = {
      chip = "RESIZE";
      rows = [
        (mkExit modes.resize.key)
        (bindH [ "h" "Left" ] [ { Resize = "Increase Left"; } ] [ "hjkl" "grow" 10 ])
        (bind [ "j" "Down" ] [ { Resize = "Increase Down"; } ])
        (bind [ "k" "Up" ] [ { Resize = "Increase Up"; } ])
        (bind [ "l" "Right" ] [ { Resize = "Increase Right"; } ])
        (bindH [ "H" ] [ { Resize = "Decrease Left"; } ] [ "HJKL" "shrink" 20 ])
        (bind [ "J" ] [ { Resize = "Decrease Down"; } ])
        (bind [ "K" ] [ { Resize = "Decrease Up"; } ])
        (bind [ "L" ] [ { Resize = "Decrease Right"; } ])
        (bindH [ "=" "+" ] [ { Resize = "Increase"; } ] [ "= -" "all" 30 ])
        (bind [ "-" ] [ { Resize = "Decrease"; } ])
      ];
    };
    scroll = {
      chip = "SCROLL";
      rows = [
        (mkExit modes.scroll.key)
        (bindNH [ "e" ] { EditScrollback = { }; } [
          "edit"
          40
        ])
        (bindH [ "s" ]
          [
            { SwitchToMode = "EnterSearch"; }
            { SearchInput = 0; }
          ]
          [ "search" 50 ]
        )
        (bindNH [ "Ctrl c" ] { ScrollToBottom = { }; } [
          "⌃c"
          "bottom"
          60
        ])
        (bindNH [ "c" ] { CopyLastCommandOutput = { }; } [
          "copy output"
          65
        ])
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
      rows = [
        (mkExit modes.scroll.key)
        (bindN [ "Ctrl c" ] { ScrollToBottom = { }; })
        (bindH [ "c" ] [ { SearchToggleOption = "CaseSensitivity"; } ] [ "case" 20 ])
        (bindH [ "w" ] [ { SearchToggleOption = "Wrap"; } ] [ "wrap" 30 ])
        (bindH [ "o" ] [ { SearchToggleOption = "WholeWord"; } ] [ "word" 40 ])
        (bindH [ "n" ] [ { Search = "down"; } ] [ "n p" "next prev" 10 ])
        (bind [ "p" ] [ { Search = "up"; } ])
      ]
      ++ navRows
      ++ [ (hintRow "jk" "scroll" 50) ];
    };
    session = {
      chip = "SESSION";
      rows = [
        (mkExit modes.session.key)
        (bindH [ "d" ] [ { Detach = { }; } ] [ "detach" 20 ])
        (bindNH [ "i" ] { ToggleSessionCard = { }; } [
          "inbox"
          3
        ])
        (bindH [ next.key ] (next.actions ++ [ normal ]) [
          "next"
          5
        ])
        (bindNH [ "u" ] { MuteSession = { }; } [
          "mute"
          7
        ])
        (bindNH [ "Tab" ] { ToggleSession = { }; } [
          "⇥"
          "last"
          8
        ])
        (bindNH [ "Left" ] { GoToPreviousSession = { }; } [
          "← →"
          "history"
          9
        ])
        (bindN [ "Right" ] { GoToNextSession = { }; })
        (launchRow "s" "session-manager" "manager" 10)
        (bindH [ "r" ]
          [
            { SwitchToMode = "RenameSession"; }
            { SessionNameInput = 0; }
          ]
          [ "rename" 15 ]
        )
        (launchRow "l" "zellij:layout-manager" "layouts" 25)
        (launchRow "c" "configuration" "config" 30)
        (launchRow "p" "plugin-manager" "plugins" 40)
        (launchRow "a" "about" "about" 50)
      ];
    };
    entersearch = {
      chip = "FIND";
      note = "type query";
      done = false;
      rows = [
        (bindH [ "Ctrl c" "Esc" ] [ { SwitchToMode = "Scroll"; } ] [ "esc" "back" 20 ])
        (bindH [ "Enter" ] [ { SwitchToMode = "Search"; } ] [ "⏎" "search" 10 ])
      ];
    };
    renametab = renameMode "RENAME TAB" "UndoRenameTab" "Tab";
    renamepane = renameMode "RENAME PANE" "UndoRenamePane" "Pane";
    renamesession = renameMode "RENAME SESSION" "UndoRenameSession" "Session";
    prompt = {
      chip = "PROMPT";
      done = false;
      rows = [ ];
    };
    tmux = {
      chip = "TMUX";
      rows = [
        (bindN [ "${pH} ${modes.tmux.key}" ] { Write = 2; })
        (bind [ "[" ] [ { SwitchToMode = "Scroll"; } ])
        (bindNH [ "\"" ] { NewPane = "Down"; } [
          "\" %"
          "split"
          10
        ])
        (bindN [ "%" ] { NewPane = "Right"; })
        (bindNH [ "z" ] { ToggleFocusFullscreen = { }; } [
          "zoom"
          30
        ])
        (bindNH [ "c" ] { NewTab = { }; } [
          "tab"
          20
        ])
        (bind [ "," ] [ { SwitchToMode = "RenameTab"; } ])
        (bindN [ "p" ] { GoToPreviousTab = { }; })
        (bindNH [ "n" ] { GoToNextTab = { }; } [
          "n p"
          "tab ±"
          40
        ])
        (bindN [ "Left" ] { MoveFocus = "Left"; })
        (bindN [ "Right" ] { MoveFocus = "Right"; })
        (bindN [ "Down" ] { MoveFocus = "Down"; })
        (bindN [ "Up" ] { MoveFocus = "Up"; })
        (bindNH [ "h" ] { MoveFocus = "Left"; } [
          "hjkl"
          "focus"
          50
        ])
        (bindN [ "l" ] { MoveFocus = "Right"; })
        (bindN [ "j" ] { MoveFocus = "Down"; })
        (bindN [ "k" ] { MoveFocus = "Up"; })
        (bind [ "o" ] [ { FocusNextPane = { }; } ])
        (bindH [ "d" ] [ { Detach = { }; } ] [ "detach" 60 ])
        (bindN [ "x" ] { CloseFocus = { }; })
      ];
    };
  };

  # --- [KEYBINDINGS]
  modeBinds =
    modeTable
    |> lib.mapAttrsToList (
      name: m:
      let
        binds = lib.filter (r: r ? keys) m.rows;
      in
      lib.optional (binds != [ ]) {
        ${name}._children = map (r: chords.zellij.bind r.keys r.actions) binds;
      }
    )
    |> lib.concatLists;
  keybinds = {
    _props.clear-defaults = true;
    _children = [
      { normal._children = chords.zellij.normalBinds; }
      {
        shared_except = {
          _args = [ "locked" ];
          _children = chords.zellij.hyperBinds ++ chords.zellij.superBinds;
        };
      }
      {
        shared_except = {
          _args = [
            "normal"
            "locked"
          ];
          _children = [ (chords.zellij.bind [ "Enter" "Esc" ] [ normal ]) ];
        };
      }
    ]
    ++ chords.zellij.entryBinds
    ++ modeBinds;
  };

  # --- [STATUSBAR_DATA]
  hex = color: lib.fromHexString (lib.removePrefix "#" color.hex);
  barLayer = n: color: {
    mark = layers.${n}.chip;
    color = hex color;
    name = lib.toLower layers.${n}.name;
  };
  hyper = barLayer "hyper" roles.accent.secondary;
  super = barLayer "super" roles.accent.structural;
  hint = h: {
    key = h.k;
    word = h.l;
    keep = h.k == chords.zellij.sheetKey;
  };
  group = layer: joined: hints: {
    inherit layer joined;
    hints = map hint hints;
  };
  specialGroups = {
    normal = [
      (group hyper false chords.zellij.ribbon.hyperGroup)
      (group super false chords.zellij.ribbon.superGroup)
    ];
    locked = [
      (group hyper true [
        {
          k = modes.locked.exitKey;
          l = "unlock";
        }
      ])
    ];
  };
  groupsOf =
    name: m:
    specialGroups.${name} or [
      (
        m.rows or [ ]
        |> lib.filter (x: x ? hint)
        |> lib.sort (a: b: a.hint.rank < b.hint.rank)
        |> map (x: {
          k = x.hint.k or (builtins.head x.keys);
          inherit (x.hint) l;
        })
        |> group null false
      )
    ];
  ribbon =
    name: m:
    let
      fill = roles.mode.${name};
    in
    {
      inherit (m) chip;
      fill = hex fill;
      label = hex (
        if fill.hex == roles.surface.selected.hex then roles.text.primary else roles.text.inverse
      );
      note = m.note or null;
      groups = groupsOf name m;
      done = m.done or true;
    };
  ribbonModes = modeTable // {
    normal = {
      chip = "NORMAL";
      done = false;
    };
  };
  asks = {
    kinds = {
      Question = "question";
      Permission = "permission";
      Auth = "login";
    };
    sources = {
      Bell = "bell";
      Notification = "notice";
      Watch = "watch";
    };
    other = "input";
  };
  statusbarData = builtins.toJSON {
    palette = lib.mapAttrs (_: hex) {
      surface = roles.surface.surface;
      fg = roles.text.primary;
      muted = roles.text.muted;
      subtle = roles.text.subtle;
      selected = roles.surface.selected;
      inverse = roles.text.inverse;
      focus = roles.accent.primary;
      session = roles.accent.secondary;
      run = roles.inbox.working;
      idle = roles.state.info;
      need = roles.inbox.needs_you;
      fail = roles.inbox.failed;
    };
    legend = [
      hyper
      super
    ];
    next = {
      inherit (next) key pipe;
      chord = "${pH} ${next.key}";
      modes = lib.remove "locked" (lib.attrNames ribbonModes);
      layer = hyper;
    };
    ribbons = lib.mapAttrs ribbon ribbonModes;
    inherit asks;
    inherit (zellijPlugins.statusbar) permissions;
  };
in
{
  _module.args = {
    zellijAsks = asks;
    zellijStatusbarData = statusbarData;
  };

  programs.zellij.settings = {
    theme = theme.name;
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
    scrollback_lines_to_serialize = 1000;
    scroll_buffer_size = 100000;
    host_notification_protocol = "off";
    load_plugins = { };
    env = {
      TERM = "xterm-256color";
      COLORTERM = "truecolor";
      FORCE_HYPERLINK = "1";
    };
    attention = {
      track_commands = true;
      tray_badge_colors = lib.mapAttrs (_: c: c.hex) roles.inbox;
    };
    plugins = {
      ${aliases.forgot}._props.location = "file:${zellijPlugins.zellij_forgot.file}";
    }
    // lib.genAttrs' [ "top" "bottom" ] (
      role:
      lib.nameValuePair aliases.${role} {
        _props.location = "file:${zellijPlugins.statusbar.file}";
        inherit role;
      }
    );
    inherit keybinds;
  };
}
