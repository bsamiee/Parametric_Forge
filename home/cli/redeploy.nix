{
  host,
  lib,
  osConfig,
  pkgs,
  ...
}:
let
  brew = "${osConfig.homebrew.prefix}/bin/brew";
  brewfile = "/etc/homebrew/Brewfile";
  greedyCasks =
    osConfig.homebrew.casks |> lib.filter (cask: cask.greedy == true) |> map (cask: cask.name);
  relaunchApp = pkgs.writeShellScript "redeploy-relaunch-app" ''
    /usr/bin/osascript -e 'on run argv' -e 'quit application (item 1 of argv)' -e 'end run' "$1" \
      && /usr/bin/caffeinate -w "$2" \
      && /usr/bin/open "$1"
  '';
  redeploy = pkgs.writeShellApplication {
    name = "redeploy";
    runtimeInputs = [
      pkgs.jq
      pkgs.nh
    ];
    text = ''
      shopt -s nullglob

      default_flake=${lib.escapeShellArg host.flakeRoot}
      export NH_FLAKE="''${NH_FLAKE:-$default_flake}"
      export NH_ELEVATION_STRATEGY="''${NH_ELEVATION_STRATEGY:-passwordless}"

      cdhash() {
        local out line
        out=''${ /usr/bin/codesign -dvvv "$1" 2>&1; } || return 1
        while IFS= read -r line; do
          [[ $line == CDHash=* ]] && { REPLY=$line; return 0; }
        done <<<"$out"
        return 1
      }

      declare -A ppid_of=() comm_pids=() comm_multi=() protected_pids=()
      mark_ancestors() {
        local cur=$1
        while ((cur > 1)) && [[ ! -v protected_pids[$cur] ]]; do
          protected_pids[$cur]=1
          cur=''${ppid_of[$cur]:-0}
        done
      }

      run_upgrade() {
        local brew_installed kind val pid ppid comm args exe app app_name running disk
        local -a brew_prune=() stale_candidates=()

        ${lib.escapeShellArg brew} update --quiet
        ${lib.escapeShellArg brew} bundle install --upgrade --file=${lib.escapeShellArg brewfile}
        brew_installed=''${ ${lib.escapeShellArg brew} info --json=v2 --installed; }

        while IFS=$'\t' read -r kind val; do
          case $kind in
            prune) brew_prune+=("$val") ;;
            app) stale_candidates+=("$val") ;;
          esac
        done < <(
          jq -r --argjson greedy ${lib.escapeShellArg (builtins.toJSON greedyCasks)} '
            ([(.formulae[] | [(.tap // empty), .name]),
              (.casks[] | select(.version != "latest") | [(.tap // empty), .token])]
              | map(join("/")) | unique[] | ["prune", .]),
            (.casks[]
              | select((.auto_updates != true and .version != "latest")
                  or (.full_token | IN($greedy[])))
              | .artifacts[] | select(has("app")) | ["app", .target])
            | @tsv
          ' <<<"$brew_installed"
        )
        ((''${#brew_prune[@]} == 0)) || ${lib.escapeShellArg brew} cleanup --prune=all "''${brew_prune[@]}"

        ppid_of=() comm_pids=() comm_multi=() protected_pids=()
        while read -r pid ppid comm; do
          [[ -n $pid && -n $comm ]] || continue
          ppid_of[$pid]=$ppid
          [[ -v comm_pids[$comm] ]] && comm_multi[$comm]=1 || comm_pids[$comm]=$pid
        done < <(/bin/ps -axo pid=,ppid=,comm=)

        mark_ancestors "$$"
        [[ ''${WEZTERM_UNIX_SOCKET:-} =~ gui-sock-([0-9]+)$ ]] && mark_ancestors "''${BASH_REMATCH[1]}"
        [[ -z ''${ZELLIJ_SESSION_NAME:-} ]] || while read -r pid ppid args; do
          exe=''${args%% *}
          ((ppid > 1)) && [[ ($exe == zellij || $exe == */zellij) && $args != *--server* && $args == *" $ZELLIJ_SESSION_NAME" ]] && mark_ancestors "$pid"
        done < <(/bin/ps -axo pid=,ppid=,args=)

        for app in "''${stale_candidates[@]}"; do
          exe=''${ /usr/bin/plutil -extract CFBundleExecutable raw "$app/Contents/Info.plist" 2>/dev/null; } || continue
          comm="$app/Contents/MacOS/$exe"
          [[ -v comm_pids[$comm] ]] || continue
          [[ -v comm_multi[$comm] ]] && { printf 'skipping %s: more than one process runs it\n' "$app" >&2; continue; }
          pid=''${comm_pids[$comm]}
          cdhash "$pid" || continue
          running=$REPLY
          cdhash "$app" || continue
          disk=$REPLY
          [[ $running == "$disk" ]] && continue
          if [[ -v protected_pids[$pid] ]]; then
            app_name=''${app##*/}
            printf 'notice: %s (pid %s) was upgraded and hosts this session; restart it manually when ready\n' "$app_name" "$pid" >&2
            /usr/bin/osascript \
              -e 'on run argv' \
              -e 'display notification (item 1 of argv) with title "redeploy upgrade"' \
              -e 'end run' \
              "$app_name was upgraded; restart it manually when ready." >/dev/null 2>&1 || true
            continue
          fi
          printf 'restarting %s: its running code no longer matches its bundle\n' "$app" >&2
          /usr/bin/nohup ${relaunchApp} "$app" "$pid" >/dev/null 2>&1 &
        done
      }

      case "''${1:-}" in
        build | repl)
          cmd=$1
          shift
          exec nh darwin "$cmd" -H ${lib.escapeShellArg host.name} "$@"
          ;;
        switch)
          shift
          upgrade=0 passthrough=0 nh_args=()
          for arg in "$@"; do
            case "$passthrough:$arg" in
              0:--) passthrough=1; nh_args+=("$arg") ;;
              0:--upgrade) upgrade=1 ;;
              *) nh_args+=("$arg") ;;
            esac
          done
          ((upgrade)) || exec nh darwin switch -H ${lib.escapeShellArg host.name} "''${nh_args[@]}"
          nh darwin switch -H ${lib.escapeShellArg host.name} "''${nh_args[@]}"
          [[ -x $0 ]] && exec "$0" upgrade
          run_upgrade
          ;;
        upgrade)
          (($# == 1)) || { printf 'usage: redeploy upgrade\n' >&2; exit 2; }
          run_upgrade
          ;;
        -h | --help)
          printf 'usage: redeploy build [nh args] | switch [--upgrade] [nh args] | repl [nh args] | upgrade\n'
          ;;
        *)
          printf 'usage: redeploy build [nh args] | switch [--upgrade] [nh args] | repl [nh args] | upgrade\n' >&2
          exit 2
          ;;
      esac
    '';
  };
in
{
  home.packages = [ redeploy ];
}
