{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      osConfig,
      pkgs,
      zshCompiled,
      zshOrder,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) system;
      inherit (config.local) host secrets;

      # --- [PATHS] ----------------------------------------------------------------------

      flakeRoot = lib.escapeShellArg host.flakeRoot;

      # --- [ENV_FILTER] -----------------------------------------------------------------

      # `nix print-dev-env --json` sets each name for its builder, where a live shell needs its own value
      skipVars = [
        "HOME"
        "OLDPWD"
        "SHELL"
        "CONFIG_SHELL"
        "shell"
        "TERM"
        "TERM_PROGRAM"
        "COLORTERM"
        "TMP"
        "TMPDIR"
        "TEMP"
        "TEMPDIR"
        "NIX_BUILD_TOP"
        "NIX_BUILD_CORES"
        "NIX_LOG_FD"
        "NIX_ENFORCE_PURITY"
        "NIX_STORE"
        "USER"
        "LOGNAME"
        "UID"
        "IFS"
        "PS4"
        "ZDOTDIR"
        "PATH"
        "HOST_PATH"
        "program_PATH"
        "PATH_LOCALE"
        "XDG_CONFIG_HOME"
        "XDG_CACHE_HOME"
        "XDG_DATA_HOME"
        "XDG_STATE_HOME"
        "XDG_RUNTIME_DIR"
        "XDG_DATA_DIRS"
        "XDG_CONFIG_DIRS"
        "LANG"
        "LC_ALL"
        "TZ"
        "SOURCE_DATE_EPOCH"
        "SSH_AUTH_SOCK"
        "SSH_TTY"
        "DISPLAY"
        "WAYLAND_DISPLAY"
        "HISTFILE"
        "HISTSIZE"
        "SAVEHIST"
        "out"
        "outputs"
        "builder"
        "buildPhase"
        "phases"
        "patches"
        "stdenv"
        "strictDeps"
        "system"
        "allowSubstitutes"
        "preferLocalBuild"
        "dontAddDisableDepTrack"
        "doCheck"
        "doInstallCheck"
        "buildInputs"
        "nativeBuildInputs"
        "propagatedBuildInputs"
        "propagatedNativeBuildInputs"
        "configureFlags"
        "cmakeFlags"
        "mesonFlags"
        "shellHook"
      ];
      envFilter = pkgs.writeText "nix-devshell-env.jq" ''
        def skip: IN(${
          lib.concatMapStringsSep ", " builtins.toJSON skipVars
        }) or startswith("__") or startswith("deps");
        .variables
        | (select(.PATH.type? == "exported" and (.PATH.value // "") != "") | "__nds_path \(.PATH.value | @sh)"),
          (to_entries[]
            | select(.value.type == "exported" and (.key | test("^[A-Za-z_][A-Za-z0-9_]*$")) and (.key | skip | not))
            | "__nds_var \(.key) \(.value.value | @sh)")
      '';

      # --- [UNDO_FUNCTIONS] -------------------------------------------------------------

      undoFunctions = deref: ''
        __nds_unload() {
          [[ -n ''${__NIX_DEVSHELL_UNDO-} ]] && eval "$__NIX_DEVSHELL_UNDO"
          unset __NIX_DEVSHELL_DIR __NIX_DEVSHELL_STAMP __NIX_DEVSHELL_UNDO __NIX_DEVSHELL_ENV_FILE
        }
        __nds_path() {
          local _q
          printf -v _q %q "$PATH"
          __NIX_DEVSHELL_UNDO+="PATH=$_q;"
          export PATH="$1:$PATH"
        }
        __nds_var() {
          local _q
          if [[ -v $1 ]]; then
            printf -v _q %q "${deref}"
            __NIX_DEVSHELL_UNDO+="export $1=$_q;"
          else
            __NIX_DEVSHELL_UNDO+="unset $1;"
          fi
          export "$1=$2"
        }
      '';

      # --- [NIX_DEVSHELL_ENV] -----------------------------------------------------------

      nixDevshellEnv = pkgs.writeShellApplication {
        name = "nix-devshell-env";
        runtimeInputs = [
          osConfig.nix.package
          pkgs.coreutils
          pkgs.jq
        ];
        text = ''
          shopt -s nullglob
          dir=''${ realpath -- "''${1:?usage: nix-devshell-env <flake-dir>}"; }
          [[ -f $dir/flake.nix && $dir != ${flakeRoot} ]] || exit 0

          watched=("$dir/flake.nix")
          [[ -f $dir/flake.lock ]] && watched+=("$dir/flake.lock")
          stamp=''${ stat --printf '%Y:%s|' -- "''${watched[@]}"; }
          path_hash=''${ printf '%s' "$dir" | sha256sum; }
          cache_dir=${lib.escapeShellArg osConfig.local.env.devshellCache}/''${path_hash:0:16}

          if [[ -f $cache_dir/stamp && $(<"$cache_dir/stamp") == "$stamp" ]]; then
            [[ -f $cache_dir/none ]] && exit 0
            if [[ -f $cache_dir/env.sh && -e $cache_dir/profile ]]; then
              touch -h -- "$cache_dir/profile" "$cache_dir"/profile-*-link 2>/dev/null || true
              touch -- "$cache_dir/attempt"
              printf '%s\n' "$cache_dir/env.sh"
              exit 0
            fi
          fi

          mkdir -p "$cache_dir"
          tmp_env=''${ mktemp "$cache_dir/env.sh.XXXXXX"; }
          tmp_err=''${ mktemp "$cache_dir/err.XXXXXX"; }
          trap 'rm -f -- "$tmp_env" "$tmp_err"' EXIT

          if nix print-dev-env --json --profile "$cache_dir/profile" -- "$dir#devShells.${system}.default" 2>"$tmp_err" \
            | jq -r -f ${envFilter} >"$tmp_env"; then
            mv -f "$tmp_env" "$cache_dir/env.sh"
            rm -f -- "$cache_dir/none"
            printf '%s\n' "$stamp" >"$cache_dir/stamp"
            nix profile wipe-history --profile "$cache_dir/profile" 2>/dev/null || true
            printf '%s\n' "$cache_dir/env.sh"
          elif [[ $(<"$tmp_err") == *"does not provide attribute"* ]]; then
            rm -f -- "$cache_dir/env.sh" "$cache_dir/profile" "$cache_dir"/profile-*-link
            : >"$cache_dir/none"
            printf '%s\n' "$stamp" >"$cache_dir/stamp"
          elif [[ -s $tmp_err ]]; then
            printf 'nix-devshell-env: %s\n' "$(<"$tmp_err")" >&2
            # The stale stamp retries on the next flake edit, and the last good environment stays loaded meanwhile
            if [[ -f $cache_dir/env.sh && -e $cache_dir/profile ]]; then
              printf 'nix-devshell-env: evaluation failed, loading the last good environment\n' >&2
              printf '%s\n' "$cache_dir/env.sh"
            fi
          fi
          touch -- "$cache_dir/attempt"
        '';
      };
      nixDevshellEnvBin = lib.getExe nixDevshellEnv;

      # --- [ZSH_GUARD] ------------------------------------------------------------------

      nixDevshellGuard = zshCompiled (
        pkgs.writeTextFile {
          name = "nix-devshell-guard";
          destination = "/init.zsh";
          text = ''
            zmodload -F zsh/stat b:zstat
            ${undoFunctions "\${(P)1}"}
            _nix_devshell_hook() {
              local dir=''${PWD:P} env_file
              local -a watched=() st=() sz=()
              until [[ -f $dir/flake.nix || $dir == / || $dir == $HOME ]]; do
                dir=''${dir:h}
              done
              if [[ ! -f $dir/flake.nix || $dir == ${flakeRoot} ]]; then
                [[ -n ''${__NIX_DEVSHELL_DIR-} ]] && __nds_unload
                return 0
              fi
              watched=($dir/flake.{nix,lock}(N))
              zstat -A st +mtime -- $watched 2>/dev/null
              zstat -A sz +size -- $watched 2>/dev/null
              local stamp="$dir|''${(j:,:)watched}|''${(j:,:)st}|''${(j:,:)sz}"
              [[ ''${__NIX_DEVSHELL_DIR-} == $dir && ''${__NIX_DEVSHELL_STAMP-} == $stamp ]] && return 0
              [[ -n ''${__NIX_DEVSHELL_DIR-} ]] && __nds_unload
              env_file=$(${nixDevshellEnvBin} $dir)
              __NIX_DEVSHELL_UNDO=
              [[ -f $env_file ]] && source $env_file
              export __NIX_DEVSHELL_DIR=$dir __NIX_DEVSHELL_STAMP=$stamp __NIX_DEVSHELL_UNDO __NIX_DEVSHELL_ENV_FILE=$env_file
            }
          '';
        }
      );

      # --- [CLAUDE_ENV_INIT] ------------------------------------------------------------

      claudeEnvSnippet = pkgs.writeText "claude-env-snippet.sh" ''
        # __claude_env_init_loaded
        [[ ! -f ${lib.escapeShellArg secrets.sessionCache} ]] || source ${lib.escapeShellArg secrets.sessionCache}
        ${undoFunctions "\${!1}"}
        _c_dir=$PWD _c_flake= _c_mise=
        while :; do
          [[ -z $_c_flake && -f $_c_dir/flake.nix ]] && _c_flake=$_c_dir
          [[ -z $_c_mise && $_c_dir != / && $_c_dir != "$HOME" ]] && for _c_f in ${
            lib.concatMapStringsSep " " (glob: ''"$_c_dir"/${glob}'') config.local.mise.configGlobs
          }; do [[ -e $_c_f ]] && { _c_mise=$_c_dir; break; }; done
          [[ $_c_dir == / || $_c_dir == "$HOME" ]] && break
          _c_dir=''${_c_dir%/*}; _c_dir=''${_c_dir:-/}
        done
        [[ $_c_flake == ${flakeRoot} ]] && _c_flake=
        if [[ -z $_c_flake ]]; then
          [[ -n ''${__NIX_DEVSHELL_DIR-} ]] && __nds_unload
        elif [[ ''${__NIX_DEVSHELL_DIR-} != "$_c_flake" ]] \
          || [[ -n ''${__NIX_DEVSHELL_ENV_FILE-} && ( "$_c_flake/flake.nix" -nt "''${__NIX_DEVSHELL_ENV_FILE%/*}/attempt" || "$_c_flake/flake.lock" -nt "''${__NIX_DEVSHELL_ENV_FILE%/*}/attempt" ) ]]; then
          [[ -n ''${__NIX_DEVSHELL_DIR-} ]] && __nds_unload
          _c_env=$(${nixDevshellEnvBin} "$_c_flake")
          __NIX_DEVSHELL_UNDO=
          [[ -f $_c_env ]] && source "$_c_env"
          export __NIX_DEVSHELL_DIR="$_c_flake" __NIX_DEVSHELL_UNDO __NIX_DEVSHELL_ENV_FILE="$_c_env"
        fi
        [[ -z $_c_mise && -z ''${__MISE_SESSION-} ]] || eval "$(${lib.getExe config.programs.mise.package} hook-env -s bash)"
        unset _c_dir _c_flake _c_mise _c_f _c_env
      '';
      claudeEnvInit = pkgs.writeShellApplication {
        name = "claude-env-init";
        text = ''
          [[ -n ''${CLAUDE_ENV_FILE:-} ]] || exit 0
          [[ -f $CLAUDE_ENV_FILE && $(<"$CLAUDE_ENV_FILE") == *__claude_env_init_loaded* ]] && exit 0
          printf '%s\n' "$(<${claudeEnvSnippet})" >>"$CLAUDE_ENV_FILE"
        '';
      };
    in
    {

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [
        claudeEnvInit
        nixDevshellEnv
      ];

      # --- [ZSH_INIT] -------------------------------------------------------------------

      programs.zsh = {
        envExtra = lib.mkOrder zshOrder.env.nixDevshell ''
          source ${nixDevshellGuard}/init.zsh
          [[ -o interactive ]] || _nix_devshell_hook
        '';

        initContent = lib.mkOrder zshOrder.nixDevshell ''
          autoload -Uz add-zsh-hook
          add-zsh-hook chpwd _nix_devshell_hook
          add-zsh-hook precmd _nix_devshell_hook
          _nix_devshell_hook
        '';
      };
    };
}
