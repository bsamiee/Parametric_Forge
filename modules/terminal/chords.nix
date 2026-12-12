{ lib, siteOptions, ... }:
let
  inherit (lib.strings) toSentenceCase;

  # --- [LAYERS] -------------------------------------------------------------------------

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
  modsOf = to: lib.filter (m: lib.elem m.kc ([ to.key_code ] ++ to.modifiers)) modVocab;
  glyphsOf = to: lib.concatMapStrings (m: m.glyph) (modsOf to);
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
  layers =
    lib.mapAttrs
      (
        n: l:
        let
          side = lib.removePrefix "right_" l.from;
          zellij = lib.concatMapStringsSep " " (m: m.word) (modsOf l.to);
        in
        {
          inherit zellij;
          chip = "R${glyphOf "left_${side}"}";
          rule = karabinerRule {
            description = "Right ${toSentenceCase side} → ${toSentenceCase n} (${glyphsOf l.to}) leader";
            inherit (l) from to;
          };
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

  # --- [MODES] --------------------------------------------------------------------------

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
  next = {
    key = "n";
    word = "next";
    pipe = "next";
    chord = "${layers.hyper.zellij} ${next.key}";
    actions = [
      {
        MessagePlugin = {
          _args = [ aliases.top ];
          name = next.pipe;
        };
      }
    ];
  };

  # --- [BIND_ROWS] ----------------------------------------------------------------------

  row =
    keys: actions: extra:
    {
      keys = lib.toList keys;
      inherit actions;
    }
    // extra;
  # One sheet line and ribbon hint list the head key of every row in a group
  group =
    {
      label,
      hint ? null,
    }:
    rows:
    let
      keys = map (r: builtins.head r.keys) rows;
    in
    [
      (
        builtins.head rows
        // {
          sheet = {
            inherit label;
            keys = lib.concatStringsSep " / " keys;
          };
        }
        // lib.optionalAttrs (hint != null) {
          hint = {
            l = hint;
            k = lib.concatStringsSep " " keys;
          };
        }
      )
    ]
    ++ builtins.tail rows;
  superRows = [
    (row "n" [ { NewPane = { }; } ] {
      sheet.label = "new pane";
      hint.l = "pane";
    })
    (row "f" [ { ToggleFloatingPanes = { }; } ] {
      sheet.label = "toggle floating panes";
      hint.l = "float";
    })
  ]
  ++
    group
      {
        label = "previous/next tab";
        hint = "tab ±";
      }
      [
        (row "[" [ { GoToPreviousTab = { }; } ] { })
        (row "]" [ { GoToNextTab = { }; } ] { })
      ]
  ++ group { label = "move focus"; } [
    (row [ "h" "Left" ] [ { MoveFocusOrTab = "Left"; } ] { })
    (row [ "j" "Down" ] [ { MoveFocus = "Down"; } ] { })
    (row [ "k" "Up" ] [ { MoveFocus = "Up"; } ] { })
    (row [ "l" "Right" ] [ { MoveFocusOrTab = "Right"; } ] { })
  ]
  ++ group { label = "resize"; } [
    (row [ "=" "+" ] [ { Resize = "Increase"; } ] { })
    (row "-" [ { Resize = "Decrease"; } ] { })
  ]
  ++ group { label = "pane group toggle/mark"; } [
    (row "p" [ { TogglePaneInGroup = { }; } ] { })
    (row "g" [ { ToggleGroupMarking = { }; } ] { })
  ];
  normalRows = [
    (row "t" [ { NewTab = { }; } ] { sheet.label = "new tab"; })
    (row "w" [ { CloseFocus = { }; } ] { sheet.label = "close pane"; })
  ];

  # --- [WEZTERM_KEYS] -------------------------------------------------------------------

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
          f = {
            label = "wezterm fullscreen";
            action = "ToggleFullScreen";
          };
          w = {
            label = "wezterm close outer tab";
            action.CloseCurrentTab.confirm = false;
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
  hints =
    rows:
    rows
    |> lib.filter (r: r ? hint)
    |> map (r: {
      k = r.hint.k or (builtins.head r.keys);
      inherit (r.hint) l;
    });
  bindsOf = prefix: map (r: bind (lib.concatMap (bindKeys prefix) r.keys) r.actions);

  # --- [BUILDER] ------------------------------------------------------------------------

  mkChords =
    {
      isDarwin,
      editorCli ? "code-insiders",
      chromeBundleId ? "com.google.Chrome",
    }:
    let
      sheetKey = "/";
      sheetOf =
        prefix: rows:
        rows
        |> lib.filter (r: r ? sheet)
        |> map (r: lib.nameValuePair r.sheet.label "${prefix} ${r.sheet.keys or (builtins.head r.keys)}")
        |> lib.listToAttrs;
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
      sheet = lib.mergeAttrsList [
        { "unlock (locked)" = "${layers.hyper.chip} ${unlockKey}"; }
        (lib.genAttrs' entryModes (m: lib.nameValuePair "${m} mode" "${layers.hyper.chip} ${modes.${m}}"))
        (sheetOf layers.hyper.chip hyperRows)
        (sheetOf layers.super.chip superRows)
        (sheetOf (glyphOf "left_command") normalRows)
        {
          deploy = "redeploy build / switch";
          http = "xh GET <url> / xh POST <url> / xh PUT <url>";
        }
        # The editor CLI exists where its app does, while WezTerm keys act in the client terminal over SSH too
        (lib.optionalAttrs isDarwin {
          editor = "${editorCli} <path> / ${editorCli} -g <file>:<line>";
        })
        (
          weztermRows
          |> lib.filter (r: r ? label)
          |> map (r: lib.nameValuePair r.label (weztermChord r))
          |> lib.listToAttrs
        )
      ];
      cheatsheet.LaunchOrFocusPlugin = {
        _args = [ aliases.forgot ];
        _children = lib.mapAttrsToList (label: display: { ${builtins.toJSON label} = display; }) sheet;
        LOAD_ZELLIJ_BINDINGS = "false";
        floating = true;
        move_to_focused_tab = true;
      };
    in
    {
      inherit
        editorCli
        layers
        modVocab
        modes
        unlockKey
        ;
      wezterm.rows = weztermRows;
      karabiner.rules = [
        (
          let
            to = {
              key_code = "left_command";
              modifiers = [ "left_option" ];
            };
          in
          karabinerRule {
            description = "Caps Lock → ${glyphsOf to} (hold) / Caps Lock (tap)";
            from = "caps_lock";
            inherit to;
            alone = {
              hold_down_milliseconds = 100;
              key_code = "caps_lock";
            };
          }
        )
      ]
      ++ lib.mapAttrsToList (_: l: l.rule) layers
      ++ lib.optional isDarwin {
        description = "Chrome: Cmd+T opens the Raycast Chrome new-tab command";
        manipulators = [
          {
            type = "basic";
            from = {
              key_code = "t";
              modifiers = {
                mandatory = [ "command" ];
                optional = [ "caps_lock" ];
              };
            };
            to = [
              { shell_command = "/usr/bin/open 'raycast://extensions/Codely/google-chrome/new-tab'"; }
            ];
            conditions = [
              {
                type = "frontmost_application_if";
                bundle_identifiers = [ "^${lib.escapeRegex chromeBundleId}$" ];
              }
            ];
          }
        ];
      };
      zellij = {
        inherit
          aliases
          bind
          hints
          normal
          next
          sheetKey
          ;
        layerBinds = bindsOf layers.hyper.zellij hyperRows ++ bindsOf layers.super.zellij superRows;
        normalBinds = bindsOf "Super" normalRows;
        entryBinds = map (m: {
          shared_except = {
            _args = [
              m
              "locked"
            ]
            ++ lib.optional (m == "scroll") "search";
            _children = [
              (bind [ "${layers.hyper.zellij} ${modes.${m}}" ] [ { SwitchToMode = toSentenceCase m; } ])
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
          superGroup = hints superRows;
        };
      };
    };
in
{

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  _module.args = { inherit mkChords; };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.base =
    { config, pkgs, ... }:
    let
      apps =
        if (config.local.site.applications or { }) != { } then
          config.local.site.applications
        else
          config.local.applications or { };
      vscodeBins = apps.vscode.appBins or apps.vscode.bins or { };
      editorCli = if vscodeBins != { } then lib.head (lib.attrNames vscodeBins) else "code-insiders";
      chromeBundleId = apps.chrome.id or "com.google.Chrome";
    in
    {
      imports = [ siteOptions ];

      # --- [MODULE_ARGUMENTS]

      _module.args.chords = mkChords {
        inherit (pkgs.stdenv.hostPlatform) isDarwin;
        inherit editorCli chromeBundleId;
      };
    };
}
