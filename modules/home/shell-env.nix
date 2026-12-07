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
      inherit (osConfig.local.env) dotnetRoot;
      inherit (config.local) host secrets;
      direnvBin = lib.getExe config.programs.direnv.package;
      miseBin = lib.getExe config.programs.mise.package;
      globalMiseConfig = "${config.xdg.configHome}/mise/config.toml";

      # --- [DIRENV_GUARD]
      direnvGuard = zshInit "direnv-guard" { } ''
        cat <<'EOF' > $out/init.zsh
        zmodload -F zsh/stat b:zstat
        _direnv_guarded_hook() {
          local dir=''${PWD:P} found="" f
          local -a watched=() st=() ino=()
          while [[ -n $dir ]]; do
            if [[ -f "$dir/.envrc" ]]; then
              found=$dir
              break
            fi
            [[ $dir == / || $dir == $HOME ]] && break
            dir=''${dir:h}
          done
          if [[ -z $found ]]; then
            if [[ -n ''${DIRENV_DIR-} ]]; then
              eval "$(${direnvBin} export zsh)"
              unset __DIRENV_WATCH_STAMP
            fi
            return 0
          fi
          for f in "$found/.envrc" "$found/flake.nix" "$found/flake.lock"; do
            [[ -e $f ]] && watched+=("$f")
          done
          zstat -A st +mtime -- $watched 2>/dev/null
          zstat -A ino +inode -- $watched 2>/dev/null
          local stamp="$found|''${(j:,:)watched}|''${(j:,:)st}|''${(j:,:)ino}"
          if [[ ''${DIRENV_DIR-} != "-$found" || $stamp != ''${__DIRENV_WATCH_STAMP-} ]]; then
            eval "$(${direnvBin} export zsh)"
            export __DIRENV_WATCH_STAMP=$stamp
          fi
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
            for f in "$dir"/mise.toml "$dir"/mise.local.toml "$dir"/.mise.toml "$dir"/.mise.local.toml \
              "$dir"/.config/mise.toml "$dir"/.config/mise.local.toml \
              "$dir"/.config/mise/config.toml "$dir"/.config/mise/config.local.toml; do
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
        _c_dir=$PWD _c_envrc="" _c_mise=""
        while [[ -n $_c_dir ]]; do
          [[ -z $_c_envrc && -f $_c_dir/.envrc ]] && _c_envrc=$_c_dir
          [[ -z $_c_mise && $_c_dir != / && $_c_dir != "$HOME" ]] && for _c_f in "$_c_dir/mise.toml" "$_c_dir/.mise.toml" "$_c_dir/.config/mise.toml" "$_c_dir/.config/mise/config.toml"; do [[ -e $_c_f ]] && { _c_mise=$_c_dir; break; }; done
          [[ $_c_dir == / || $_c_dir == "$HOME" ]] && break
          _c_dir=''${_c_dir%/*}; _c_dir=''${_c_dir:-/}
        done
        if [[ -n $_c_envrc && ''${DIRENV_DIR:-} != "-$_c_envrc" ]] || [[ -z $_c_envrc && -n ''${DIRENV_DIR:-} ]]; then eval "$(${direnvBin} export bash)"; fi
        if [[ -z ''${__MISE_SESSION:-} && -n $_c_mise ]]; then eval "$(${miseBin} hook-env -s bash)"; fi
        unset _c_op _c_dir _c_envrc _c_mise _c_f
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
      home.packages = [ claudeEnvInit ];

      programs = {
        direnv = {
          enable = true;
          silent = true;
          enableGitIntegration = true;
          config = {
            global = {
              hide_env_diff = true;
              warn_timeout = "30s";
            };
            whitelist.prefix = [ host.devRoot ];
          };
        };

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
            dotnet.dotnet_root = dotnetRoot;
          };
        };

        zsh = {
          envExtra = lib.mkMerge [
            (lib.mkOrder 1050 ''
              if [[ ! -o interactive ]]; then
                source ${direnvGuard}/init.zsh
                _direnv_guarded_hook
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
            (lib.mkOrder zshOrder.direnv ''
              autoload -Uz add-zsh-hook
              source ${direnvGuard}/init.zsh
              add-zsh-hook chpwd _direnv_guarded_hook
              add-zsh-hook precmd _direnv_guarded_hook
              _direnv_guarded_hook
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
