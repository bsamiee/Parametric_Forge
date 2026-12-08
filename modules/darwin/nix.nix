{ launchdJob, ... }:
{
  flake.modules.darwin.base =
    {
      config,
      lib,
      options,
      pkgs,
      ...
    }:
    let
      inherit (config.local) host;

      # --- [PATHS] ----------------------------------------------------------------------

      mountBin = "/usr/local/libexec/nix-store-mount";

      # --- [NIX_STORE_MOUNT] ------------------------------------------------------------

      hasNixStore = host.nixStoreUuid != null;
      nixStoreMount = pkgs.writeText "nix-store-mount" ''
        #!/bin/sh
        set -eu
        [ ! -d /nix/store ] || exit 0
        uuid=${lib.escapeShellArg host.nixStoreUuid}
        if [ ! -d /nix ]; then
          /usr/bin/grep -qE '^nix([[:space:]]|$)' /etc/synthetic.conf 2>/dev/null || printf 'nix\n' >>/etc/synthetic.conf
          /System/Library/Filesystems/apfs.fs/Contents/Resources/apfs.util -t || true
        fi
        if /sbin/mount | /usr/bin/grep -qF ' on /Volumes/Nix Store '; then
          /usr/sbin/diskutil unmount force '/Volumes/Nix Store'
        fi
        if /usr/sbin/diskutil info "$uuid" | /usr/bin/grep -q 'Locked:.*Yes'; then
          /usr/bin/security find-generic-password -s 'Nix Store' -a 'Nix Store' -w /Library/Keychains/System.keychain \
            | /usr/sbin/diskutil apfs unlockVolume "$uuid" -nomount -stdinpassphrase
        fi
        /usr/sbin/diskutil mount nobrowse -mountOptions rw,noatime,nosuid,nodev,owners -mountPoint /nix "$uuid"
        [ -d /nix/store ]
      '';

      # --- [NIX_MAINTENANCE] ------------------------------------------------------------

      angrrConfig = pkgs.runCommandLocal "angrr-config.toml" { } ''
        ${lib.getExe pkgs.angrr} validate --no-global-config --config ${
          (pkgs.formats.toml { }).generate "angrr-raw.toml" config.local.nix.angrrPolicy
        } > "$out"
      '';
      nixMaintenance = pkgs.writeShellApplication {
        name = "nix-maintenance";
        runtimeInputs = [
          config.programs.nh.package
          config.nix.package
          pkgs.angrr
        ];
        text = ''
          dry=0
          optimise=0
          for arg in "$@"; do
            case $arg in
              --dry) dry=1 ;;
              --optimise) optimise=1 ;;
              *)
                printf 'usage: nix-maintenance [--optimise] [--dry]\n' >&2
                exit 2
                ;;
            esac
          done

          status=0
          TZ=UTC printf '%(%Y-%m-%dT%H:%M:%SZ)T [nix-maintenance] start\n' -1
          printf -v dow '%(%u)T' -1

          angrr_args=(run --no-prompt)
          (( dry )) && angrr_args+=(--dry-run)
          angrr "''${angrr_args[@]}" || {
            status=$?
            printf 'nix-maintenance: angrr exited with %d; continuing\n' "$status" >&2
          }

          nh_args=(${config.programs.nh.clean.extraArgs})
          (( dow == 7 || optimise )) && nh_args+=(--optimise)
          (( dry )) && nh_args+=(--dry)
          nh clean all "''${nh_args[@]}" || status=$?

          (( dry )) || ${lib.getExe config.local.nix.cachePrunePackage} /var/root/.cache/nix || status=$?

          TZ=UTC printf '%(%Y-%m-%dT%H:%M:%SZ)T [nix-maintenance] done (status=%d)\n' -1 "$status"
          exit "$status"
        '';
      };
    in
    {

      # --- [OPTIONS] --------------------------------------------------------------------

      options.local.nix.maintenancePackage = lib.mkOption {
        type = lib.types.package;
        readOnly = true;
        default = nixMaintenance;
      };

      # --- [DAEMON] ---------------------------------------------------------------------

      config.nix = {
        daemonProcessType = "Interactive";
        settings = {
          trusted-users = [ "@admin" ];
          sandbox = "relaxed";
        };
      };

      # --- [LINUX_BUILDER] --------------------------------------------------------------

      # The Virtualization.framework guest boots on the first build connection, stops after 10 idle minutes,
      # and substitutes its own closure from cache.nixos.org; nested /dev/kvm accelerates aarch64 guests alone
      config.nix.linux-builder = {
        enable = true;
        package = pkgs.darwin.linux-builder-vz;
        systems = [ "aarch64-linux" ];
        # Four slots at the fleet's 4 cores give 16 processes on 8 vCPUs
        maxJobs = 4;
        supportedFeatures = [
          "kvm"
          "benchmark"
          "big-parallel"
          "nixos-test"
        ];
        config.virtualisation = {
          cores = 8;
          darwin-builder = {
            memorySize = 16 * 1024;
            diskSize = 64 * 1024;
          };
          # M3 and later hand the guest a working /dev/kvm, which kvm and nixos-test derivations need
          vz.nestedVirtualization = true;
        };
      };
      # Rosetta runs x86_64-linux builds in the same guest without kvm, behind native derby, on a copy of
      # upstream's guest row that keeps its connection and pinned host key
      config.nix.buildMachines =
        options.nix.buildMachines.definitionsWithLocations
        |> lib.findFirst (def: lib.hasSuffix "/linux-builder.nix" def.file) (
          throw "nix-darwin defines no linux-builder machine"
        )
        |> (def: lib.head def.value)
        |> (guest: [
          (
            guest
            // {
              speedFactor = 1;
              systems = [ "x86_64-linux" ];
              supportedFeatures = [
                "benchmark"
                "big-parallel"
              ];
            }
          )
        ]);

      # --- [GARBAGE_COLLECTION] ---------------------------------------------------------

      config.environment.etc."angrr/config.toml".source = angrrConfig;
      config.environment.systemPackages = [ nixMaintenance ];
      config.launchd.daemons.nix-maintenance.serviceConfig = launchdJob {
        name = "nix-maintenance";
        argv = [ (lib.getExe nixMaintenance) ];
        logDir = "/var/log";
        lowPriority = true;
        extra = {
          WorkingDirectory = "/var/root";
          StartCalendarInterval = [
            {
              Hour = config.local.nix.maintenanceTime.hour;
              Minute = config.local.nix.maintenanceTime.minute;
            }
          ];
        };
      };

      # --- [STORE_VOLUME] ---------------------------------------------------------------

      config.system = lib.mkIf hasNixStore {
        build = { inherit nixStoreMount; };
        activationScripts.preActivation.text = ''
          /usr/bin/cmp -s ${nixStoreMount} ${mountBin} 2>/dev/null \
            || { /usr/bin/install -d -m 0755 -o root -g wheel ${dirOf mountBin} && /usr/bin/install -m 0755 -o root -g wheel ${nixStoreMount} ${mountBin}; }
        '';
      };
      config.launchd.daemons.darwin-store = lib.mkIf hasNixStore {
        serviceConfig =
          let
            log = "/var/log/nix-store-mount.log";
          in
          {
            KeepAlive.SuccessfulExit = false;
            ProgramArguments = [ mountBin ];
            StandardOutPath = log;
            StandardErrorPath = log;
          };
      };
    };
}
