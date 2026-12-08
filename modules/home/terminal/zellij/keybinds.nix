{
  flake.modules.homeManager.base =
    {
      chords,
      config,
      lib,
      ...
    }:
    let
      inherit (config.local.theme) roles;
      inherit (chords) modes;
      inherit (chords.zellij) next normal;

      # --- [BIND_ROWS] ------------------------------------------------------------------

      pH = chords.layers.hyper.zellij;
      row = keys: actions: { inherit keys actions; };
      back =
        keys: action:
        row keys [
          action
          normal
        ];
      exit = key: row [ "${pH} ${key}" ] [ normal ];
      hint = l: r: r // { hint.l = l; };
      hintAs =
        k: l: r:
        r // { hint = { inherit k l; }; };
      hintFirst =
        k: l: rows:
        [ (hintAs k l (lib.head rows)) ] ++ lib.tail rows;
      doneRow = hintAs "⏎" "done" (row [ "Enter" "Esc" ] [ normal ]);
      dirRows =
        {
          upper ? false,
          prefix ? "",
          exits ? false,
        }:
        action: l:
        let
          rows =
            lib.mapAttrsToList
              (
                k: dir:
                row (
                  if upper then
                    [ (lib.toUpper k) ]
                  else
                    [
                      k
                      dir
                    ]
                ) ([ { ${action} = prefix + dir; } ] ++ lib.optional exits normal)
              )
              {
                h = "Left";
                j = "Down";
                k = "Up";
                l = "Right";
              };
        in
        hintFirst (lib.concatMapStrings (r: lib.head r.keys) rows) l rows;
      launch =
        key: plugin: l:
        hint l (
          back [ key ] {
            LaunchOrFocusPlugin = {
              _args = [ plugin ];
              floating = true;
              move_to_focused_tab = true;
            };
          }
        );
      rename = mode: parent: {
        inherit (parent) fill;
        chip = "RENAME ${lib.toUpper mode}";
        note = "type name";
        done = false;
        rows = [
          (row [ "Ctrl c" ] [ normal ])
          { inherit (doneRow) hint; }
          (hintAs "esc" "undo" (
            row
              [ "Esc" ]
              [
                { "UndoRename${mode}" = { }; }
                { SwitchToMode = mode; }
              ]
          ))
        ];
      };
      navRows = [
        (row [ "j" "Down" ] [ { ScrollDown = { }; } ])
        (row [ "k" "Up" ] [ { ScrollUp = { }; } ])
        (row [ "l" "Right" ] [ { PageScrollDown = { }; } ])
        (row [ "h" "Left" ] [ { PageScrollUp = { }; } ])
        (row [ "d" ] [ { HalfPageScrollDown = { }; } ])
        (row [ "u" ] [ { HalfPageScrollUp = { }; } ])
        (hintAs "[ ]" "prompt" (row [ "[" ] [ { ScrollToPreviousPrompt = { }; } ]))
        (row [ "]" ] [ { ScrollToNextPrompt = { }; } ])
        (hint "select" (row [ "m" ] [ { SelectCommandAtScrollPosition = { }; } ]))
      ];

      # --- [MODES] ----------------------------------------------------------------------

      modeTable = {
        locked = {
          chip = "LOCKED";
          fill = roles.surface.selected;
          done = false;
          rows = [ (exit chords.unlockKey) ];
        };
        tab = {
          chip = "TAB";
          fill = roles.accent.secondary;
          rows = [
            (exit modes.tab)
            (hintAs "[ ]" "switch" (row [ "[" "Left" ] [ { GoToPreviousTab = { }; } ]))
            (row [ "]" "Right" ] [ { GoToNextTab = { }; } ])
            (hintAs "; '" "move" (row [ ";" ] [ { MoveTab = "Left"; } ]))
            (row [ "'" ] [ { MoveTab = "Right"; } ])
            (hint "new" (row [ "n" ] [ { NewTab = { }; } ]))
            (hint "close" (row [ "x" ] [ { CloseTab = { }; } ]))
            (hint "rename" (
              row
                [ "r" ]
                [
                  { SwitchToMode = "RenameTab"; }
                  { TabNameInput = 0; }
                ]
            ))
          ]
          ++ hintFirst "1-9" "jump" (map (i: row [ (toString i) ] [ { GoToTab = i; } ]) (lib.range 1 9))
          ++ [
            (hintAs "⇥" "toggle" (row [ "Tab" ] [ { ToggleTab = { }; } ]))
            (hint "mute" (back [ "u" ] { MuteTab = { }; }))
          ];
        };
        pane = {
          chip = "PANE";
          fill = roles.accent.structural;
          rows = [
            (exit modes.pane)
          ]
          ++ dirRows { } "MoveFocus" "focus"
          ++ [
            (hint "new" (back [ "n" ] { NewPane = { }; }))
            (hint "down" (back [ "d" ] { NewPane = "Down"; }))
            (hint "right" (back [ "r" ] { NewPane = "Right"; }))
            (hint "stack" (back [ "s" ] { NewPane = "stacked"; }))
            (hint "close" (back [ "x" ] { CloseFocus = { }; }))
            (hint "full" (back [ "f" ] { ToggleFocusFullscreen = { }; }))
            (hint "float" (back [ "e" ] { TogglePaneEmbedOrFloating = { }; }))
            (hint "new float" (back [ "a" ] { NewFloatingPane = { }; }))
            (hint "float all" (back [ "w" ] { ToggleFloatingPanes = { }; }))
            (hint "rename" (
              row
                [ "c" ]
                [
                  { SwitchToMode = "RenamePane"; }
                  { PaneNameInput = 0; }
                ]
            ))
            (hint "pin" (back [ "i" ] { TogglePanePinned = { }; }))
            (hint "frames" (back [ "z" ] { TogglePaneFrames = { }; }))
            (hint "watch" (back [ "v" ] { WatchPane = { }; }))
            (hint "mute" (back [ "u" ] { MutePane = { }; }))
            (back [ "g" ] { IgnorePaneOutput = { }; })
            (row [ "b" ] [ { BreakPane = { }; } ])
            (row [ "]" ] [ { BreakPaneRight = { }; } ])
            (row [ "[" ] [ { BreakPaneLeft = { }; } ])
            (row [ "p" ] [ { SwitchFocus = { }; } ])
            (row [ ";" ] [ { FocusLastPane = { }; } ])
            (back [ "Shift f" ] { ToggleFocusNoUiFullscreen = { }; })
            (back [ "Shift z" ] { ToggleBars = { }; })
          ];
        };
        move = {
          chip = "MOVE";
          fill = roles.accent.structural;
          rows = [
            (exit modes.move)
          ]
          ++ dirRows { } "MovePane" "move"
          ++ [
            (hint "next" (row [ "m" "Tab" ] [ { MovePane = { }; } ]))
            (hint "prev" (row [ "p" ] [ { MovePaneBackwards = { }; } ]))
          ];
        };
        resize = {
          chip = "RESIZE";
          fill = roles.accent.structural;
          rows = [
            (exit modes.resize)
          ]
          ++ dirRows { prefix = "Increase "; } "Resize" "grow"
          ++ dirRows {
            upper = true;
            prefix = "Decrease ";
          } "Resize" "shrink"
          ++ [
            (hintAs "= -" "all" (row [ "=" "+" ] [ { Resize = "Increase"; } ]))
            (row [ "-" ] [ { Resize = "Decrease"; } ])
          ];
        };
        scroll = {
          chip = "SCROLL";
          fill = roles.text.primary;
          rows = [
            (exit modes.scroll)
            (hintAs "jk" "line" { })
            (hintAs "hl" "page" { })
            (hintAs "du" "half" { })
            (hint "edit" (back [ "e" ] { EditScrollback = { }; }))
            (hint "search" (
              row
                [ "s" ]
                [
                  { SwitchToMode = "EnterSearch"; }
                  { SearchInput = 0; }
                ]
            ))
            (hintAs "⌃c" "bottom" (back [ "Ctrl c" ] { ScrollToBottom = { }; }))
            (hint "copy output" (back [ "c" ] { CopyLastCommandOutput = { }; }))
          ]
          ++ navRows;
        };
        search = {
          chip = "SEARCH";
          fill = roles.text.primary;
          rows = [
            (exit modes.scroll)
            (back [ "Ctrl c" ] { ScrollToBottom = { }; })
            (hintAs "n p" "next prev" (row [ "n" ] [ { Search = "down"; } ]))
            (row [ "p" ] [ { Search = "up"; } ])
            (hint "case" (row [ "c" ] [ { SearchToggleOption = "CaseSensitivity"; } ]))
            (hint "wrap" (row [ "w" ] [ { SearchToggleOption = "Wrap"; } ]))
            (hint "word" (row [ "o" ] [ { SearchToggleOption = "WholeWord"; } ]))
            (hintAs "jk" "scroll" { })
          ]
          ++ navRows;
        };
        session = {
          chip = "SESSION";
          fill = roles.accent.secondary;
          rows = [
            (exit modes.session)
            (hint "inbox" (back [ "i" ] { ToggleSessionCard = { }; }))
            (hint next.word (row [ next.key ] (next.actions ++ [ normal ])))
            (hintAs "N" "global next" (back [ "Shift n" ] { GoToNextAttention = { }; }))
            (hint "mute" (back [ "u" ] { MuteSession = { }; }))
            (hintAs "⇥" "last" (back [ "Tab" ] { ToggleSession = { }; }))
            (hintAs "← →" "history" (back [ "Left" ] { GoToPreviousSession = { }; }))
            (back [ "Right" ] { GoToNextSession = { }; })
            (hintAs "[ ]" "guest/host" (back [ "[" ] { FocusGuestSession = { }; }))
            (back [ "]" ] { FocusHostSession = { }; })
            (hint "zoom host" (back [ "f" ] { ToggleHostFullscreen = { }; }))
            (hint "rename" (
              row
                [ "r" ]
                [
                  { SwitchToMode = "RenameSession"; }
                  { SessionNameInput = 0; }
                ]
            ))
            (launch "s" "session-manager" "manager")
            (hint "detach" (row [ "d" ] [ { Detach = { }; } ]))
            (launch "l" "zellij:layout-manager" "layouts")
            (launch "c" "configuration" "config")
            (launch "p" "plugin-manager" "plugins")
            (launch "a" "about" "about")
          ];
        };
        entersearch = {
          chip = "FIND";
          fill = roles.text.primary;
          note = "type query";
          done = false;
          rows = [
            (hintAs "⏎" "search" (row [ "Enter" ] [ { SwitchToMode = "Search"; } ]))
            (hintAs "esc" "back" (row [ "Ctrl c" "Esc" ] [ { SwitchToMode = "Scroll"; } ]))
          ];
        };
        prompt = {
          chip = "PROMPT";
          fill = roles.text.primary;
          done = false;
          rows = [ ];
        };
        tmux = {
          chip = "TMUX";
          fill = roles.surface.selected;
          rows = [
            (back [ "${pH} ${modes.tmux}" ] { Write = 2; })
            (row [ "[" ] [ { SwitchToMode = "Scroll"; } ])
            (hintAs "\" %" "split" (back [ "\"" ] { NewPane = "Down"; }))
            (back [ "%" ] { NewPane = "Right"; })
            (hint "tab" (back [ "c" ] { NewTab = { }; }))
            (hint "zoom" (back [ "z" ] { ToggleFocusFullscreen = { }; }))
            (row [ "," ] [ { SwitchToMode = "RenameTab"; } ])
            (hintAs "n p" "tab ±" (back [ "n" ] { GoToNextTab = { }; }))
            (back [ "p" ] { GoToPreviousTab = { }; })
          ]
          ++ dirRows { exits = true; } "MoveFocus" "focus"
          ++ [
            (row [ "o" ] [ { FocusNextPane = { }; } ])
            (hint "detach" (row [ "d" ] [ { Detach = { }; } ]))
            (back [ "x" ] { CloseFocus = { }; })
          ];
        };
      }
      // lib.genAttrs' [ "Tab" "Pane" "Session" ] (
        mode: lib.nameValuePair "rename${lib.toLower mode}" (rename mode modeTable.${lib.toLower mode})
      );
    in
    {

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local.zellij = {
        modes = modeTable;
        done = doneRow.hint;
      };

      # --- [KEYBINDS] -------------------------------------------------------------------

      programs.zellij.settings.keybinds = {
        _props.clear-defaults = true;
        _children = [
          { normal._children = chords.zellij.normalBinds; }
          {
            shared_except = {
              _args = [ "locked" ];
              _children = chords.zellij.layerBinds;
            };
          }
          {
            shared_except = {
              _args = [
                "normal"
                "locked"
              ];
              _children = [ (chords.zellij.bind doneRow.keys doneRow.actions) ];
            };
          }
        ]
        ++ chords.zellij.entryBinds
        ++ lib.concatLists (
          lib.mapAttrsToList (
            name: m:
            let
              binds = lib.filter (r: r ? keys) m.rows;
            in
            lib.optional (binds != [ ]) {
              ${name}._children = map (r: chords.zellij.bind r.keys r.actions) binds;
            }
          ) modeTable
        );
      };
    };
}
