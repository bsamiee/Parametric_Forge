let
  startupDir = "etc/profile.d/zsh";
in
{

  # --- [SYSTEM] -------------------------------------------------------------------------

  flake.modules.generic.base =
    { config, lib, ... }:
    let
      inherit (config.local) host user;
      home = config.home-manager.users.${user.username};
    in
    {
      programs.zsh = {
        enableCompletion = false;
        promptInit = "";
        # ZDOTDIR resolves once and stays unexported so a child shell picks up its own generation
        shellInit = lib.optionalString host.homeManager ''
          (( EUID )) && [[ $HOME == ${lib.escapeShellArg host.homeDir} && ( -z ''${ZDOTDIR-} || $ZDOTDIR == ${lib.escapeShellArg "${home.xdg.configHome}/zsh"} ) ]] &&
            typeset +x ZDOTDIR=''${''${:-${lib.escapeShellArg "${home.home.profileDirectory}/${startupDir}"}}:A}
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
      inherit (config.local.shell) nonInteractiveEnvVars sessionEnvPkg sessionEnvZsh;
      inherit (config.lib.zsh) dotDirRel;
      inherit (config.programs) zsh;
      nonInteractiveGuard = lib.concatMapStrings (v: "\${${v}-}") nonInteractiveEnvVars;

      # --- [INIT_ORDER]

      zshOrder = {
        env = {
          path = 500;
          atuinPtyProxy = 600;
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

      # --- [TERM_GUARD]

      zshHasEditor = "[[ -o zle && -t 0 && -t 1 ]]";
      # zsh -ic runs one command and never draws a prompt
      zshTermGuard = "${zshHasEditor} && [[ -z \${ZSH_EXECUTION_STRING+x} && -n \${TERM-} && $TERM != (dumb|linux)${
        lib.optionalString (nonInteractiveGuard != "") " && -z ${nonInteractiveGuard}"
      } ]]";

      # --- [WORDCODE]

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

      # --- [STARTUP]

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

      # --- [DEFERRED_INIT]

      deferredLines =
        (lib.hm.dag.topoSort config.local.zsh.deferred).result
        |> lib.concatMapStringsSep "\n" (entry: entry.data);
      deferredInit = zshInit "zsh-deferred-init" { } ''
        cp ${pkgs.writeText "deferred.zsh" deferredLines} "$out/init.zsh"
      '';
      sessionEnvFile = "${config.home.profileDirectory}/etc/profile.d/session-env.zsh";
    in
    {

      # --- [OPTIONS]

      options.local.zsh.deferred = lib.mkOption {
        type = lib.hm.types.dagOf lib.types.lines;
        default = { };
        description = "DAG-ordered Zsh snippets sourced by ZLE before the first editable line.";
      };

      # --- [MODULE_ARGUMENTS]

      config._module.args = {
        inherit
          zshCompiled
          zshHasEditor
          zshInit
          zshOrder
          zshTermGuard
          ;
      };

      # --- [ZSH]

      config.programs.zsh = {

        # --- [PROGRAM]

        enable = true;

        # --- [SHELL_OPTIONS]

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
          # bindkey loads zsh/zle, so keymaps bind only where a line gets edited, and -e stays explicit as an EDITOR path holding vi selects viins
          (lib.mkOrder zshOrder.keys ''
            if ${zshHasEditor} && [[ -z ''${ZSH_EXECUTION_STRING+x} ]]; then
              bindkey -e
              bindkey -M emacs '^[[H' beginning-of-line
              bindkey -M emacs '^[[F' end-of-line
              bindkey -M emacs '^[[1~' beginning-of-line
              bindkey -M emacs '^[[4~' end-of-line
              bindkey -M emacs '^[[3~' delete-char
              bindkey -M emacs '^[[5~' beginning-of-buffer-or-history
              bindkey -M emacs '^[[6~' end-of-buffer-or-history
            fi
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
            # Seed key comes from the generation embedded in .zshenv, even during a profile switch
            if zmodload -F zsh/stat b:zstat 2>/dev/null; then
              _session-env-key() { local -A st; zstat -H st -- $1 2>/dev/null && REPLY=$st[device]:$st[inode]:$st[mtime] }
              () { local REPLY=; _session-env-key "$_session_env_source"; typeset -g _session_env_key=$REPLY }
              _session-env-refresh() {
                local REPLY=
                _session-env-key ${lib.escapeShellArg sessionEnvFile} && [[ $REPLY != "$_session_env_key" ]] || return 0
                source ${lib.escapeShellArg sessionEnvFile} && _session_env_key=$REPLY
                return 0
              }
              add-zsh-hook precmd _session-env-refresh
            fi
          '')
        ];
      };

      # --- [STARTUP_FILES]

      config.home.shell.enableShellIntegration = false;

      # Startup stays out of home.packages, which supplies its own completion paths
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
