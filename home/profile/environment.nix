{
  config,
  launchdAgent,
  lib,
  osConfig,
  pkgs,
  ...
}:
let
  inherit (osConfig.local) env;
  inherit (config.local) secrets;
  expandUser = builtins.replaceStrings [ "$USER" ] [ config.home.username ];
  nixGuiEnv =
    [
      "NIX_SSL_CERT_FILE"
      "NIX_PATH"
      "TERMINFO_DIRS"
      "XDG_DATA_DIRS"
      "XDG_CONFIG_DIRS"
    ]
    |> lib.filter (name: osConfig.environment.variables ? ${name})
    |> lib.flip lib.genAttrs (name: expandUser (toString osConfig.environment.variables.${name}));
  nixProfiles = osConfig.environment.profiles |> map expandUser |> lib.concatStringsSep " ";
  guiEnvRows =
    nixGuiEnv
    // env.sharedEnv
    // {
      PATH = lib.concatStringsSep ":" env.pathEntries;
      SSH_AUTH_SOCK = "${config.home.homeDirectory}/${env.sshAgentSocketRel}";
    }
    // lib.optionalAttrs (nixProfiles != "") { NIX_PROFILES = nixProfiles; };
  guiEnv = pkgs.writeShellApplication {
    name = "gui-env";
    excludeShellChecks = [ "SC1091" ];
    text = ''
      shopt -s nullglob
      ledger=${lib.escapeShellArg "${config.xdg.stateHome}/gui-setenv/gui-env"}
      unset ${lib.escapeShellArgs secrets.cacheNames}
      [[ ! -f ${lib.escapeShellArg secrets.sessionCache} ]] || . ${lib.escapeShellArg secrets.sessionCache}

      declare -A desired=(${
        guiEnvRows
        |> lib.mapAttrsToList (name: value: "[${lib.escapeShellArg name}]=${lib.escapeShellArg value}")
        |> lib.concatStringsSep " "
      })
      for k in ${lib.escapeShellArgs secrets.cacheNames}; do
        desired["$k"]="''${!k:-}"
      done

      pairs=()
      cleared=()
      for k in "''${!desired[@]}"; do
        case "''${desired[$k]}" in
          "") cleared+=("$k") ;;
          *) pairs+=("$k" "''${desired[$k]}") ;;
        esac
      done
      if [[ -f $ledger ]]; then
        mapfile -t prev <"$ledger"
        for k in "''${prev[@]}"; do
          [[ -n $k ]] || continue
          [[ -v desired[$k] ]] || cleared+=("$k")
        done
      fi
      (( ''${#pairs[@]} == 0 )) || /bin/launchctl setenv "''${pairs[@]}"
      (( ''${#cleared[@]} == 0 )) || /bin/launchctl unsetenv "''${cleared[@]}"
      /bin/mkdir -p "''${ledger%/*}"
      printf '%s\n' "''${!desired[@]}" >"$ledger"

      for plist in ${lib.escapeShellArg "${config.home.homeDirectory}/Library/LaunchAgents"}/*.plist; do
        label=''${ /usr/bin/plutil -extract Label raw "$plist"; } || continue
        [[ $label != "''${XPC_SERVICE_NAME:-}" ]] || continue
        job=''${ /bin/launchctl print "gui/$UID/$label" 2>/dev/null; } || continue
        [[ $job =~ $'\n'[[:space:]]*pid\ =\ ([0-9]+) ]] || continue
        process=''${ /bin/ps -E -ww -o command= -p "''${BASH_REMATCH[1]}"; } || continue
        [[ $process == *"="* && $process != *" XDG_CONFIG_HOME="* ]] || continue
        echo "restarting $label: it started before the GUI environment" >&2
        /bin/launchctl kickstart -k "gui/$UID/$label" || echo "gui-env: kickstart of $label failed" >&2
      done
    '';
  };
  workstationMaintenance = pkgs.writeShellApplication {
    name = "workstation-maintenance";
    runtimeInputs = [
      pkgs.git
      pkgs.local.jdupes
      pkgs.local.mise
      pkgs.local.uv
      pkgs.pnpm
    ];
    text = ''
      shopt -s nullglob
      printf '[%(%Y-%m-%dT%H:%M:%S%z)T] workstation-maintenance: start\n' -1
      status=0
      force_weekly=0
      [[ ''${1:-} == --weekly || ''${1:-} == --all ]] && force_weekly=1

      home_dir=${lib.escapeShellArg config.home.homeDirectory}
      cache_home=${lib.escapeShellArg config.xdg.cacheHome}
      data_home=${lib.escapeShellArg config.xdg.dataHome}
      brew_bin=${lib.escapeShellArg "${osConfig.homebrew.prefix}/bin/brew"}

      # --- [DAILY_SWEEP]
      eval_cache="$cache_home/nix/eval-cache-v6"
      if [[ -d $eval_cache ]]; then
        /usr/bin/find "$eval_cache" -name '*.sqlite*' -mtime +14 -delete || status=$?
      fi

      fetcher_locks="$cache_home/nix/fetcher-locks"
      if [[ -d $fetcher_locks ]]; then
        /usr/bin/find "$fetcher_locks" -type f -mtime +14 -delete || status=$?
      fi

      tarball_cache="$cache_home/nix/tarball-cache-v2"
      if [[ -d "$tarball_cache/objects/pack" ]]; then
        git -C "$tarball_cache" multi-pack-index write \
          && git -C "$tarball_cache" multi-pack-index repack \
          && git -C "$tarball_cache" multi-pack-index expire \
          || status=$?
      fi

      uv cache prune --ci || status=$?

      npm_cache="$cache_home/npm"
      if [[ -d $npm_cache ]]; then
        /usr/bin/find "$npm_cache" -mindepth 1 \( \( -type f -mtime +14 \) -o \( -type d -empty \) \) -delete || status=$?
      fi

      pnpm_store="$data_home/pnpm/store"
      if [[ -d $pnpm_store ]]; then
        pnpm store prune --config.store-dir="$pnpm_store" --reporter=silent || status=$?
      fi
      for pnpm_dir in "$cache_home/pnpm/v12" "$cache_home/pnpm/dlx"; do
        if [[ -d $pnpm_dir ]]; then
          /usr/bin/find "$pnpm_dir" -mindepth 1 -type f -mtime +14 -delete || status=$?
          /usr/bin/find "$pnpm_dir" -depth -mindepth 1 -type d -empty -delete || status=$?
        fi
      done

      if [[ -d $cache_home ]]; then
        # Prune broken symlinks and empty orphan dirs under ~/.cache (excluding protected caches)
        /usr/bin/find "$cache_home" -mindepth 1 \
          \( -path "$cache_home/fontconfig" -o -path "$cache_home/aube" -o -path "$cache_home/huggingface" -o -path "$cache_home/nix" \) -prune -o \
          -type l ! -exec /bin/test -e {} \; -delete || status=$?
        /usr/bin/find "$cache_home" -depth -mindepth 1 \
          ! -path "$cache_home/fontconfig" ! -path "$cache_home/fontconfig/*" \
          ! -path "$cache_home/aube" ! -path "$cache_home/aube/*" \
          ! -path "$cache_home/huggingface" ! -path "$cache_home/huggingface/*" \
          ! -path "$cache_home/nix" ! -path "$cache_home/nix/*" \
          -type d -empty -delete || status=$?
      fi

      # --- [WEEKLY_SUNDAY_SWEEP]
      printf -v dow '%(%u)T' -1
      if (( dow == 7 || force_weekly )); then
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

        dotnet_bin="$data_home/mise/shims/dotnet"
        if [[ -x $dotnet_bin ]]; then
          "$dotnet_bin" nuget locals http-cache --clear >/dev/null || status=$?
        fi

        derived_data="$home_dir/Library/Developer/Xcode/DerivedData"
        if [[ -d $derived_data ]] && ! /usr/bin/pgrep -qx Xcode; then
          for sub in \
            "$derived_data/ModuleCache.noindex" \
            "$derived_data/SDKExplicitPrecompiledModules" \
            "$derived_data"/CMAKE_TRY_COMPILE-* \
            "$derived_data"/CompilerIdCXX-*; do
            if [[ -d $sub ]]; then
              /usr/bin/find "$sub" -type f -mtime +7 -delete || status=$?
              /usr/bin/find "$sub" -depth -type d -empty -delete || status=$?
            fi
          done
        fi

        if [[ -x $brew_bin ]]; then
          "$brew_bin" cleanup -s --prune=7 || status=$?
        fi

        for log_name in CreativeCloud Adobe OneDrive com.openai.codex NGL DiagnosticReports; do
          log_dir="$home_dir/Library/Logs/$log_name"
          if [[ -d $log_dir ]]; then
            /usr/bin/find "$log_dir" -mindepth 1 -type f -mtime +14 -delete || status=$?
            /usr/bin/find "$log_dir" -depth -mindepth 1 -type d -empty -delete || status=$?
          fi
        done

        for app_cache in Sparkle_generate_appcast superhuman-updater; do
          app_cache_dir="$home_dir/Library/Caches/$app_cache"
          if [[ -d $app_cache_dir ]]; then
            /usr/bin/find "$app_cache_dir" -mindepth 1 -type f -mtime +14 -delete || status=$?
            /usr/bin/find "$app_cache_dir" -depth -mindepth 1 -type d -empty -delete || status=$?
          fi
        done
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
  config = {
    # --- [LAUNCHD_AGENT_ROW]
    _module.args.launchdAgent =
      {
        name,
        argv,
        ...
      }@row:
      let
        topLevelKeys = [
          "domain"
          "launcher"
          "restartTriggers"
          "waitForNixStore"
        ];
      in
      {
        enable = true;
        config = {
          Label = "dev.bsamiee.${name}";
          ProgramArguments = argv;
          ProcessType = "Background";
        }
        // lib.optionalAttrs (!(row.KeepAlive or false)) {
          StandardOutPath = "${config.home.homeDirectory}/Library/Logs/${name}.log";
          StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/${name}.log";
        }
        // removeAttrs row (
          [
            "name"
            "argv"
          ]
          ++ topLevelKeys
        );
      }
      // builtins.intersectAttrs (lib.genAttrs topLevelKeys (_: null)) row;

    home.packages = [
      env.editor
      workstationMaintenance
    ];

    home.sessionVariables = env.sessionEnv;

    # --- [WORKSTATION_AGENTS]
    launchd.agents = {
      gui-env = launchdAgent {
        name = "gui-env";
        argv = [ (lib.getExe guiEnv) ];
        RunAtLoad = true;
      };
      workstation-maintenance = launchdAgent {
        name = "workstation-maintenance";
        argv = [ (lib.getExe workstationMaintenance) ];
        StartCalendarInterval = [
          {
            Hour = 4;
            Minute = 30;
          }
        ];
        LowPriorityIO = true;
        LowPriorityBackgroundIO = true;
        waitForNixStore = false;
      };
    };
  };
}
