{
  flake.modules.homeManager.terminal =
    {
      chords,
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin isLinux;
      inherit (config.local)
        host
        theme
        typography
        zellij
        ;
      inherit (lib.generators) mkLuaInline toLua;
      inherit (theme) projections roles;
      chordRows = chords.wezterm.rows;
      profileBin = "${config.home.profileDirectory}/bin";
      homeDir = config.home.homeDirectory;

      # --- [FONT_ROW] -------------------------------------------------------------------
      fontRow = typography.projections.luaFont;
      fontWithFallback = list: mkLuaInline "wezterm.font_with_fallback(${toLua { } list})";
      platformSans = if isDarwin then "SF Pro" else "DejaVu Sans";
      boldFamilies = [
        "Geist Mono"
        "Scheherazade New"
        "Noto Naskh Arabic"
        platformSans
      ];
      styledFamilies = [
        "Geist Mono"
        platformSans
      ];
      fontEntry =
        weight: style: family:
        let
          w =
            lib.optionalAttrs (lib.elem family (if weight == "Bold" then boldFamilies else styledFamilies))
              {
                inherit weight;
              };
          s = lib.optionalAttrs (style == "Italic" && lib.elem family styledFamilies) { inherit style; };
        in
        if w == { } && s == { } then family else { inherit family; } // w // s;
      fontChain = weight: style: fontWithFallback (map (fontEntry weight style) fontRow.chain);

      # --- [WORKSPACE_ROWS] -------------------------------------------------------------
      workspaceRows = [
        {
          name = "main";
          label = "[MAIN]";
          cwd = homeDir;
        }
      ];
      defaultWorkspace = (builtins.head workspaceRows).name;

      # --- [QUICK_SELECT_ROWS] ----------------------------------------------------------
      quickSelectRows = [
        {
          id = "nix-store-path";
          regex = "/nix/store/[a-z0-9]{32}-[a-zA-Z0-9+._?=-]+";
        }
        {
          id = "flake-ref";
          regex = "(?:github|gitlab|sourcehut):[A-Za-z0-9._-]+/[A-Za-z0-9._-]+(?:/[A-Za-z0-9._/-]+)?";
        }
        {
          id = "file-span";
          regex = "[A-Za-z0-9~._/-]+[.][a-z]+:[0-9]+(?::[0-9]+)?";
          select = "edit";
        }
        {
          id = "issue-id";
          regex = "[A-Z]{2,10}-[0-9]{1,6}|#[0-9]{2,6}";
        }
        {
          id = "open-target";
          regex = "(?:https?|file)://[^\\s'\"<>]+|[A-Za-z0-9~._/-]+[.](?:png|jpe?g|gif|webp|pdf|svg|html|mp4|mov)";
          select = "open";
        }
      ];

      # --- [FLOAT_ROWS] -----------------------------------------------------------------
      floatRows = {
        utility = {
          width = 120;
          height = 32;
          level = "AlwaysOnTop";
          opacity = 0.92;
        };
        log = {
          width = 150;
          height = 24;
          level = "AlwaysOnTop";
          opacity = 0.88;
        };
      };

      # --- [COMMAND_DECK_ROWS] ----------------------------------------------------------
      commandRows = [
        {
          id = "redeploy-build";
          label = "deploy: redeploy build";
          float = "log";
          args = [
            "${profileBin}/redeploy"
            "build"
          ];
        }
        {
          id = "redeploy-switch";
          label = "deploy: redeploy SWITCH";
          float = "log";
          destructive = true;
          args = [
            "${profileBin}/redeploy"
            "switch"
          ];
        }
        {
          id = "telemetry";
          label = "deck: system telemetry";
          float = "log";
          args = [ (lib.getExe config.programs.bottom.package) ];
        }
        {
          id = "scratch";
          label = "deck: scratch shell";
          float = "utility";
          scope = "workspace";
          args = [
            host.shell
            "-l"
          ];
        }
      ];

      # --- [KEY_ACTIONS] ----------------------------------------------------------------
      keyActions = {
        copy.CopyTo = "Clipboard";
        paste.PasteFrom = "Clipboard";
        spawn-window.EmitEvent = "deck.spawn-window";
        quit = "QuitApplication";
        hide-app = "HideApplication";
        minimize = "Hide";
        font-inc = "IncreaseFontSize";
        font-dec = "DecreaseFontSize";
        font-reset = "ResetFontSize";
        reload = "ReloadConfiguration";
        palette = "ActivateCommandPalette";
        char-select.CharSelect = { };
        debug-overlay = "ShowDebugOverlay";
        quick-select = "QuickSelect";
        launcher.ShowLauncherArgs = {
          flags = "FUZZY|COMMANDS|KEY_ASSIGNMENTS|WORKSPACES";
          title = "deck launcher";
          help_text = "Enter=run  Esc=cancel  /=filter";
          fuzzy_help_text = "Launcher: ";
        };
        workspace-switch.EmitEvent = "deck.workspace-switch";
        workspace-new.EmitEvent = "deck.workspace-new";
      };

      # --- [SETTINGS] -------------------------------------------------------------------
      overlaySettings =
        lib.concatMapAttrs
          (
            prefix: extra:
            {
              "${prefix}_bg_color" = roles.surface.raised.hex;
              "${prefix}_fg_color" = roles.accent.primary.hex;
              "${prefix}_font_size" = fontRow.size;
            }
            // extra
          )
          {
            command_palette.command_palette_rows = 10;
            char_select = { };
          };

      settings = {
        color_scheme = theme.name;
        color_schemes.${theme.name} = projections.weztermColorScheme;
        check_for_updates = false;

        font = fontWithFallback fontRow.chain;
        font_size = fontRow.size;
        inherit (fontRow) line_height;
        window_frame.font = fontWithFallback fontRow.chain;
        font_rules =
          lib.concatMap
            (
              row:
              map
                (italic: {
                  inherit (row) intensity;
                  inherit italic;
                  font = fontChain row.weight (if italic then "Italic" else "Normal");
                })
                [
                  false
                  true
                ]
            )
            [
              {
                intensity = "Bold";
                weight = "Bold";
              }
              {
                intensity = "Half";
                weight = "Light";
              }
            ];

        window_background_opacity = 0.85;
        window_decorations = "RESIZE";
        window_padding = {
          left = "5pt";
          right = "5pt";
          top = "2.5pt";
          bottom = "5pt";
        };
        initial_cols = 150;
        initial_rows = 34;

        default_cursor_style = "SteadyBar";
        cursor_thickness = "1pt";
        force_reverse_video_cursor = true;

        enable_kitty_keyboard = true;
        adjust_window_size_when_changing_font_size = false;
        window_close_confirmation = "NeverPrompt";
        exit_behavior = "CloseOnCleanExit";
        use_cap_height_to_scale_fallback_fonts = true;
        text_min_contrast_ratio = 4.5;
        bidi_enabled = true;
        audible_bell = "Disabled";

        disable_default_key_bindings = true;
        keys = map (r: {
          inherit (r) key mods;
          action = keyActions.${r.action};
        }) chordRows;
        mouse_bindings = [
          {
            event.Down = {
              streak = 1;
              button = "Left";
            };
            mods = "SUPER";
            mouse_reporting = true;
            action = "Nop";
          }
          {
            event.Up = {
              streak = 1;
              button = "Left";
            };
            mods = "SUPER";
            mouse_reporting = true;
            action = "OpenLinkAtMouseCursor";
          }
        ];

        enable_tab_bar = false;
        window_content_alignment = {
          horizontal = "Center";
          vertical = "Center";
        };
        allow_square_glyphs_to_overflow_width = "Never";
        cursor_blink_ease_in = "Constant";
        cursor_blink_ease_out = "Constant";
        text_blink_rate = 400;
        text_blink_ease_in = "Constant";
        text_blink_ease_out = "Constant";
        unicode_version = 14;

        front_end = "WebGpu";
        max_fps = 120;
        status_update_interval = 2000;

        default_workspace = defaultWorkspace;
        quick_select_patterns = map (r: r.regex) quickSelectRows;
        quick_select_remove_styling = true;
        mux_enable_ssh_agent = false;
      }
      // overlaySettings
      // lib.optionalAttrs isDarwin {
        macos_window_background_blur = 20;
        native_macos_fullscreen_mode = true;
      }
      // lib.optionalAttrs isLinux {
        wayland_window_background_blur = true;
      };

      # --- [RUNTIME_DATA] ---------------------------------------------------------------
      runtimeData = {
        paths = {
          zsh = host.shell;
          zellij = lib.getExe config.programs.zellij.package;
          zellij_attach = lib.getExe zellij.attachPackage;
          code =
            if isDarwin then
              "${config.local.applications.vscode.path}/Contents/Resources/app/bin/code"
            else if config.programs.vscode.enable && config.programs.vscode.package != null then
              lib.getExe config.programs.vscode.package
            else
              "code";
        };
        commands = map (c: c // { float = floatRows.${c.float}; }) commandRows;
        workspaces = workspaceRows;
        workspace_cwds = workspaceRows |> map (w: lib.nameValuePair w.name w.cwd) |> lib.listToAttrs;
        quick_select = quickSelectRows;
        inherit (zellij) asks;
        palette_icons = {
          command = "md_dock_window";
          quick_select = "md_select_search";
        };
      };

      # --- [ENTRY_POINT] ----------------------------------------------------------------
      configAssignments =
        settings |> lib.mapAttrs' (k: v: lib.nameValuePair "config.${k}" v) |> toLua { asBindings = true; };

      weztermLua =
        pkgs.runCommandLocal "wezterm.lua"
          {
            text = ''
              local wezterm = require("wezterm")
              local config = wezterm.config_builder()
              config:set_strict_mode(true)
              ${configAssignments}
              require("runtime").setup(config, ${toLua { } runtimeData})
              return config
            '';
            passAsFile = [ "text" ];
          }
          ''
            ${lib.getExe' pkgs.lua5_4 "luac"} -p "$textPath"
            cp "$textPath" "$out"
          '';
    in
    lib.mkIf host.hasGui {
      # --- [CONFIG_FILES] ---------------------------------------------------------------
      home.packages = lib.optionals isLinux [ pkgs.wezterm ];
      xdg.configFile."wezterm".source = pkgs.linkFarm "wezterm-config" {
        "wezterm.lua" = weztermLua;
        "runtime.lua" = ./runtime.lua;
      };
    };
}
