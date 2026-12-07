{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      zshInit,
      zshOrder,
      ...
    }:
    let
      # --- [PATHS] ----------------------------------------------------------------------
      # mise installs lock-pinned SDKs into this root; left unset, mise falls back to the
      # session DOTNET_ROOT, which names the read-only Nix SDK and refuses every install.
      miseDotnetRoot = "${config.xdg.dataHome}/mise/dotnet-root";
      miseBin = lib.getExe config.programs.mise.package;
      globalMiseConfig = "${config.xdg.configHome}/mise/config.toml";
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

      # --- [QUARANTINE_GUARD] -----------------------------------------------------------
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
    in
    {
      programs = {
        # --- [MISE] ---------------------------------------------------------------------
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

        # --- [ZSH_HOOKS] ----------------------------------------------------------------
        zsh = {
          envExtra = lib.mkOrder 1100 ''
            if [[ ! -o interactive ]]; then
              source ${miseGuard}/init.zsh
              _mise_guarded_hook
            fi
          '';

          initContent = lib.mkOrder zshOrder.mise ''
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
          '';
        };
      };
    };
}
