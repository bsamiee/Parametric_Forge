{ config, ... }:
let
  inherit (config.local.lib) mkUserService;
in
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
      inherit (pkgs.stdenv.hostPlatform) isDarwin isLinux;
      inherit (osConfig.local) env;
      inherit (config.local) secrets;
      pgrepBin = if isDarwin then "/usr/bin/pgrep" else lib.getExe' pkgs.procps "pgrep";
      zellijCacheDir =
        if isDarwin then
          "${config.home.homeDirectory}/Library/Caches/org.Zellij-Contributors.Zellij"
        else
          "${config.xdg.cacheHome}/zellij";
      protectedCaches = [
        "fontconfig"
        "aube"
        "huggingface"
        "nix"
        "nix-devshell"
        "codex-runtimes"
        "vcpkg"
      ];
      pruneExpr = lib.concatMapStringsSep " -o " (name: ''-path "$cache_home/${name}"'') protectedCaches;
      excludeExpr = lib.concatMapStringsSep " \\\n              " (
        name: ''! -path "$cache_home/${name}" ! -path "$cache_home/${name}/*"''
      ) protectedCaches;

      dirRows = {
        "700" = [
          "${config.home.homeDirectory}/.ssh"
          "${config.home.homeDirectory}/.ssh/sockets"
          "${config.xdg.configHome}/op"
          "${config.xdg.stateHome}/op"
        ]
        ++ lib.optional isDarwin "${config.home.homeDirectory}/Library/LaunchAgents";
        "755" = [
          "${config.home.homeDirectory}/.local/bin"
          "${config.xdg.cacheHome}/ab-av1"
          "${config.xdg.cacheHome}/dylint/drivers"
          "${config.xdg.cacheHome}/parallel"
          "${config.xdg.cacheHome}/zsh"
          "${config.xdg.stateHome}/bash"
          "${config.xdg.stateHome}/sqlite"
        ];
      };

      workstationMaintenance = pkgs.writeShellApplication {
        name = "workstation-maintenance";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.findutils
          pkgs.git
          pkgs.jdupes
          pkgs.local.mise
          pkgs.openssh
          pkgs.pnpm
          pkgs.tlrc
          pkgs.uv
        ]
        ++ lib.optionals isLinux [
          pkgs.iproute2
          pkgs.procps
        ];
        text = ''
          shopt -s nullglob
          printf '[%(%Y-%m-%dT%H:%M:%S%z)T] workstation-maintenance: start\n' -1
          status=0
          force_weekly=0
          [[ ''${1:-} == --weekly || ''${1:-} == --all ]] && force_weekly=1

          home_dir=${lib.escapeShellArg config.home.homeDirectory}
          config_home=${lib.escapeShellArg config.xdg.configHome}
          cache_home=${lib.escapeShellArg config.xdg.cacheHome}
          data_home=${lib.escapeShellArg config.xdg.dataHome}
          state_home=${lib.escapeShellArg config.xdg.stateHome}
          ${
            if isDarwin then
              ''
                tmp_dir=''${TMPDIR:-''${ /usr/bin/getconf DARWIN_USER_TEMP_DIR 2>/dev/null || printf /tmp; }}
              ''
            else
              ''
                tmp_dir=''${TMPDIR:-/tmp}
              ''
          }
          tmp_dir=''${tmp_dir%/}

          prune_dir() {
            local dir=$1 days=$2
            [[ -d $dir ]] || return 0
            find "$dir" -mindepth 1 -type f -mtime "+$days" -delete || status=$?
            find "$dir" -depth -mindepth 1 -type d -empty -delete || status=$?
          }

          # --- [DAILY_SWEEP]
          eval_cache="$cache_home/nix/eval-cache-v6"
          if [[ -d $eval_cache ]]; then
            find "$eval_cache" -name '*.sqlite*' -mtime +14 -delete || status=$?
          fi
          prune_dir "$cache_home/nix/fetcher-locks" 14

          tarball_cache="$cache_home/nix/tarball-cache-v2"
          if [[ -d "$tarball_cache/objects/pack" ]]; then
            git -C "$tarball_cache" multi-pack-index write \
              && git -C "$tarball_cache" multi-pack-index repack \
              && git -C "$tarball_cache" multi-pack-index expire \
              || status=$?
          fi

          uv cache prune --ci || status=$?
          prune_dir "$cache_home/npm" 14

          pnpm_store="$data_home/pnpm/store"
          if [[ -d $pnpm_store ]]; then
            pnpm store prune --config.store-dir="$pnpm_store" --reporter=silent || status=$?
          fi
          prune_dir "$cache_home/pnpm/v12" 14
          prune_dir "$cache_home/pnpm/dlx" 14
          prune_dir "$state_home/atuin/logs" 14

          # --- [SOCKET_AND_SESSION_HYGIENE]
          declare -A open_socks=()
          add_open_sock() {
            local path=$1 real
            [[ $path == /* ]] || return 0
            open_socks["$path"]=1
            if real=''${ realpath "$path" 2>/dev/null; } && [[ -n $real ]]; then
              open_socks["$real"]=1
            fi
          }
          is_sock_open() {
            local path=$1 real
            [[ -v open_socks[$path] ]] && return 0
            real=''${ realpath "$path" 2>/dev/null; } && [[ -n $real && -v open_socks[$real] ]]
          }
          ${
            if isDarwin then
              ''
                if [[ -x /usr/sbin/lsof ]]; then
                  while IFS= read -r line; do
                    [[ $line == n/* ]] && add_open_sock "''${line#n}"
                  done < <(/usr/sbin/lsof -F n -U 2>/dev/null || true)
                fi
              ''
            else
              ''
                while read -r _ _ _ _ sock _; do
                  [[ $sock == /* ]] && add_open_sock "$sock"
                done < <(ss -xlH 2>/dev/null || true)
              ''
          }

          wezterm_dir="$data_home/wezterm"
          if [[ -d $wezterm_dir ]]; then
            default_sock=''${ readlink "$wezterm_dir/default-org.wezfurlong.wezterm" 2>/dev/null || true; }
            if ((''${#open_socks[@]} > 0)); then
              while IFS= read -r sock; do
                base=''${sock##*/}
                if [[ $sock != "$default_sock" && $base =~ ^gui-sock-([0-9]+)$ ]] \
                  && ! is_sock_open "$sock" \
                  && ! kill -0 "''${BASH_REMATCH[1]}" 2>/dev/null; then
                  rm -f -- "$sock" || status=$?
                fi
              done < <(find "$wezterm_dir" -maxdepth 1 -type s -name 'gui-sock-*' -mtime +1)
            fi
            while IFS= read -r log_file; do
              base=''${log_file##*/}
              if [[ $base =~ -([0-9]+)\.txt$ ]] && ! kill -0 "''${BASH_REMATCH[1]}" 2>/dev/null; then
                rm -f -- "$log_file" || status=$?
              fi
            done < <(find "$wezterm_dir" -maxdepth 1 -type f -name 'wezterm*-log-*.txt' -mtime +1)
            if [[ -f "$wezterm_dir/pid" && -n ''${ find "$wezterm_dir/pid" -mtime +1 -print -quit; } ]]; then
              wez_pid=$(<"$wezterm_dir/pid")
              if [[ $wez_pid =~ ^[0-9]+$ ]] && ! kill -0 "$wez_pid" 2>/dev/null; then
                rm -f -- "$wezterm_dir/pid" "$wezterm_dir/log" || status=$?
              fi
            fi
          fi

          zellij_sock_dirs=("$tmp_dir/zellij-$UID/contract_version_1")
          ${lib.optionalString isLinux ''
            [[ -z ''${XDG_RUNTIME_DIR:-} ]] || zellij_sock_dirs+=("''${XDG_RUNTIME_DIR%/}/zellij/contract_version_1")
          ''}
          if ((''${#open_socks[@]} > 0)); then
            for sock_dir in "''${zellij_sock_dirs[@]}"; do
              [[ -d $sock_dir ]] || continue
              while IFS= read -r sock; do
                if ! is_sock_open "$sock"; then
                  base=''${sock##*/}
                  rm -f -- "$sock" "$sock_dir/.$base.lock" || status=$?
                fi
              done < <(find "$sock_dir" -maxdepth 1 -type s -mtime +1)
            done
          fi

          zellij_log="$tmp_dir/zellij-$UID/zellij-log/zellij.log"
          if [[ -f $zellij_log ]]; then
            log_bytes=''${ stat -c %s "$zellij_log" 2>/dev/null || printf 0; }
            if ((log_bytes > 5242880)); then
              tmp_log=''${ mktemp "$zellij_log.XXXXXX"; }
              if ! { tail -n 1000 "$zellij_log" >"$tmp_log" && mv -f "$tmp_log" "$zellij_log"; }; then
                status=$?
                rm -f -- "$tmp_log"
              fi
            fi
          fi

          zellij_cache=${lib.escapeShellArg zellijCacheDir}
          if [[ -d $zellij_cache ]]; then
            for session_dir in "$zellij_cache"/*; do
              [[ -d $session_dir && ! -L $session_dir ]] || continue
              base=''${session_dir##*/}
              if [[ $base =~ ^[0-9a-f]{8}-([0-9a-f]{4}-){3}[0-9a-f]{12}$ ]] \
                && [[ -z ''${ find "$session_dir" -mtime -14 -print -quit; } ]]; then
                rm -rf -- "$session_dir" || status=$?
              fi
            done
          fi

          ssh_sock_dir="$home_dir/.ssh/sockets"
          if [[ -d $ssh_sock_dir ]]; then
            while IFS= read -r sock; do
              if ! ssh -O check -S "$sock" _ >/dev/null 2>&1; then
                rm -f -- "$sock" || status=$?
              fi
            done < <(find "$ssh_sock_dir" -maxdepth 1 -type s -mtime +1)
          fi

          blender_debug="$tmp_dir/blender-debug"
          if [[ -d $blender_debug ]]; then
            while IFS= read -r dbg_file; do
              base=''${dbg_file##*/}
              if [[ $base =~ ^([0-9]+)\.(json|stacks)$ ]] && ! kill -0 "''${BASH_REMATCH[1]}" 2>/dev/null; then
                rm -f -- "$dbg_file" || status=$?
              fi
            done < <(find "$blender_debug" -maxdepth 1 -type f \( -name '*.json' -o -name '*.stacks' \) -mtime +1)
          fi

          rom_csv="$state_home/rom/build-reports-v1.csv"
          if [[ -f $rom_csv ]]; then
            rom_lines=''${ wc -l <"$rom_csv"; }
            if ((rom_lines > 5000)); then
              tmp_csv=''${ mktemp "$rom_csv.XXXXXX"; }
              if ! { { head -n 1 "$rom_csv" && tail -n 2000 "$rom_csv"; } >"$tmp_csv" && mv -f "$tmp_csv" "$rom_csv"; }; then
                status=$?
                rm -f -- "$tmp_csv"
              fi
            fi
          fi

          if [[ -d $cache_home ]]; then
            # Prune broken symlinks and empty orphan dirs under ~/.cache (excluding protected caches)
            find "$cache_home" -mindepth 1 \
              \( ${pruneExpr} \) -prune -o \
              -type l ! -exec test -e {} \; -delete || status=$?
            find "$cache_home" -depth -mindepth 1 \
              ${excludeExpr} \
              -type d -empty -delete || status=$?
          fi

          # --- [WEEKLY_SUNDAY_SWEEP]
          printf -v dow '%(%u)T' -1
          if ((dow == 7 || force_weekly)); then
            mise cache clear || status=$?

            conda_clang_dirs=("$data_home"/mise/installs/conda-clang*)
            if ((''${#conda_clang_dirs[@]} > 0)); then
              jdupes -r -q --dedupe "''${conda_clang_dirs[@]}" || status=$?
            fi

            cargo_bin="$home_dir/.cargo/bin/cargo"
            rustup_bin="$home_dir/.cargo/bin/rustup"
            if [[ -x $cargo_bin && -x $rustup_bin ]]; then
              nightly_tc=""
              while IFS= read -r tc_line; do
                tc=''${tc_line%% *}
                if [[ $tc == nightly* ]]; then
                  nightly_tc=$tc
                  break
                fi
              done < <(RUSTUP_AUTO_INSTALL=0 "$rustup_bin" toolchain list 2>/dev/null || true)
              if [[ -n $nightly_tc ]]; then
                RUSTUP_AUTO_INSTALL=0 "$cargo_bin" "+$nightly_tc" -Zgc clean gc --max-src-age="7 days" || status=$?
              fi
            fi

            dotnet_bin=${lib.escapeShellArg "${env.dotnetRoot}/dotnet"}
            if [[ -x $dotnet_bin ]]; then
              "$dotnet_bin" nuget locals http-cache --clear >/dev/null || status=$?
            fi

            TLRC_CONFIG="$config_home/tlrc/config.toml" tldr --update >/dev/null 2>&1 || status=$?

            for cache_sub in gh github-actions pycache; do
              prune_dir "$cache_home/$cache_sub" 14
            done
            for swc_dir in "$cache_home"/swc-native-*; do
              prune_dir "$swc_dir" 14
            done
            if [[ -d "$cache_home/cycles" ]] && ! ${lib.escapeShellArg pgrepBin} -qx Blender; then
              prune_dir "$cache_home/cycles" 60
            fi

            ${lib.optionalString isDarwin ''
              derived_data="$home_dir/Library/Developer/Xcode/DerivedData"
              if [[ -d $derived_data ]] && ! /usr/bin/pgrep -qx Xcode; then
                for sub in \
                  "$derived_data/ModuleCache.noindex" \
                  "$derived_data/SDKExplicitPrecompiledModules" \
                  "$derived_data"/CMAKE_TRY_COMPILE-* \
                  "$derived_data"/CompilerIdCXX-*; do
                  prune_dir "$sub" 7
                done
              fi

              brew_bin=${lib.escapeShellArg "${osConfig.homebrew.prefix}/bin/brew"}
              if [[ -x $brew_bin ]]; then
                "$brew_bin" cleanup -s --prune=7 || status=$?
                "$brew_bin" autoremove --quiet || status=$?
              fi

              for log_name in CreativeCloud Adobe OneDrive com.openai.codex NGL DiagnosticReports com.adobe.crashreporter AdobeVulcan CoreSimulator com.raycast.macos app.rasm.rasad mcp-muxer; do
                prune_dir "$home_dir/Library/Logs/$log_name" 14
              done
              for big_log in CreativeCloud Adobe OneDrive; do
                big_dir="$home_dir/Library/Logs/$big_log"
                if [[ -d $big_dir ]]; then
                  find "$big_dir" -mindepth 1 -type f -size +50M -mtime +7 -delete || status=$?
                fi
              done

              for app_cache in Sparkle_generate_appcast superhuman-updater; do
                prune_dir "$home_dir/Library/Caches/$app_cache" 14
              done
            ''}
          fi

          ${lib.optionalString config.programs.nix-search-tv.enable ''
            ${lib.getExe config.programs.nix-search-tv.package} print >/dev/null 2>&1 || status=$?
          ''}

          ${lib.getExe secrets.refreshPackage} || status=$?

          printf '[%(%Y-%m-%dT%H:%M:%S%z)T] workstation-maintenance: done (status=%d)\n' -1 "$status"
          exit "$status"
        '';
      };
    in
    {
      options.local.maintenance.package = lib.mkOption {
        type = lib.types.package;
        readOnly = true;
        default = workstationMaintenance;
      };

      config = lib.mkMerge [
        {
          xdg.enable = true;

          home = {
            preferXdgDirectories = true;
            packages = [
              env.editor
              workstationMaintenance
            ];
            sessionVariables = env.sessionEnv // {
              TERMINFO_DIRS = "${config.home.profileDirectory}/share/terminfo:/run/current-system/sw/share/terminfo:/usr/share/terminfo";
            };
            activation.dirRows =
              lib.hm.dag.entryBetween ([ "linkGeneration" ] ++ lib.optional isDarwin "setupLaunchAgents")
                [ "writeBoundary" ]
                (
                  lib.concatMapAttrsStringSep "\n" (
                    mode: dirs:
                    "run mkdir -p ${lib.escapeShellArgs dirs}\nrun chmod ${mode} ${lib.escapeShellArgs dirs}"
                  ) dirRows
                );
          };
        }
        (mkUserService { inherit config pkgs; } {
          name = "workstation-maintenance";
          description = "Daily workstation cache and session maintenance";
          argv = [ (lib.getExe workstationMaintenance) ];
          daily = {
            hour = 4;
            minute = 30;
          };
          lowPriority = true;
        })
      ];
    };
}
