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

      # --- [WORDCODE] -------------------------------------------------------------------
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

      # --- [SESSION_ENV] ----------------------------------------------------------------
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
      # --- [EXPORTS] --------------------------------------------------------------------
      _module.args = {
        inherit zshCompiled zshInit zshOrder;
      };

      # --- [STARTUP_FILES] --------------------------------------------------------------
      home = {
        shell.enableShellIntegration = false;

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
      };

      programs.zsh = {
        enable = true;

        # --- [ENV_EXTRA] ----------------------------------------------------------------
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

        # --- [TERMINAL_MARKS] -----------------------------------------------------------
        initContent = lib.mkOrder zshOrder.terminalMarks ''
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
        '';
      };
    };
}
