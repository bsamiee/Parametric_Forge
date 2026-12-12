{
  flake.modules.homeManager = {

    # --- [BASE] -------------------------------------------------------------------------

    base =
      {
        config,
        lib,
        pkgs,
        zshCompiled,
        zshOrder,
        ...
      }:
      let

        # --- [PATHS]

        miseBin = lib.getExe config.programs.mise.package;
        leadPattern = lib.concatStringsSep "|" (
          lib.unique config.local.shell.prependPath ++ [ "/nix/store/*/(bin|sbin)" ]
        );

        # --- [ZSH_GUARD]

        miseGuard = zshCompiled (
          pkgs.writeTextFile {
            name = "mise-guard";
            destination = "/init.zsh";
            text = ''
              zmodload -F zsh/stat b:zstat
              _mise_hook() {
                setopt local_options extended_glob
                local -a lead=(''${path[1,''${path[(i)^(${leadPattern})]}-1]})
                local _mise_env
                if _mise_env=$(${miseBin} hook-env --shell-pid $$ -s zsh "$@"); then
                  eval "$_mise_env" || print -u2 "mise: hook-env eval failed ($?)"
                else
                  print -u2 "mise: hook-env failed ($?)"
                fi
                path=($lead $path)
              }
              _mise_watch_stamp() {
                local dir=''${PWD:P}
                local -a found=() watched=() st=() ino=()
                while [[ $dir != / && $dir != $HOME ]]; do
                  found+=(${lib.concatMapStringsSep " " (glob: "$dir/${glob}(N)") config.local.mise.configGlobs})
                  watched+=($dir/.git/HEAD(N))
                  dir=''${dir:h}
                done
                if (( ! $#found )); then
                  REPLY=
                  return 0
                fi
                watched=($found $watched ${lib.escapeShellArg "${config.xdg.configHome}/mise/config.toml"}(N))
                zstat -A st +mtime -- $watched 2>/dev/null
                zstat -A ino +inode -- $watched 2>/dev/null
                REPLY="$PWD|''${(j:,:)watched}|''${(j:,:)st}|''${(j:,:)ino}"
              }
              _mise_guarded_hook() {
                if [[ -n ''${_FLAKENV_ACTIVE_DIR-} || -n ''${IN_NIX_SHELL-} ]]; then
                  if [[ -n ''${__MISE_SESSION-} ]]; then
                    _mise_hook "$@"
                    unset __MISE_SESSION __MISE_DIFF __MISE_WATCH_STAMP __MISE_WATCH_ENV
                  fi
                  return 0
                fi
                local REPLY
                _mise_watch_stamp
                if [[ -z $REPLY ]]; then
                  if [[ -n ''${__MISE_SESSION-} ]]; then
                    _mise_hook "$@"
                    unset __MISE_SESSION __MISE_DIFF __MISE_WATCH_STAMP __MISE_WATCH_ENV
                  fi
                  return 0
                fi
                if [[ $REPLY != ''${__MISE_WATCH_STAMP-} || ''${MISE_ENV-} != ''${__MISE_WATCH_ENV-} || -z ''${__MISE_SESSION-} ]]; then
                  _mise_hook "$@"
                  export __MISE_WATCH_STAMP=$REPLY __MISE_WATCH_ENV=''${MISE_ENV-}
                fi
              }
            '';
          }
        );
      in
      {

        # --- [OPTIONS]

        options.local.mise.configGlobs = lib.mkOption {
          readOnly = true;
          type = lib.types.listOf lib.types.str;
          default = [
            "{,.}mise{,.*}.toml"
            ".config/mise{,.*}.toml"
            ".config/mise/config{,.*}.toml"
          ];
        };

        # --- [DEFINITIONS]

        config.local.shell.scrubPathPatterns = [ "${config.xdg.dataHome}/mise/shims" ];

        config.local.redeploy.cleaners.mise = {
          tier = "deep";
          command = "${miseBin} cache clear";
        };

        # --- [MISE]

        config.programs.mise =
          let
            miseDotnetRoot = "${config.xdg.dataHome}/mise/dotnet-root";
          in
          {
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
              # Without it mise installs into DOTNET_ROOT, the read-only Nix SDK
              dotnet.dotnet_root = miseDotnetRoot;
            };
            # Running dotnet hosts keep the old inode when dotnet-install rewrites the file in place
            globalConfig.hooks.preinstall = ''
              if [ -f "${miseDotnetRoot}/dotnet" ]; then
                cp -p "${miseDotnetRoot}/dotnet" "${miseDotnetRoot}/dotnet.next"
                mv -f "${miseDotnetRoot}/dotnet.next" "${miseDotnetRoot}/dotnet"
              fi
            '';
          };

        # --- [ZSH_INIT]

        config.programs.zsh = {
          envExtra = lib.mkOrder zshOrder.env.mise ''
            source ${miseGuard}/init.zsh
            [[ -o interactive ]] || _mise_guarded_hook
          '';

          initContent = lib.mkOrder zshOrder.mise ''
            autoload -Uz add-zsh-hook
            export MISE_SHELL=zsh
            _mise_hook_chpwd() { _mise_guarded_hook --reason chpwd; }
            _mise_hook_precmd() { _mise_guarded_hook --reason precmd; }
            mise() {
              if [[ ''${1-} == (shell|sh) && " $* " != *" -h "* && " $* " != *" --help "* ]]; then
                eval "$(command ${miseBin} "$@")"
              else
                command ${miseBin} "$@"
              fi
              local rc=$?
              unset __MISE_WATCH_STAMP
              _mise_guarded_hook --force
              return $rc
            }
            add-zsh-hook chpwd _mise_hook_chpwd
            add-zsh-hook precmd _mise_hook_precmd
            _mise_guarded_hook
          '';
        };
      };

    # --- [DEV] --------------------------------------------------------------------------

    dev =
      { config, lib, ... }:
      let
        prependPath = lib.unique config.local.shell.prependPath;
      in
      {

        # --- [DEFINITIONS]

        # Agent shells run hook-env below a mise config and once more after leaving its project
        local.agentEnv = ''
          if [[ -z "''${_FLAKENV_ACTIVE_DIR-}" ]]; then
            __mise_project() {
              local dir="$PWD" f
              while [[ -n "$dir" && "$dir" != "''${HOME-}" ]]; do
                for f in ${
                  lib.concatMapStringsSep " " (glob: ''"$dir"/${glob}'') config.local.mise.configGlobs
                }; do
                  [[ -e "$f" ]] && return 0
                done
                dir=''${dir%/*}
              done
              return 1
            }
            if [[ -n "''${__MISE_SESSION-}" ]] || __mise_project; then
              eval "$(${lib.getExe config.programs.mise.package} hook-env -s bash)"
            fi
            unset -f __mise_project
            ${lib.optionalString (prependPath != [ ]) ''
              _pp_new=${lib.escapeShellArg (lib.concatStringsSep ":" prependPath)}
              IFS=: read -ra _pp_parts <<<"$PATH"
              for _pp_entry in "''${_pp_parts[@]}"; do
                case "$_pp_entry" in
                  "" | ${lib.concatMapStringsSep " | " lib.escapeShellArg prependPath}) ;;
                  *) _pp_new+=":$_pp_entry" ;;
                esac
              done
              PATH="$_pp_new"
              unset _pp_new _pp_parts _pp_entry
            ''}
          fi
        '';
      };
  };
}
