{
  config,
  lib,
  osConfig,
  pkgs,
  ...
}:
let
  inherit (osConfig.local) env;
  inherit (config.local) secrets theme;
  inherit (theme) roles palette;
  fg = c: "fg=${c.hex}";
  sgr = c: "\\e[38;2;${toString c.r};${toString c.g};${toString c.b}m";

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
    name: env: cmd:
    pkgs.runCommandLocal "${name}-zwc" env ''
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
    youShouldUse = 960;
    atuin = 1005;
    autosuggestSync = 1010;
    carapace = 1020;
    mise = 1030;
    nixYourShell = 1040;
    starship = 1050;
    transientPrompt = 1500;
    terminalMarks = 1900;
    sessionCacheRefresh = 1950;
  };

  sessionRows = removeAttrs (config.home.sessionVariables // env.sharedEnv) (
    builtins.attrNames env.runtimeEnv
  );
  envStamp =
    sessionRows
    |> builtins.toJSON
    |> builtins.hashString "sha256"
    |> builtins.substring 0 16;
  mise = lib.getExe config.programs.mise.package;
in
{
  # --- [WORDCODE]
  _module.args = {
    inherit zshCompiled zshInit zshOrder;
  };

  home = {
    shell.enableShellIntegration = false;
    packages = [ pkgs.zsh-forgit ];

    file = lib.genAttrs' [ ".zshenv" ".zshrc" ".zprofile" ] (
      name:
      lib.nameValuePair "${dotDir}/${name}.zwc" {
        source = pkgs.runCommandLocal "zsh${name}.zwc" { } ''
          cp ${config.home.file."${dotDir}/${name}".source} ${name}
          ${zshBin} -f -c 'zcompile -- $1' _ ${name}
          mv ${name}.zwc $out
        '';
      }
    );

    # --- [TERMINFO_FORGIT]
    sessionVariables = {
      TERMINFO_DIRS = "${config.home.profileDirectory}/share/terminfo:/run/current-system/sw/share/terminfo:/usr/share/terminfo";
      FORGIT_ADD_FZF_OPTS = "--border-label='[GIT ADD]'";
      FORGIT_DIFF_FZF_OPTS = "--border-label='[GIT DIFF]'";
      FORGIT_LOG_FZF_OPTS = "--border-label='[GIT LOG]'";
      FORGIT_RESET_HEAD_FZF_OPTS = "--border-label='[GIT RESET]'";
      FORGIT_CHECKOUT_FILE_FZF_OPTS = "--border-label='[GIT CHECKOUT]'";
      FORGIT_STASH_FZF_OPTS = "--border-label='[GIT STASH]'";
      FORGIT_CHERRY_PICK_FZF_OPTS = "--border-label='[GIT CHERRY-PICK]'";
      FORGIT_REBASE_FZF_OPTS = "--border-label='[GIT REBASE]'";
      FORGIT_FIXUP_FZF_OPTS = "--border-label='[GIT FIXUP]'";
      FORGIT_FZF_DEFAULT_OPTS = ''
        --height=80%
        --preview-window=right:60%:border-bold
      '';
    };
  };

  programs.zsh = {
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
      YSU_MESSAGE_FORMAT = "${sgr roles.state.warning}Found existing %alias_type for ${sgr roles.accent.primary}\"%command\"${sgr roles.state.warning}. You should use: ${sgr roles.accent.primary}\"%alias\"\\e[0m";
    };

    # --- [FUNCTIONS]
    siteFunctions = {
      gwt = ''
        (( $# )) && { git forgit worktree "$@"; return }
        local tree
        tree=$(git forgit worktree) || return
        [[ -d $tree ]] && builtin cd -- "$tree"
      '';
      gwa = ''
        local tree
        tree=$(git forgit worktree_add "$@") || return
        [[ -d $tree ]] || return 0
        builtin cd -- "$tree"
      '';
    };

    # --- [SYNTAX_HIGHLIGHTING]
    syntaxHighlighting = {
      enable = true;
      package = zshCompiled pkgs.zsh-syntax-highlighting;
      styles = {
        unknown-token = "${fg roles.state.danger},bold";
        reserved-word = fg roles.accent.tertiary;
        alias = fg roles.state.success;
        suffix-alias = fg roles.state.success;
        global-alias = fg roles.state.success;
        builtin = fg roles.state.success;
        function = fg roles.state.success;
        command = fg roles.state.success;
        precommand = "${fg roles.state.success},underline";
        hashed-command = fg roles.state.success;
        autodirectory = "${fg roles.accent.primary},underline";
        path = "${fg roles.text.primary},underline";
        globbing = fg roles.accent.structural;
        history-expansion = fg roles.accent.structural;
        command-substitution-delimiter = fg roles.text.subtle;
        process-substitution-delimiter = fg roles.text.subtle;
        back-quoted-argument-delimiter = fg roles.text.subtle;
        single-hyphen-option = fg roles.text.subtle;
        double-hyphen-option = fg roles.text.subtle;
        single-quoted-argument = fg palette.yellow;
        double-quoted-argument = fg palette.yellow;
        dollar-quoted-argument = fg palette.yellow;
        dollar-double-quoted-argument = fg roles.state.info;
        back-double-quoted-argument = fg roles.state.info;
        back-dollar-quoted-argument = fg roles.state.info;
        assign = fg roles.state.info;
        redirection = fg roles.text.subtle;
        commandseparator = fg roles.text.subtle;
        comment = fg roles.text.muted;
        arg0 = fg roles.state.success;
      };
    };

    # --- [HISTORY]
    history = {
      path = "${config.xdg.stateHome}/zsh/history";
      size = 50000;
      expireDuplicatesFirst = true;
    };

    # --- [ENV_EXTRA]
    envExtra = lib.mkMerge [
      (lib.mkOrder 500 ''
        setopt no_equals
        setopt no_nomatch
        disable log
        (( $(ulimit -n) >= 65536 )) || ulimit -n 65536 2>/dev/null || ulimit -n 10240 2>/dev/null || true

        typeset -U PATH path
        [[ -z ''${TERMINFO_DIRS-} ]] || { typeset -aU _td=(''${(s.:.)TERMINFO_DIRS}); export TERMINFO_DIRS=''${(j.:.)_td}; unset _td; }
        if [[ ''${IN_NIX_SHELL-} != pure ]]; then
          _session_path=(${lib.escapeShellArgs env.pathEntries})
          _session_missing=(''${_session_path:|path})
          path=($_session_missing $path)
          unset _session_path _session_missing
        fi
      '')
      ''
        ${config.lib.shell.exportAll env.runtimeEnv}
        if [[ ''${SESSION_ENV_STAMP-} != ${envStamp} ]]; then
          typeset -A _session_defaults=(${
            sessionRows
            |> lib.mapAttrsToList (
              name: value: [
                name
                value
              ]
            )
            |> lib.concatLists
            |> lib.escapeShellArgs
          })
          for _session_name in ''${=SESSION_ENV_NAMES-}; do
            (( ''${+_session_defaults[$_session_name]} )) || unset "$_session_name"
          done
          for _session_name _session_default in "''${(@kv)_session_defaults}"; do
            export "$_session_name=$_session_default"
          done
          export SESSION_ENV_STAMP=${envStamp} SESSION_ENV_NAMES=${lib.escapeShellArg (toString (builtins.attrNames sessionRows))}
          unset _session_defaults _session_name _session_default
        fi
        [[ ! -f ${lib.escapeShellArg secrets.sessionCache} ]] || source ${lib.escapeShellArg secrets.sessionCache}

        if [[ ! -o interactive ]]; then
          _nix_store_path=()
          for _p in $path; do
            [[ $_p == /nix/store/*/bin || $_p == /nix/store/*/sbin ]] && _nix_store_path+=("$_p") || break
          done
          if _mise_env=$(${mise} hook-env -s zsh); then
            eval "$_mise_env" || print -u2 "zsh: mise hook-env eval failed ($?)"
          else
            print -u2 "zsh: mise hook-env failed ($?)"
          fi
          if (( $#_nix_store_path )); then
            path=($_nix_store_path $path)
          fi
          unset _mise_env _nix_store_path _p
        fi
      ''
    ];

    # --- [INIT_CONTENT]
    initContent = lib.mkMerge [
      (lib.mkOrder zshOrder.autosuggestions ''
        source ${zshCompiled pkgs.zsh-autosuggestions}/share/zsh-autosuggestions/zsh-autosuggestions.zsh
        ZSH_AUTOSUGGEST_HIGHLIGHT_STYLE="${fg roles.text.muted}"
      '')

      (lib.mkOrder zshOrder.youShouldUse ''
        source ${zshCompiled pkgs.local.zsh-you-should-use}/share/zsh/plugins/you-should-use/you-should-use.plugin.zsh
        add-zsh-hook -d preexec _check_global_aliases
        add-zsh-hook -d preexec _check_git_aliases
        add-zsh-hook -d precmd _flush_ysu_buffer
      '')

      (lib.mkOrder zshOrder.autosuggestSync ''
        # --- [SUGGESTION_SOURCE]
        unset ZSH_AUTOSUGGEST_USE_ASYNC
      '')

      (lib.mkOrder zshOrder.transientPrompt ''
        # --- [TRANSIENT_PROMPT]
        if [[ $PROMPT == *starship* ]]; then
          autoload -Uz add-zsh-hook add-zle-hook-widget
          typeset -gi _transient_prompt_status=0
          _transient-prompt-save() {
            TRAPINT() { _transient-prompt-apply; return $(( 128 + $1 )) }
            _transient_prompt_status=''${STARSHIP_CMD_STATUS:-0}
          }
          _transient-prompt-apply() {
            if zle; then
              local pointer=❯ pointer_color
              if [[ $KEYMAP == vicmd ]]; then
                pointer=❮
                pointer_color="${theme.roles.state.success.hex}"
              elif (( _transient_prompt_status == 0 )); then
                pointer_color="${theme.roles.state.success.hex}"
              else
                pointer_color="${theme.roles.state.danger.hex}"
              fi
              local PROMPT="%F{${theme.roles.text.muted.hex}}%D{%H:%M}%f %B%F{''${pointer_color}}''${pointer}%f%b "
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
          local LC_ALL=C char
          if [[ $1 != *[^[:alnum:]/._~-]* ]]; then
            REPLY=$1
            return
          fi
          REPLY=
          for char in ''${(s::)1}; do
            [[ $char == [[:alnum:]/._~-] ]] && REPLY+=$char || REPLY+=%''${(l:2::0:)$(( [##16] #char ))}
          done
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
        typeset -ga _session_cache_stat
        typeset -g _session_cache_stamp=
        if zstat -A _session_cache_stat -- ${lib.escapeShellArg secrets.sessionCache} 2>/dev/null; then
          _session_cache_stamp="''${_session_cache_stat[10]}:''${_session_cache_stat[2]}"
        fi
        _session-cache-refresh() {
          local -a st
          if zstat -A st -- ${lib.escapeShellArg secrets.sessionCache} 2>/dev/null && [[ "''${st[10]}:''${st[2]}" != $_session_cache_stamp ]]; then
            _session_cache_stamp="''${st[10]}:''${st[2]}"
            source ${lib.escapeShellArg secrets.sessionCache}
          fi
        }
        autoload -Uz add-zsh-hook
        add-zsh-hook precmd _session-cache-refresh
      '')
    ];
  };
}
