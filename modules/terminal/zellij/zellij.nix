{
  config,
  lib,
  pythonFor,
  siteOptions,
  ...
}:
let
  flakeTheme = config.local.theme;
  flakeZellij = config.local.zellij;
  inherit (flakeTheme) roles;

  # --- [THEME] --------------------------------------------------------------------------

  inbox = {
    needs_you = roles.state.attention;
    failed = roles.state.danger;
    done = roles.accent.structural;
    working = roles.state.success;
    quiet = roles.text.subtle;
    new_output = roles.state.info;
  };
  tone = {
    bg = roles.surface.base;
    inherit (roles.surface) surface selected overlay;
    fg = roles.text.primary;
    inherit (roles.text) subtle muted inverse;
    focus = roles.accent.primary;
    session = roles.accent.secondary;
    need = inbox.needs_you;
    run = inbox.working;
    idle = roles.state.info;
    fail = inbox.failed;
    inherit (inbox) done;
  };

  # --- [KDL] ----------------------------------------------------------------------------

  # Pure-Nix KDL v1 emitter (byte-identical to HM toKDL; zero inputs.home-manager dependency)
  toKdl =
    let
      indent = s: lib.concatMapStringsSep "\n" (l: "\t" + l) (lib.splitString "\n" s);
      lit =
        v:
        {
          "null" = "null";
          bool = lib.boolToString v;
          string = ''"${lib.replaceStrings [ "\\" "\n" "\t" ''"'' ] [ "\\\\" "\\n" "\\t" ''\"'' ] v}"'';
        }
        .${builtins.typeOf v} or (toString v);
      renderAttr =
        name: v:
        if builtins.isAttrs v then
          let
            args = map lit (v._args or [ ]);
            props = lib.mapAttrsToList (k: x: "${k}=${lit x}") (v._props or { });
            ordered = lib.concatMap (lib.mapAttrsToList renderAttr) (v._children or [ ]);
            rest = lib.mapAttrsToList renderAttr (
              removeAttrs v [
                "_args"
                "_props"
                "_children"
              ]
            );
            kids = ordered ++ rest;
          in
          lib.concatStringsSep " " (
            [ name ]
            ++ args
            ++ props
            ++ lib.optional (kids != [ ]) "{\n${indent (lib.concatStringsSep "\n" kids)}\n}"
          )
        else if builtins.isList v then
          if name == "_children" then
            lib.concatMapStringsSep "\n" (c: lib.concatStringsSep "\n" (lib.mapAttrsToList renderAttr c)) v
          else if lib.any (x: builtins.isAttrs x || builtins.isList x) v then
            "${name} {\n${indent (lib.concatMapStringsSep "\n" (renderAttr "-") v)}\n}"
          else
            "${name} ${lib.concatMapStringsSep " " lit v}"
        else
          "${name} ${lit v}";
    in
    attrs: "${lib.concatStringsSep "\n" (lib.mapAttrsToList renderAttr attrs)}\n";
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.zellij = lib.mkOption {
    type = lib.types.lazyAttrsOf lib.types.raw;
    default = { };
  };

  # --- [DEFINITIONS] --------------------------------------------------------------------

  config.local.zellij = { inherit inbox tone; };

  # --- [WRAPPERS] -----------------------------------------------------------------------

  config.local.wrappers.zellij =
    {
      config,
      lib,
      manifest,
      mkChords,
      pkgFor,
      pkgs,
      theme,
      zellij,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      inherit (theme) palette;
      chords = mkChords {
        inherit isDarwin;
        inherit (config) editorCli;
      };
      inherit (chords.zellij) aliases;
      statusbar = zellij.mkStatusbar pkgs chords;
      plugins = {
        inherit statusbar;
        zellij_forgot = {
          source = pkgs.fetchurl { inherit (manifest.pins.zellij-forgot) url hash; };
          permissions = [
            "ReadApplicationState"
            "ChangeApplicationState"
          ];
        };
      };
      cell = base: background: e0: e1: {
        inherit base background;
        emphasis_0 = e0;
        emphasis_1 = e1;
        emphasis_2 = "idle";
        emphasis_3 = "session";
      };
      themeDoc.themes.${theme.name} =
        lib.mapAttrs (_: lib.mapAttrs (_: t: zellij.tone.${t}.rgb)) {
          text_unselected = cell "subtle" "bg" "need" "run";
          text_selected = cell "fg" "overlay" "need" "run";
          ribbon_unselected = cell "fg" "surface" "need" "run";
          ribbon_selected = cell "focus" "overlay" "need" "run";
          ribbon_hover = cell "fg" "overlay" "need" "run";
          table_title = cell "fg" "bg" "focus" "run";
          table_cell_unselected = cell "fg" "bg" "subtle" "focus";
          table_cell_selected = cell "fg" "overlay" "focus" "run";
          list_unselected = cell "fg" "bg" "subtle" "focus";
          list_selected = cell "fg" "overlay" "focus" "run";
          frame_unselected = cell "muted" "bg" "need" "run";
          frame_selected = cell "focus" "bg" "need" "run";
          frame_highlight = cell "session" "bg" "need" "session" // {
            emphasis_3 = "run";
          };
          exit_code_success = cell "done" "bg" "fg" "focus" // {
            emphasis_3 = "subtle";
          };
          exit_code_error = cell "fail" "bg" "fg" "focus" // {
            emphasis_3 = "subtle";
          };
        }
        // {
          multiplayer_user_colors =
            [
              "cyan"
              "yellow"
              "magenta"
              "green"
              "pink"
              "orange"
              "comment"
              "red"
              "purple"
              "blue"
            ]
            |> lib.imap1 (i: n: lib.nameValuePair "player_${toString i}" palette.${n}.rgb)
            |> lib.listToAttrs;
        };
      bar = location: {
        pane = {
          _props = {
            size = 1;
            borderless = true;
          };
          plugin._props = { inherit location; };
        };
      };
      chromeNodes = [
        (bar aliases.top)
        { children = { }; }
        (bar aliases.bottom)
      ];
      defaultLayout.layout.default_tab_template._children = chromeNodes;
      swapLayout._children = [
        {
          tab_template = {
            _props.name = "ui";
            _children = chromeNodes;
          };
        }
        {
          swap_tiled_layout = {
            _props.name = "vertical";
            _children = [
              {
                ui = {
                  _props.max_panes = 5;
                  pane = {
                    _props.split_direction = "vertical";
                    _children = [
                      { pane = { }; }
                      { pane.children = { }; }
                    ];
                  };
                };
              }
              {
                ui = {
                  _props.min_panes = 6;
                  pane = {
                    _props.split_direction = "vertical";
                    _children = [
                      { pane = { }; }
                      {
                        pane = {
                          _props.stacked = true;
                          children = { };
                        };
                      }
                    ];
                  };
                };
              }
            ];
          };
        }
        {
          swap_tiled_layout = {
            _props.name = "horizontal";
            _children = [
              {
                ui = {
                  _props.max_panes = 4;
                  _children = [
                    { pane = { }; }
                    { pane = { }; }
                  ];
                };
              }
              {
                ui = {
                  _props.min_panes = 5;
                  pane = {
                    _props.split_direction = "vertical";
                    _children = [
                      { pane = { }; }
                      {
                        pane = {
                          _props.stacked = true;
                          children = { };
                        };
                      }
                    ];
                  };
                };
              }
            ];
          };
        }
        {
          swap_tiled_layout = {
            _props.name = "stacked";
            ui = {
              _props.min_panes = 3;
              pane = {
                _props.stacked = true;
                children = { };
              };
            };
          };
        }
        {
          swap_floating_layout = {
            _props.name = "enlarged";
            floating_panes = {
              _props.max_panes = 6;
              pane = {
                x = "5%";
                y = 1;
                width = "90%";
                height = "90%";
              };
            };
          };
        }
      ];
      devLayout.layout = {
        default_tab_template._children = chromeNodes;
        tab.pane = {
          _props.split_direction = "vertical";
          _children = [
            { pane._props.size = "65%"; }
            { pane._props.size = "35%"; }
          ];
        };
      };
      fleetLayout.layout = {
        default_tab_template._children = chromeNodes;
        tab.pane = {
          _props.split_direction = "vertical";
          _children = map (peer: {
            pane = {
              _props = {
                name = peer;
                command = config.sshBin;
                start_suspended = true;
              };
              args = [ peer ];
            };
          }) config.fleetPeers;
        };
      };
      configDoc = {
        theme = theme.name;
        explicit_theme_hue = "dark";
        default_shell = config.defaultShell;
        on_quit = "ask_detach";
        show_startup_tips = false;
        show_release_notes = false;
        show_setup_screen = false;
        simplified_ui = true;
        auto_layout = false;
        visual_bell = false;
        mouse_hover_tips = false;
        pane_frame_style = "full";
        ui.pane_frames.hide_session_name = true;
        stacked_pane_list = false;
        serialize_pane_viewport = true;
        scrollback_lines_to_serialize = 1000;
        scroll_buffer_size = 100000;
        nested_session_handling = "never";
        context_menu.pane._children = [
          {
            item = {
              _args = [ "Toggle pin" ];
              _props.after = "Make floating";
              _children = [ { TogglePanePinnedByPaneId = { }; } ];
            };
          }
          {
            item = {
              _args = [ "Toggle pane group membership" ];
              _props.after = "Toggle pin";
              _children = [ { TogglePaneInGroupByPaneId = { }; } ];
            };
          }
        ];
        load_plugins = { };
        env = {
          TERM = "xterm-256color";
          COLORTERM = "truecolor";
          FORCE_HYPERLINK = "1";
        };
        attention = {
          track_commands = true;
          tray_badge_colors = theme.hexOf zellij.inbox;
        };
        keybinds = zellij.mkKeybinds chords;
        plugins = {
          ${aliases.forgot}._props.location = "file:@configDir@/plugins/zellij_forgot.wasm";
        }
        // lib.genAttrs' [ "top" "bottom" ] (
          role:
          lib.nameValuePair aliases.${role} {
            _props.location = "file:@configDir@/plugins/statusbar.wasm";
            inherit role;
            settings = statusbar.settingsJson;
          }
        );
      }
      // lib.optionalAttrs isDarwin {
        # WezTerm's attention poller toasts local sessions, Linux hosts pass notifications to the outer terminal
        host_notification_protocol = "off";
      }
      // lib.optionalAttrs (config.postCommandDiscoveryHook != null) {
        post_command_discovery_hook = config.postCommandDiscoveryHook;
      };
      configDir = pkgs.runCommand "zellij-config" { } ''
        mkdir -p "$out/layouts" "$out/themes" "$out/plugins"
        ln -s ${plugins.statusbar.source} "$out/plugins/statusbar.wasm"
        ln -s ${plugins.zellij_forgot.source} "$out/plugins/zellij_forgot.wasm"
        cp ${pkgs.writeText "theme.kdl" (toKdl themeDoc)} "$out/themes/${theme.name}.kdl"
        cp ${pkgs.writeText "default.kdl" (toKdl defaultLayout)} "$out/layouts/default.kdl"
        cp ${pkgs.writeText "default.swap.kdl" (toKdl swapLayout)} "$out/layouts/default.swap.kdl"
        cp ${pkgs.writeText "dev.kdl" (toKdl devLayout)} "$out/layouts/dev.kdl"
        ${lib.optionalString (config.fleetPeers != [ ]) ''
          cp ${pkgs.writeText "fleet.kdl" (toKdl fleetLayout)} "$out/layouts/fleet.kdl"
        ''}
        substitute ${pkgs.writeText "config.kdl" (toKdl configDoc)} "$out/config.kdl" \
          --replace-fail "@configDir@" "$out"
      '';
    in
    {
      options = {
        defaultShell = lib.mkOption {
          type = lib.types.str;
          default = "/bin/sh";
        };
        editorCli = lib.mkOption {
          type = lib.types.str;
          default = "code-insiders";
        };
        postCommandDiscoveryHook = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
        };
        fleetPeers = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
        };
        sshBin = lib.mkOption {
          type = lib.types.str;
          default = "ssh";
        };
      };
      config = {
        package = lib.mkDefault (pkgFor "zellij-unwrapped");
        envDefault.ZELLIJ_CONFIG_DIR = configDir;
        passthru = {
          inherit configDir;
          pluginPermissions = {
            "${builtins.unsafeDiscardStringContext configDir}/plugins/statusbar.wasm" =
              plugins.statusbar.permissions;
            "${builtins.unsafeDiscardStringContext configDir}/plugins/zellij_forgot.wasm" =
              plugins.zellij_forgot.permissions;
          };
        };
      };
    };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  config.flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      inherit (config.local) host;

      # --- [PATHS]

      cacheDir =
        if isDarwin then
          "${config.home.homeDirectory}/Library/Caches/org.Zellij-Contributors.Zellij"
        else
          "${config.xdg.cacheHome}/zellij";
      legacyPluginPrefix = "${config.xdg.configHome}/zellij/plugins/";

      # --- [PACKAGE]

      apps =
        if (config.local.site.applications or { }) != { } then
          config.local.site.applications
        else
          config.local.applications or { };
      vscodeBins = apps.vscode.appBins or apps.vscode.bins or { };
      editorCli = if vscodeBins != { } then lib.head (lib.attrNames vscodeBins) else "code-insiders";
      fleetPeers = lib.attrNames (
        lib.filterAttrs (_: p: p.class == "nixos" && lib.elem "server" p.roles) (
          removeAttrs (config.local.site.hosts or { }) [ host.name ]
        )
      );
      zellijPkg = pkgs.wrapped.zellij.wrap {
        defaultShell = host.shell;
        inherit editorCli fleetPeers;
        sshBin = lib.getExe' (lib.defaultTo pkgs.openssh config.programs.ssh.package) "ssh";
        postCommandDiscoveryHook = ''
          set -f; set -- $RESURRECT_COMMAND; case ''${1##*/}:$2:$# in claude:attach:3|claude:--resume:3) printf 'zellij-claude %s %s\n' "$2" "$3" ;; *) printf '%s\n' ${lib.escapeShellArg host.shell} ;; esac
        '';
      };

      # --- [ZELLIJ_PLUGIN_GRANTS]

      grants = pkgs.writeShellApplication {
        name = "zellij-plugin-grants";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.diffutils
          ((pythonFor pkgs).withPackages (ps: [ ps.kdl-py ]))
        ];
        text = ''
          enable -f mktemp mktemp 2>/dev/null || :
          enable -f rm rm 2>/dev/null || :
          file=${lib.escapeShellArg "${cacheDir}/permissions.kdl"}
          [[ -d ''${file%/*} ]] || mkdir -p "''${file%/*}"
          tmp=''${ mktemp "$file.XXXXXX"; }
          trap 'rm -f "$tmp"' EXIT
          python3 - "$file" ${lib.escapeShellArg legacyPluginPrefix} ${
            builtins.toJSON zellijPkg.pluginPermissions |> lib.escapeShellArg
          } >"$tmp" <<'PY'
          import json
          import re
          import sys
          from pathlib import Path

          import kdl

          path = Path(sys.argv[1])
          legacy_prefix = sys.argv[2]
          required_map = json.loads(sys.argv[3])
          store_re = re.compile(r"^/nix/store/[0-9a-z]{32}-zellij-config/plugins/[^/]+\.wasm$")
          try:
              original = path.read_text()
          except FileNotFoundError:
              original = ""
          document = kdl.parse(original)
          kept = [
              node
              for node in document.nodes
              if node.name in required_map
              or (not store_re.match(node.name) and not (node.name.startswith(legacy_prefix) and node.name.endswith(".wasm")))
          ]
          changed = len(kept) != len(document.nodes)
          document.nodes = kept
          existing = {node.name: node for node in document.nodes}
          for name, required in required_map.items():
              node = existing.get(name)
              if node is None:
                  node = kdl.Node(name)
                  document.nodes.append(node)
                  changed = True
              granted = {permission.name for permission in node.nodes}
              missing = [kdl.Node(permission) for permission in required if permission not in granted]
              node.nodes.extend(missing)
              changed |= bool(missing)
          print(document if changed else original, end="")
          PY
          if ! cmp -s "$file" "$tmp"; then
            mv "$tmp" "$file"
          fi
        '';
      };
    in
    {
      imports = [ siteOptions ];

      # --- [OPTIONS]

      options.local.zellij = lib.mkOption { type = lib.types.lazyAttrsOf lib.types.raw; };

      # --- [DEFINITIONS]

      config.local.zellij = {
        inherit (flakeZellij)
          asks
          done
          modes
          tone
          ;
        package = zellijPkg;
      };
      config.local.activationStamps.zellijPluginGrants.paths = [
        (lib.escapeShellArg "${cacheDir}/permissions.kdl")
      ];
      # Each server names its session dir by a startup UUID and holds it open while it runs
      config.local.redeploy.cleaners.zellij-sessions = {
        tier = "deep";
        command = ''
          shopt -s nullglob
          zellij_cache=${lib.escapeShellArg cacheDir}
          [[ -d $zellij_cache ]] || exit 0
          declare -A zellij_live=()
          while IFS= read -r zellij_open; do
            [[ $zellij_open == "n$zellij_cache/"* ]] || continue
            zellij_open=''${zellij_open#"n$zellij_cache/"}
            zellij_live[''${zellij_open%%/*}]=1
          done < <(${lib.getExe pkgs.lsof} -w -Fn -c zellij 2>/dev/null || :)
          rc=0
          for dir in "$zellij_cache"/*; do
            [[ ''${dir##*/} =~ ^[0-9a-f]{8}-([0-9a-f]{4}-){3}[0-9a-f]{12}$ && ! -v zellij_live[''${dir##*/}] && -d $dir && ! -L $dir ]] || continue
            [[ -z ''${ fd --hidden --no-ignore --changed-within 14d --max-results 1 . "$dir"; } ]] || continue
            rm -rf -- "$dir" || rc=$?
          done
          exit "$rc"
        '';
      };

      # --- [PACKAGES]

      config.home.packages = [ zellijPkg ];

      # --- [ACTIVATION]

      config.home.activation.zellijPluginGrants = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run ${lib.getExe grants}
      '';
    };
}
