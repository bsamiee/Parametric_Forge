{ config, ... }:
let
  inherit (config.local) services;
in
{
  flake.modules.homeManager.core =
    {
      config,
      lib,
      pkgFor,
      pkgs,
      zshCompiled,
      zshInit,
      zshOrder,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      inherit (config.local) host theme;
      inherit (theme)
        roles
        palette
        icons
        projections
        ;
      yaml = pkgs.formats.yaml { };
      json = pkgs.formats.json { };

      # --- [CARAPACE]
      carapace = lib.getExe config.programs.carapace.finalPackage;
      bridgeSpecs =
        (lib.genAttrs [
          "tscli"
          "hostinger"
          "yq"
          "doppler"
          "regctl"
          "pdfcpu"
          "ipsw"
        ] (_: "Cobra"))
        // {
          cf = "Yargs";
        }
        |> lib.mapAttrs (
          name: bridge:
          yaml.generate "carapace-${name}.yaml" {
            inherit name;
            parsing = "disabled";
            completion.positionalany = [ "$carapace.bridge.${bridge}([${name}])" ];
          }
        );
      customSpecs = lib.mapAttrs (name: spec: yaml.generate "carapace-${name}.yaml" spec) {
        redeploy = {
          name = "redeploy";
          description = "Build, activate, clean, and inspect host configuration";
          flags = {
            "-h, --help" = "Show usage";
          };
          commands = [
            {
              name = "build";
              description = "Build host configuration";
            }
            {
              name = "switch";
              description = "Build and activate host configuration";
              flags = {
                "--upgrade" = "Also upgrade Homebrew apps";
                "-n, --dry" = "Dry run";
              };
            }
            {
              name = "repl";
              description = "Inspect configuration in nix repl";
            }
            {
              name = "clean";
              description = "Run nix-maintenance, workstation-maintenance, and cache cleanup";
              flags."--dry" = "Preview cleanup without deleting";
            }
            {
              name = "rollback";
              description = "Roll back to previous or specified generation";
            }
            {
              name = "generations";
              description = "List system generations";
            }
            {
              name = "diff";
              description = "Inspect closure diff via dix";
              commands = [
                {
                  name = "last";
                  description = "Diff latest generations";
                }
                {
                  name = "diff";
                  description = "Diff two store paths";
                }
              ];
            }
            {
              name = "stats";
              description = "Show Nix store and rom build statistics";
            }
          ]
          ++ lib.optionals isDarwin [
            {
              name = "upgrade";
              description = "Upgrade Homebrew packages and relaunch updated apps";
            }
          ]
          ++ lib.optionals (!isDarwin) [
            {
              name = "boot";
              description = "Build and register next boot configuration";
            }
            {
              name = "test";
              description = "Build and activate configuration without boot entry";
            }
            {
              name = "dry-activate";
              description = "Dry-run configuration activation";
            }
          ];
        };
        secrets-refresh = {
          name = "secrets-refresh";
          description = "Refresh 1Password session cache, netrc, and secret files";
          flags = {
            "--reauth" = "Re-authenticate 1Password service account token";
            "-h, --help" = "Show usage";
          };
        };
        workstation-maintenance = {
          name = "workstation-maintenance";
          description = "Run daily and weekly workstation cache and session hygiene";
          flags = {
            "--weekly" = "Force weekly maintenance sweeps";
            "--all" = "Run daily and weekly maintenance sweeps";
          };
        };
      };
      allSpecs = bridgeSpecs // customSpecs;
      specsDir = pkgs.linkFarm "carapace-specs" (
        lib.mapAttrs' (name: path: lib.nameValuePair "carapace/specs/${name}.yaml" path) allSpecs
      );
      carapaceInit =
        zshInit "carapace-init"
          {
            CARAPACE_ENV = "0";
            XDG_CONFIG_HOME = "${specsDir}";
          }
          ''
            ${carapace} _carapace zsh | awk '
              /^export PATH=/ { next }
              /^compdef _carapace_completer / {
                found = 1
                printf "_comps+=("
                for (i = 3; i <= NF; i++) printf "%s%s _carapace_completer", (i > 3 ? " " : ""), $i
                printf ")\n"
                next
              }
              { print }
              END { if (!found) exit 1 }
            ' > $out/init.zsh
            substituteInPlace $out/init.zsh --replace-fail \
              'local command="$(basename $words[1])"' \
              'local command="''${words[1]:t}"'
          '';
      carapaceStyles = {
        carapace = {
          Value = roles.text.primary.hex;
          Description = roles.text.muted.hex;
          Error = "bold ${roles.state.danger.hex}";
          Usage = roles.text.subtle.hex;
          FlagArg = roles.accent.primary.hex;
          FlagMultiArg = roles.accent.secondary.hex;
          FlagNoArg = roles.accent.structural.hex;
          FlagOptArg = roles.state.warning.hex;
          KeywordAmbiguous = roles.state.warning.hex;
          KeywordNegative = roles.state.danger.hex;
          KeywordPositive = roles.state.success.hex;
          KeywordUnknown = roles.text.muted.hex;
          LogLevelCritical = "bold ${roles.state.danger.hex}";
          LogLevelDebug = roles.text.muted.hex;
          LogLevelError = roles.state.danger.hex;
          LogLevelFatal = "bold ${roles.accent.secondary.hex}";
          LogLevelInfo = roles.state.info.hex;
          LogLevelTrace = roles.text.subtle.hex;
          LogLevelWarning = roles.state.warning.hex;
          Highlight1 = roles.accent.primary.hex;
          Highlight2 = roles.state.warning.hex;
          Highlight3 = roles.accent.secondary.hex;
          Highlight4 = roles.accent.structural.hex;
          Highlight5 = roles.state.success.hex;
        };
      };

      # --- [ATUIN]
      atuin = lib.getExe config.programs.atuin.package;
      atuinPtyProxyInit = zshInit "atuin-pty-proxy-init" { } ''
        ${atuin} pty-proxy init zsh > $out/init.zsh
        substituteInPlace $out/init.zsh --replace-fail \
          '  elif __atuin_pty_proxy_answer=$(atuin __internal pty-proxy-active 2>/dev/null) &&' \
          '  elif [[ -z ''${ATUIN_PTY_PROXY_ACTIVE-} ]]; then
            __atuin_pty_proxy_owns_tty=0
          elif __atuin_pty_proxy_answer=$(atuin __internal pty-proxy-active 2>/dev/null) &&'
      '';
      atuinShellInit = zshInit "atuin-init" { } ''
        mkdir config
        ln -s ${config.xdg.configFile."atuin/config.toml".source} config/config.toml
        HOME=$PWD ATUIN_CONFIG_DIR=$PWD/config ${atuin} init zsh ${lib.escapeShellArgs config.programs.atuin.flags} > $out/init.zsh
        substituteInPlace $out/init.zsh \
          --replace-fail \
            'if [ -n "''${ZSH_AUTOSUGGEST_STRATEGY:-}" ]; then
            ZSH_AUTOSUGGEST_STRATEGY=("atuin" "''${ZSH_AUTOSUGGEST_STRATEGY[@]}")
        else
            ZSH_AUTOSUGGEST_STRATEGY=("atuin")
        fi' \
            "" \
          --replace-fail \
            '    export ATUIN_SESSION=$(atuin uuid)' \
            '    zmodload -F zsh/datetime p:EPOCHREALTIME
            _atuin_t=''${EPOCHREALTIME}
            _atuin_ms=$(( ''${_atuin_t%.*} * 1000 + 10#''${''${(r:3::0:)''${_atuin_t#*.}}:0:3} ))
            printf -v ATUIN_SESSION "%012x7%03x%04x%03x%03x%03x%03x" $_atuin_ms $(( RANDOM & 0xfff )) $(( 0x8000 | (RANDOM & 0x3fff) )) $(( RANDOM & 0xfff )) $(( RANDOM & 0xfff )) $(( RANDOM & 0xfff )) $(( RANDOM & 0xfff ))
            export ATUIN_SESSION
            unset _atuin_t _atuin_ms' \
          --replace-fail \
            'if [[ -z ''${__atuin_pty_proxy_owns_tty-} ]] && [[ -n ''${ATUIN_PTY_PROXY_ACTIVE-} ]]; then' \
            'if [[ -t 0 && -t 1 ]] && [[ -z ''${__atuin_pty_proxy_owns_tty-} ]] && [[ -n ''${ATUIN_PTY_PROXY_ACTIVE-} ]]; then'
      '';

      # --- [FZF]
      fd = "fd --hidden --follow";
      fdFiles = "${fd} --type f";
      fdDirs = "${fd} --type d";
      fzfShare = zshCompiled "${config.programs.fzf.package}/share/fzf";

      # --- [STARSHIP]
      glyph = lib.mapAttrs (_: c: builtins.fromJSON ''"\u${c}"'') {
        ellipsis = "EA7C";
        github = "EA84";
        dotnet = "E77F";
        rust = "E7A8";
      };
      m = lib.mapAttrs (
        _: r:
        r.ascii
        |> lib.removeSuffix "]"
        |> lib.removePrefix "["
        |> lib.escape [ "$" ]
      ) roles.git;
      devRel = lib.removePrefix "${config.home.homeDirectory}/" host.devRoot;
      starship = lib.getExe config.programs.starship.package;
      starshipInit =
        zshInit "starship-init"
          {
            STARSHIP_CONFIG = config.home.file.${config.programs.starship.configPath}.source;
            STARSHIP_SHELL = "zsh";
          }
          ''
            export STARSHIP_CACHE=$TMPDIR
            ${starship} init zsh > $out/init.zsh
            substituteInPlace $out/init.zsh --replace-fail \
              'PROMPT2="$(${starship} prompt --continuation)"' \
              "PROMPT2=$(printf %q "$(${starship} prompt --continuation)")"
          '';
    in
    {
      # --- [SESSION_VARIABLES]
      home.sessionVariables = {
        ATUIN_LOG = "error";
        CARAPACE_MATCH = "1";
        CARAPACE_ENV = "0";
        CARAPACE_LENIENT = "1";
        STARSHIP_LOG = "error";
      };

      # --- [CARAPACE_FILES]
      xdg.configFile = {
        "carapace/styles.json".source = json.generate "carapace-styles.json" carapaceStyles;
      }
      // lib.mapAttrs' (
        name: source: lib.nameValuePair "carapace/specs/${name}.yaml" { inherit source; }
      ) allSpecs;

      # --- [ATUIN_DAEMON_DARWIN]
      launchd.agents.atuin-daemon = lib.mkIf isDarwin {
        waitForNixStore = false;
        launcher.name = "atuin";
        config = {
          Label = "dev.bsamiee.atuin-daemon";
          ProgramArguments = lib.mkForce [
            atuin
            "daemon"
            "start"
            "--force"
          ];
          RunAtLoad = true;
          ProcessType = lib.mkForce "Interactive";
        };
      };

      # --- [ZSH_INIT]
      programs = {
        zsh = {
          envExtra = lib.mkOrder 600 ''
            [[ ! -o interactive ]] || source ${atuinPtyProxyInit}/init.zsh
          '';

          initContent = lib.mkMerge [
            (lib.mkOrder zshOrder.fzf ''
              if [[ -o zle && -t 0 ]]; then
                source ${fzfShare}/key-bindings.zsh
                source ${fzfShare}/completion.zsh
              fi

              _fzf_compgen_path() {
                ${fd} . "$1"
              }

              _fzf_compgen_dir() {
                ${fdDirs} . "$1"
              }
            '')

            (lib.mkOrder zshOrder.atuin ''
              if [[ $options[zle] = on ]]; then
                source ${atuinShellInit}/init.zsh
              fi
            '')

            (lib.mkOrder zshOrder.fzfBindings ''
              (( $+widgets[fzf-file-widget] )) && bindkey -M emacs '^[f' fzf-file-widget
            '')

            (lib.mkOrder zshOrder.carapace ''
              source ${carapaceInit}/init.zsh
            '')

            (lib.mkOrder zshOrder.starship ''
              if [[ "$TERM" != "dumb" && "$TERM" != "linux" ]]; then
                source ${starshipInit}/init.zsh
              fi
            '')
          ];
        };

        carapace.enable = true;

        atuin = {
          enable = true;
          package = pkgFor "atuin";
          daemon = {
            enable = true;
            logLevel = "error";
          };

          settings = {
            sync_address = services.atuin.url;
            output = {
              enabled = true;
              max_disk_usage = "10GiB";
              command_filter = [
                "^\\s*(cd\\s+\\S+\\s*(&&|;)\\s*)?(cat|bat|head|tail|nl|less|sed\\s+-[a-zA-Z]*n[a-zA-Z]*)\\s[^;&|\\n]*$"
              ];
            };
            threads = {
              enabled = true;
              capture_tool_output = false;
              filter_mode = "workspace";
              resume.codex = "codex resume --no-daemon {id}";
            };
            update_check = false;
            search_mode = "daemon-fuzzy";
            search_mode_shell_up_key_binding = "prefix";
            filter_mode = "workspace";
            filter_mode_shell_up_key_binding = "global";
            search.filters = [
              "workspace"
              "directory"
              "session"
              "global"
            ];
            command_chaining = true;
            ctrl_n_shortcuts = true;
            style = "full";
            inline_height = 50;
            inline_height_shell_up_key_binding = 15;
            invert = true;
            preview.strategy = "fixed";
            max_preview_height = 6;
            keymap_mode = "auto";
            word_jump_mode = "subl";
            word_chars = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-";
            scroll_context_lines = 2;
            ui.columns = [
              "exit"
              "duration"
              "time"
              {
                type = "directory";
                width = 24;
              }
              "command"
            ];
            history_filter = [ "^echo wait(ing)?$" ];
            cwd_filter = [
              ".*/\\.git/.*"
              ".*/node_modules/.*"
              ".*/target/debug/.*"
              ".*/target/release/.*"
            ];
            history_format = "{time} {directory} ❯ {command}";
            keymap.emacs.down = "select-next";
            stats = {
              common_prefix = [
                "sudo"
                "time"
                "nohup"
              ];
              common_subcommands = [
                "git"
                "cargo"
                "pnpm"
                "docker"
              ];
              ignored_commands = [
                "ls"
                "cd"
                "pwd"
                "exit"
                "clear"
                "history"
              ];
            };
            theme.name = theme.name;
          };

          themes.${theme.name} = {
            theme.name = theme.name;
            colors = lib.mapAttrs (_: c: c.hex) {
              Base = roles.text.primary;
              Muted = roles.text.muted;
              Title = roles.accent.tertiary;
              Annotation = roles.text.muted;
              Guidance = roles.accent.primary;
              Important = roles.accent.secondary;
              AlertInfo = roles.state.info;
              AlertWarn = roles.state.warning;
              AlertError = roles.state.danger;
            };
          };
        };

        fzf = {
          enable = true;
          colors = projections.fzfColors;
          defaultCommand = fdFiles;
          defaultOptions = [
            "--border=sharp"
            "--prompt='❯ '"
            "--marker='✓'"
            "--pointer='❯'"
            "--scrollbar=│"
            "--info=right"
            "--highlight-line"
            "--height=80%"
            "--layout=reverse"
            "--preview-window=border-bold"
            "--bind=ctrl-k:preview-page-up"
            "--bind=ctrl-j:preview-page-down"
          ];
          fileWidget = {
            command = fdFiles;
            options = [
              "--border-label='[FILES]'"
              "--preview='bat --color=always --style=numbers --line-range=:500 {}'"
            ];
          };
          changeDirWidget = {
            command = fdDirs;
            options = [
              "--border-label='[DIRECTORIES]'"
              "--preview='eza --tree --level=2 --all --git-ignore --group-directories-first --color=always --icons=always {}'"
            ];
          };
          historyWidget.command = "";
        };

        starship = {
          enable = true;
          validateFiles.config = true;

          settings = {
            palette = theme.name;
            continuation_prompt = "[❯](muted) ";
            format = lib.concatStrings [
              "$username"
              "$hostname"
              "$container"
              "$directory"
              "$vcs"
              "$fill"
              "$direnv"
              "$nix_shell"
              "$rust"
              "$python"
              "$nodejs"
              "$dotnet"
              "$jobs"
              "$cmd_duration"
              "$status"
              "$line_break"
              "$character"
            ];

            palettes.${theme.name} = lib.mapAttrs (_: c: c.hex) {
              primary = roles.text.primary;
              subtle = roles.text.subtle;
              muted = roles.text.muted;
              accent = roles.accent.primary;
              accent2 = roles.accent.secondary;
              structural = roles.accent.structural;
              success = roles.state.success;
              warning = roles.state.warning;
              attention = roles.state.attention;
              danger = roles.state.danger;
              info = roles.state.info;
              syntax = palette.yellow;
            };

            fill.symbol = " ";

            character = {
              success_symbol = "[❯](bold success)";
              error_symbol = "[❯](bold danger)";
              vimcmd_symbol = "[❮](bold success)";
              vimcmd_visual_symbol = "[❮](bold syntax)";
              vimcmd_replace_symbol = "[❮](bold accent2)";
              vimcmd_replace_one_symbol = "[❮](bold accent2)";
            };

            username = {
              style_user = "primary";
              style_root = "bold danger";
              format = "[$user]($style) ";
            };

            hostname = {
              ssh_symbol = "${icons.process.ssh} ";
              style = "bold warning";
              format = "[$ssh_symbol$hostname]($style) ";
            };

            container = {
              symbol = "${icons.process.container} ";
              style = "bold structural";
              format = "[$symbol$name]($style) ";
            };

            directory = {
              truncation_symbol = "${glyph.ellipsis}/";
              read_only = " 󰌾";
              read_only_style = "danger";
              style = "accent";
              before_repo_root_style = "muted";
              repo_root_style = "bold accent";
              substitutions."~/${devRel}" = "${glyph.github} ";
            };

            vcs = {
              order = [ "git" ];
              git_modules = "$git_branch$git_commit$git_state$git_status";
            };

            git_branch = {
              style = "bold accent2";
              truncation_length = 24;
              truncation_symbol = "..";
              only_attached = true;
              format = "[$branch]($style) ";
            };

            git_commit = {
              tag_disabled = false;
              tag_symbol = " #";
              style = "bold attention";
              format = "[@$hash$tag]($style) ";
            };

            git_state.style = "attention";

            git_status = {
              ignore_submodules = true;
              use_git_executable = true;
              format = "([\\[ ](muted)$all_status$ahead_behind[\\]](muted) )";
              conflicted = "[${m.conflict}$count ](bold accent2)";
              stashed = "[${m.stashed}$count ](muted)";
              deleted = "[${m.deleted}$count ](danger)";
              renamed = "[${m.renamed}$count ](structural)";
              modified = "[${m.modified}$count ](info)";
              typechanged = "[${m.typechange}$count ](info)";
              staged = "[${m.staged}$count ](success)";
              untracked = "[${m.untracked}$count ](success)";
              ahead = "[${m.ahead}$count ](accent)";
              behind = "[${m.behind}$count ](accent)";
              diverged = "[${m.ahead}$ahead_count ${m.behind}$behind_count ](accent)";
            };

            direnv = {
              disabled = false;
              style = "structural";
              format = "[$symbol$loaded/$allowed]($style) ";
            };

            nix_shell = {
              symbol = "${icons.process.nix} ";
              style = "structural";
              format = "[$symbol$state( $name)]($style) ";
            };

            rust = {
              symbol = "${glyph.rust} ";
              style = "attention";
              version_format = "v\${major}.\${minor}";
              format = "[$symbol]($style)[($version)](subtle) ";
            };

            python = {
              symbol = "${icons.process.python} ";
              style = "syntax";
              version_format = "v\${major}.\${minor}";
              format = "[$symbol]($style)[($version)](subtle)[( \\($virtualenv\\))](subtle) ";
              detect_extensions = [ "py" ];
              detect_files = [
                ".python-version"
                "Pipfile"
                "pyproject.toml"
                "requirements.txt"
              ];
              detect_folders = [
                "__pycache__"
                ".venv"
                "venv"
              ];
            };

            nodejs = {
              symbol = "${icons.process.node} ";
              style = "success";
              not_capable_style = "danger";
              version_format = "v\${major}";
              format = "[$symbol]($style)[($version)](subtle) ";
            };

            dotnet = {
              symbol = "${glyph.dotnet} ";
              style = "structural";
              version_format = "v\${major}";
              format = "[$symbol]($style)[($version)](subtle) ";
            };

            jobs = {
              symbol = "${icons.alphabet.running.glyph} ";
              style = "accent";
              number_threshold = 1;
            };

            cmd_duration = {
              style = "warning";
              format = "[󱎫 $duration]($style) ";
            };

            status = {
              disabled = false;
              symbol = "${icons.alphabet.failure.glyph} ";
              style = "bold danger";
              pipestatus = true;
              pipestatus_format = "[\\[$symbol$pipestatus\\]]($style) ";
              pipestatus_segment_format = "[$status]($style)";
              format = "[\\[$symbol$status( $common_meaning)( $signal_name)\\]]($style) ";
            };
          };
        };
      };
    };
}
