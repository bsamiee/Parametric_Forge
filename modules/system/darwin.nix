{
  flake.modules.darwin.base =
    {
      config,
      lib,
      ...
    }:
    let
      inherit (config.local) darwin host user;
      maxfiles = {
        soft = 65536;
        hard = 245760;
      };

      # --- [VOLUME_MOUNT] ---------------------------------------------------------------

      # Boot daemons run before the store mounts, so each script is inline POSIX sh over host binaries
      mountScript =
        name: vol:
        let
          inherit (lib) escapeShellArg;
        in
        ''
          set -eu
          mp=${escapeShellArg vol.mountPoint} uuid=${escapeShellArg (lib.toUpper vol.uuid)}
          fail() { printf 'volume-${name}: %s\n' "$*" >&2; exit 1; }
          field() { printf '%s\n' "$info" | /usr/bin/plutil -extract "$1" raw - 2>/dev/null || :; }
          info=$(/usr/sbin/diskutil info -plist "$uuid") || fail "APFS volume $uuid unavailable"
          current=$(field MountPoint)
          if [ "$current" != "$mp" ]; then
            [ -z "$current" ] || fail "$uuid already mounted at $current"
            ${
              {
                true = ''[ -d "$mp" ] || fail "missing synthetic mount point $mp"'';
                false = ''/bin/mkdir -p "$mp"'';
              }
              .${lib.boolToString vol.synthetic}
            }
            ${lib.optionalString (vol.keychain != null) ''
              [ "$(field Locked)" != true ] || /usr/bin/security find-generic-password -s ${escapeShellArg vol.keychain} -a ${escapeShellArg vol.keychain} -w /Library/Keychains/System.keychain |
                /usr/sbin/diskutil apfs unlockVolume "$uuid" -nomount -stdinpassphrase
            ''}
            /usr/sbin/diskutil mount ${lib.optionalString vol.hide "nobrowse "}-mountOptions rw,noatime,nosuid,nodev,owners -mountPoint "$mp" "$uuid"
            info=$(/usr/sbin/diskutil info -plist "$mp")
            [ "$(field VolumeUUID)" = "$uuid" ] || fail "expected $uuid at $mp"
          fi
          ${lib.optionalString vol.hide ''/usr/bin/chflags hidden "$mp"''}
          ${lib.optionalString (
            vol.sentinel != null
          ) ''[ -d ${escapeShellArg vol.sentinel} ] || fail "missing ${vol.sentinel}"''}
        '';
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
                synthetic = lib.mkEnableOption "a mount point that /etc/synthetic.conf supplies";
                hide = lib.mkEnableOption "hiding the volume from Finder";
                keychain = lib.mkOption {
                  type = lib.types.nullOr lib.types.str;
                  default = null;
                  description = "System keychain service and account holding the volume passphrase.";
                };
                sentinel = lib.mkOption {
                  type = lib.types.nullOr lib.types.str;
                  default = null;
                };
              };
            }
          );
        };
        sysctl = lib.mkOption {
          type = lib.types.attrsOf (lib.types.either lib.types.int lib.types.str);
          default = { };
        };
      };

      # --- [DEFINITIONS] ----------------------------------------------------------------

      config.local.darwin.sysctl = {
        "kern.maxvnodes" = 1048576;
        "kern.ipc.somaxconn" = 2048;
      };

      # --- [SYSTEM] ---------------------------------------------------------------------

      config.documentation.enable = false;
      config.programs.info.enable = false;
      config.system.tools = {
        darwin-uninstaller.enable = false;
        darwin-option.enable = false;
      };
      config.system.defaults.SoftwareUpdate.AutomaticallyInstallMacOSUpdates = false;

      # --- [POWER] ----------------------------------------------------------------------

      config.power = {
        sleep = {
          display = 30;
          computer = "never";
        };
        restartAfterFreeze = true;
      };
      config.system.activationScripts.postActivation.text = ''
        [[ ''${ /usr/bin/pmset -g cap; } != *highpowermode* ]] || /usr/bin/pmset -c powermode 2
      '';

      # --- [LOG_ROTATION] ---------------------------------------------------------------

      config.system.newsyslog = {
        enable = true;
        files.launchd =
          let
            rotation = {
              count = 3;
              size = "1024";
              flags = [
                "N"
                "Z"
              ];
            };
          in
          lib.optional host.homeManager (
            rotation
            // {
              logfilename = "${host.logDir}/launchd/*.log";
              owner = user.username;
              group = "staff";
              mode = "640";
              flags = [ "G" ] ++ rotation.flags;
            }
          )
          ++ (
            config.launchd.daemons
            |> lib.attrValues
            |> lib.concatMap (d: [
              (d.serviceConfig.StandardOutPath or null)
              (d.serviceConfig.StandardErrorPath or null)
            ])
            |> lib.remove null
            |> lib.unique
            |> map (logfilename: rotation // { inherit logfilename; })
          );
      };

      # --- [LAUNCHD] --------------------------------------------------------------------

      config.launchd.daemons = {
        sysctl-tuning.serviceConfig = {
          ProgramArguments = [
            "/bin/sh"
            "-c"
            ''
              /usr/sbin/sysctl -w ${
                darwin.sysctl |> lib.mapAttrsToList (k: v: "${k}=${toString v}") |> lib.escapeShellArgs
              }
              /bin/launchctl limit maxfiles ${toString maxfiles.soft} ${toString maxfiles.hard}
            ''
          ];
          RunAtLoad = true;
          StandardErrorPath = "/var/log/sysctl-tuning.log";
        };
      }
      // lib.mapAttrs' (
        name: vol:
        lib.nameValuePair ({ nix-store = "darwin-store"; }.${name} or "volume-${name}") {
          serviceConfig = {
            ProgramArguments = [
              "/bin/sh"
              "-c"
              (mountScript name vol)
            ];
            KeepAlive.SuccessfulExit = false;
            StandardErrorPath = "/var/log/volume-${name}.log";
          };
        }
      ) darwin.volumes;
    };
}
