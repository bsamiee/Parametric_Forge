{ lib, ... }:
let
  # --- [PHYSICAL_LAYERS]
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
  layers =
    lib.mapAttrs
      (
        _: l:
        let
          mods = lib.filter (m: lib.elem m.kc ([ l.to.key_code ] ++ l.to.modifiers)) modVocab;
          zellij = lib.concatMapStringsSep " " (m: m.word) mods;
        in
        l
        // {
          inherit mods zellij;
          glyphs = lib.concatMapStrings (m: m.glyph) mods;
          display = l.display or zellij;
        }
      )
      {
        hyper = {
          name = "Hyper";
          physical = "Right Command";
          chip = "R⌘";
          rank = 30;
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
          name = "Super";
          physical = "Right Option";
          chip = "R⌥";
          rank = 20;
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
          name = "Power";
          physical = "Right Shift";
          chip = "R⇧";
          rank = 10;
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

  mkKarabinerRule = r: {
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
  capsRule = mkKarabinerRule {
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
  };

  # --- [MODE_TABLE]
  modes = {
    pane = {
      key = "p";
      ribbon = "pane";
      rank = 30;
    };
    tab = {
      key = "t";
      ribbon = "tab";
      rank = 40;
    };
    resize = {
      key = "r";
      ribbon = "resize";
      rank = 50;
    };
    scroll = {
      key = "s";
      ribbon = "scroll";
      rank = 60;
    };
    session = {
      key = "o";
      ribbon = "session";
      rank = 70;
    };
    move = {
      key = "m";
      ribbon = "move";
      rank = 80;
    };
    tmux = {
      key = "b";
      rank = 90;
    };
    locked = {
      key = "g";
      ribbon = "lock";
      exitKey = "l";
    };
  };
  entryOrder =
    modes
    |> lib.attrNames
    |> lib.filter (m: modes.${m} ? rank)
    |> lib.sort (a: b: modes.${a}.rank < modes.${b}.rank);
  ribbonOrder = [
    "pane"
    "tab"
    "resize"
    "move"
    "scroll"
    "session"
    "locked"
  ];

  # --- [ZELLIJ_NODES]
  bind = keys: actions: {
    bind = {
      _args = keys;
      _children = actions;
    };
  };
  normal = {
    SwitchToMode = "Normal";
  };
  aliases = {
    forgot = "zellij-forgot";
    top = "statusbar-top";
    bottom = "statusbar-bottom";
  };
  cheatsheetKey = "/";
  next =
    let
      pipe = "next";
    in
    {
      key = "n";
      inherit pipe;
      actions = [
        {
          MessagePlugin = {
            _args = [ aliases.top ];
            name = pipe;
          };
        }
      ];
    };
  cheatsheet = {
    LaunchOrFocusPlugin = {
      _args = [ aliases.forgot ];
      _children = map (r: { ${builtins.toJSON r.label} = r.display; }) forgotRows;
      LOAD_ZELLIJ_BINDINGS = "false";
      floating = true;
      move_to_focused_tab = true;
    };
  };

  # --- [BIND_ROWS]
  mkBind =
    keys: actions: extra:
    {
      keys = lib.toList keys;
      inherit actions;
    }
    // extra;
  hyperRows = [
    (mkBind modes.locked.key [ { SwitchToMode = "Locked"; } ] {
      forgot = {
        label = "lock";
        rank = 10;
      };
    })
    (mkBind "i" [ { ToggleSessionCard = { }; } ] {
      forgot = {
        label = "attention inbox";
        rank = 104;
      };
    })
    (mkBind next.key next.actions {
      forgot = {
        label = "next pane that needs you";
        rank = 106;
      };
    })
    (mkBind "c"
      [
        {
          Run = {
            _args = [ "zellij-claude" ];
            close_on_exit = true;
          };
        }
        normal
      ]
      {
        forgot = {
          label = "claude pane kept by its supervisor";
          rank = 107;
        };
      }
    )
    (mkBind "a"
      [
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
      ]
      {
        forgot = {
          label = "resume agent thread";
          rank = 108;
        };
      }
    )
    (mkBind cheatsheetKey [ cheatsheet normal ] {
      forgot = {
        label = "cheatsheet";
        rank = 120;
      };
    })
  ];

  normalRows = [
    {
      key = "t";
      action = {
        NewTab = { };
      };
      forgot = {
        label = "new tab";
        rank = 130;
      };
    }
    {
      key = "w";
      action = {
        CloseFocus = { };
      };
      forgot = {
        label = "close pane";
        rank = 140;
      };
    }
  ];

  superRows = [
    (mkBind "[" [ { GoToPreviousTab = { }; } ] {
      forgot = {
        label = "previous/next tab";
        keys = "[ / ]";
        rank = 170;
      };
      ribbon = {
        label = "tab ±";
        key = "[ ]";
        rank = 50;
      };
    })
    (mkBind "]" [ { GoToNextTab = { }; } ] { })
    (mkBind "f" [ { ToggleFloatingPanes = { }; } ] {
      forgot = {
        label = "toggle floating panes";
        rank = 190;
      };
      ribbon = {
        label = "float";
        rank = 30;
      };
    })
    (mkBind "n" [ { NewPane = { }; } ] {
      forgot = {
        label = "new pane";
        rank = 180;
      };
      ribbon = {
        label = "pane";
        rank = 20;
      };
    })
    (mkBind [ "h" "Left" ] [ { MoveFocusOrTab = "Left"; } ] {
      forgot = {
        label = "move focus";
        keys = "h/j/k/l";
        rank = 200;
      };
    })
    (mkBind [ "l" "Right" ] [ { MoveFocusOrTab = "Right"; } ] { })
    (mkBind [ "j" "Down" ] [ { MoveFocus = "Down"; } ] { })
    (mkBind [ "k" "Up" ] [ { MoveFocus = "Up"; } ] { })
    (mkBind [ "=" "+" ] [ { Resize = "Increase"; } ] {
      forgot = {
        label = "resize";
        keys = "= / -";
        rank = 210;
      };
    })
    (mkBind "-" [ { Resize = "Decrease"; } ] { })
    (mkBind "p" [ { TogglePaneInGroup = { }; } ] {
      forgot = {
        label = "pane group toggle/mark";
        keys = "p / g";
        rank = 220;
      };
    })
    (mkBind "g" [ { ToggleGroupMarking = { }; } ] { })
  ];

  bindRows = {
    hyper = hyperRows;
    super = superRows;
  };

  forgotExtras = [
    {
      rank = 230;
      label = "editor";
      display = "code <path> / code -g <file>:<line>";
    }
    {
      rank = 290;
      label = "deploy";
      display = "redeploy build / switch";
    }
    {
      rank = 300;
      label = "http";
      display = "GET/POST/PUT -> xh";
    }
  ];

  # --- [WEZTERM_OUTER_LAYER]
  weztermModGlyph = modVocab |> map (m: lib.nameValuePair m.wez m.glyph) |> lib.listToAttrs;
  weztermDisplay =
    r:
    let
      glyphs =
        r.mods
        |> lib.splitString "|"
        |> lib.reverseList
        |> lib.concatMapStrings (m: weztermModGlyph.${m});
      keyLabel = if lib.stringLength r.key == 1 then lib.toUpper r.key else r.key;
    in
    "${glyphs}${keyLabel}";
  wez =
    action: key: mods: label: extra:
    {
      inherit
        action
        key
        mods
        label
        ;
    }
    // extra;
  weztermRows = [
    (wez "copy" "c" "CMD" "copy" { })
    (wez "paste" "v" "CMD" "paste" { })
    (wez "spawn-window" "n" "CMD" "new window" { })
    (wez "quit" "q" "CMD" "quit wezterm" { })
    (wez "hide-app" "h" "CMD" "hide app" { })
    (wez "minimize" "m" "CMD" "minimize" { })
    (wez "font-inc" "=" "CMD" "font size +" { })
    (wez "font-dec" "-" "CMD" "font size -" { })
    (wez "font-reset" "0" "CMD" "font size reset" { })
    (wez "reload" "r" "CMD" "reload config" { })
    (wez "palette" "p" "CMD|SHIFT" "wezterm palette" { forgot.rank = 310; })
    (wez "quick-select" "Space" "CMD|SHIFT" "wezterm quick select" { forgot.rank = 320; })
    (wez "launcher" "l" "CMD|SHIFT" "wezterm launcher" { forgot.rank = 330; })
    (wez "char-select" "u" "CMD|SHIFT" "wezterm unicode picker" { forgot.rank = 340; })
    (wez "debug-overlay" "d" "CMD|SHIFT" "wezterm debug overlay" { forgot.rank = 350; })
    (wez "workspace-switch" "o" "CMD|SHIFT" "wezterm workspace switch" { forgot.rank = 360; })
    (wez "workspace-new" "n" "CMD|SHIFT" "wezterm workspace new" { forgot.rank = 365; })
  ];
  weztermForgot = lib.concatMap (
    r:
    lib.optional (r ? forgot) {
      rank = r.forgot.rank;
      label = r.forgot.label or r.label;
      display = r.forgot.display or (weztermDisplay r);
    }
  ) weztermRows;

  # --- [PROJECTIONS]
  forgotOf =
    prefix:
    lib.concatMap (
      r:
      lib.optional (r ? forgot) {
        inherit (r.forgot) label rank;
        display = "${prefix} ${r.forgot.keys or (builtins.head r.keys)}";
      }
    );

  modeForgot = [
    {
      rank = 20;
      label = "unlock (locked)";
      display = "${layers.hyper.display} ${modes.locked.exitKey}";
    }
  ]
  ++ map (m: {
    inherit (modes.${m}) rank;
    label = "${m} mode";
    display = "${layers.hyper.display} ${modes.${m}.key}";
  }) entryOrder;

  forgotRows =
    modeForgot
    ++ (bindRows |> lib.mapAttrsToList (n: forgotOf layers.${n}.display) |> lib.concatLists)
    ++ map (r: r.forgot // { display = "Super ${r.key}"; }) normalRows
    ++ forgotExtras
    ++ weztermForgot
    |> lib.sort (a: b: a.rank < b.rank);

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
  stripShift =
    prefix:
    prefix
    |> lib.splitString " "
    |> lib.filter (w: w != "Shift")
    |> lib.concatStringsSep " ";
  bindKeys =
    prefix: k:
    if lib.hasInfix "Shift" prefix && shiftedGlyph ? ${k} then
      [
        "${prefix} ${shiftedGlyph.${k}}"
        "${stripShift prefix} ${shiftedGlyph.${k}}"
      ]
    else
      [ "${prefix} ${k}" ];

  layerBinds = lib.mapAttrs (
    n: map (r: bind (lib.concatMap (bindKeys layers.${n}.zellij) r.keys) r.actions)
  ) bindRows;

  normalBinds = map (r: bind [ "Super ${r.key}" ] [ r.action ]) normalRows;

  entryBinds = map (m: {
    shared_except = {
      _args = [
        m
        "locked"
      ];
      _children = [
        (bind
          [ "${layers.hyper.zellij} ${modes.${m}.key}" ]
          [ { SwitchToMode = lib.strings.toSentenceCase m; } ]
        )
      ];
    };
  }) entryOrder;

  ribbonHyperGroup =
    map (m: {
      k = modes.${m}.key;
      l = modes.${m}.ribbon;
    }) ribbonOrder
    ++ [
      {
        k = cheatsheetKey;
        l = "sheet";
      }
    ];
  ribbonSuperGroup =
    superRows
    |> builtins.filter (r: r ? ribbon)
    |> lib.sort (a: b: a.ribbon.rank < b.ribbon.rank)
    |> map (r: {
      k = r.ribbon.key or (builtins.head r.keys);
      l = r.ribbon.label;
    });

  chords = {
    inherit layers modes;
    wezterm.rows = weztermRows;
    karabiner.rules = [
      capsRule
    ]
    ++ (
      layers
      |> lib.attrValues
      |> lib.sort (a: b: a.rank < b.rank)
      |> map (
        l:
        mkKarabinerRule {
          description = "${l.physical} → ${l.name} (${l.glyphs}) leader";
          inherit (l) from to;
        }
      )
    );
    zellij = {
      inherit
        aliases
        bind
        normal
        next
        normalBinds
        entryBinds
        ;
      sheetKey = cheatsheetKey;
      hyperBinds = layerBinds.hyper;
      superBinds = layerBinds.super;
      prefix = lib.mapAttrs (_: l: l.zellij) layers;
      ribbon = {
        hyperGroup = ribbonHyperGroup;
        superGroup = ribbonSuperGroup;
      };
    };
  };
in
{
  flake.modules.homeManager = {
    # --- [CHORDS_AND_TMUX]
    core =
      { pkgs, ... }:
      let
        tmux = lib.getExe pkgs.tmux;
      in
      {
        _module.args.chords = chords;

        home.packages = [ pkgs.tmux ];
        xdg.configFile."tmux/tmux.conf".text = ''
          set -s escape-time 0
          set -s extended-keys on
          set -g history-limit 100000
          set -g status off
          set -g window-size manual
          set -g remain-on-exit on
          run-shell '${tmux} show-environment -g | while IFS== read -r name _; do case $name in ZELLIJ*) ${tmux} set-environment -gu "$name" ;; esac; done'
        '';
      };

    # --- [KARABINER]
    darwin =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        inherit (config.local) applications;
        cfgDir = "${config.xdg.configHome}/karabiner";
        jsonFormat = pkgs.formats.json { };

        chordRules = chords.karabiner.rules ++ [
          {
            description = "Chrome: Cmd+T opens the Raycast Chrome new-tab command";
            manipulators = [
              {
                type = "basic";
                from = {
                  key_code = "t";
                  modifiers.mandatory = [ "command" ];
                };
                to = [
                  { shell_command = "/usr/bin/open 'raycast://extensions/Codely/google-chrome/new-tab'"; }
                ];
                conditions = [
                  {
                    type = "frontmost_application_if";
                    bundle_identifiers = [ "^${lib.escapeRegex applications.chrome.id}$" ];
                  }
                ];
              }
            ];
          }
        ];

        karabinerJson = jsonFormat.generate "karabiner.json" {
          global = {
            check_for_updates = false;
            show_in_menu_bar = false;
            accessibility_monitoring = {
              focused_ui_element = false;
              focused_window = false;
            };
          };
          profiles = [
            {
              name = "Default profile";
              selected = true;
              complex_modifications.rules = chordRules;
              virtual_hid_keyboard.keyboard_type_v2 = "ansi";
            }
          ];
        };

        mergeProgram = ''
          ($live[0] | if type == "object" and ((.profiles // []) | type == "array") and all(.profiles[]?; type == "object") then . else null end) as $l
          | if $l == null then . else
            (.profiles | map(.name)) as $names
            | $l * .
            | .profiles = (.profiles | map(
                . as $p
                | (first($l.profiles[]? | select(.name == $p.name)) // {}) as $m
                | $m * $p
                | (if $m | has("selected") then .selected = $m.selected else . end)
              ))
              + [$l.profiles[]? | select(.name as $n | $names | index($n) | not)]
            end
        '';
        target = "${cfgDir}/karabiner.json";
        stamp = "${config.xdg.stateHome}/karabiner-config.stamp";

        stageConfig = pkgs.writeShellApplication {
          name = "stage-karabiner-config";
          runtimeInputs = [
            pkgs.coreutils
            pkgs.diffutils
            pkgs.jq
          ];
          text = ''
            src=${karabinerJson}
            target=${lib.escapeShellArg target}
            stamp=${lib.escapeShellArg stamp}
            meta=""
            [[ -f $target ]] && meta=''${ stat -c '%Y:%s:%a' "$target"; }
            [[ -n $meta && -r $stamp ]] && IFS= read -r prev <"$stamp" && [[ $prev == "$src:$meta" ]] && exit 0
            mkdir -p ${lib.escapeShellArg cfgDir} ${lib.escapeShellArg config.xdg.stateHome}
            tmp=''${ mktemp; }
            staged=""
            trap 'rm -f "$tmp" ''${staged:+"$staged"}' EXIT
            { [[ -f $target ]] && jq --slurpfile live "$target" ${lib.escapeShellArg mergeProgram} "$src" >"$tmp" 2>/dev/null; } || cp "$src" "$tmp"
            if ! cmp -s "$tmp" "$target" 2>/dev/null; then
              staged=''${ mktemp "$target.XXXXXX"; }
              install -m 600 "$tmp" "$staged"
              mv "$staged" "$target"
              staged=""
            elif [[ ''${meta##*:} != 600 ]]; then
              chmod 600 "$target"
            fi
            printf '%s:%s\n' "$src" "''${ stat -c '%Y:%s:%a' "$target"; }" >"$stamp"
          '';
        };
      in
      lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
        home.activation.ensureKarabinerConfig = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          run ${lib.getExe stageConfig}
        '';
      };
  };
}
