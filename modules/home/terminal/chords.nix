{ lib, ... }:
let
  # --- [PHYSICAL_LAYERS] ----------------------------------------------------------------
  modVocab = [
    {
      kc = "left_command";
      word = "Super";
      wez = "CMD";
      glyph = "⌘";
    }
    {
      kc = "left_option";
      word = "Alt";
      wez = "ALT";
      glyph = "⌥";
    }
    {
      kc = "left_control";
      word = "Ctrl";
      wez = "CTRL";
      glyph = "⌃";
    }
    {
      kc = "left_shift";
      word = "Shift";
      wez = "SHIFT";
      glyph = "⇧";
    }
  ];
  glyphOf = kc: (lib.findFirst (m: m.kc == kc) (throw "unknown modifier ${kc}") modVocab).glyph;
  layers =
    lib.mapAttrs
      (
        n: l:
        let
          mods = lib.filter (m: lib.elem m.kc ([ l.to.key_code ] ++ l.to.modifiers)) modVocab;
          side = lib.removePrefix "right_" l.from;
          zellij = lib.concatMapStringsSep " " (m: m.word) mods;
        in
        l
        // {
          inherit zellij;
          name = lib.strings.toSentenceCase n;
          physical = "Right ${lib.strings.toSentenceCase side}";
          chip = "R${glyphOf "left_${side}"}";
          glyphs = lib.concatMapStrings (m: m.glyph) mods;
          display = l.display or zellij;
        }
      )
      {
        hyper = {
          from = "right_command";
          to = {
            key_code = "left_shift";
            modifiers = [
              "left_command"
              "left_control"
              "left_option"
            ];
          };
          display = "Hyper";
        };
        super = {
          from = "right_option";
          to = {
            key_code = "left_control";
            modifiers = [
              "left_command"
              "left_option"
            ];
          };
        };
        power = {
          from = "right_shift";
          to = {
            key_code = "left_option";
            modifiers = [
              "left_control"
              "left_shift"
            ];
          };
        };
      };

  karabinerRule = r: {
    inherit (r) description;
    manipulators = [
      (
        {
          type = "basic";
          from = {
            key_code = r.from;
            modifiers.optional = [ "any" ];
          };
          to = [ r.to ];
        }
        // lib.optionalAttrs (r ? alone) { to_if_alone = [ r.alone ]; }
      )
    ];
  };

  # --- [MODE_TABLE] ---------------------------------------------------------------------
  modes = {
    pane = "p";
    tab = "t";
    resize = "r";
    scroll = "s";
    session = "o";
    move = "m";
    tmux = "b";
    locked = "g";
  };
  unlockKey = "l";
  entryModes = lib.attrNames (removeAttrs modes [ "locked" ]);

  # --- [ZELLIJ_NODES] -------------------------------------------------------------------
  bind = keys: actions: {
    bind = {
      _args = keys;
      _children = actions;
    };
  };
  normal.SwitchToMode = "Normal";
  aliases = {
    forgot = "zellij-forgot";
    top = "statusbar-top";
    bottom = "statusbar-bottom";
  };
  sheetKey = "/";
  next = {
    key = "n";
    pipe = "next";
    actions = [
      {
        MessagePlugin = {
          _args = [ aliases.top ];
          name = next.pipe;
        };
      }
    ];
  };
  cheatsheet.LaunchOrFocusPlugin = {
    _args = [ aliases.forgot ];
    _children = lib.mapAttrsToList (label: display: { ${builtins.toJSON label} = display; }) sheet;
    LOAD_ZELLIJ_BINDINGS = "false";
    floating = true;
    move_to_focused_tab = true;
  };

  # --- [BIND_ROWS] ----------------------------------------------------------------------
  row =
    keys: actions: extra:
    {
      keys = lib.toList keys;
      inherit actions;
    }
    // extra;
  hyperRows = [
    (row modes.locked [ { SwitchToMode = "Locked"; } ] { sheet.label = "lock"; })
    (row "i" [ { ToggleSessionCard = { }; } ] { sheet.label = "attention inbox"; })
    (row next.key next.actions { sheet.label = "next pane that needs you"; })
    (row "c" [
      {
        Run = {
          _args = [ "zellij-claude" ];
          close_on_exit = true;
        };
      }
      normal
    ] { sheet.label = "claude pane kept by its supervisor"; })
    (row "a" [
      {
        Run = {
          _args = [
            "atuin"
            "resume"
          ];
          floating = true;
          close_on_exit = true;
        };
      }
      normal
    ] { sheet.label = "resume agent thread"; })
    (row sheetKey [ cheatsheet normal ] { sheet.label = "cheatsheet"; })
  ];
  superRows = [
    (row "n" [ { NewPane = { }; } ] {
      sheet.label = "new pane";
      ribbon.label = "pane";
    })
    (row "f" [ { ToggleFloatingPanes = { }; } ] {
      sheet.label = "toggle floating panes";
      ribbon.label = "float";
    })
    (row "[" [ { GoToPreviousTab = { }; } ] {
      sheet = {
        label = "previous/next tab";
        keys = "[ / ]";
      };
      ribbon = {
        label = "tab ±";
        key = "[ ]";
      };
    })
    (row "]" [ { GoToNextTab = { }; } ] { })
    (row [ "h" "Left" ] [ { MoveFocusOrTab = "Left"; } ] {
      sheet = {
        label = "move focus";
        keys = "h/j/k/l";
      };
    })
    (row [ "l" "Right" ] [ { MoveFocusOrTab = "Right"; } ] { })
    (row [ "j" "Down" ] [ { MoveFocus = "Down"; } ] { })
    (row [ "k" "Up" ] [ { MoveFocus = "Up"; } ] { })
    (row [ "=" "+" ] [ { Resize = "Increase"; } ] {
      sheet = {
        label = "resize";
        keys = "= / -";
      };
    })
    (row "-" [ { Resize = "Decrease"; } ] { })
    (row "p" [ { TogglePaneInGroup = { }; } ] {
      sheet = {
        label = "pane group toggle/mark";
        keys = "p / g";
      };
    })
    (row "g" [ { ToggleGroupMarking = { }; } ] { })
  ];
  normalRows = [
    (row "t" [ { NewTab = { }; } ] { sheet.label = "new tab"; })
    (row "w" [ { CloseFocus = { }; } ] { sheet.label = "close pane"; })
  ];

  # --- [WEZTERM_OUTER_LAYER] ------------------------------------------------------------
  weztermRows =
    lib.mapAttrsToList
      (key: action: {
        inherit key action;
        mods = "CMD";
      })
      {
        c.CopyTo = "Clipboard";
        v.PasteFrom = "Clipboard";
        n.EmitEvent = "spawn-window";
        q = "QuitApplication";
        h = "HideApplication";
        m = "Hide";
        "=" = "IncreaseFontSize";
        "-" = "DecreaseFontSize";
        "0" = "ResetFontSize";
        r = "ReloadConfiguration";
      }
    ++
      lib.mapAttrsToList
        (
          key: r:
          r
          // {
            inherit key;
            mods = "CMD|SHIFT";
          }
        )
        {
          p = {
            label = "wezterm palette";
            action = "ActivateCommandPalette";
          };
          Space = {
            label = "wezterm quick select";
            action = "QuickSelect";
          };
          l = {
            label = "wezterm launcher";
            action.ShowLauncherArgs = {
              flags = "FUZZY|COMMANDS|KEY_ASSIGNMENTS";
              help_text = "Enter=run  Esc=cancel  /=filter";
              fuzzy_help_text = "Launcher: ";
            };
          };
          u = {
            label = "wezterm unicode picker";
            action.CharSelect = { };
          };
          d = {
            label = "wezterm debug overlay";
            action = "ShowDebugOverlay";
          };
          o = {
            label = "wezterm workspace switch";
            action.EmitEvent = "workspace-switch";
          };
          n = {
            label = "wezterm workspace new";
            action.EmitEvent = "workspace-new";
          };
        };
  weztermGlyph = modVocab |> map (m: lib.nameValuePair m.wez m.glyph) |> lib.listToAttrs;
  weztermChord =
    r:
    (
      r.mods
      |> lib.splitString "|"
      |> lib.reverseList
      |> lib.concatMapStrings (m: weztermGlyph.${m})
    )
    + (if lib.stringLength r.key == 1 then lib.toUpper r.key else r.key);

  # --- [CHEATSHEET] ---------------------------------------------------------------------
  sheetOf =
    prefix: rows:
    rows
    |> lib.filter (r: r ? sheet)
    |> map (r: lib.nameValuePair r.sheet.label "${prefix} ${r.sheet.keys or (builtins.head r.keys)}")
    |> lib.listToAttrs;
  sheet = lib.mergeAttrsList [
    { "unlock (locked)" = "${layers.hyper.display} ${unlockKey}"; }
    (lib.genAttrs' entryModes (
      m: lib.nameValuePair "${m} mode" "${layers.hyper.display} ${modes.${m}}"
    ))
    (sheetOf layers.hyper.display hyperRows)
    (sheetOf layers.super.display superRows)
    (sheetOf "Super" normalRows)
    {
      editor = "code <path> / code -g <file>:<line>";
      deploy = "redeploy build / switch";
      http = "GET/POST/PUT -> xh";
    }
    (
      weztermRows
      |> lib.filter (r: r ? label)
      |> map (r: lib.nameValuePair r.label (weztermChord r))
      |> lib.listToAttrs
    )
  ];

  # --- [PROJECTIONS] --------------------------------------------------------------------
  shiftedGlyph = {
    "`" = "~";
    "1" = "!";
    "2" = "@";
    "3" = "#";
    "4" = "$";
    "5" = "%";
    "6" = "^";
    "7" = "&";
    "8" = "*";
    "9" = "(";
    "0" = ")";
    "-" = "_";
    "=" = "+";
    "[" = "{";
    "]" = "}";
    "\\" = "|";
    ";" = ":";
    "'" = "\"";
    "," = "<";
    "." = ">";
    "/" = "?";
  };
  bindKeys =
    prefix: k:
    if lib.hasInfix "Shift" prefix && shiftedGlyph ? ${k} then
      [
        "${prefix} ${shiftedGlyph.${k}}"
        "${lib.concatStringsSep " " (lib.remove "Shift" (lib.splitString " " prefix))} ${shiftedGlyph.${k}}"
      ]
    else
      [ "${prefix} ${k}" ];
  bindsOf = prefix: map (r: bind (lib.concatMap (bindKeys prefix) r.keys) r.actions);
