{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      osConfig,
      pkgs,
      ...
    }:
    let
      inherit (osConfig.local) env;
      inherit (config.local) secrets;
      inherit (config.lib.zsh) dotDirRel;

      # --- [INIT_ORDER] -----------------------------------------------------------------

      zshOrder = {
        env = {
          path = 500;
          atuinPtyProxy = 600;
          session = 1000;
          envs = 1050;
          mise = 1100;
          buildbroker = 1150;
        };
        fpathPreinit = 400;
        zstyle = 550;
        fzfTab = 580;
        autosuggestions = 700;
        zoxide = 851;
        fzf = 910;
        atuin = 1005;
        carapace = 1020;
        envs = 1025;
        buildbroker = 1027;
        mise = 1030;
        nixYourShell = 1040;
        starship = 1050;
        transientPrompt = 1500;
        terminalMarks = 1900;
        sessionCacheRefresh = 1950;
      };

      # --- [TERM_GUARD] -----------------------------------------------------------------

      zshTermGuard = "[[ -o zle && -t 1 && -n $TERM && $TERM != (dumb|linux) ]]";

      # --- [WORDCODE] -------------------------------------------------------------------

      zshBin = lib.getExe config.programs.zsh.package;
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
    in
    {

      # --- [MODULE_ARGUMENTS] -----------------------------------------------------------

      _module.args = {
        inherit
          zshCompiled
          zshInit
          zshOrder
          zshTermGuard
          ;
      };

      # --- [ZSH] ------------------------------------------------------------------------

      programs.zsh = {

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

        envExtra =
          let
            sessionRows = config.home.sessionVariables // env.sharedEnv;
            sessionNames = builtins.attrNames sessionRows;
            envStamp =
              sessionRows
              |> builtins.toJSON
              |> builtins.hashString "sha256"
              |> builtins.substring 0 16;
          in
          lib.mkMerge [
            (lib.mkOrder zshOrder.env.path ''
              setopt no_equals no_nomatch
              ${lib.optionalString pkgs.stdenv.hostPlatform.isDarwin "disable log"}
              () {
                local soft=$(ulimit -Sn) hard target=65536
                if [[ $soft == <-> ]] && (( soft < target )); then
                  hard=$(ulimit -Hn)
                  if [[ $hard == <-> ]] && (( hard < target )); then
                    target=$hard
                  fi
                  ulimit -Sn "$target" 2>/dev/null
                fi
              }

              typeset -U PATH path
              [[ -z ''${TERMINFO_DIRS-} ]] || export TERMINFO_DIRS=''${(j.:.)''${(us.:.)TERMINFO_DIRS}}
              ${lib.optionalString (env.pathEntries != [ ]) ''
                if [[ ''${IN_NIX_SHELL-} != pure ]]; then
                  () {
                    local -a _desired=(${lib.escapeShellArgs env.pathEntries})
                    local -a _managed=(''${(s.:.)SESSION_PATH_MANAGED} $_desired)
                    local _i=''${path[(i)(''${(j:|:)~''${(@b)_managed}})]}
                    path=(''${path[1,_i-1]} $_desired ''${''${path[_i,-1]}:|_managed})
                  }
                  export SESSION_PATH_MANAGED=${lib.escapeShellArg (lib.concatStringsSep ":" env.pathEntries)}
                fi
              ''}
            '')
            (lib.mkOrder zshOrder.env.session ''
              if [[ ''${SESSION_ENV_STAMP-} != ${envStamp} ]]; then
                () {
                  local -a _keep=(${lib.escapeShellArgs sessionNames})
                  local -a _stale=(''${''${=SESSION_ENV_NAMES-}:|_keep})
                  (( ! $#_stale )) || unset -- $_stale
                }
                export ${
                  lib.concatMapAttrsStringSep " " (k: v: "${k}=${lib.escapeShellArg (toString v)}") sessionRows
                } SESSION_ENV_STAMP=${envStamp} SESSION_ENV_NAMES=${lib.escapeShellArg (toString sessionNames)}
              fi
              [[ ! -f ${lib.escapeShellArg secrets.sessionCache} ]] || source ${lib.escapeShellArg secrets.sessionCache}
            '')
          ];

        # --- [TERMINAL_MARKS]

        initContent = lib.mkOrder zshOrder.terminalMarks ''
          # --- [TERMINAL_MARKS]
          if ${zshTermGuard}; then
            autoload -Uz add-zsh-hook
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
        '';
      };

      # --- [STARTUP_FILES] --------------------------------------------------------------

      home.shell.enableShellIntegration = false;

      home.file = {
        ".zshenv".enable = false;
      }
      // lib.genAttrs' [ ".zshenv" ".zshrc" ".zprofile" ] (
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
