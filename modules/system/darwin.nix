{
  stampStatInit,
  ...
}:
{
  flake.modules.darwin.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) darwin host user;
      inherit (darwin) volumes;
      tmpfsCfg = darwin.tmpfsScratch;

      # --- [STAMPS] ---------------------------------------------------------------------

      hasEntriesInit = ''
        # shellcheck disable=SC2329
        _has_entries() {
          local _ng=0 _rc=1
          shopt -q nullglob || { _ng=1; shopt -s nullglob; }
          set -- "$1"/*"$2"
          (( $# == 0 )) || _rc=0
          (( !_ng )) || shopt -u nullglob
          return "$_rc"
        }
      '';
      appsDir = "/Applications/Nix Apps";
      appEntries = suffix: "_has_entries ${lib.escapeShellArg appsDir} ${lib.escapeShellArg suffix}";
      usersStamp = {
        key = {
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
        };
        paths = map (
          name: lib.escapeShellArg "/var/db/dslocal/nodes/Default/users/${name}.plist"
        ) config.users.knownUsers;
      };
      stampSpec =
        {
          name,
          key,
          paths,
          bypass ? null,
        }:
        let
          v = "_${lib.replaceStrings [ "-" ] [ "_" ] name}";
          stamp = lib.escapeShellArg "/var/db/nix-darwin-${name}.stamp";
          hash = lib.escapeShellArg (builtins.hashString "sha256" (builtins.toJSON key));
          sig = "\${| _stamp_stat ${hash} ${lib.concatStringsSep " " paths}; }";
        in
        {
          open = ''
            ${v}_sig=${sig}
            ${v}_prev=""
            [[ ! -f ${stamp} ]] || IFS= read -r ${v}_prev <${stamp} || :
            ${v}_run=0
            [[ ''$${v}_prev == "''$${v}_sig" ]] || ${v}_run=1
            ${lib.optionalString (bypass != null) "(( ${v}_run )) || ! ${bypass} || ${v}_run=1"}
            if (( ${v}_run )); then
          '';
          close = ''
              ${
                if bypass != null then
                  ''
                    ${bypass} || printf '%s\n' "${sig}" >${stamp}
                  ''
                else
                  ''printf '%s\n' "${sig}" >${stamp}''
              }
            fi
          '';
        };
      mkStampGate =
        {
          order ? {
            open = 500;
            close = 2000;
          },
          ...
        }@args:
        let
          spec = stampSpec (removeAttrs args [ "order" ]);
        in
        lib.mkMerge [
          (lib.mkOrder order.open spec.open)
          (lib.mkOrder order.close spec.close)
        ];

      # --- [BOOT_SCRIPTS] ---------------------------------------------------------------

      sysctlPairs =
        darwin.sysctl |> lib.mapAttrsToList (k: v: "${k}=${toString v}") |> lib.escapeShellArgs;
      mkVolumeMount =
        name: vol:
        let
          ensureMountPoint =
            if vol.synthetic != null then
              ''
                [ -d "$mp" ] || fail "missing synthetic mount point $mp (see /etc/synthetic.conf)"
              ''
            else
              ''
                [ -d "$parent" ] || fail "mount point parent unavailable: $parent"
                [ -d "$mp" ] || /bin/mkdir -m 0755 "$mp"
              '';
          unlockBlock = lib.optionalString (vol.encrypted != null) ''
            if [ "$(volume_field Locked)" = true ]; then
              /usr/bin/security find-generic-password -s ${lib.escapeShellArg vol.encrypted.service} -a ${lib.escapeShellArg vol.encrypted.account} -w /Library/Keychains/System.keychain \
                | /usr/sbin/diskutil apfs unlockVolume "$uuid" -nomount -stdinpassphrase
            fi
          '';
          hideBlock = lib.optionalString vol.hide ''
            case ",$(/usr/bin/stat -f %Sf "$mp")," in
              *,hidden,*) ;;
              *) /usr/bin/chflags hidden "$mp" ;;
            esac
          '';
          noLogBlock = lib.optionalString vol.fseventsNoLog ''
            [ ! -L "$mp/.fseventsd" ] || fail "refusing symbolic FSEvents directory on $mp"
            [ -d "$mp/.fseventsd" ] || /bin/mkdir -m 0700 "$mp/.fseventsd"
            /bin/chmod 0700 "$mp/.fseventsd"
            ensure_marker "$mp/.fseventsd/no_log"
          '';
          neverIndexBlock = lib.optionalString vol.metadataNeverIndex ''
            ensure_marker "$mp/.metadata_never_index"
          '';
          ownerBlock = lib.optionalString (vol.owner != null) ''
            current_owner=$(/usr/bin/stat -f '%Su:%Sg' "$mp")
            [ "$current_owner" = ${lib.escapeShellArg "${vol.owner}:${vol.group}"} ] \
              || /usr/sbin/chown ${lib.escapeShellArg "${vol.owner}:${vol.group}"} "$mp"
          '';
          postCheck = lib.optionalString (vol.sentinel != null) ''
            [ -d ${lib.escapeShellArg vol.sentinel} ] || fail "expected directory unavailable on $mp:" ${lib.escapeShellArg vol.sentinel}
          '';
        in
        # Runs before /nix/store mounts; strictly POSIX /bin/sh + host binaries; zero tmutil -v
        pkgs.writeText "mount-volume-${name}" ''
          #!/bin/sh
          set -eu
          mp=${lib.escapeShellArg vol.mountPoint}
          uuid=${lib.escapeShellArg (lib.toUpper vol.uuid)}
          parent=${lib.escapeShellArg (dirOf vol.mountPoint)}

          fail() { printf '%s\n' "mount-volume-${name}: $*" >&2; exit 1; }
          volume_field() {
            printf '%s\n' "$info" | /usr/bin/plutil -extract "$1" raw - 2>/dev/null
          }
          read_volume() {
            info=$(/usr/sbin/diskutil info -plist "$1") || fail "cannot inspect $1 for APFS volume $uuid"
            [ "$(volume_field VolumeUUID)" = "$uuid" ] && [ "$(volume_field FilesystemType)" = apfs ] \
              || fail "diskutil did not return APFS volume $uuid"
            current_mp=$(volume_field MountPoint) || current_mp=""
          }
          verify_mounted() {
            read_volume "$mp"
            [ "$current_mp" = "$mp" ] || fail "expected $uuid mounted at $mp, found: ''${current_mp:-unmounted}"
            ${postCheck}
          }
          ${lib.optionalString (vol.fseventsNoLog || vol.metadataNeverIndex) ''
            ensure_marker() {
              [ ! -L "$1" ] || fail "refusing symbolic marker $1"
              [ -f "$1" ] && return 0
              [ ! -e "$1" ] || fail "refusing non-file marker $1"
              (set -C; : >"$1")
            }
          ''}

          if [ "''${1-}" = --verify-mounted ]; then
            verify_mounted
            exit 0
          fi
          read_volume "$uuid"
          if [ "$current_mp" != "$mp" ]; then
            [ -z "$current_mp" ] || fail "$uuid already mounted at $current_mp"
            ${ensureMountPoint}
            [ "$(cd -- "$mp" && /bin/pwd -P)" = "$mp" ] || fail "mount point is not a physical path: $mp"
            target_device=$(/usr/bin/stat -f %d "$mp")
            parent_device=$(/usr/bin/stat -f %d "$parent")
            [ "$target_device" = "$parent_device" ] || fail "another filesystem is mounted at $mp"
            for entry in "$mp"/* "$mp"/.[!.]* "$mp"/..?*; do
              if [ -e "$entry" ] || [ -L "$entry" ]; then fail "mount point is not empty: $mp"; fi
            done
            ${unlockBlock}
            /usr/sbin/diskutil mount ${lib.optionalString vol.nobrowse "nobrowse "}-mountOptions ${lib.escapeShellArg (lib.concatStringsSep "," vol.mountOptions)} -mountPoint "$mp" "$uuid"
          fi
          verify_mounted
          ${hideBlock}${noLogBlock}${neverIndexBlock}${ownerBlock}'';
      volumeScripts = lib.mapAttrs mkVolumeMount volumes;
      verifyStoreMount = lib.optionalString (
        volumeScripts ? nix-store
      ) "/bin/sh ${volumeScripts.nix-store} --verify-mounted || exit $?";
      sysctlTuningScript = pkgs.writeText "sysctl-tuning" ''
        #!/bin/sh
        set -eu
        ${lib.optionalString (darwin.sysctl != { }) "/usr/sbin/sysctl -w ${sysctlPairs}"}
        /bin/launchctl limit maxfiles ${toString darwin.maxfiles.soft} ${toString darwin.maxfiles.hard} || true
      '';
      tmpfsScratchScript = pkgs.writeText "mount-tmpfs-scratch" ''
        #!/bin/sh
        set -eu
        mp=${lib.escapeShellArg tmpfsCfg.mountPoint}
        mounted=$(/sbin/mount)
        case "$mounted" in
          *" on $mp (tmpfs,"*) ;;
          *" on $mp ("*)
            printf 'mount-tmpfs-scratch: another filesystem is mounted at %s\n' "$mp" >&2
            exit 1
            ;;
          *)
            [ -d "$mp" ] || /bin/mkdir -m 0755 "$mp"
            [ "$(cd -- "$mp" && /bin/pwd -P)" = "$mp" ] || exit 1
            for entry in "$mp"/* "$mp"/.[!.]* "$mp"/..?*; do
              if [ -e "$entry" ] || [ -L "$entry" ]; then
                printf 'mount-tmpfs-scratch: mount point is not empty: %s\n' "$mp" >&2
                exit 1
              fi
            done
            /sbin/mount_tmpfs -e -s ${lib.escapeShellArg tmpfsCfg.size} -o noatime,nobrowse "$mp"
            ;;
        esac
        ${lib.optionalString tmpfsCfg.claudeSubdir ''
          [ -d "$mp/claude" ] || /bin/mkdir -p "$mp/claude"
          /usr/sbin/chown ${lib.escapeShellArg "${user.username}:staff"} "$mp/claude"
          /bin/chmod 0700 "$mp/claude"
        ''}
      '';
      bootScripts = {
        sysctl-tuning = sysctlTuningScript;
      }
      // lib.optionalAttrs tmpfsCfg.enable {
        mount-tmpfs-scratch = tmpfsScratchScript;
      };
      bootDir = "/usr/local/libexec/darwin-boot";
      # Preserve generation 431's helper outside bootDir and replace its daemon by label.
      bootJobs =
        lib.mapAttrs' (
          binary: source:
          lib.nameValuePair (if binary == "mount-tmpfs-scratch" then "tmpfs-scratch" else binary) {
            inherit binary source;
            RunAtLoad = true;
          }
        ) bootScripts
        // lib.mapAttrs' (
          name: source:
          lib.nameValuePair (if name == "nix-store" then "darwin-store" else "volume-${name}") (
            {
              inherit source;
              binary = "mount-volume-${name}";
              KeepAlive.SuccessfulExit = false;
            }
            // lib.optionalAttrs (name == "nix-store") { Label = "org.nixos.darwin-store"; }
          )
        ) volumeScripts;
      bootStoreGuard = lib.optionalString (
        bootJobs ? darwin-store
      ) "${bootDir}/${bootJobs.darwin-store.binary} --verify-mounted && ";

    in
    {

      # --- [OPTIONS] --------------------------------------------------------------------

      options.local.darwin = {
        volumes = lib.mkOption {
          default = { };
          type = lib.types.attrsOf (
            lib.types.submodule {
              options = {
                uuid = lib.mkOption {
                  type = lib.types.strMatching "[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}";
                };
                mountPoint = lib.mkOption { type = lib.types.str; };
                owner = lib.mkOption {
                  type = lib.types.nullOr lib.types.str;
                  default = null;
                };
                group = lib.mkOption {
                  type = lib.types.str;
                  default = "staff";
                };
                synthetic = lib.mkOption {
                  type = lib.types.nullOr lib.types.str;
                  default = null;
                };
                nobrowse = lib.mkOption {
                  type = lib.types.bool;
                  default = false;
                };
                hide = lib.mkOption {
                  type = lib.types.bool;
                  default = false;
                };
                encrypted = lib.mkOption {
                  type = lib.types.nullOr (
                    lib.types.submodule {
                      options = {
                        service = lib.mkOption { type = lib.types.str; };
                        account = lib.mkOption { type = lib.types.str; };
                      };
                    }
                  );
                  default = null;
                };
                sentinel = lib.mkOption {
                  type = lib.types.nullOr lib.types.str;
                  default = null;
                };
                mountOptions = lib.mkOption {
                  type = lib.types.listOf lib.types.str;
                  default = [
                    "rw"
                    "noatime"
                    "nosuid"
                    "nodev"
                    "owners"
                  ];
                };
                fseventsNoLog = lib.mkOption {
                  type = lib.types.bool;
                  default = false;
                };
                metadataNeverIndex = lib.mkOption {
                  type = lib.types.bool;
                  default = false;
                };
              };
            }
          );
        };
        sysctl = lib.mkOption {
          type = lib.types.attrsOf (lib.types.either lib.types.int lib.types.str);
          default = { };
        };
        maxfiles = {
          soft = lib.mkOption {
            type = lib.types.ints.positive;
            default = 65536;
          };
          hard = lib.mkOption {
            type = lib.types.ints.positive;
            default = 245760;
          };
        };
        tmpfsScratch = {
          enable = lib.mkEnableOption "demand-paged tmpfs scratch mount";
          mountPoint = lib.mkOption {
            type = lib.types.str;
            default = "/private/var/tmp/scratch";
          };
          size = lib.mkOption {
            type = lib.types.str;
            default = "12g";
          };
          claudeSubdir = lib.mkOption {
            type = lib.types.bool;
            default = true;
          };
        };
        acHighPowerMode = lib.mkOption {
          type = lib.types.bool;
          default = true;
        };
      };

      # --- [MODULE_ARGUMENTS] -----------------------------------------------------------

      config._module.args = { inherit bootStoreGuard mkStampGate; };

      # --- [DEFINITIONS] ----------------------------------------------------------------

      config.local.darwin.sysctl = {
        "kern.maxvnodes" = lib.mkDefault 524288;
        "kern.ipc.somaxconn" = lib.mkDefault 2048;
      };

      # --- [IDENTITY] -------------------------------------------------------------------

      config.networking.computerName = host.label;

      # --- [DOCUMENTATION] --------------------------------------------------------------

      config.documentation.enable = false;
      config.programs.info.enable = false;

      # --- [TOOLS] ----------------------------------------------------------------------

      config.system.tools = {
        darwin-uninstaller.enable = false;
        darwin-option.enable = false;
      };

      # --- [SOFTWARE_UPDATE] ------------------------------------------------------------

      config.system.defaults.SoftwareUpdate.AutomaticallyInstallMacOSUpdates = false;

      # --- [LOG_ROTATION] ---------------------------------------------------------------

      config.system.newsyslog = {
        enable = true;
        files.launchd =
          lib.optionals host.homeManager [
            {
              logfilename = "${host.logDir}/launchd/*.log";
              owner = user.username;
              group = "staff";
              mode = "640";
              count = 3;
              size = "1024";
              flags = [
                "G"
                "N"
                "Z"
              ];
            }
          ]
          ++ (
            config.launchd.daemons
            |> lib.attrValues
            |> lib.concatMap (d: [
              (d.serviceConfig.StandardOutPath or null)
              (d.serviceConfig.StandardErrorPath or null)
            ])
            |> lib.remove null
            |> lib.unique
            |> map (logfilename: {
              inherit logfilename;
              owner = "root";
              group = "wheel";
              mode = "644";
              count = 3;
              size = "1024";
              flags = [
                "N"
                "Z"
              ];
            })
          );
      };

      # --- [POWER] ----------------------------------------------------------------------

      config.power = {
        sleep = {
          display = 30;
          computer = "never";
        };
        restartAfterFreeze = true;
      };

      # --- [ACTIVATION_GATES] -----------------------------------------------------------

      config.system.build = {
        darwinVolumeMounts = volumeScripts;
        darwinBootScripts = bootScripts;
      };
      config.system.checks.text = mkStampGate (
        usersStamp
        // {
          name = "checks-users";
          bypass = appEntries ".app";
          order = {
            open = 1400;
            close = 1600;
          };
        }
      );
      config.system.activationScripts = {
        preActivation.text = lib.mkMerge [
          (lib.mkOrder 90 verifyStoreMount)
          (lib.mkOrder 100 "${stampStatInit}${hasEntriesInit}")
          (lib.mkOrder 200 ''
            [[ -d ${bootDir} ]] || /usr/bin/install -d -m 0755 -o root -g wheel ${bootDir}
            ${lib.concatMapStringsSep "\n" (
              job:
              "/usr/bin/install -CS -m 0755 -o root -g wheel ${job.source} ${lib.escapeShellArg "${bootDir}/${job.binary}"}"
            ) (lib.attrValues bootJobs)}
          '')
        ];
        fonts.text = mkStampGate {
          name = "fonts";
          key = "${config.system.build.fonts}";
          paths = [ (lib.escapeShellArg "/Library/Fonts/Nix Fonts") ];
        };
        groups.text = mkStampGate {
          name = "groups";
          key = {
            inherit (config.users) knownGroups;
            groups = lib.filterAttrs (_: g: lib.elem g.name config.users.knownGroups) config.users.groups;
          };
          paths = map (
            name: lib.escapeShellArg "/var/db/dslocal/nodes/Default/groups/${name}.plist"
          ) config.users.knownGroups;
        };
        networking.text = mkStampGate {
          name = "networking";
          key = {
            inherit (config.networking)
              hostName
              computerName
              localHostName
              dns
              search
              knownNetworkServices
              dhcpClientId
              wakeOnLan
              applicationFirewall
              ;
          };
          paths = map lib.escapeShellArg [
            "/Library/Preferences/SystemConfiguration/preferences.plist"
            "/Library/Preferences/com.apple.alf.plist"
            "/etc/hosts.before-nix-darwin"
          ];
        };
        defaults.text =
          let
            customSystemPlist =
              domain:
              let
                base = if lib.hasPrefix "/" domain then domain else "/Library/Preferences/${domain}";
              in
              if lib.hasSuffix ".plist" base then base else "${base}.plist";
          in
          mkStampGate {
            name = "defaults";
            key = {
              inherit (config.system.defaults)
                loginwindow
                smb
                SoftwareUpdate
                CustomSystemPreferences
                ;
            };
            paths = map lib.escapeShellArg (
              lib.unique (
                [
                  "/Library/Preferences/com.apple.SoftwareUpdate.plist"
                  "/Library/Preferences/com.apple.loginwindow.plist"
                  "/Library/Preferences/SystemConfiguration/com.apple.smb.server.plist"
                ]
                ++ map customSystemPlist (lib.attrNames config.system.defaults.CustomSystemPreferences)
              )
            );
          };
        pam.text = mkStampGate {
          name = "pam";
          key = config.security.pam.services.sudo_local;
          paths = map lib.escapeShellArg [
            "/etc/pam.d/sudo"
            "/etc/pam.d/sudo_local"
          ];
        };
        users.text = lib.mkMerge [
          (mkStampGate (usersStamp // { name = "users"; }))
          (lib.mkOrder 2010 ''
            (( !_users_run )) || /bin/cp -f /var/db/nix-darwin-users.stamp /var/db/nix-darwin-checks-users.stamp
          '')
        ];
        applications.text = mkStampGate {
          name = "applications";
          key = "${config.system.build.applications}";
          paths = [ (lib.escapeShellArg appsDir) ];
          bypass = "{ [[ ! -d ${lib.escapeShellArg appsDir} || -L ${lib.escapeShellArg appsDir} ]] || ${appEntries ""}; }";
        };
        power.text = lib.mkMerge [
          (mkStampGate {
            name = "power";
            key = {
              inherit (config) power;
              inherit (darwin) acHighPowerMode;
            };
            paths = [ "/Library/Preferences/com.apple.PowerManagement*.plist" ];
          })
          (lib.mkOrder 1550 (
            lib.optionalString darwin.acHighPowerMode ''
              [[ ''${ /usr/bin/pmset -g cap 2>/dev/null; } != *highpowermode* ]] || /usr/bin/pmset -c powermode 2
            ''
          ))
        ];
      };

      # --- [LAUNCHD] --------------------------------------------------------------------

      config.launchd.daemons =
        lib.mapAttrs (
          _: job:
          let
            log = "/var/log/${job.binary}.log";
          in
          {
            serviceConfig =
              removeAttrs job [
                "binary"
                "source"
              ]
              // {
                ProgramArguments = [
                  "${bootDir}/${job.binary}"
                  (builtins.hashString "sha256" job.source.text)
                ];
                StandardOutPath = log;
                StandardErrorPath = log;
              };
          }
        ) bootJobs
        // {
          activate-system.script = lib.mkBefore "${stampStatInit}${hasEntriesInit}";
        };
    };
}
