{
  flake.modules.homeManager.core =
    {
      config,
      lib,
      osConfig,
      pkgs,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      inherit (osConfig.local) env;
      inherit (config.local) secrets theme;
      inherit (theme) roles palette;
      fg = c: "fg=${c.hex}";

      dotDir = lib.removePrefix "${config.home.homeDirectory}/" config.programs.zsh.dotDir;
      zshBin = lib.getExe config.programs.zsh.package;
      zshCompiled =
        src:
        pkgs.runCommandLocal "${src.name or (baseNameOf (toString src))}-zwc" { } ''
          cp -RL ${src} $out
          chmod -R u+w $out
          ${zshBin} -f -c 'for f in $1/**/*.zsh(N.); zcompile -- $f' _ $out
        '';
      zshInit =
        name: envVars: cmd:
        pkgs.runCommandLocal "${name}-zwc" envVars ''
          mkdir $out
          ${cmd}
          ${zshBin} -f -c 'zcompile -- $1' _ $out/init.zsh
        '';
      zshOrder = {
        fpathPreinit = 400;
        zstyle = 550;
        fzfTab = 580;
        autosuggestions = 700;
        zoxide = 851;
        fzf = 910;
        atuin = 1005;
        fzfBindings = 1008;
        carapace = 1020;
        nixDevshell = 1025;
        mise = 1030;
        nixYourShell = 1040;
        starship = 1050;
        transientPrompt = 1500;
        terminalMarks = 1900;
        sessionCacheRefresh = 1950;
      };

      # --- [COMPLETIONS]
      completionPackages = [ pkgs.zsh-completions ];
      siteFunctions = map (p: "${p}/share/zsh/site-functions") completionPackages;
      fingerprint =
        completionPackages ++ config.home.packages ++ osConfig.environment.systemPackages
        |> map toString
        |> builtins.toJSON
        |> builtins.hashString "sha256"
        |> builtins.substring 0 12;
      cacheDir = "${config.xdg.cacheHome}/zsh";

      styles = {
        ":completion:*" = {
          matcher-list = "'m:{[:lower:][:upper:]}={[:upper:][:lower:]}'";
          use-cache = "true";
          cache-path = lib.escapeShellArg "${cacheDir}/zcompcache";
          menu = "no";
          group-name = "''";
          accept-exact-dirs = "true";
          special-dirs = "true";
          squeeze-slashes = "true";
          list-colors = ''"''${(@s.:.)LS_COLORS}"'';
        };
        ":completion:*:descriptions".format = "'[%d]'";
        ":fzf-tab:*" = {
          use-fzf-default-opts = "yes";
          fzf-pad = "4";
          switch-group = "'<' '>'";
        };
        ":fzf-tab:complete:(cd|cdi|__zoxide_z|__zoxide_zi):*".fzf-preview =
          "'eza -1 --color=always --icons=always $realpath'";
        ":fzf-tab:complete:(ls|eza|bat|cat|vim|code):*".fzf-preview =
          "'[[ -d $realpath ]] && eza -la --color=always --icons=always $realpath || bat --color=always --style=numbers --line-range=:200 $realpath 2>/dev/null'";
        ":fzf-tab:complete:kill:*".fzf-preview = "'ps -p $word -o pid,ppid,stat,command 2>/dev/null'";
        ":fzf-tab:complete:(-parameter-|-brace-parameter-|export|unset|expand):*".fzf-preview =
          "'print -r -- \${(P)word}'";
      };
      zstyleLines =
        styles
        |> lib.mapAttrsToList (
          context: entries: lib.mapAttrsToList (key: value: "zstyle '${context}' ${key} ${value}") entries
        )
        |> lib.flatten
        |> lib.concatStringsSep "\n";

      # --- [ZOXIDE]
      zoxideBin = lib.getExe config.programs.zoxide.package;
      zoxideVars = {
        _ZO_DATA_DIR = "${config.xdg.dataHome}/zoxide";
        _ZO_RESOLVE_SYMLINKS = "1";
        _ZO_EXCLUDE_DIRS = lib.concatStringsSep ":" (
          [
            config.home.homeDirectory
            "/tmp"
            "/tmp/*"
            "/var/tmp/*"
            "/usr/bin/*"
            "/usr/sbin/*"
            "/sbin/*"
            "/bin/*"
          ]
          ++ lib.optionals isDarwin [
            "/private/tmp"
            "/private/tmp/*"
            "/private/var/tmp/*"
            "/private/var/folders/*"
          ]
          ++ lib.optionals (!isDarwin) [
            "/run/*"
            "/proc/*"
            "/sys/*"
          ]
        );
      };
      zoxideInit = zshInit "zoxide-init" zoxideVars ''
        ${zoxideBin} init zsh ${lib.escapeShellArgs config.programs.zoxide.options} > $out/init.zsh
      '';

      # --- [FORGIT_AND_SYNTAX]
      forgit = {
        gaf = "add";
        gdf = "diff";
        glo = "log";
        grl = "reflog";
        gso = "show";
        grh = "reset_head";
        grsf = "restore";
        gcf = "checkout_file";
        gcff = "checkout_file_from_commit";
        gcb = "checkout_branch";
        gsw = "switch_branch";
        gcof = "checkout_commit";
        gct = "checkout_tag";
        gbdf = "branch_delete";
        grc = "revert_commit";
        gclean = "clean";
        gss = "stash_show";
        gsp = "stash_push";
        gcpf = "cherry_pick_from_branch";
        grbf = "rebase";
        gfu = "fixup";
        gsq = "squash";
        grw = "reword";
        gbl = "blame";
        gi = "ignore";
        gat = "attributes";
        gwd = "worktree_delete";
      };
      forgitFzfOpts =
        lib.mapAttrs'
          (name: label: lib.nameValuePair "FORGIT_${name}_FZF_OPTS" "--border-label='[${label}]'")
          {
            ADD = "GIT ADD";
            DIFF = "GIT DIFF";
            LOG = "GIT LOG";
            RESET_HEAD = "GIT RESET";
            CHECKOUT_FILE = "GIT CHECKOUT";
            STASH = "GIT STASH";
            CHERRY_PICK = "GIT CHERRY-PICK";
            REBASE = "GIT REBASE";
            FIXUP = "GIT FIXUP";
          };
      syntaxStyles =
        [
          (lib.genAttrs [
            "alias"
            "arg0"
            "builtin"
            "command"
            "function"
            "global-alias"
            "hashed-command"
            "suffix-alias"
          ] (_: fg roles.state.success))
          (lib.genAttrs [
            "back-quoted-argument-delimiter"
            "command-substitution-delimiter"
            "commandseparator"
            "double-hyphen-option"
            "process-substitution-delimiter"
            "redirection"
            "single-hyphen-option"
          ] (_: fg roles.text.subtle))
          (lib.genAttrs [
            "assign"
            "back-dollar-quoted-argument"
            "back-double-quoted-argument"
            "dollar-double-quoted-argument"
          ] (_: fg roles.state.info))
          (lib.genAttrs [
            "dollar-quoted-argument"
            "double-quoted-argument"
            "single-quoted-argument"
          ] (_: fg palette.yellow))
          (lib.genAttrs [
            "globbing"
            "history-expansion"
          ] (_: fg roles.accent.structural))
          {
            unknown-token = "${fg roles.state.danger},bold";
            reserved-word = fg roles.accent.tertiary;
            precommand = "${fg roles.state.success},underline";
            autodirectory = "${fg roles.accent.primary},underline";
            path = "${fg roles.text.primary},underline";
            comment = fg roles.text.muted;
          }
        ]
        |> lib.mergeAttrsList;

      # --- [SESSION_ENV]
      sessionRows = removeAttrs (config.home.sessionVariables // env.sharedEnv) (
        builtins.attrNames env.runtimeEnv
      );
      envStamp =
        sessionRows
        |> builtins.toJSON
        |> builtins.hashString "sha256"
        |> builtins.substring 0 16;
      sessionExports =
        sessionRows
        |> lib.mapAttrsToList (k: v: "${k}=${lib.escapeShellArg (toString v)}")
        |> lib.concatStringsSep " ";
    in
    {
      # --- [WORDCODE]
      _module.args = {
        inherit zshCompiled zshInit zshOrder;
      };

      home = {
        shell.enableShellIntegration = false;
        packages = [ pkgs.zsh-forgit ];

        file = {
          ".zshenv".enable = false;
        }
        // lib.genAttrs' [ ".zshenv" ".zshrc" ".zprofile" ] (
          name:
          lib.nameValuePair "${dotDir}/${name}.zwc" {
            source = pkgs.runCommandLocal "zsh${name}.zwc" { } ''
              cp ${config.home.file."${dotDir}/${name}".source} ${name}
              ${zshBin} -f -c 'zcompile -- $1' _ ${name}
              mv ${name}.zwc $out
            '';
          }
        );

        sessionVariables = {
          TERMINFO_DIRS = "${config.home.profileDirectory}/share/terminfo:/run/current-system/sw/share/terminfo:/usr/share/terminfo";
          FORGIT_FZF_DEFAULT_OPTS = ''
            --height=80%
            --preview-window=right:60%:border-bold
          '';
        }
        // forgitFzfOpts
        // zoxideVars;
      };

      programs = {
        zoxide = {
          enable = true;
          options = [ "--cmd=cd" ];
        };

        zsh = {
          enable = true;

          # --- [DIRECTORY_NAVIGATION]
          autocd = true;
          setOptions = [
            "AUTO_PUSHD"
            "PUSHD_IGNORE_DUPS"
            "CDABLE_VARS"
            "COMPLETE_IN_WORD"
          ];

          # --- [ZLE_VARIABLES]
          localVariables = {
            KEYTIMEOUT = 10;
            ZSH_AUTOSUGGEST_BUFFER_MAX_SIZE = 20;
            ZSH_AUTOSUGGEST_MANUAL_REBIND = 1;
          };

          # --- [FUNCTIONS_AND_ALIASES]
          siteFunctions = {
            agy = ''
              (( $# )) || set -- --remote-control
              command agy "$@"
            '';
            nw = ''
              nix-locate --at-root -w "/bin/''${1:?usage: nw <command>}" "''${@:2}"
            '';
            gwt = ''
              (( $# )) && { git forgit worktree "$@"; return }
              local tree
              tree=$(git forgit worktree) || return
              [[ -d $tree ]] || return 0
              builtin cd -- "$tree"
            '';
            gwa = ''
              local tree
              tree=$(git forgit worktree_add "$@") || return
              [[ -d $tree ]] || return 0
              builtin cd -- "$tree"
            '';
          };

          shellAliases =
            [
              {
                ls = "eza -la --header --no-user --time-style=relative";
                mkdir = "mkdir -pv";
                cl = "clear";
                ff = "fastfetch";
                top = "btm";
                load =
                  if isDarwin then
                    "/usr/bin/top -l 2 -n 12 -o cpu -stats pid,command,cpu,mem,state | tail -n 24"
                  else
                    "ps -eo pid,comm,pcpu,pmem,stat --sort=-pcpu | head -n 13";
                memhog = ''ps -axo rss=,comm= | gawk '{k=$1; sub(/^ *[0-9]+ +/,""); sub(/.*\//,""); m[$0]+=k} END {PROCINFO["sorted_in"]="@val_num_desc"; for (c in m) { printf "%7d MB  %s\n", m[c]/1024, c; if (++i == 20) break }}' '';
                dfi = "dua i";
                envs = "env | sort";
                g = "git";
                gcm = "git commit -m";
                awake = if isDarwin then "caffeinate -dims" else "systemd-inhibit --what=idle:sleep sleep infinity";
                ns = "nh search";
                nso = "nh search options";
                nsd = "nh search options --scope=nix-darwin";
                nsh = "nh search options --scope=home-manager";
                nsn = "nh search options --scope=nixos";
                nsi = "nh search issues";
                nspr = "nh search prs";
                nrepl = if isDarwin then "nh darwin repl" else "nh os repl";
                ndiff = "dix last";
                nparse = "nix-instantiate --parse";
              }
              (lib.mapAttrs (_: cmd: "git forgit ${cmd}") forgit)
            ]
            |> lib.mergeAttrsList;

          # --- [SYNTAX_HIGHLIGHTING]
          syntaxHighlighting = {
            enable = true;
            package = zshCompiled pkgs.zsh-syntax-highlighting;
            styles = syntaxStyles;
          };

          # --- [HISTORY]
          history = {
            path = "${config.xdg.stateHome}/zsh/history";
            size = 50000;
            expireDuplicatesFirst = true;
          };

          # --- [COMPLETION_INIT]
          completionInit = ''
            autoload -Uz compinit
            compinit -C -d "$ZSH_COMPDUMP"
            if [[ ! -f $ZSH_COMPDUMP.zwc || $ZSH_COMPDUMP -nt $ZSH_COMPDUMP.zwc ]]; then
              {
                setopt extended_glob
                zcompile -- "$ZSH_COMPDUMP"
                old=(${lib.escapeShellArg cacheDir}/zcompdump-*~"$ZSH_COMPDUMP"*(N))
                (( $#old )) && rm -f -- $old
              } &!
            fi
          '';

          # --- [ENV_EXTRA]
          envExtra = lib.mkMerge [
            (lib.mkOrder 500 ''
              setopt no_equals
              setopt no_nomatch
              disable log
              ulimit -Sn 65536 2>/dev/null || ulimit -Sn 10240 2>/dev/null || true

              typeset -U PATH path
              [[ -z ''${TERMINFO_DIRS-} ]] || export TERMINFO_DIRS=''${(j.:.)''${(us.:.)TERMINFO_DIRS}}
              ${lib.optionalString (env.pathEntries != [ ]) ''
                if [[ ''${IN_NIX_SHELL-} != pure ]]; then
                  () {
                    local -a _desired=(${lib.escapeShellArgs env.pathEntries})
                    local -a _managed=(''${(s.:.)SESSION_PATH_MANAGED} $_desired)
                    local -a _lead=() _tail=()
                    local _p _seen=0
                    for _p in $path; do
                      if (( ''${_managed[(Ie)$_p]} )); then
                        _seen=1
                      elif (( ! _seen )); then
                        _lead+=("$_p")
                      else
                        _tail+=("$_p")
                      fi
                    done
                    path=($_lead $_desired $_tail)
                  }
                  export SESSION_PATH_MANAGED=${lib.escapeShellArg (lib.concatStringsSep ":" env.pathEntries)}
                fi
              ''}
            '')
            ''
              ${lib.optionalString (env.runtimeEnv != { }) (config.lib.shell.exportAll env.runtimeEnv)}
              if [[ ''${SESSION_ENV_STAMP-} != ${envStamp} ]]; then
                if [[ -n ''${SESSION_ENV_NAMES-} ]]; then
                  () {
                    local -a _keep=(${lib.escapeShellArgs (builtins.attrNames sessionRows)}) _stale
                    _stale=(''${''${=SESSION_ENV_NAMES}:|_keep})
                    if (( $#_stale )); then
                      unset -- $_stale
                    fi
                  }
                fi
                export ${sessionExports} SESSION_ENV_STAMP=${envStamp} SESSION_ENV_NAMES=${lib.escapeShellArg (toString (builtins.attrNames sessionRows))}
              fi
              [[ ! -f ${lib.escapeShellArg secrets.sessionCache} ]] || source ${lib.escapeShellArg secrets.sessionCache}
            ''
          ];

          # --- [INIT_CONTENT]
          initContent = lib.mkMerge [
            (lib.mkOrder zshOrder.fpathPreinit ''
              # --- [FPATH_PREINIT]
              typeset -g ZSH_COMPDUMP="${cacheDir}/zcompdump-''${ZSH_VERSION}-${fingerprint}"
              fpath=(${lib.escapeShellArgs siteFunctions} $fpath)
            '')

            (lib.mkOrder zshOrder.zstyle ''
              # --- [ZSTYLE_ROWS]
              ${zstyleLines}
            '')

            (lib.mkOrder zshOrder.fzfTab ''
              # --- [FZF_TAB_SOURCE]
              source ${zshCompiled pkgs.zsh-fzf-tab}/share/fzf-tab/fzf-tab.plugin.zsh
            '')

            (lib.mkOrder zshOrder.autosuggestions ''
              source ${zshCompiled pkgs.zsh-autosuggestions}/share/zsh-autosuggestions/zsh-autosuggestions.zsh
              ZSH_AUTOSUGGEST_HIGHLIGHT_STYLE="${fg roles.text.muted}"
              unset ZSH_AUTOSUGGEST_USE_ASYNC
            '')

            (lib.mkOrder zshOrder.zoxide ''
              source ${zoxideInit}/init.zsh
            '')

            (lib.mkOrder zshOrder.transientPrompt ''
              # --- [TRANSIENT_PROMPT]
              if [[ $PROMPT == *starship* ]]; then
                autoload -Uz add-zsh-hook add-zle-hook-widget
                typeset -gi _transient_prompt_status=0
                TRAPINT() { _transient-prompt-apply; return $(( 128 + $1 )) }
                _transient-prompt-save() {
                  _transient_prompt_status=''${STARSHIP_CMD_STATUS:-0}
                }
                _transient-prompt-apply() {
                  if zle; then
                    local pointer=❯ pointer_color
                    if [[ $KEYMAP == vicmd ]]; then
                      pointer=❮
                      pointer_color="${roles.state.success.hex}"
                    elif (( _transient_prompt_status == 0 )); then
                      pointer_color="${roles.state.success.hex}"
                    else
                      pointer_color="${roles.state.danger.hex}"
                    fi
                    local PROMPT="%F{${roles.text.muted.hex}}%D{%H:%M}%f %B%F{''${pointer_color}}''${pointer}%f%b "
                    zle .reset-prompt
                  fi
                }
                add-zsh-hook precmd _transient-prompt-save
                add-zle-hook-widget zle-line-finish _transient-prompt-apply
              fi
            '')

            (lib.mkOrder zshOrder.terminalMarks ''
              # --- [TERMINAL_MARKS]
              autoload -Uz add-zsh-hook
              typeset -U precmd_functions preexec_functions
              typeset -gi _terminal_command=0
              _terminal-encode() {
                local LC_ALL=C
                [[ $1 != *[^[:alnum:]/._~-]* ]] && { REPLY=$1; return }
                emulate -L zsh
                setopt extended_glob
                local MATCH MBEGIN MEND
                REPLY=''${1//(#m)[^[:alnum:]\/._~-]/%''${(l:2::0:)$(( [##16] #MATCH ))}}
              }
              _terminal-marks-precmd() {
                local code=$?
                (( _terminal_command )) && print -n "\e]133;D;$code\a"
                _terminal_command=0
                _terminal-encode $PWD
                print -n "\e]7;file://$HOST$REPLY\a"
              }
              _terminal-marks-preexec() {
                _terminal_command=1
                _terminal-encode ''${1:0:512}
                print -n "\e]133;C;cmdline_url=$REPLY\a"
              }
              add-zsh-hook precmd _terminal-marks-precmd
              add-zsh-hook preexec _terminal-marks-preexec
              PROMPT=$'%{\e]133;A;k=i\a%}'$PROMPT$'%{\e]133;B\a%}'
              RPROMPT=
            '')

            (lib.mkOrder zshOrder.sessionCacheRefresh ''
              # --- [SESSION_CACHE_REFRESH]
              zmodload -F zsh/stat b:zstat
              typeset -g _session_cache_stamp=
              () {
                local -a st
                if zstat -A st -- ${lib.escapeShellArg secrets.sessionCache} 2>/dev/null; then
                  _session_cache_stamp="''${st[10]}:''${st[2]}"
                fi
              }
              _session-cache-refresh() {
                local -a st
                if zstat -A st -- ${lib.escapeShellArg secrets.sessionCache} 2>/dev/null && [[ "''${st[10]}:''${st[2]}" != $_session_cache_stamp ]]; then
                  _session_cache_stamp="''${st[10]}:''${st[2]}"
                  source ${lib.escapeShellArg secrets.sessionCache}
                fi
              }
              add-zsh-hook precmd _session-cache-refresh
            '')
          ];
        };
      };
    };
}
