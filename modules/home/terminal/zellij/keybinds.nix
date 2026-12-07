{
  flake.modules.homeManager.base =
    { chords, lib, ... }:
    let
      pH = chords.zellij.prefix.hyper;
      inherit (chords) modes layers;
      inherit (chords.zellij) next normal;

      # --- [MODE_TABLE] -----------------------------------------------------------------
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
      dirs = {
        h = "Left";
        j = "Down";
        k = "Up";
        l = "Right";
      };
      mkDirBinds =
        {
          upper ? false,
          back ? false,
          prefix ? "",
        }:
        act: l: rank:
        lib.imap0 (
          i: k:
          bind (
            if upper then
              [ (lib.toUpper k) ]
            else
              [
                k
                dirs.${k}
              ]
          ) ([ { ${act} = "${prefix}${dirs.${k}}"; } ] ++ lib.optional back normal)
          // lib.optionalAttrs (i == 0) {
            hint = hintOf [
              (if upper then "HJKL" else "hjkl")
              l
              rank
            ];
          }
        ) (builtins.attrNames dirs);
      dirBinds = mkDirBinds { };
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
          ]
          ++ dirBinds "MoveFocus" "focus" 10
          ++ [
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
          ]
          ++ dirBinds "MovePane" "move" 10;
        };
        resize = {
          chip = "RESIZE";
          rows = [
            (mkExit modes.resize.key)
          ]
          ++ mkDirBinds { prefix = "Increase "; } "Resize" "grow" 10
          ++ mkDirBinds {
            upper = true;
            prefix = "Decrease ";
          } "Resize" "shrink" 20
          ++ [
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
          ]
          ++ mkDirBinds { back = true; } "MoveFocus" "focus" 50
          ++ [
            (bind [ "o" ] [ { FocusNextPane = { }; } ])
            (bindH [ "d" ] [ { Detach = { }; } ] [ "detach" 60 ])
            (bindN [ "x" ] { CloseFocus = { }; })
          ];
        };
      };

      # --- [KEYBINDINGS] ----------------------------------------------------------------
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
    in
    {
      # --- [EXPORTS] --------------------------------------------------------------------
      options.local.zellij = lib.mkOption {
        type = lib.types.submodule {
          options.modes = lib.mkOption {
            readOnly = true;
            type = lib.types.attrsOf lib.types.anything;
            default = modeTable;
          };
        };
      };

      config.programs.zellij.settings = { inherit keybinds; };
    };
}
