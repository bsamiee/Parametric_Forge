let
  startupDir = "etc/profile.d/zsh";
in
{
  # --- [SYSTEM] -------------------------------------------------------------------------

  flake.modules.generic.base =
    { config, lib, ... }:
    let
      inherit (config.local) host;
    in
    {
      programs.zsh = {
        enableCompletion = false;
        promptInit = "";
        # Resolve the profile once. A child shell must pick up its own generation.
        shellInit = lib.optionalString host.homeManager ''
          if (( EUID )) && [[ $HOME == ${lib.escapeShellArg host.homeDir} && ( -z ''${ZDOTDIR-} || $ZDOTDIR == ${lib.escapeShellArg "${host.xdg.configHome}/zsh"} ) ]]; then
            typeset +x ZDOTDIR=${lib.escapeShellArg "${host.profileDir}/${startupDir}"}
            ZDOTDIR=$ZDOTDIR:A
          fi
        '';
      };
    };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local.shell) sessionEnvPkg sessionEnvZsh;
      inherit (config.lib.zsh) dotDirRel;
      inherit (config.programs) zsh;

      # --- [INIT_ORDER] -----------------------------------------------------------------

      zshOrder = {
        env = {
          path = 500;
          atuinPtyProxy = 600;
          flakenvRebase = 990;
          session = 1000;
          sessionCache = 1010;
          flakenv = 1050;
        };
        dumbGuard = 100;
        fpathPreinit = 400;
        keys = 535;
        zoxide = 851;
        atuin = 1005;
        sessionEnvRefresh = 1010;
        sessionCacheRefresh = 1015;
        flakenv = 1025;
        starship = 1050;
        deferredLoader = 1400;
        terminalMarks = 1900;
      };

      # --- [TERM_GUARD] -----------------------------------------------------------------

      zshHasEditor = "[[ -o zle && -t 0 && -t 1 ]]";
      zshTermGuard = "${zshHasEditor} && [[ -n \${TERM-} && $TERM != (dumb|linux) && -z \${CLAUDECODE-}\${CODEX_SANDBOX-}\${ANTIGRAVITY_AGENT-} ]]";

      # --- [WORDCODE] -------------------------------------------------------------------

      zshBin = lib.getExe zsh.package;
      zshCompiled =
        src:
        pkgs.runCommandLocal "${src.name or (baseNameOf (toString src))}-zwc" { } ''
          cp -RL ${src} $out
          chmod -R u+w $out
          ${zshBin} -f -c 'for f in $1/**/*.zsh(N.); do zcompile -- "$f" || exit; done' _ $out
        '';
      zshInit =
        name: envVars: cmd:
        pkgs.runCommandLocal "${name}-zwc" envVars ''
          mkdir $out
          ${cmd}
          ${zshBin} -f -c 'zcompile -- $1' _ $out/init.zsh
        '';

      # --- [STARTUP] --------------------------------------------------------------------

      startupFiles = {
        ".zshenv" = zsh.envExtra;
        ".zshrc" = zsh.initContent;
      }
      // lib.filterAttrs (_: script: script != "") {
        ".zprofile" = zsh.profileExtra;
        ".zlogin" = zsh.loginExtra;
        ".zlogout" = zsh.logoutExtra;
      };
      startup = pkgs.runCommandLocal "zsh-startup" { } ''
        mkdir "$out"
        cd "$out"
        ${lib.concatMapAttrsStringSep "\n" (
          name: script: "cp ${pkgs.writeText "zsh${name}" script} ${lib.escapeShellArg name}"
        ) startupFiles}
        ${zshBin} -f -c 'for f; do zcompile -- "$f" || exit; done' _ ${lib.escapeShellArgs (lib.attrNames startupFiles)}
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
        description = "DAG-ordered Zsh snippets sourced by ZLE before the first editable line.";
      };

      # --- [MODULE_ARGUMENTS] -----------------------------------------------------------

      config._module.args = {
        inherit
          zshCompiled
          zshHasEditor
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
          '')
          (lib.mkOrder zshOrder.env.session ''
            ${sessionEnvZsh}
            [[ ! -o interactive ]] || typeset -g _session_env_source=${sessionEnvPkg}/etc/profile.d/session-env.zsh
          '')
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
          (lib.mkOrder zshOrder.deferredLoader ''
            if ${zshHasEditor}; then
              autoload -Uz add-zle-hook-widget
              _zsh-deferred-load() {
                add-zle-hook-widget -d line-init _zsh-deferred-load
                zle -D _zsh-deferred-load
                unfunction _zsh-deferred-load
                source ${deferredInit}/init.zsh
              }
              add-zle-hook-widget line-init _zsh-deferred-load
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
            if (( $+builtins[zstat] )) || zmodload -F zsh/stat b:zstat 2>/dev/null; then
              () {
                local -A _st
                # Seed from the generation embedded in .zshenv, even during a profile switch.
                typeset -g _session_env_key=
                if zstat -H _st -- "$_session_env_source" 2>/dev/null; then
                  _session_env_key="$_st[device]:$_st[inode]:$_st[mtime]"
                fi
              }
              _session-env-refresh() {
                local -A _st
                local _file=${lib.escapeShellArg sessionEnvFile} _key
                zstat -H _st -- "$_file" 2>/dev/null || return 0
                _key="$_st[device]:$_st[inode]:$_st[mtime]"
                [[ $_key != "$_session_env_key" ]] || return 0
                if (( $+functions[_flakenv_leave] )) && [[ -n ''${_FLAKENV_ACTIVE_DIR-}''${DIRENV_DIFF-} ]]; then
                  _flakenv_leave || return 0
                fi
                source "$_file" && _session_env_key=$_key
                return 0
              }
              add-zsh-hook precmd _session-env-refresh
            fi
          '')
        ];
      };

      # --- [STARTUP_FILES] --------------------------------------------------------------

      config.home.shell.enableShellIntegration = false;

      # Keep startup out of home.packages, which supplies its own completion paths.
      config.home.extraProfileCommands = ''
        ln -s ${startup} "$out/${startupDir}"
      '';
      config.home.file = {
        ".zshenv".enable = false;
        "${dotDirRel}/.zprofile".enable = zsh.profileExtra != "";
        ".hushlogin" = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin { text = ""; };
      }
      //
        lib.genAttrs'
          (lib.concatMap (name: [
            name
            "${name}.zwc"
          ]) (lib.attrNames startupFiles))
          (name: lib.nameValuePair "${dotDirRel}/${name}" { source = "${startup}/${name}"; });
    };
}