in
{
  # --- [EXPORTS] ------------------------------------------------------------------------
  flake.modules.homeManager.base._module.args.chords = {
    inherit layers modes unlockKey;
    wezterm.rows = weztermRows;
    karabiner.rules = [
      (karabinerRule {
        description = "Caps Lock → ⌘⌥ super-modifier (hold) / Caps Lock (tap)";
        from = "caps_lock";
        to = {
          key_code = "left_command";
          modifiers = [ "left_option" ];
        };
        alone = {
          hold_down_milliseconds = 100;
          key_code = "caps_lock";
        };
      })
    ]
    ++ lib.mapAttrsToList (
      _: l:
      karabinerRule {
        description = "${l.physical} → ${l.name} (${l.glyphs}) leader";
        inherit (l) from to;
      }
    ) layers;
    zellij = {
      inherit
        aliases
        bind
        normal
        next
        sheetKey
        ;
      hyperBinds = bindsOf layers.hyper.zellij hyperRows;
      superBinds = bindsOf layers.super.zellij superRows;
      normalBinds = bindsOf "Super" normalRows;
      entryBinds = map (m: {
        shared_except = {
          _args = [
            m
            "locked"
          ];
          _children = [
            (bind
              [ "${layers.hyper.zellij} ${modes.${m}}" ]
              [ { SwitchToMode = lib.strings.toSentenceCase m; } ]
            )
          ];
        };
      }) entryModes;
      ribbon = {
        hyperGroup =
          map
            (m: {
              k = modes.${m};
              l = m;
            })
            [
              "pane"
              "tab"
              "resize"
              "move"
              "scroll"
              "session"
            ]
          ++ [
            {
              k = modes.locked;
              l = "lock";
            }
            {
              k = sheetKey;
              l = "sheet";
            }
          ];
        superGroup =
          superRows
          |> lib.filter (r: r ? ribbon)
          |> map (r: {
            k = r.ribbon.key or (builtins.head r.keys);
            l = r.ribbon.label;
          });
      };
    };
  };
}
