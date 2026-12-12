{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) secrets;
      inherit (config.local.shell) pathEntries sessionEnvZsh;
      prependPath = lib.unique config.local.shell.prependPath;
      inherit (config.lib.zsh) dotDirRel;

      # --- [INIT_ORDER] -----------------------------------------------------------------

      zshOrder = {
        env = {
          path = 500;
          atuinPtyProxy = 600;
          session = 1000;
          direnv = 1050;
          mise = 1100;
          prependPath = 1150;
        };
        dumbGuard = 100;
        fpathPreinit = 400;
        keys = 535;
        zoxide = 851;
        atuin = 1005;
        direnv = 1025;
        prependPath = 1027;
        mise = 1030;
        starship = 1050;
        deferredLoader = 1400;
        transientPrompt = 1500;
        terminalMarks = 1900;
        sessionEnvRefresh = 1940;
        sessionCacheRefresh = 1950;
      };

      # --- [TERM_GUARD] -----------------------------------------------------------------

      zshTermGuard = "[[ -o zle && -t 1 && -n $TERM && $TERM != (dumb|linux) && -z \${CLAUDECODE-}\${CODEX_SANDBOX-}\${ANTIGRAVITY_AGENT-} ]]";

      # --- [WORDCODE] -------------------------------------------------------------------

      zshBin = lib.getExe config.programs.zsh.package;
      zshCompiled =
        arg:
        let
          isSpec = builtins.isAttrs arg && !(lib.isDerivation arg);
          src = if isSpec then arg.src else arg;
          postCopy = if isSpec then arg.postCopy or "" else "";
        in
        pkgs.runCommandLocal "${src.name or (baseNameOf (toString src))}-zwc" { } ''
          cp -RL ${src} $out
          chmod -R u+w $out
          ${postCopy}
          ${zshBin} -f -c 'for f in $1/**/*.zsh(N.); do zcompile -- "$f" || exit; done' _ $out
        '';
      zshInit =
        name: envVars: cmd:
        pkgs.runCommandLocal "${name}-zwc" envVars ''
          mkdir $out
          ${cmd}
          ${zshBin} -f -c 'zcompile -- $1' _ $out/init.zsh
        '';

      # --- [DEFERRED_INIT] --------------------------------------------------------------

      deferredLines =
        let
          sorted = lib.hm.dag.topoSort config.local.zsh.deferred;
        in
        if sorted ? result then
          lib.concatMapStringsSep "\n" (entry: entry.data) sorted.result
        else
          throw "local.zsh.deferred cycle: ${builtins.toJSON sorted.cycle}";
      deferredInit = zshInit "zsh-deferred-init" { } ''
        cp ${pkgs.writeText "deferred.zsh" deferredLines} "$out/init.zsh"
      '';
      sessionEnvFile = "${config.home.profileDirectory}/etc/profile.d/session-env.zsh";
    in
    {

      # --- [OPTIONS] --------------------------------------------------------------------

      options.local.zsh.deferred = lib.mkOption {
        type = lib.hm.types.dagOf lib.types.lines;
        default = { };
        description = "DAG-ordered Zsh snippets sourced inside the first-prompt zle -F deferred pass.";
      };

      # --- [MODULE_ARGUMENTS] -----------------------------------------------------------

      config._module.args = {
        inherit
          zshCompiled
          zshInit
          zshOrder
          zshTermGuard
          ;
      };

      # --- [ZSH] ------------------------------------------------------------------------

      config.programs.zsh = {

        # --- [PROGRAM]

        enable = true;

        # --- [SHELL_OPTIONS]

        defaultKeymap = "emacs";
        autocd = true;
        setOptions = [
          "AUTO_PUSHD"
          "PUSHD_IGNORE_DUPS"
          "CDABLE_VARS"
          "RM_STAR_SILENT"
        ];

        # --- [ZLE_VARIABLES]

        localVariables.KEYTIMEOUT = 10;

        # --- [HISTORY]

        history = {
          path = "${config.xdg.stateHome}/zsh/history";
          size = 60000;
          save = 50000;
          expireDuplicatesFirst = true;
        };

        # --- [ENV_EXTRA]

        envExtra = lib.mkMerge [
          (lib.mkOrder zshOrder.env.path ''
            setopt no_global_rcs no_equals no_nomatch
            ${lib.optionalString pkgs.stdenv.hostPlatform.isDarwin "disable log"}
            ulimit -Sn 65536 2>/dev/null || ulimit -Sn hard 2>/dev/null || :

            typeset -U PATH path
            [[ -z ''${TERMINFO_DIRS-} ]] || export TERMINFO_DIRS=''${(j.:.)''${(us.:.)TERMINFO_DIRS}}
            ${lib.optionalString (pathEntries != [ ]) ''
              if [[ ''${IN_NIX_SHELL-} != pure ]]; then
                () {
                  local -a _desired=(${lib.escapeShellArgs pathEntries})
                  local -a _managed=(''${(s.:.)SESSION_PATH_MANAGED} $_desired)
                  local _i=''${path[(i)(''${(j:|:)~''${(@b)_managed}})]}
                  path=(''${path[1,_i-1]} $_desired ''${''${path[_i,-1]}:|_managed})
                }
                export SESSION_PATH_MANAGED=${lib.escapeShellArg (lib.concatStringsSep ":" pathEntries)}
              fi
            ''}
          '')
          (lib.mkOrder zshOrder.env.session ''
            ${sessionEnvZsh}
            [[ ! -f ${lib.escapeShellArg secrets.sessionCache} ]] || source ${lib.escapeShellArg secrets.sessionCache}
          '')
          (lib.mkIf (prependPath != [ ]) (
            lib.mkOrder zshOrder.env.prependPath ''
              path=(${lib.escapeShellArgs prependPath} $path)
            ''
          ))
        ];

        # --- [INIT_CONTENT]

        initContent = lib.mkMerge [
          (lib.mkOrder zshOrder.dumbGuard ''
            [[ ''${TERM-} != dumb ]] || { unsetopt zle prompt_cr prompt_subst; unset RPS1 RPROMPT; PS1='$ '; PROMPT='$ '; return; }
          '')
          (lib.mkOrder zshOrder.fpathPreinit ''
            autoload -Uz add-zsh-hook
          '')
          (lib.mkOrder zshOrder.keys ''
            bindkey -M emacs '^[[H' beginning-of-line
            bindkey -M emacs '^[[F' end-of-line
            bindkey -M emacs '^[[1~' beginning-of-line
            bindkey -M emacs '^[[4~' end-of-line
            bindkey -M emacs '^[[3~' delete-char
            bindkey -M emacs '^[[5~' beginning-of-buffer-or-history
            bindkey -M emacs '^[[6~' end-of-buffer-or-history
          '')
          (lib.mkIf (prependPath != [ ]) (
            lib.mkOrder zshOrder.prependPath ''
              _shell_prepend_path() { path=(${lib.escapeShellArgs prependPath} $path); }
              add-zsh-hook chpwd _shell_prepend_path
            ''
          ))
          (lib.mkOrder zshOrder.deferredLoader ''
            if [[ -o zle ]]; then
              _zsh-deferred-load() {
                zle -F "$1"
                exec {1}<&-
                unset __zsh_defer_fd
                unfunction _zsh-deferred-load
                source ${deferredInit}/init.zsh
              }
              exec {__zsh_defer_fd}</dev/null
              zle -F "$__zsh_defer_fd" _zsh-deferred-load
            fi
          '')
          (lib.mkOrder zshOrder.terminalMarks ''
            # --- [TERMINAL_MARKS]
            if ${zshTermGuard}; then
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
            fi
          '')
          (lib.mkOrder zshOrder.sessionEnvRefresh ''
            zmodload -F zsh/stat b:zstat 2>/dev/null || :
            typeset -g _session_env_key=
            _session-env-refresh() {
              local -A _st
              local _file=${lib.escapeShellArg sessionEnvFile} _key
              zstat -H _st -- "$_file" 2>/dev/null || return 0
              _key="''${_st[inode]}:''${_st[mtime]}"
              [[ $_key != "$_session_env_key" ]] || return 0
              _session_env_key=$_key
              [[ ''${1-} != init ]] || return 0
              source "$_file"
              if (( $+functions[_df_sync] )) && [[ -n ''${_DF_ACTIVE_DIR-} || -n ''${DIRENV_DIR-} ]]; then
                _df_leave
                unset _DF_ACTIVE_STAMP
                _df_sync
              fi
            }
            _session-env-refresh init
            add-zsh-hook precmd _session-env-refresh
          '')
        ];
      };

      # --- [STARTUP_FILES] --------------------------------------------------------------

      config.home.shell.enableShellIntegration = false;

      config.home.file = {
        ".zshenv".enable = false;
        "${dotDirRel}/.zshenv".text = lib.mkForce ''
          export ZDOTDIR=${lib.escapeShellArg config.programs.zsh.dotDir}
          ${config.programs.zsh.envExtra}
        '';
        "${dotDirRel}/.zprofile".enable = false;
        ".hushlogin" = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin { text = ""; };
      }
      // lib.genAttrs' [ ".zshenv" ".zshrc" ] (
        name:
        lib.nameValuePair "${dotDirRel}/${name}.zwc" {
          source = pkgs.runCommandLocal "zsh${name}.zwc" { } ''
            cp ${config.home.file."${dotDirRel}/${name}".source} ${name}
            ${zshBin} -f -c 'zcompile -- $1' _ ${name}
            mv ${name}.zwc $out
          '';
        }
      );
    };
}
