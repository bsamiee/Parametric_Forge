{ config, ... }:
let
  inherit (config.local.lib)
    angrrPolicy
    launchdJob
    mkStampGate
    ;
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
      xdgState = config.local.env.xdg.stateHome;
      hasNixStore = host.nixStoreUuid != null;
      nixStoreMount = pkgs.writeText "nix-store-mount" ''
        #!/bin/sh
        set -eu
        uuid='${host.nixStoreUuid}'
        log() {
          printf '%s [nix-store-mount] %s\n' "$(/bin/date -u '+%Y-%m-%dT%H:%M:%SZ')" "$*"
        }

        if [ ! -d /nix ]; then
          if ! /usr/bin/grep -qE '^nix([[:space:]]|$)' /etc/synthetic.conf 2>/dev/null; then
            log "restoring nix entry in /etc/synthetic.conf"
            printf 'nix\n' >>/etc/synthetic.conf
            /bin/chmod 0644 /etc/synthetic.conf
            /usr/sbin/chown root:wheel /etc/synthetic.conf
          fi
          /System/Library/Filesystems/apfs.fs/Contents/Resources/apfs.util -t || true
        fi

        fstab_line="UUID=''${uuid} /nix apfs rw,noatime,noauto,nobrowse,nosuid,nodev,owners # Nix Store"
        if ! /usr/bin/grep -qxF "$fstab_line" /etc/fstab 2>/dev/null; then
          log "updating /etc/fstab"
          tmp_fstab="/etc/fstab.nix-store-mount.$$"
          if [ -f /etc/fstab ]; then
            /usr/bin/grep -viE "^UUID=''${uuid}[[:space:]]" /etc/fstab >"$tmp_fstab" || true
          else
            : >"$tmp_fstab"
          fi
          printf '%s\n' "$fstab_line" >>"$tmp_fstab"
          /bin/chmod 0644 "$tmp_fstab"
          /usr/sbin/chown root:wheel "$tmp_fstab"
          /bin/mv -f "$tmp_fstab" /etc/fstab
        fi

        i=0
        while [ ! -d /nix/store ] && [ "$i" -lt 30 ]; do
          if [ -d '/Volumes/Nix Store' ] && /sbin/mount | /usr/bin/grep -q ' on /Volumes/Nix Store '; then
            log "unmounting mis-mounted /Volumes/Nix Store"
            /usr/sbin/diskutil unmount force '/Volumes/Nix Store' || true
          fi
          if /usr/sbin/diskutil info "$uuid" 2>/dev/null | /usr/bin/grep -q 'Locked:.*Yes'; then
            pw=$(/usr/bin/security find-generic-password -s 'Nix Store' -a 'Nix Store' -w /Library/Keychains/System.keychain 2>/dev/null || true)
            if [ -n "$pw" ]; then
              log "unlocking APFS volume $uuid"
              printf '%s\n' "$pw" | /usr/sbin/diskutil apfs unlockVolume "$uuid" -nomount -stdinpassphrase || true
            else
              log "keychain passphrase unavailable for $uuid"
            fi
          fi
          /usr/sbin/diskutil mount nobrowse -mountOptions rw,noatime,nosuid,nodev,owners -mountPoint /nix "$uuid" || true
          if [ -d /nix/store ]; then
            log "mounted /nix/store"
            exit 0
          fi
          i=$((i + 1))
          /bin/sleep 1
        done
        [ -d /nix/store ]
      '';
      angrrConfigRaw = (pkgs.formats.toml { }).generate "angrr-raw.toml" angrrPolicy;
      angrrConfig = pkgs.runCommand "angrr-config.toml" { } ''
        ${lib.getExe pkgs.angrr} validate --no-global-config --config ${lib.escapeShellArg angrrConfigRaw} > "$out"
      '';
      nixMaintenance = pkgs.writeShellApplication {
        name = "nix-maintenance";
        runtimeInputs = [
          config.programs.nh.package
          config.nix.package
          pkgs.angrr
          pkgs.coreutils
          pkgs.git
        ];
        text = ''
          shopt -s nullglob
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

          angrr_args=(run --no-global-config --config ${lib.escapeShellArg angrrConfig} --no-prompt)
          (( dry )) && angrr_args+=(--dry-run)
          angrr "''${angrr_args[@]}" || {
            status=$?
            printf 'nix-maintenance: angrr exited with %d; continuing\n' "$status" >&2
          }

          # angrr skips dangling auto-gcroot symlinks whose target no longer exists.
          if [[ -d /nix/var/nix/gcroots/auto ]]; then
            stale=()
            for link in /nix/var/nix/gcroots/auto/*; do
              if [[ -L $link && ! -e $link ]]; then
                stale+=("$link")
              fi
            done
            if (( ''${#stale[@]} )); then
              if (( dry )); then
                printf 'would remove dangling gcroot: %s\n' "''${stale[@]}"
              else
                rm -f -- "''${stale[@]}" || status=$?
              fi
            fi
          fi

          nh_args=(--keep 3 --keep-since 3d --no-gcroots)
          (( dow == 7 || optimise )) && nh_args+=(--optimise)
          (( dry )) && nh_args+=(--dry)
          nh clean all "''${nh_args[@]}" || status=$?

          if (( ! dry )); then
            root_cache=/var/root/.cache/nix
            if [[ -d $root_cache/eval-cache-v6 ]]; then
              /usr/bin/find "$root_cache/eval-cache-v6" -name '*.sqlite*' -mtime +14 -delete || status=$?
            fi
            if [[ -d $root_cache/fetcher-locks ]]; then
              /usr/bin/find "$root_cache/fetcher-locks" -type f -mtime +14 -delete || status=$?
            fi
            if [[ -d $root_cache/tarball-cache-v2/objects/pack ]]; then
              git -C "$root_cache/tarball-cache-v2" multi-pack-index write \
                && git -C "$root_cache/tarball-cache-v2" multi-pack-index repack \
                && git -C "$root_cache/tarball-cache-v2" multi-pack-index expire \
                || status=$?
            fi
            detsys=("$root_cache"/binary-cache-detsys-*)
            if (( ''${#detsys[@]} )); then
              rm -f -- "''${detsys[@]}" || status=$?
            fi
            if (( dow == 7 )) && [[ -d /nix/var/nix/temproots ]]; then
              /usr/bin/find /nix/var/nix/temproots -type f -mtime +10 -delete || status=$?
            fi
          fi

          TZ=UTC printf '%(%Y-%m-%dT%H:%M:%SZ)T [nix-maintenance] done (status=%d)\n' -1 "$status"
          exit "$status"
        '';
      };
      usersSpecHash =
        {
          inherit (config.users) knownUsers;
          users =
            config.users.users
            |> lib.filterAttrs (_: u: lib.elem u.name config.users.knownUsers)
            |> lib.mapAttrs (
              _: u: {
                inherit (u)
                  name
                  uid
                  gid
                  description
                  home
                  shell
                  isHidden
                  createHome
                  ;
              }
            );
        }
        |> builtins.toJSON
        |> builtins.hashString "sha256";
    in
    {
      options.local.nix.maintenancePackage = lib.mkOption {
        type = lib.types.package;
        readOnly = true;
        default = nixMaintenance;
      };

      config = {
        nix = {
          daemonProcessType = "Interactive";
          extraOptions = "!include ${xdgState}/op/nix-tokens.conf";

          settings = {
            trusted-users = [ "@admin" ];
            sandbox = "relaxed";
            netrc-file = "${xdgState}/op/nix-netrc";
          };

          # --- [LINUX_BUILDER_VZ]
          # Bootstrap with `config = { }` first so prebuilt linux-builder-vz substitutes cleanly.
          linux-builder = {
            package = pkgs.darwin.linux-builder-vz;
            systems = [
              "aarch64-linux"
              "x86_64-linux"
            ];
            speedFactor = 2;
            supportedFeatures = [
              "kvm"
              "benchmark"
              "big-parallel"
              "nixos-test"
            ];
            config.virtualisation = {
              cores = 6;
              darwin-builder = {
                memorySize = 8192;
                diskSize = 40960;
              };
              vz.nestedVirtualization = true;
            };
          };
        };

        # --- [ANGRR_AND_CLI]
        environment = {
          etc."angrr/config.toml".source = angrrConfig;
          systemPackages = [ nixMaintenance ];
        };

        # --- [ACTIVATION_CHECKS_AND_HARDENING]
        system = {
          checks.text = lib.mkMerge [
            (lib.mkOrder 1400 ''
              _checks_stamp=/var/db/nix-darwin-checks-users.stamp
              _checks_sig="${usersSpecHash}:''${ /usr/bin/stat -f '%m:%i' /var/db/dslocal/nodes/Default/users 2>/dev/null || true; }"
              _checks_prev=""
              if [[ -f $_checks_stamp ]]; then
                IFS= read -r _checks_prev <"$_checks_stamp" || true
              fi
              _checks_apps=('/Applications/Nix Apps'/*.app)
              if [[ ''${checkActivation:-0} -eq 1 || $_checks_prev != "$_checks_sig" || -e ''${_checks_apps[0]:-} || -L ''${_checks_apps[0]:-} ]]; then
            '')
            (lib.mkOrder 1600 ''
                _checks_apps=('/Applications/Nix Apps'/*.app)
                if [[ ''${checkActivation:-0} -ne 1 && ! -e ''${_checks_apps[0]:-} && ! -L ''${_checks_apps[0]:-} ]]; then
                  printf '%s\n' "$_checks_sig" >"$_checks_stamp"
                fi
              fi
            '')
          ];

          activationScripts = {
            # --- [ROOT_VOLUME_MOUNT_HELPER]
            preActivation.text = lib.mkIf hasNixStore ''
              /usr/bin/cmp -s ${nixStoreMount} /usr/local/libexec/nix-store-mount 2>/dev/null \
                || { /usr/bin/install -d -m 0755 -o root -g wheel /usr/local/libexec && /usr/bin/install -m 0755 -o root -g wheel ${nixStoreMount} /usr/local/libexec/nix-store-mount; }
            '';

            # --- [USERS_STAMP_GATE]
            users.text = mkStampGate {
              name = "users";
              sigExpr = ''"${usersSpecHash}:''${ /usr/bin/stat -f '%m:%i' /var/db/dslocal/nodes/Default/users 2>/dev/null || true; }"'';
            };

            # --- [APPLICATIONS_STAMP_GATE]
            applications.text = mkStampGate {
              name = "applications";
              sigExpr = ''
                ''${
                  _apps_dir='/Applications/Nix Apps'
                  _apps_entries=("$_apps_dir"/*)
                  if [[ -d $_apps_dir && ! -L $_apps_dir && ! -e ''${_apps_entries[0]:-} && ! -L ''${_apps_entries[0]:-} ]]; then
                    printf '%s:%s' ${lib.escapeShellArg "${config.system.build.applications}"} "''${ /usr/bin/stat -f '%m:%i' "$_apps_dir" 2>/dev/null || true; }"
                  fi
                }
              '';
            };

            # --- [NIX_DAEMON_RELOAD]
            nix-daemon.text = lib.mkForce ''
              if [[ -e /etc/nix/nix.custom.conf ]]; then
                mv /etc/nix/nix.custom.conf{,.before-nix-darwin}
              fi
              reload=0
              if { [[ ! /etc/nix/nix.conf -ef /run/current-system/etc/nix/nix.conf ]] \
                  && ! /usr/bin/cmp -s /etc/nix/nix.conf /run/current-system/etc/nix/nix.conf; } \
                || { [[ -e /etc/nix/machines || -e /run/current-system/etc/nix/machines ]] \
                  && [[ ! /etc/nix/machines -ef /run/current-system/etc/nix/machines ]] \
                  && ! /usr/bin/cmp -s /etc/nix/machines /run/current-system/etc/nix/machines; } \
                || ! /usr/bin/cmp -s /Library/LaunchDaemons/org.nixos.nix-daemon.plist /run/current-system/Library/LaunchDaemons/org.nixos.nix-daemon.plist; then
                reload=1
                echo "reloading nix-daemon..." >&2
                /bin/launchctl kill HUP system/org.nixos.nix-daemon || true
              fi
              if (( reload )) || [[ ! -S /nix/var/nix/daemon-socket/socket ]]; then
                while ! nix-store --store daemon -q --hash ${pkgs.stdenv.shell} &>/dev/null; do
                  echo "waiting for nix-daemon" >&2
                  /bin/launchctl kickstart system/org.nixos.nix-daemon
                done
              fi
            '';
          };
        };

        # --- [DAEMONS]
        launchd.daemons = {
          darwin-store = lib.mkIf hasNixStore {
            serviceConfig = {
              Label = "org.nixos.darwin-store";
              RunAtLoad = true;
              KeepAlive.SuccessfulExit = false;
              ThrottleInterval = 10;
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
