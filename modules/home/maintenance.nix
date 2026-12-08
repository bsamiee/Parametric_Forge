{ mkUserService, ... }:
{
  flake.modules.homeManager = {

    # --- [BASE] -------------------------------------------------------------------------

    base =
      {
        config,
        lib,
        osConfig,
        pkgs,
        ...
      }:
      let
        inherit (osConfig.local) env;

        # --- [PATHS]

        stateDir = "${config.xdg.stateHome}/workstation-maintenance";

        # --- [WORKSTATION_MAINTENANCE]

        taskLines =
          weekly:
          config.local.maintenance.tasks
          |> lib.filterAttrs (_: task: task.weekly == weekly)
          |> lib.concatMapAttrsStringSep "\n" (_: task: task.text);
        workstationMaintenanceWorker = pkgs.writeShellApplication {
          name = "workstation-maintenance-worker";
          runtimeInputs = [
            pkgs.coreutils
            pkgs.findutils
          ];
          text = ''
            shopt -s nullglob
            printf '[%(%Y-%m-%dT%H:%M:%S%z)T] workstation-maintenance: start\n' -1
            status=0
            weekly_stamp=${lib.escapeShellArg "${stateDir}/weekly"}
            printf -v today '%(%F)T' -1
            dow=$(date -d "$today" +%u)
            week=$(date -d "$today $((dow % 7)) days ago" +%F)
            last_week=""
            [[ ! -f $weekly_stamp ]] || IFS= read -r last_week <"$weekly_stamp" || true
            weekly=$1
            [[ $last_week == "$week" ]] || weekly=1

            prune() {
              local days=$1 dir
              shift
              for dir; do
                [[ -d $dir ]] || continue
                find "$dir" -mindepth 1 \( -type f -mtime "+$days" -o -type d -empty \) -delete || status=$?
              done
            }

            ${taskLines false}
            if ((weekly)); then
              daily_status=$status
              status=0
            ${taskLines true}
              if ((status == 0)); then
                printf '%s\n' "$week" >"$weekly_stamp" || status=$?
              fi
              ((status != 0)) || status=$daily_status
            fi

            printf '[%(%Y-%m-%dT%H:%M:%S%z)T] workstation-maintenance: done (status=%d)\n' -1 "$status"
            exit "$status"
          '';
        };
        workstationMaintenance = pkgs.writeShellApplication {
          name = "workstation-maintenance";
          runtimeInputs = [
            pkgs.coreutils
            pkgs.flock
          ];
          text = ''
            case $#:''${1-} in
              0:) force_weekly=0 ;;
              1:--weekly) force_weekly=1 ;;
              1:-h | 1:--help) printf 'usage: workstation-maintenance [--weekly]\n'; exit 0 ;;
              *) printf 'usage: workstation-maintenance [--weekly]\n' >&2; exit 2 ;;
            esac
            install -d -m 0700 ${lib.escapeShellArg stateDir}
            exec flock --close ${lib.escapeShellArg "${stateDir}/maintenance.lock"} ${lib.getExe workstationMaintenanceWorker} "$force_weekly"
          '';
        };
      in
      {

        # --- [OPTIONS]

        options.local.maintenance = {
          package = lib.mkOption {
            type = lib.types.package;
            readOnly = true;
            default = workstationMaintenance;
          };
          # Task text runs with coreutils, findutils, `prune DAYS DIR...`, and a `status` that failures set
          tasks = lib.mkOption {
            type = lib.types.attrsOf (
              lib.types.submodule {
                options = {
                  weekly = lib.mkOption {
                    type = lib.types.bool;
                    default = false;
                  };
                  text = lib.mkOption { type = lib.types.lines; };
                };
              }
            );
            default = { };
          };
        };

        # --- [DEFINITIONS]

        config.local.maintenance.tasks = {
          nix-cache.text = ''
            ${lib.getExe osConfig.local.nix.cachePrunePackage} ${lib.escapeShellArg "${config.xdg.cacheHome}/nix"} || status=$?
          '';
          cargo-gc = {
            weekly = true;
            text = ''
              cargo_bin=${lib.escapeShellArg "${env.cargoHome}/bin"}
              if [[ -x $cargo_bin/cargo && ''${ RUSTUP_AUTO_INSTALL=0 "$cargo_bin/rustup" toolchain list 2>/dev/null || :; } =~ (^|$'\n')(nightly[^[:space:]]*) ]]; then
                RUSTUP_AUTO_INSTALL=0 "$cargo_bin/cargo" "+''${BASH_REMATCH[2]}" -Zgc clean gc --max-src-age="7 days" || status=$?
              fi
            '';
          };
        };

        # --- [USER_SERVICES]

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

        # --- [PACKAGES]

        config.home.packages = [ workstationMaintenance ];

        # --- [COMPLETION]

        config.local.carapace.specs.workstation-maintenance = {
          description = "Run daily and weekly workstation cache and session hygiene";
          flags."--weekly" = "Force weekly maintenance sweeps";
          flags."-h, --help" = "Show usage";
        };
      };

    # --- [DARWIN] -----------------------------------------------------------------------

    darwin =
      {
        config,
        lib,
        osConfig,
        ...
      }:
      let
        brew = osConfig.local.homebrew;
      in
      {

        # --- [DEFINITIONS]

        local.maintenance.tasks = {
          derived-data = {
            weekly = true;
            text = ''
              /usr/bin/pgrep -qx Xcode || prune 7 ${lib.escapeShellArg "${config.home.homeDirectory}/Library/Developer/Xcode/DerivedData"}/{ModuleCache.noindex,SDKExplicitPrecompiledModules,CMAKE_TRY_COMPILE-*,CompilerIdCXX-*}
            '';
          };
          homebrew = {
            weekly = true;
            text = ''
              ${lib.escapeShellArg brew.bin} cleanup -s --prune=${toString brew.cleanupDays} || status=$?
              ${lib.escapeShellArg brew.bin} autoremove --quiet || status=$?
            '';
          };
          logs = {
            weekly = true;
            text = ''
              logs=${lib.escapeShellArg config.local.host.logDir}
              find "$logs" -mindepth 1 \( -type f \( -mtime +14 -o -size +50M -mtime +7 \) -o -type d -empty -path "$logs/*/*" \) -delete || status=$?
            '';
          };
        };
      };
  };
}
