{
  flake.modules.homeManager.darwin =
    {
      chords,
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) host theme;
      inherit (lib.generators) mkLuaInline toLua;
      inherit (theme) roles;

      # --- [FONTS] ----------------------------------------------------------------------

      inherit (theme.fonts.surfaces.terminal) size leading;
      inherit (theme.fonts.roles) mono system scripts;
      chain = theme.fonts.chains.mono;
      fontWithFallback = list: mkLuaInline "wezterm.font_with_fallback(${toLua { } list})";
      styled = [
        mono
        system
      ];
      weighted = {
        Bold = lib.genAttrs ([ mono ] ++ scripts.naskh ++ [ system ]) (_: {
          weight = "Bold";
        });
        Half = lib.genAttrs styled (_: {
          weight = "Light";
        });
        Normal = { };
      };

      # --- [QUICK_SELECT_ROWS] ----------------------------------------------------------

      quickSelectRows = [
        {
          id = "nix-store-path";
          regex = "${lib.escapeRegex builtins.storeDir}/[a-z0-9]{32}-[a-zA-Z0-9+._?=-]+";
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

      # --- [COMMAND_ROWS] ---------------------------------------------------------------

      redeploy = lib.getExe config.local.redeploy.package;
      floats = {
        utility = {
          width = 120;
          height = 32;
          opacity = 0.92;
        };
        log = {
          width = 150;
          height = 24;
          opacity = 0.88;
        };
      };
      commandRows = [
        {
          id = "redeploy-build";
          label = "deploy: redeploy build";
          float = floats.log;
          args = [
            redeploy
            "build"
          ];
        }
        {
          id = "redeploy-switch";
          label = "deploy: redeploy SWITCH";
          float = floats.log;
          destructive = true;
          args = [
            redeploy
            "switch"
          ];
        }
        {
          id = "telemetry";
          label = "system telemetry";
          float = floats.log;
          args = [ (lib.getExe config.programs.bottom.package) ];
        }
        {
          id = "scratch";
          label = "scratch shell";
          float = floats.utility;
          per_workspace = true;
          args = [
            host.shell
            "-l"
          ];
        }
      ];

      # --- [SETTINGS] -------------------------------------------------------------------

      settings = {
        check_for_updates = false;

        font = fontWithFallback chain;
        font_size = size;
        line_height = leading;
        window_frame.font = fontWithFallback chain;
        font_rules =
          lib.cartesianProduct {
            intensity = lib.attrNames weighted;
            italic = [
              false
              true
            ];
          }
          |> lib.filter (r: r.intensity != "Normal" || r.italic)
          |> map (
            r:
            r
            // {
              font = fontWithFallback (
                map (
                  family:
                  {
                    inherit family;
                  }
                  // weighted.${r.intensity}.${family} or { }
                  // lib.optionalAttrs (r.italic && lib.elem family styled) { style = "Italic"; }
                ) chain
              );
            }
          );

        window_background_opacity = 0.85;
        macos_window_background_blur = 20;
        native_macos_fullscreen_mode = true;
        window_decorations = "RESIZE|MACOS_FORCE_SQUARE_CORNERS";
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
        use_cap_height_to_scale_fallback_fonts = true;
        text_min_contrast_ratio = 4.5;
        bidi_enabled = true;
        audible_bell = "Disabled";
        notification_handling = "SuppressFromFocusedWindow";
        quote_dropped_files = "Posix";

        disable_default_key_bindings = true;
        keys = map (r: { inherit (r) key mods action; }) chords.wezterm.rows;
        mouse_bindings =
          lib.mapAttrsToList
            (edge: action: {
              event.${edge} = {
                streak = 1;
                button = "Left";
              };
              mods = "SUPER";
              mouse_reporting = true;
              inherit action;
            })
            {
              Down = "Nop";
              Up = "OpenLinkAtMouseCursor";
            };

        enable_tab_bar = false;
        window_content_alignment = {
          horizontal = "Center";
          vertical = "Center";
        };
        allow_square_glyphs_to_overflow_width = "Never";
        text_blink_rate = 0;
        unicode_version = 14;

        animation_fps = 1;
        max_fps = 120;

        default_workspace = "main";
        quick_select_patterns = map (r: r.regex) quickSelectRows;
        quick_select_remove_styling = true;
        mux_enable_ssh_agent = false;
        ssh_domains = [ ];
        command_palette_line_height = leading;

        color_scheme = theme.name;
        color_schemes.${theme.name} =
          theme.hexOf {
            foreground = roles.text.primary;
            background = roles.surface.base;
            # Low-contrast cells, composition, and unfocused windows skip reverse video and would draw WezTerm's built-in green
            cursor_bg = roles.focus.active;
            cursor_fg = roles.text.inverse;
            cursor_border = roles.focus.inactive;
            selection_fg = roles.text.primary;
            selection_bg = roles.surface.selected;
          }
          // lib.mapAttrs (_: map (c: c.hex)) {
            ansi = theme.ansi.normal;
            brights = theme.ansi.bright;
          }
          //
            lib.concatMapAttrs
              (n: p: {
                "${n}_bg".Color = p.bg.hex;
                "${n}_fg".Color = p.fg.hex;
              })
              {
                quick_select_label = {
                  bg = roles.accent.structural;
                  fg = roles.text.inverse;
                };
                quick_select_match = {
                  bg = roles.surface.selected;
                  fg = roles.text.primary;
                };
                input_selector_label = {
                  bg = roles.surface.raised;
                  fg = roles.accent.primary;
                };
                launcher_label = {
                  bg = roles.surface.raised;
                  fg = roles.accent.primary;
                };
              };
      }
      // lib.mergeAttrsList (
        map
          (prefix: {
            "${prefix}_bg_color" = roles.surface.raised.hex;
            "${prefix}_fg_color" = roles.accent.primary.hex;
            "${prefix}_font_size" = size;
          })
          [
            "command_palette"
            "char_select"
          ]
      );

      # --- [WEZTERM_LUA] ----------------------------------------------------------------

      eventOptions = {
        # New children drop terminal, Zellij, Home Manager and agent state the GUI inherited, and each variable that makes zsh skip its prompt; attached sessions keep theirs
        launch_environment = ''
          unset -m ${
            lib.escapeShellArgs (
              [
                "WEZTERM_*"
                "TERM_PROGRAM*"
                "__HM_*"
                "ZELLIJ*"
                "CODEX_*"
                "CLAUDECODE*"
                "ANTIGRAVITY_AGENT*"
                "NO_COLOR"
              ]
              ++ config.local.shell.nonInteractiveEnvVars
            )
          }
          for pager (PAGER GIT_PAGER GH_PAGER) [[ ''${(P)pager-} != cat ]] || unset $pager
          exec "$@"
        '';
        paths = {
          zsh = host.shell;
          zellij = "${config.home.profileDirectory}/bin/${baseNameOf (lib.getExe config.local.zellij.package)}";
          code = config.local.applications.vscode.bins.${chords.editorCli};
        };
        commands = commandRows;
        quick_select = quickSelectRows;
        remote_sessions = lib.mapAttrsToList (name: args: {
          inherit name;
          args = [ (lib.getExe' config.programs.ssh.package "ssh") ] ++ args;
        }) config.local.ssh.agentSessions;
      };
      weztermLua = pkgs.writeText "wezterm.lua" ''
        local wezterm = require("wezterm")
        local config = wezterm.config_builder()
        config:set_strict_mode(true)
        ${settings |> lib.mapAttrs' (k: lib.nameValuePair "config.${k}") |> toLua { asBindings = true; }}
        -- overrides.lua is user-owned in the config dir or ~/.wezterm, and require watches it for reload
        for key, value in pairs(package.searchpath("overrides", package.path) and require("overrides") or {}) do
            config[key] = value
        end
        require("events").apply_to_config(config, ${toLua { } eventOptions})
        return config
      '';
    in
    {

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local.redeploy.cleaners.wezterm.reap =
        let
          weztermData = "${config.xdg.dataHome}/wezterm";
        in
        {
          "^(gui-sock-|default-)" = {
            dirs = [ weztermData ];
            age = "1min";
            when = ''
              [[ ( -S $path || -L $path ) && $(realpath -m -- "$path") =~ /gui-sock-([0-9]+)$ ]] &&
                [[ ! -v alive[''${BASH_REMATCH[1]}] ]]'';
          };
          "^(agent\\.|wezterm(-gui)?-log-)([0-9]+)" = {
            dirs = [ weztermData ];
            age = "1min";
            when = "[[ ! -v alive[\${BASH_REMATCH[3]}] ]]";
          };
          "^(log|pid)$" = {
            dirs = [ weztermData ];
            age = "1d";
            when = "[[ ! -v alive_comm[wezterm-mux-server] ]]";
          };
        };

      # --- [CONFIG_FILES] ---------------------------------------------------------------

      xdg.configFile = {
        "wezterm/wezterm.lua".source = weztermLua;
        "wezterm/events.lua".source = ./events.lua;
      };
    };
}
