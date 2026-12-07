{
  flake.modules.homeManager.base =
    { chords, lib, ... }:
    let
      inherit (chords) modes;
      inherit (chords.zellij) next normal;
      pH = chords.layers.hyper.zellij;

      # --- [ROWS] -----------------------------------------------------------------------
      bind = keys: actions: { inherit keys actions; };
      back =
        keys: action:
        bind keys [
          action
          normal
        ];
      exit = key: bind [ "${pH} ${key}" ] [ normal ];
      hint = l: r: r // { hint.l = l; };
      hintAs =
        k: l: r:
        r // { hint = { inherit k l; }; };
      hintFirst =
        k: l: rows:
        [ (hintAs k l (lib.head rows)) ] ++ lib.tail rows;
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
                bind (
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
      rename = mode: {
        chip = "RENAME ${lib.toUpper mode}";
        note = "type name";
        done = false;
        rows = [
          (bind [ "Ctrl c" ] [ normal ])
          (hintAs "⏎" "done" { })
          (hintAs "esc" "undo" (
            bind
              [ "Esc" ]
              [
                { "UndoRename${mode}" = { }; }
                { SwitchToMode = mode; }
              ]
          ))
        ];
      };
      navRows = [
        (bind [ "j" "Down" ] [ { ScrollDown = { }; } ])
        (bind [ "k" "Up" ] [ { ScrollUp = { }; } ])
        (bind [ "l" "Right" ] [ { PageScrollDown = { }; } ])
        (bind [ "h" "Left" ] [ { PageScrollUp = { }; } ])
        (bind [ "d" ] [ { HalfPageScrollDown = { }; } ])
        (bind [ "u" ] [ { HalfPageScrollUp = { }; } ])
        (hintAs "[ ]" "prompt" (bind [ "[" ] [ { ScrollToPreviousPrompt = { }; } ]))
        (bind [ "]" ] [ { ScrollToNextPrompt = { }; } ])
        (hint "select" (bind [ "m" ] [ { SelectCommandAtScrollPosition = { }; } ]))
      ];

      # --- [MODE_TABLE] -----------------------------------------------------------------
      modeTable = {
        locked = {
          chip = "LOCKED";
          done = false;
          rows = [ (exit chords.unlockKey) ];
        };
        tab = {
          chip = "TAB";
          rows = [
            (exit modes.tab)
            (hintAs "[ ]" "switch" (bind [ "[" "Left" ] [ { GoToPreviousTab = { }; } ]))
            (bind [ "]" "Right" ] [ { GoToNextTab = { }; } ])
            (hintAs "; '" "move" (bind [ ";" ] [ { MoveTab = "Left"; } ]))
            (bind [ "'" ] [ { MoveTab = "Right"; } ])
            (hint "new" (bind [ "n" ] [ { NewTab = { }; } ]))
            (hint "close" (bind [ "x" ] [ { CloseTab = { }; } ]))
            (hint "rename" (
              bind
                [ "r" ]
                [
                  { SwitchToMode = "RenameTab"; }
                  { TabNameInput = 0; }
                ]
            ))
          ]
          ++ hintFirst "1-9" "jump" (map (i: bind [ (toString i) ] [ { GoToTab = i; } ]) (lib.range 1 9))
          ++ [
            (hintAs "⇥" "toggle" (bind [ "Tab" ] [ { ToggleTab = { }; } ]))
            (hint "mute" (back [ "u" ] { MuteTab = { }; }))
          ];
        };
        pane = {
          chip = "PANE";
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
              bind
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
            (bind [ "b" ] [ { BreakPane = { }; } ])
            (bind [ "]" ] [ { BreakPaneRight = { }; } ])
            (bind [ "[" ] [ { BreakPaneLeft = { }; } ])
            (bind [ "p" ] [ { SwitchFocus = { }; } ])
            (bind [ ";" ] [ { FocusLastPane = { }; } ])
            (back [ "Shift f" ] { ToggleFocusNoUiFullscreen = { }; })
            (back [ "Shift z" ] { ToggleBars = { }; })
          ];
        };
        move = {
          chip = "MOVE";
          rows = [
            (exit modes.move)
          ]
          ++ dirRows { } "MovePane" "move"
          ++ [
            (hint "next" (bind [ "m" "Tab" ] [ { MovePane = { }; } ]))
            (hint "prev" (bind [ "p" ] [ { MovePaneBackwards = { }; } ]))
          ];
        };
        resize = {
          chip = "RESIZE";
          rows = [
            (exit modes.resize)
          ]
          ++ dirRows { prefix = "Increase "; } "Resize" "grow"
          ++ dirRows {
            upper = true;
            prefix = "Decrease ";
          } "Resize" "shrink"
          ++ [
            (hintAs "= -" "all" (bind [ "=" "+" ] [ { Resize = "Increase"; } ]))
            (bind [ "-" ] [ { Resize = "Decrease"; } ])
          ];
        };
        scroll = {
          chip = "SCROLL";
          rows = [
            (exit modes.scroll)
            (hintAs "jk" "line" { })
            (hintAs "hl" "page" { })
            (hintAs "du" "half" { })
            (hint "edit" (back [ "e" ] { EditScrollback = { }; }))
            (hint "search" (
              bind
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
          rows = [
            (exit modes.scroll)
            (back [ "Ctrl c" ] { ScrollToBottom = { }; })
            (hintAs "n p" "next prev" (bind [ "n" ] [ { Search = "down"; } ]))
            (bind [ "p" ] [ { Search = "up"; } ])
            (hint "case" (bind [ "c" ] [ { SearchToggleOption = "CaseSensitivity"; } ]))
            (hint "wrap" (bind [ "w" ] [ { SearchToggleOption = "Wrap"; } ]))
            (hint "word" (bind [ "o" ] [ { SearchToggleOption = "WholeWord"; } ]))
            (hintAs "jk" "scroll" { })
          ]
          ++ navRows;
        };
        session = {
          chip = "SESSION";
          rows = [
            (exit modes.session)
            (hint "inbox" (back [ "i" ] { ToggleSessionCard = { }; }))
            (hint "next" (bind [ next.key ] (next.actions ++ [ normal ])))
            (hint "mute" (back [ "u" ] { MuteSession = { }; }))
            (hintAs "⇥" "last" (back [ "Tab" ] { ToggleSession = { }; }))
            (hintAs "← →" "history" (back [ "Left" ] { GoToPreviousSession = { }; }))
            (back [ "Right" ] { GoToNextSession = { }; })
            (launch "s" "session-manager" "manager")
            (hint "rename" (
              bind
                [ "r" ]
                [
                  { SwitchToMode = "RenameSession"; }
                  { SessionNameInput = 0; }
                ]
            ))
            (hint "detach" (bind [ "d" ] [ { Detach = { }; } ]))
            (launch "l" "zellij:layout-manager" "layouts")
            (launch "c" "configuration" "config")
            (launch "p" "plugin-manager" "plugins")
            (launch "a" "about" "about")
          ];
        };
        entersearch = {
          chip = "FIND";
          note = "type query";
          done = false;
          rows = [
            (hintAs "⏎" "search" (bind [ "Enter" ] [ { SwitchToMode = "Search"; } ]))
            (hintAs "esc" "back" (bind [ "Ctrl c" "Esc" ] [ { SwitchToMode = "Scroll"; } ]))
          ];
        };
        prompt = {
          chip = "PROMPT";
          done = false;
          rows = [ ];
        };
        tmux = {
          chip = "TMUX";
          rows = [
            (back [ "${pH} ${modes.tmux}" ] { Write = 2; })
            (bind [ "[" ] [ { SwitchToMode = "Scroll"; } ])
            (hintAs "\" %" "split" (back [ "\"" ] { NewPane = "Down"; }))
            (back [ "%" ] { NewPane = "Right"; })
            (hint "tab" (back [ "c" ] { NewTab = { }; }))
            (hint "zoom" (back [ "z" ] { ToggleFocusFullscreen = { }; }))
            (bind [ "," ] [ { SwitchToMode = "RenameTab"; } ])
            (hintAs "n p" "tab ±" (back [ "n" ] { GoToNextTab = { }; }))
            (back [ "p" ] { GoToPreviousTab = { }; })
          ]
          ++ dirRows { exits = true; } "MoveFocus" "focus"
          ++ [
            (bind [ "o" ] [ { FocusNextPane = { }; } ])
            (hint "detach" (bind [ "d" ] [ { Detach = { }; } ]))
            (back [ "x" ] { CloseFocus = { }; })
          ];
        };
      }
      // lib.genAttrs' [ "Tab" "Pane" "Session" ] (
        mode: lib.nameValuePair "rename${lib.toLower mode}" (rename mode)
      );
    in
    {
      # --- [EXPORTS] --------------------------------------------------------------------
      local.zellij.modes = modeTable;

      # --- [KEYBINDINGS] ----------------------------------------------------------------
      programs.zellij.settings.keybinds = {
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
