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
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      inherit (osConfig.local) env;
      inherit (config.local) secrets;
      home = config.home.homeDirectory;

      # --- [SCRIPT] ---------------------------------------------------------------------
      workstationMaintenance = pkgs.writeShellApplication {
        name = "workstation-maintenance";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.findutils
          config.programs.git.package
          config.programs.mise.package
          pkgs.pnpm
          pkgs.tlrc
          config.programs.uv.package
        ];
        text = ''
          shopt -s nullglob
          printf '[%(%Y-%m-%dT%H:%M:%S%z)T] workstation-maintenance: start\n' -1
          status=0
          printf -v dow '%(%u)T' -1
          weekly=$((dow == 7))
          [[ ''${1-} != --weekly ]] || weekly=1
          home=${lib.escapeShellArg home}
          cache=${lib.escapeShellArg config.xdg.cacheHome}
          data=${lib.escapeShellArg config.xdg.dataHome}

          prune() {
            local days=$1 dir
            shift
            for dir; do
              [[ -d $dir ]] || continue
              find "$dir" -mindepth 1 \( -type f -mtime "+$days" -o -type d -empty \) -delete || status=$?
            done
          }

          # --- [DAILY]
          prune 14 "$cache"/{nix/eval-cache-v6,nix/fetcher-locks,pnpm} ${
            lib.escapeShellArgs [
              env.sharedEnv.npm_config_cache
              "${config.xdg.stateHome}/atuin/logs"
            ]
          }
          if [[ -d $cache/nix/tarball-cache-v2/objects/pack ]]; then
            for step in write repack expire; do
              git -C "$cache/nix/tarball-cache-v2" multi-pack-index "$step" || { status=$?; break; }
            done
          fi
          uv cache prune || status=$?
          [[ ! -d $data/pnpm/store ]] || pnpm store prune --config.store-dir="$data/pnpm/store" --reporter=silent || status=$?
          for dir in ${lib.escapeShellArg config.local.zellij.cacheDir}/*; do
            [[ ''${dir##*/} =~ ^[0-9a-f]{8}-([0-9a-f]{4}-){3}[0-9a-f]{12}$ && -d $dir && ! -L $dir && -z ''${ find "$dir" -mtime -14 -print -quit; } ]] || continue
            rm -rf -- "$dir" || status=$?
          done
          ${lib.optionalString isDarwin ''
            tmp=''${TMPDIR:-''${ /usr/bin/getconf DARWIN_USER_TEMP_DIR; }}
            while IFS= read -r file; do
              pid=''${file##*/}
              kill -0 "''${pid%.*}" 2>/dev/null || rm -f -- "$file" || status=$?
            done < <(find "''${tmp%/}/blender-debug" -maxdepth 1 -type f -mtime +1 -regex '.*/[0-9]+\.\(json\|stacks\)' 2>/dev/null)
          ''}

          # --- [WEEKLY]
          if ((weekly)); then
            mise cache clear || status=$?
            if [[ -x $home/.cargo/bin/cargo && ''${ RUSTUP_AUTO_INSTALL=0 "$home/.cargo/bin/rustup" toolchain list 2>/dev/null || :; } =~ (^|$'\n')(nightly[^[:space:]]*) ]]; then
              RUSTUP_AUTO_INSTALL=0 "$home/.cargo/bin/cargo" "+''${BASH_REMATCH[2]}" -Zgc clean gc --max-src-age="7 days" || status=$?
            fi
            ${lib.optionalString (env.sharedEnv ? DOTNET_ROOT) ''
              ${lib.escapeShellArg "${env.sharedEnv.DOTNET_ROOT}/dotnet"} nuget locals http-cache --clear >/dev/null || status=$?
            ''}
            tldr --update >/dev/null 2>&1 || status=$?
            prune 14 "$cache"/{gh,github-actions,swc-native-*}
            ${lib.optionalString isDarwin ''
              [[ ! -d $data/mise/installs ]] || ${lib.getExe pkgs.jdupes} -r -q --dedupe "$data/mise/installs" || status=$?
              /usr/bin/pgrep -qx Blender || prune 60 "$cache"/cycles
              xcode="$home/Library/Developer/Xcode/DerivedData"
              /usr/bin/pgrep -qx Xcode || prune 7 "$xcode"/{ModuleCache.noindex,SDKExplicitPrecompiledModules,CMAKE_TRY_COMPILE-*,CompilerIdCXX-*}
              ${lib.escapeShellArg "${osConfig.homebrew.prefix}/bin/brew"} cleanup -s --prune=7 || status=$?
              ${lib.escapeShellArg "${osConfig.homebrew.prefix}/bin/brew"} autoremove --quiet || status=$?
              logs="$home/Library/Logs"
              find "$logs" -mindepth 1 \( -type f \( -mtime +14 -o -size +50M -mtime +7 \) -o -type d -empty -path "$logs/*/*" \) -delete || status=$?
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
      # --- [EXPORTS] --------------------------------------------------------------------
      options.local.maintenance.package = lib.mkOption {
        type = lib.types.package;
        readOnly = true;
        default = workstationMaintenance;
      };

      # --- [DAILY_AGENT] ----------------------------------------------------------------
      imports = [
        (mkUserService {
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

      config = {
        home.packages = [ workstationMaintenance ];

        # --- [COMPLETION] ---------------------------------------------------------------
        xdg.configFile."carapace/specs/workstation-maintenance.yaml".source =
          (pkgs.formats.yaml { }).generate "carapace-workstation-maintenance.yaml"
            {
              name = "workstation-maintenance";
              description = "Run daily and weekly workstation cache and session hygiene";
              flags."--weekly" = "Force weekly maintenance sweeps";
            };
      };
    };
}
