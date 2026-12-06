{
  config,
  toolchainEnv,
  lib,
  opSessionCache,
  ...
}: let
  sessionRows = removeAttrs (config.home.sessionVariables // toolchainEnv.sharedEnv) (builtins.attrNames toolchainEnv.runtimeEnv);
  envStamp = builtins.substring 0 16 (builtins.hashString "sha256" (builtins.toJSON sessionRows));
  mise = lib.getExe config.programs.mise.package;
in {
  programs.zsh = {
    envExtra = lib.mkMerge [
      (lib.mkOrder 500 ''
        setopt no_equals
        setopt no_nomatch
        disable log

        typeset -U PATH path
        _session_path=(${lib.concatMapStringsSep " " lib.escapeShellArg toolchainEnv.pathEntries})
        _session_missing=(''${_session_path:|path})
        path=($_session_missing $path)
        unset _session_path _session_missing
      '')
      ''
        ${config.lib.shell.exportAll toolchainEnv.runtimeEnv}
        if [[ ''${SESSION_ENV_STAMP-} != ${envStamp} ]]; then
          typeset -A _session_defaults=(${lib.escapeShellArgs (lib.concatLists (lib.mapAttrsToList (name: value: [name value]) sessionRows))})
          for _session_name in ''${=SESSION_ENV_NAMES-}; do
            (( ''${+_session_defaults[$_session_name]} )) || unset "$_session_name"
          done
          for _session_name _session_default in "''${(@kv)_session_defaults}"; do
            export "$_session_name=$_session_default"
          done
          export SESSION_ENV_STAMP=${envStamp} SESSION_ENV_NAMES=${lib.escapeShellArg (toString (builtins.attrNames sessionRows))}
          unset _session_defaults _session_name _session_default
        fi
        [[ ! -f ${lib.escapeShellArg opSessionCache} ]] || source ${lib.escapeShellArg opSessionCache}

        if [[ ! -o interactive ]]; then
          _mise_env=$(${mise} env -s zsh) || exit $?
          eval "$_mise_env" || exit $?
          unset _mise_env
        fi
      ''
    ];
    initContent = lib.mkOrder 1950 ''
      # --- [SESSION_CACHE_REFRESH]
      _session-cache-refresh() {
        [[ ! -f ${lib.escapeShellArg opSessionCache} ]] || source ${lib.escapeShellArg opSessionCache}
      }
      autoload -Uz add-zsh-hook
      add-zsh-hook precmd _session-cache-refresh
    '';
  };
}
