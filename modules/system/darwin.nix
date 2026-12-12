{ stampStatInit, ... }:
{
  flake.modules.darwin.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) host user;
      darwin = config.local.darwin;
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
        paths = [ "/var/db/dslocal/nodes/Default/users" ];
      };
      etcParentDirs =
        config.environment.etc
        |> lib.filterAttrs (_: f: f.enable)
        |> lib.mapAttrsToList (_: f: dirOf "/etc/${f.target}")
        |> lib.unique;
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
            [[ ! -f ${stamp} ]] || IFS= read -r ${v}_prev <${stamp} || true
            ${v}_run=0
            [[ ''$${v}_prev == "''$${v}_sig" ]] || ${v}_run=1
            ${lib.optionalString (bypass != null) "if (( ${v}_run == 0 )) && ${bypass}; then ${v}_run=1; fi"}
            if (( ${v}_run )); then
          '';
          close = ''
              ${
                if bypass != null then
                  ''
                    if ! ${bypass}; then
                      printf '%s\n' "${sig}" >${stamp}
                    fi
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
      mkStampBlock =
        { body, ... }@args:
        let
          spec = stampSpec (removeAttrs args [ "body" ]);
        in
        ''
          ${spec.open}
          ${body}
          ${spec.close}
        '';

      # --- [BOOT_SCRIPTS] ---------------------------------------------------------------

      sysctlPairs =
        darwin.sysctl |> lib.mapAttrsToList (k: v: "${k}=${toString v}") |> lib.escapeShellArgs;
      mkVolumeMount =
        name: vol:
        let
          alreadyMounted =
            if vol.sentinel != null then
              "[ ! -d ${lib.escapeShellArg vol.sentinel} ] || exit 0"
            else
              ''if /sbin/mount | /usr/bin/grep -qF " on $mp ("; then exit 0; fi'';
          ensureMountPoint =
            if vol.synthetic != null then
              ''
                if [ ! -d "$mp" ]; then
                  /usr/bin/grep -qE ${lib.escapeShellArg "^${vol.synthetic}([[:space:]]|$)"} /etc/synthetic.conf 2>/dev/null \
                    || printf '%s\n' ${lib.escapeShellArg vol.synthetic} >>/etc/synthetic.conf
                  /System/Library/Filesystems/apfs.fs/Contents/Resources/apfs.util -t || true
                fi
              ''
            else
              ''
                parent=''${mp%/*}
                /bin/wait4path "''${parent:-/}"
                [ -d "$mp" ] || /bin/mkdir -p "$mp"
              '';
          unlockBlock = lib.optionalString (vol.encrypted != null) ''
            if /usr/sbin/diskutil info "$uuid" | /usr/bin/grep -q 'Locked:.*Yes'; then
              /usr/bin/security find-generic-password -s ${lib.escapeShellArg vol.encrypted.service} -a ${lib.escapeShellArg vol.encrypted.account} -w /Library/Keychains/System.keychain \
                | /usr/sbin/diskutil apfs unlockVolume "$uuid" -nomount -stdinpassphrase
            fi
          '';
          hideBlock = lib.optionalString vol.hide ''
            /usr/bin/chflags hidden "$mp"
          '';
          noLogBlock = lib.optionalString vol.fseventsNoLog ''
            [ -d "$mp/.fseventsd" ] || /bin/mkdir -p "$mp/.fseventsd"
            /bin/chmod 0700 "$mp/.fseventsd"
            [ -f "$mp/.fseventsd/no_log" ] || : >"$mp/.fseventsd/no_log"
          '';
          neverIndexBlock = lib.optionalString vol.metadataNeverIndex ''
            [ -f "$mp/.metadata_never_index" ] || : >"$mp/.metadata_never_index"
          '';
          ownerBlock = lib.optionalString (vol.owner != null) ''
            current_owner=$(/usr/bin/stat -f '%Su:%Sg' "$mp")
            [ "$current_owner" = ${lib.escapeShellArg "${vol.owner}:${vol.group}"} ] \
              || /usr/sbin/chown ${lib.escapeShellArg "${vol.owner}:${vol.group}"} "$mp"
          '';
          postCheck = lib.optionalString (vol.sentinel != null) ''
            [ -d ${lib.escapeShellArg vol.sentinel} ]
          '';
        in
        # Runs before /nix/store mounts; strictly POSIX /bin/sh + host binaries; zero tmutil -v
        pkgs.writeText "mount-volume-${name}" ''
          #!/bin/sh
          set -eu
          mp=${lib.escapeShellArg vol.mountPoint}
          uuid=${lib.escapeShellArg vol.uuid}
          ${alreadyMounted}
          ${ensureMountPoint}
          current_mp=$(/usr/sbin/diskutil info -plist "$uuid" 2>/dev/null | /usr/bin/plutil -extract MountPoint raw - 2>/dev/null || true)
          if [ -n "$current_mp" ] && [ "$current_mp" != "$mp" ]; then
            /usr/sbin/diskutil unmount force "$uuid"
          fi
          ${unlockBlock}/usr/sbin/diskutil mount ${lib.optionalString vol.nobrowse "nobrowse "}-mountOptions ${lib.escapeShellArg (lib.concatStringsSep "," vol.mountOptions)} -mountPoint "$mp" "$uuid"
          ${hideBlock}${noLogBlock}${neverIndexBlock}${ownerBlock}${postCheck}'';
      volumeScripts = lib.mapAttrs mkVolumeMount volumes;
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
        if ! /sbin/mount | /usr/bin/grep -qF " on $mp (tmpfs,"; then
          [ -d "$mp" ] || /bin/mkdir -p "$mp"
          /sbin/mount_tmpfs -e -s ${lib.escapeShellArg tmpfsCfg.size} -o noatime,nobrowse "$mp"
        fi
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
      libexecScripts =
        lib.mapAttrs' (name: drv: lib.nameValuePair "mount-volume-${name}" drv) volumeScripts
        // bootScripts;

      # --- [FEATURE_FLAGS] --------------------------------------------------------------

      plistFormat = pkgs.formats.plist { };
      featureFlagDir = "/Library/Preferences/FeatureFlags/Domain";
      featureFlagManifest = "/var/db/nix-darwin-feature-flags.list";
      featureFlagPlists = lib.mapAttrs (domain: flags: plistFormat.generate "${domain}.plist" flags) {
        IntelligenceFlow = {
          Campo.Enabled = false;
          IntelligenceFlow.Enabled = false;
          Linwood.Enabled = false;
        };
        GenerativeLearningPlatform = {
          PlatformDaemons.Enabled = false;
          ObservationIndexing.Enabled = false;
          MailIndexing.Enabled = false;
        };
        Tamale.DaemonEnabled.Enabled = false;
        Spotlight = {
          EmbeddingDonation.Enabled = false;
          EmbeddingImport.Enabled = false;
          FullTextFileEmbedding.Enabled = false;
          GenerativeSearch.Enabled = false;
          GenerativeSearchMail.Enabled = false;
          VectorIndex.Enabled = false;
          PersonalAnswersSiri.Enabled = false;
          PersonalAnswersSpotlightUI.Enabled = false;
        };
        SpotlightKnowledge = {
          SpotlightKnowledgePipelineGLPEmbeddings.Enabled = false;
          SpotlightKnowledgePipelineGLPIndexing.Enabled = false;
          SpotlightKnowledgePipelineGLPMailAttachments.Enabled = false;
        };
        GenerativeModels = {
          GenerativeModelsAvailability.Enabled = false;
          PQAIndexingReadiness.Enabled = false;
        };
        PrivateCloudCompute = {
          vaultConfiguration.Enabled = false;
          featureUsageAnalyzer.Enabled = false;
        };
      };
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
                  default = true;
                };
                metadataNeverIndex = lib.mkOption {
                  type = lib.types.bool;
                  default = true;
                };
              };
            }
          );
        };
        devCacheDir = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          readOnly = true;
          default =
            if config.local.darwin.volumes ? developer then
              "${config.local.darwin.volumes.developer.mountPoint}/.cache"
            else
              null;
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
          enable = lib.mkEnableOption "demand-paged tmpfs scratch mount" // {
            default = true;
          };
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

      config._module.args = { inherit mkStampGate; };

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
          (lib.mkOrder 100 "${stampStatInit}${hasEntriesInit}")
          ''
            [[ ! -e /usr/local/libexec/nix-store-mount ]] || /bin/rm -f -- /usr/local/libexec/nix-store-mount
            ${mkStampBlock {
              name = "darwin-boot";
              key = libexecScripts;
              paths = [ (lib.escapeShellArg bootDir) ];
              body = ''
                /usr/bin/install -d -m 0755 -o root -g wheel ${bootDir}
                _boot_ng=0
                shopt -q nullglob || { _boot_ng=1; shopt -s nullglob; }
                for _boot_script in ${bootDir}/*; do
                  case ''${_boot_script##*/} in
                    ${lib.concatStringsSep "|" (map lib.escapeShellArg (lib.attrNames libexecScripts))}) ;;
                    *) /bin/rm -f -- "$_boot_script" ;;
                  esac
                done
                (( !_boot_ng )) || shopt -u nullglob
                ${lib.concatMapStringsSep "\n" (
                  scriptName:
                  let
                    src = libexecScripts.${scriptName};
                    bin = "${bootDir}/${scriptName}";
                  in
                  ''
                    /usr/bin/cmp -s ${src} ${lib.escapeShellArg bin} 2>/dev/null \
                      || /usr/bin/install -m 0755 -o root -g wheel ${src} ${lib.escapeShellArg bin}
                  ''
                ) (lib.attrNames libexecScripts)}
              '';
            }}
          ''
        ];
        fonts.text = mkStampGate {
          name = "fonts";
          key = "${config.system.build.fonts}";
          paths = [ (lib.escapeShellArg "/Library/Fonts/Nix Fonts") ];
        };
        etc.text = mkStampGate {
          name = "etc";
          key = "${config.system.build.etc}";
          paths = map lib.escapeShellArg ([ "/etc/static" ] ++ etcParentDirs);
        };
        groups.text = mkStampGate {
          name = "groups";
          key = {
            inherit (config.users) knownGroups;
            groups = lib.filterAttrs (_: g: lib.elem g.name config.users.knownGroups) config.users.groups;
          };
          paths = [ "/var/db/dslocal/nodes/Default/groups" ];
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
            if (( _users_run )); then
              /bin/cp -f /var/db/nix-darwin-users.stamp /var/db/nix-darwin-checks-users.stamp
            fi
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
              if [[ ''${ /usr/bin/pmset -g cap 2>/dev/null; } == *highpowermode* ]]; then
                /usr/bin/pmset -c powermode 2
              fi
            ''
          ))
        ];
        postActivation.text = lib.mkMerge [
          (mkStampBlock {
            name = "tailspin";
            key = "enabled";
            paths = [ "/var/db/tailspin_config.plist" ];
            body = ''
              [[ ''${ /usr/bin/tailspin info 2>&1; } != *'tailspin has been disabled'* ]] || /usr/bin/tailspin enable >/dev/null
            '';
          })
          (mkStampGate {
            name = "feature-flags";
            key = featureFlagPlists;
            paths = [
              (lib.escapeShellArg featureFlagManifest)
            ]
            ++ map (d: lib.escapeShellArg "${featureFlagDir}/${d}.plist") (lib.attrNames featureFlagPlists);
            order = {
              open = 1260;
              close = 1280;
            };
          })
          (lib.mkOrder 1270 ''
            /usr/bin/install -d -m 0755 -o root -g wheel /Library/Preferences/FeatureFlags ${lib.escapeShellArg featureFlagDir}
            declare -A _ff_keep=(${
              lib.concatMapStringsSep " " (d: "[${lib.escapeShellArg "${d}.plist"}]=1") (
                lib.attrNames featureFlagPlists
              )
            })
            if [[ -f ${lib.escapeShellArg featureFlagManifest} ]]; then
              while IFS= read -r _ff_old; do
                if [[ -n $_ff_old && ! -v _ff_keep[$_ff_old] ]]; then
                  /bin/rm -f -- ${lib.escapeShellArg featureFlagDir}/"$_ff_old"
                fi
              done <${lib.escapeShellArg featureFlagManifest}
            fi
            ${lib.concatMapAttrsStringSep "\n" (
              d: src:
              "/usr/bin/install -m 0644 -o root -g wheel ${src} ${lib.escapeShellArg "${featureFlagDir}/${d}.plist"}"
            ) featureFlagPlists}
            printf '%s\n' ${
              lib.escapeShellArgs (map (d: "${d}.plist") (lib.attrNames featureFlagPlists))
            } >${lib.escapeShellArg featureFlagManifest}
          '')
        ];
      };

      # --- [LAUNCHD] --------------------------------------------------------------------

      config.launchd.daemons =
        lib.mapAttrs' (
          name: _:
          let
            bin = "${bootDir}/mount-volume-${name}";
            log = "/var/log/mount-volume-${name}.log";
          in
          lib.nameValuePair "volume-${name}" {
            serviceConfig = {
              KeepAlive.SuccessfulExit = false;
              ProgramArguments = [ bin ];
              StandardOutPath = log;
              StandardErrorPath = log;
            };
          }
        ) volumes
        // {
          activate-system.script = lib.mkBefore "${stampStatInit}${hasEntriesInit}";
          sysctl-tuning.serviceConfig = {
            ProgramArguments = [ "${bootDir}/sysctl-tuning" ];
            RunAtLoad = true;
            StandardOutPath = "/var/log/sysctl-tuning.log";
            StandardErrorPath = "/var/log/sysctl-tuning.log";
          };
          tmpfs-scratch = lib.mkIf tmpfsCfg.enable {
            serviceConfig = {
              ProgramArguments = [ "${bootDir}/mount-tmpfs-scratch" ];
              RunAtLoad = true;
              StandardOutPath = "/var/log/mount-tmpfs-scratch.log";
              StandardErrorPath = "/var/log/mount-tmpfs-scratch.log";
            };
          };
        };
    };
}
