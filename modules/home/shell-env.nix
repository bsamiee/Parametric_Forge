{
  flake.modules.homeManager.core =
    {
      config,
      lib,
      osConfig,
      pkgs,
      zshInit,
      zshOrder,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) system;
      inherit (config.local) host secrets;
      # mise installs lock-pinned SDKs into this root; left unset, mise falls back to the
      # session DOTNET_ROOT, which names the read-only Nix SDK and refuses every install.
      miseDotnetRoot = "${config.xdg.dataHome}/mise/dotnet-root";
      miseBin = lib.getExe config.programs.mise.package;
      globalMiseConfig = "${config.xdg.configHome}/mise/config.toml";
      devshellCacheRoot = "${config.xdg.cacheHome}/nix-devshell";
      miseConfigRelPaths = [
        "mise.toml"
        "mise.local.toml"
        ".mise.toml"
        ".mise.local.toml"
        ".config/mise.toml"
        ".config/mise.local.toml"
        ".config/mise/config.toml"
        ".config/mise/config.local.toml"
      ];
      # Sandbox/builder variables from `nix print-dev-env --json` that must never clobber a live shell.
      devshellSkipVars = [
        "HOME"
        "PWD"
        "OLDPWD"
        "SHELL"
        "CONFIG_SHELL"
        "shell"
        "SHLVL"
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
        "EUID"
        "PPID"
        "IFS"
        "PS1"
        "PS2"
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
      devshellJqFilter = pkgs.writeText "nix-devshell-env.jq" ''
        def skip:
          IN(${lib.concatMapStringsSep ", " builtins.toJSON devshellSkipVars})
          or startswith("__")
          or startswith("deps");
        .variables
        | (if (.PATH.type? == "exported") and ((.PATH.value // "") != "") then
            ["__nds_path \(.PATH.value | @sh)"]
          else [] end)
        + (to_entries
          | map(
              select(
                .value.type == "exported"
                and (.key | test("^[A-Za-z_][A-Za-z0-9_]*$"))
                and (.key | skip | not)
              )
              | "__nds_var \(.key) \(.value.value | @sh)"
            ))
        + (if (.IN_NIX_SHELL.type? == "exported") then [] else ["__nds_var IN_NIX_SHELL 'impure'"] end)
        | .[]
      '';

      # --- [NIX_DEVSHELL_ENV]
      nixDevshellEnv = pkgs.writeShellApplication {
        name = "nix-devshell-env";
        runtimeInputs = [
          osConfig.nix.package
          pkgs.coreutils
          pkgs.jq
        ];
        text = ''
          shopt -s nullglob
          dir=''${1:?usage: nix-devshell-env <flake-dir>}
          dir=''${ realpath "$dir" 2>/dev/null || printf '%s' "$dir"; }
          [[ -f "$dir/flake.nix" ]] || exit 0
          [[ $dir != ${lib.escapeShellArg host.flakeRoot} ]] || exit 0

          watched=("$dir/flake.nix")
          [[ -f "$dir/flake.lock" ]] && watched+=("$dir/flake.lock")
          stamp=''${ stat -c '%Y:%s' -- "''${watched[@]}"; }
          stamp=''${stamp//$'\n'/|}

          path_hash=''${ printf '%s' "$dir" | sha256sum; }
          cache_dir=${lib.escapeShellArg devshellCacheRoot}"/''${path_hash:0:16}"

          if [[ -f "$cache_dir/stamp" && $(<"$cache_dir/stamp") == "$stamp" ]]; then
            if [[ -f "$cache_dir/none" ]]; then
              exit 0
            fi
            if [[ -f "$cache_dir/env.sh" && -e "$cache_dir/profile" ]]; then
              touch -h -- "$cache_dir/profile" "$cache_dir"/profile-*-link 2>/dev/null || true
              printf '%s\n' "$cache_dir/env.sh"
              exit 0
            fi
          fi

          mkdir -p "$cache_dir"
          tmp_json=''${ mktemp "$cache_dir/env.json.XXXXXX"; }
          tmp_env=''${ mktemp "$cache_dir/env.sh.XXXXXX"; }
          tmp_err=''${ mktemp "$cache_dir/err.XXXXXX"; }
          trap 'rm -f -- "$tmp_json" "$tmp_env" "$tmp_err"' EXIT

          if nix print-dev-env --json --profile "$cache_dir/profile" -- "$dir#devShells.${system}.default" >"$tmp_json" 2>"$tmp_err"; then
            jq -r -f ${devshellJqFilter} "$tmp_json" >"$tmp_env"
            mv -f "$tmp_env" "$cache_dir/env.sh"
            rm -f -- "$cache_dir/none"
            printf '%s\n' "$stamp" >"$cache_dir/stamp"
            keep=''${ readlink "$cache_dir/profile" 2>/dev/null || true; }
            for old in "$cache_dir"/profile-*-link; do
              [[ ''${old##*/} == "$keep" ]] || rm -f -- "$old"
            done
            printf '%s\n' "$cache_dir/env.sh"
          else
            err=$(<"$tmp_err")
            if [[ $err == *"does not provide attribute"* ]]; then
              rm -f -- "$cache_dir/env.sh" "$cache_dir/profile" "$cache_dir"/profile-*-link
              : >"$cache_dir/none"
              printf '%s\n' "$stamp" >"$cache_dir/stamp"
            elif [[ -n $err ]]; then
              printf 'nix-devshell-env: %s\n' "$err" >&2
            fi
          fi
        '';
      };
      nixDevshellEnvBin = lib.getExe nixDevshellEnv;

      nixDevshellGuard = zshInit "nix-devshell-guard" { } ''
        cat <<'EOF' > $out/init.zsh
        zmodload -F zsh/stat b:zstat
        __nds_unload() {
          [[ -n ''${__NIX_DEVSHELL_UNDO-} ]] && eval "$__NIX_DEVSHELL_UNDO"
          unset __NIX_DEVSHELL_DIR __NIX_DEVSHELL_STAMP __NIX_DEVSHELL_UNDO __NIX_DEVSHELL_ENV_FILE
        }
        __nds_path() {
          __NIX_DEVSHELL_UNDO+="PATH=''${(q)PATH};"
          export PATH="$1:$PATH"
        }
        __nds_var() {
          if (( $+parameters[$1] )); then
            local _cur=''${(P)1}
            __NIX_DEVSHELL_UNDO+="export $1=''${(q)_cur};"
          else
            __NIX_DEVSHELL_UNDO+="unset $1;"
          fi
          export "$1=$2"
        }
        _nix_devshell_hook() {
          local dir=''${PWD:P} found="" f env_file
          local -a watched=() st=() sz=()
          while [[ -n $dir ]]; do
            if [[ -f "$dir/flake.nix" ]]; then
              found=$dir
              break
            fi
            [[ $dir == / || $dir == $HOME ]] && break
            dir=''${dir:h}
          done
          [[ $found == ${lib.escapeShellArg host.flakeRoot} ]] && found=""
          if [[ -z $found ]]; then
            [[ -n ''${__NIX_DEVSHELL_DIR-} ]] && __nds_unload
            return 0
          fi
          for f in "$found/flake.nix" "$found/flake.lock"; do
            [[ -f $f ]] && watched+=("$f")
          done
          zstat -A st +mtime -- $watched 2>/dev/null
          zstat -A sz +size -- $watched 2>/dev/null
          local stamp="$found|''${(j:,:)watched}|''${(j:,:)st}|''${(j:,:)sz}"
          if [[ ''${__NIX_DEVSHELL_DIR-} == "$found" && ''${__NIX_DEVSHELL_STAMP-} == "$stamp" ]]; then
            return 0
          fi
          [[ -n ''${__NIX_DEVSHELL_DIR-} ]] && __nds_unload
          env_file=$(${nixDevshellEnvBin} "$found")
          __NIX_DEVSHELL_UNDO=""
          if [[ -n $env_file && -f $env_file ]]; then
            source "$env_file"
          fi
          export __NIX_DEVSHELL_DIR=$found __NIX_DEVSHELL_STAMP=$stamp __NIX_DEVSHELL_UNDO __NIX_DEVSHELL_ENV_FILE=$env_file
        }
        EOF
      '';

      # --- [MISE_QUARANTINE]
      miseGuard = zshInit "mise-guard" { } ''
        cat <<'EOF' > $out/init.zsh
        zmodload -F zsh/stat b:zstat
        _mise_hook() {
          local -a _nix_store_path=()
          local _p _mise_env
          for _p in $path; do
            [[ $_p == /nix/store/*/(bin|sbin) ]] && _nix_store_path+=("$_p") || break
          done
          if _mise_env=$(${miseBin} hook-env --shell-pid $$ -s zsh "$@"); then
            eval "$_mise_env" || print -u2 "mise: hook-env eval failed ($?)"
          else
            print -u2 "mise: hook-env failed ($?)"
          fi
          (( $#_nix_store_path )) && path=($_nix_store_path $path)
        }
        _mise_watch_stamp() {
          local dir=''${PWD:P} f
          local -a found=() watched=() st=() ino=()
          while [[ $dir != / && $dir != $HOME && -n $dir ]]; do
            for f in ${lib.concatMapStringsSep " " (p: ''"$dir/${p}"'') miseConfigRelPaths}; do
              [[ -e $f ]] && found+=("$f")
            done
            [[ -e "$dir/.git/HEAD" ]] && watched+=("$dir/.git/HEAD")
            dir=''${dir:h}
          done
          if (( ! $#found )); then
            REPLY=
            return 0
          fi
          watched=($found $watched)
          for f in ${lib.escapeShellArg globalMiseConfig} "$PWD/.python-version" "$PWD/global.json"; do
            [[ -e $f ]] && watched+=("$f")
          done
          zstat -A st +mtime -- $watched 2>/dev/null
          zstat -A ino +inode -- $watched 2>/dev/null
          REPLY="$PWD|''${(j:,:)watched}|''${(j:,:)st}|''${(j:,:)ino}"
        }
        _mise_guarded_hook() {
          local REPLY
          _mise_watch_stamp
          if [[ -z $REPLY ]]; then
            if [[ -n ''${__MISE_SESSION-} ]]; then
              _mise_hook "$@"
              unset __MISE_WATCH_STAMP __MISE_WATCH_ENV
            fi
            return 0
          fi
          if [[ $REPLY != ''${__MISE_WATCH_STAMP-} || ''${MISE_ENV-} != ''${__MISE_WATCH_ENV-} || -z ''${__MISE_SESSION-} ]]; then
            _mise_hook "$@"
            export __MISE_WATCH_STAMP=$REPLY __MISE_WATCH_ENV=''${MISE_ENV-}
          fi
        }
        EOF
      '';

      # --- [CLAUDE_ENV_INIT]
      claudeEnvSnippet = ''
        # __claude_env_init_loaded
        _c_op=${lib.escapeShellArg secrets.sessionCache}
        if [[ -f $_c_op ]]; then
          { IFS= read -r _; IFS= read -r _c_l2; } <"$_c_op"
          [[ $_c_l2 == "export SESSION_CACHE_STAMP=\"''${SESSION_CACHE_STAMP:-}\"" ]] || source "$_c_op"
          unset _c_l2
        fi
        __nds_unload() {
          [[ -n ''${__NIX_DEVSHELL_UNDO-} ]] && eval "$__NIX_DEVSHELL_UNDO"
          unset __NIX_DEVSHELL_DIR __NIX_DEVSHELL_STAMP __NIX_DEVSHELL_UNDO __NIX_DEVSHELL_ENV_FILE
        }
        __nds_path() {
          local _q
          printf -v _q '%q' "$PATH"
          __NIX_DEVSHELL_UNDO+="PATH=$_q;"
          export PATH="$1:$PATH"
        }
        __nds_var() {
          local _q
          if [[ -v $1 ]]; then
            printf -v _q '%q' "''${!1}"
            __NIX_DEVSHELL_UNDO+="export $1=$_q;"
          else
            __NIX_DEVSHELL_UNDO+="unset $1;"
          fi
          export "$1=$2"
        }
        _c_dir=$PWD _c_flake="" _c_mise=""
        while [[ -n $_c_dir ]]; do
          [[ -z $_c_flake && -f $_c_dir/flake.nix ]] && _c_flake=$_c_dir
          [[ -z $_c_mise && $_c_dir != / && $_c_dir != "$HOME" ]] && for _c_f in ${
            lib.concatMapStringsSep " " (p: ''"$_c_dir/${p}"'') miseConfigRelPaths
          }; do [[ -e $_c_f ]] && { _c_mise=$_c_dir; break; }; done
          [[ $_c_dir == / || $_c_dir == "$HOME" ]] && break
          _c_dir=''${_c_dir%/*}; _c_dir=''${_c_dir:-/}
        done
        [[ $_c_flake == ${lib.escapeShellArg host.flakeRoot} ]] && _c_flake=""
        if [[ -z $_c_flake ]]; then
          [[ -n ''${__NIX_DEVSHELL_DIR-} ]] && __nds_unload
        elif [[ ''${__NIX_DEVSHELL_DIR-} != "$_c_flake" ]] \
          || [[ -n ''${__NIX_DEVSHELL_ENV_FILE-} && ( "$_c_flake/flake.nix" -nt "$__NIX_DEVSHELL_ENV_FILE" || "$_c_flake/flake.lock" -nt "$__NIX_DEVSHELL_ENV_FILE" ) ]]; then
          [[ -n ''${__NIX_DEVSHELL_DIR-} ]] && __nds_unload
          _c_env=$(${nixDevshellEnvBin} "$_c_flake")
          __NIX_DEVSHELL_UNDO=""
          if [[ -n $_c_env && -f $_c_env ]]; then source "$_c_env"; fi
          export __NIX_DEVSHELL_DIR="$_c_flake" __NIX_DEVSHELL_UNDO __NIX_DEVSHELL_ENV_FILE="$_c_env"
        fi
        if [[ -z ''${__MISE_SESSION:-} && -n $_c_mise ]]; then eval "$(${miseBin} hook-env -s bash)"; fi
        unset _c_op _c_dir _c_flake _c_mise _c_f _c_env
      '';
      claudeEnvFile = pkgs.writeText "claude-env-snippet.sh" claudeEnvSnippet;
      claudeEnvInit = pkgs.writeShellApplication {
        name = "claude-env-init";
        runtimeInputs = [ pkgs.gnugrep ];
        text = ''
          [[ -n ''${CLAUDE_ENV_FILE:-} ]] || exit 0
          grep -qsF '__claude_env_init_loaded' "$CLAUDE_ENV_FILE" 2>/dev/null && exit 0
          printf '%s\n' "$(<${claudeEnvFile})" >>"$CLAUDE_ENV_FILE"
        '';
      };
    in
    {
      home.packages = [
        claudeEnvInit
        nixDevshellEnv
      ];

      programs = {
        mise = {
          enable = true;
          package = pkgs.local.mise;
          globalConfig.settings = {
            experimental = true;
            activate_aggressive = true;
            trusted_config_paths = [ "/" ];
            packslip.compinit = false;
            disable_hints = [ "*" ];
            disable_update_warning = true;
            use_versions_host_track = false;
            jobs = 16;
            dotnet.dotnet_root = miseDotnetRoot;
          };
          # dotnet-install rewrites the root's host in place; a fresh inode keeps running hosts intact.
          globalConfig.hooks.preinstall = ''
            if [ -f "${miseDotnetRoot}/dotnet" ]; then
              cp -p "${miseDotnetRoot}/dotnet" "${miseDotnetRoot}/dotnet.next"
              mv -f "${miseDotnetRoot}/dotnet.next" "${miseDotnetRoot}/dotnet"
            fi
          '';
        };

        zsh = {
          envExtra = lib.mkMerge [
            (lib.mkOrder 1050 ''
              if [[ ! -o interactive ]]; then
                source ${nixDevshellGuard}/init.zsh
                _nix_devshell_hook
              fi
            '')
            (lib.mkOrder 1100 ''
              if [[ ! -o interactive ]]; then
                source ${miseGuard}/init.zsh
                _mise_guarded_hook
              fi
            '')
          ];

          initContent = lib.mkMerge [
            (lib.mkOrder zshOrder.nixDevshell ''
              autoload -Uz add-zsh-hook
              source ${nixDevshellGuard}/init.zsh
              add-zsh-hook chpwd _nix_devshell_hook
              add-zsh-hook precmd _nix_devshell_hook
              _nix_devshell_hook
            '')

            (lib.mkOrder zshOrder.mise ''
              autoload -Uz add-zsh-hook
              source ${miseGuard}/init.zsh
              export MISE_SHELL=zsh
              _mise_hook_chpwd() { _mise_guarded_hook --reason chpwd; }
              _mise_hook_precmd() { _mise_guarded_hook --reason precmd; }
              mise() {
                local cmd=''${1-} rc
                command ${miseBin} "$@"
                rc=$?
                case "$cmd" in
                  use|install|i|uninstall|un|upgrade|up|set|unset|trust|prune|reshim|link|settings|config|cfg|edit|sync|plugins|plugin)
                    if [[ " $* " != *" --help "* && " $* " != *" -h "* ]]; then
                      unset __MISE_WATCH_STAMP
                      _mise_guarded_hook --force
                    fi
                    ;;
                esac
                return $rc
              }
              add-zsh-hook chpwd _mise_hook_chpwd
              add-zsh-hook precmd _mise_hook_precmd
              _mise_guarded_hook
            '')
          ];
        };
      };
    };
}
