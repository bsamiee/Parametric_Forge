{ config, ... }:
let
  inherit (config.local.lib) angrrPolicy launchdJob;
in
{
  flake.modules.darwin.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) host;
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
      angrrConfig = pkgs.runCommand "angrr-config.toml" { } ''
        ${lib.getExe pkgs.angrr} validate --no-global-config --config ${
          (pkgs.formats.toml { }).generate "angrr-raw.toml" angrrPolicy
        } > "$out"
      '';
      nixMaintenance = pkgs.writeShellApplication {
        name = "nix-maintenance";
        runtimeInputs = [
          config.programs.nh.package
          config.nix.package
          pkgs.angrr
          pkgs.git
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

          nh_args=(--keep 3 --keep-since 3d --no-gcroots)
          (( dow == 7 || optimise )) && nh_args+=(--optimise)
          (( dry )) && nh_args+=(--dry)
          nh clean all "''${nh_args[@]}" || status=$?

          if (( ! dry )); then
            root_cache=/var/root/.cache/nix
            [[ ! -d $root_cache/eval-cache-v6 ]] || /usr/bin/find "$root_cache/eval-cache-v6" -name '*.sqlite*' -mtime +14 -delete || status=$?
            [[ ! -d $root_cache/fetcher-locks ]] || /usr/bin/find "$root_cache/fetcher-locks" -type f -mtime +14 -delete || status=$?
            [[ ! -d $root_cache/tarball-cache-v2 ]] || git -C "$root_cache/tarball-cache-v2" maintenance run --task=incremental-repack --quiet || status=$?
          fi

          TZ=UTC printf '%(%Y-%m-%dT%H:%M:%SZ)T [nix-maintenance] done (status=%d)\n' -1 "$status"
          exit "$status"
        '';
      };
    in
    {
      options.local.nix.maintenancePackage = lib.mkOption {
        type = lib.types.package;
        readOnly = true;
        default = nixMaintenance;
      };

      config = {
        # --- [DAEMON] -------------------------------------------------------------------
        nix = {
          daemonProcessType = "Interactive";
          settings = {
            trusted-users = [ "@admin" ];
            sandbox = "relaxed";
          };
        };

        # --- [FILES] --------------------------------------------------------------------
        environment = {
          etc = {
            # Upstream's nix-daemon activation sends HUP whenever `diff /etc/nix/machines` fails,
            # which it does on every switch while neither generation has the file.
            "nix/machines".text = lib.mkDefault "";
            "angrr/config.toml".source = angrrConfig;
          };
          systemPackages = [ nixMaintenance ];
        };

        # --- [STORE_VOLUME] -------------------------------------------------------------
        system = lib.mkIf hasNixStore {
          build = { inherit nixStoreMount; };
          activationScripts.preActivation.text = ''
            /usr/bin/cmp -s ${nixStoreMount} /usr/local/libexec/nix-store-mount 2>/dev/null \
              || { /usr/bin/install -d -m 0755 -o root -g wheel /usr/local/libexec && /usr/bin/install -m 0755 -o root -g wheel ${nixStoreMount} /usr/local/libexec/nix-store-mount; }
          '';
        };

        # --- [JOBS] ---------------------------------------------------------------------
        launchd.daemons = {
          darwin-store = lib.mkIf hasNixStore {
            serviceConfig = {
              KeepAlive.SuccessfulExit = false;
              ProgramArguments = [ "/usr/local/libexec/nix-store-mount" ];
              StandardOutPath = "/var/log/nix-store-mount.log";
              StandardErrorPath = "/var/log/nix-store-mount.log";
            };
          };

          nix-maintenance.serviceConfig = launchdJob {
            name = "nix-maintenance";
            argv = [ (lib.getExe nixMaintenance) ];
            logDir = "/var/log";
            lowPriority = true;
            extra = {
              WorkingDirectory = "/var/root";
              StartCalendarInterval = [
                {
                  Hour = 3;
                  Minute = 15;
                }
              ];
            };
          };
        };
      };
    };
}
