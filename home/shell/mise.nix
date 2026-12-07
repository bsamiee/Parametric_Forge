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
  mise = lib.getExe config.programs.mise.package;
  globalConfigFile = "${config.xdg.configHome}/mise/config.toml";
  miseHooksFile = pkgs.writeText "mise-hooks.zsh" ''
    _mise_hook() {
      local -a _nix_store_path=()
      local _p _mise_env
      for _p in $path; do
        [[ $_p == /nix/store/*/(bin|sbin) ]] && _nix_store_path+=("$_p") || break
      done
      if _mise_env=$(${mise} hook-env --shell-pid $$ -s zsh "$@"); then
        eval "$_mise_env" || print -u2 "mise: hook-env eval failed ($?)"
      else
        print -u2 "mise: hook-env failed ($?)"
      fi
      if (( $#_nix_store_path )); then
        path=($_nix_store_path $path)
      fi
    }
    zmodload -F zsh/stat b:zstat
    _mise_watch_stamp() {
      local -a existing st ino
      local f dir=$PWD
      for f in ${lib.escapeShellArg globalConfigFile} \
        "$PWD"/mise.toml "$PWD"/mise.local.toml "$PWD"/.mise.toml "$PWD"/.mise.local.toml \
        "$PWD"/.config/mise.toml "$PWD"/.config/mise.local.toml \
        "$PWD"/.config/mise/config.toml "$PWD"/.config/mise/config.local.toml \
        "$PWD"/.python-version "$PWD"/global.json "$PWD"/.git/HEAD; do
        [[ -e $f ]] && existing+=("$f")
      done
      while [[ $dir != / && $dir != $HOME && -n $dir ]]; do
        dir=''${dir:h}
        for f in "$dir"/mise.toml "$dir"/mise.local.toml "$dir"/.config/mise.toml "$dir"/.config/mise.local.toml "$dir"/.git/HEAD; do
          [[ -e $f ]] && existing+=("$f")
        done
      done
      if (( $#existing )); then
        zstat -A st +mtime -- $existing 2>/dev/null
        zstat -A ino +inode -- $existing 2>/dev/null
        REPLY="''${(j:,:)existing}|''${(j:,:)st}|''${(j:,:)ino}"
      else
        REPLY=
      fi
    }
    _mise_watch_refresh() {
      local REPLY
      _mise_watch_stamp
      typeset -g __MISE_WATCH_STAMP=$REPLY __MISE_WATCH_ENV=''${MISE_ENV-}
    }
    _mise_hook_precmd() {
      if [[ ''${__MISE_ZSH_CHPWD_RAN:-0} == 1 ]]; then
        __MISE_ZSH_CHPWD_RAN=0
        return
      fi
      local REPLY
      _mise_watch_stamp
      if [[ $REPLY != ''${__MISE_WATCH_STAMP-} || ''${MISE_ENV-} != ''${__MISE_WATCH_ENV-} ]]; then
        __MISE_WATCH_STAMP=$REPLY
        __MISE_WATCH_ENV=''${MISE_ENV-}
        _mise_hook --reason precmd
      fi
    }
    _mise_hook_chpwd() {
      __MISE_ZSH_CHPWD_RAN=1
      _mise_hook --reason chpwd
      _mise_watch_refresh
    }
    add-zsh-hook precmd _mise_hook_precmd
    add-zsh-hook chpwd _mise_hook_chpwd

    if [[ -n ''${__MISE_SESSION-} ]]; then
      _mise_hook
    else
      _mise_hook --force
    fi
    _mise_watch_refresh
  '';
  miseInit = zshInit "mise-init" { } ''
    HOME=$TMPDIR ${mise} activate zsh > raw.zsh
    awk '!/^export (__MISE_ORIG_PATH|PATH)=/' raw.zsh > $out/init.zsh
    ! grep -qF "$TMPDIR" $out/init.zsh

    substituteInPlace $out/init.zsh \
      --replace-fail \
        '  command ${mise} "$command" "$@"' \
        '  local _mise_rc
      command ${mise} "$command" "$@"
      _mise_rc=$?
      case "$command" in
      use|install|i|uninstall|un|upgrade|up|set|unset|trust|prune|reshim|link|settings|config|cfg|edit|sync|plugins|plugin)
        if [[ -n ''${MISE_SHELL-} && " $@ " != *" --help "* && " $@ " != *" -h "* ]]; then
          _mise_hook --force
          _mise_watch_refresh
        fi
        ;;
      esac
      return $_mise_rc' \
      --replace-fail \
        '    [ -n "$(declare -f command_not_found_handler)" ] && eval "''${$(declare -f command_not_found_handler)/command_not_found_handler/_command_not_found_handler}"' \
        '    zmodload -F zsh/parameter p:functions
        (( $+functions[command_not_found_handler] )) && functions[_command_not_found_handler]=$functions[command_not_found_handler]' \
      --replace-fail \
        '        elif [ -n "$(declare -f _command_not_found_handler)" ]; then' \
        '        elif (( $+functions[_command_not_found_handler] )); then'

    awk -v replFile=${lib.escapeShellArg miseHooksFile} '
      /^_mise_hook\(\)/ {
        skipping = 1
        found = 1
        while ((getline line < replFile) > 0) print line
        close(replFile)
        next
      }
      skipping && /^export __MISE_ZSH_ACTIVATE_ENV=/ { skipping = 0; next }
      !skipping { print }
      END { if (!found || skipping) exit 1 }
    ' $out/init.zsh > $out/init.zsh.next
    mv $out/init.zsh.next $out/init.zsh
  '';
in
{
  programs.mise = {
    enable = true;
    package = pkgs.local.mise;
    globalConfig = {
      settings = {
        experimental = true;
        activate_aggressive = true;
        trusted_config_paths = [ "/" ];
        shims.fallback_to_installed = true;
        packslip.compinit = false;
        disable_hints = [ "*" ];
        disable_update_warning = true;
        use_versions_host_track = false;
        jobs = 16;
        dotnet.dotnet_root = dotnetRoot;
      };
      hooks.preinstall = ''
        if [ -f "${dotnetRoot}/dotnet" ]; then
          cp -p "${dotnetRoot}/dotnet" "${dotnetRoot}/dotnet.next"
          mv -f "${dotnetRoot}/dotnet.next" "${dotnetRoot}/dotnet"
        fi
      '';
    };
  };

  # --- [ZSH_INIT]
  programs.zsh = {
    envExtra = lib.mkOrder 1100 ''
      if [[ ! -o interactive ]]; then
        () {
          local -a _nix_store_path=()
          local _p _mise_env
          for _p in $path; do
            [[ $_p == /nix/store/*/(bin|sbin) ]] && _nix_store_path+=("$_p") || break
          done
          if _mise_env=$(${mise} hook-env -s zsh); then
            eval "$_mise_env" || print -u2 "zsh: mise hook-env eval failed ($?)"
          else
            print -u2 "zsh: mise hook-env failed ($?)"
          fi
          if (( $#_nix_store_path )); then
            path=($_nix_store_path $path)
          fi
        }
      fi
    '';
    initContent = lib.mkOrder zshOrder.mise ''
      source ${miseInit}/init.zsh
    '';
  };
}
