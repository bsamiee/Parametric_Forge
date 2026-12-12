{ launchdJob, ... }:
let

  # --- [DNS] ----------------------------------------------------------------------------

  dnsDomain = "test";
  resolverRel = "resolver/containerization.${dnsDomain}";
in
{

  # --- [DARWIN] -------------------------------------------------------------------------

  flake.modules.darwin.base =
    { lib, mkStampGate, ... }:
    let
      resolverPath = "/etc/${resolverRel}";
      resolverText = ''
        domain ${dnsDomain}
        search ${dnsDomain}
        nameserver 127.0.0.1
        port 2053
      '';
      resolverFile = builtins.toFile "containerization.${dnsDomain}" resolverText;
    in
    {
      system.activationScripts.postActivation.text = lib.mkMerge [
        (mkStampGate {
          name = "container-dns";
          key = resolverText;
          paths = [ (lib.escapeShellArg resolverPath) ];
          order = {
            open = 1230;
            close = 1250;
          };
        })
        (lib.mkOrder 1240 ''
          /usr/bin/install -d -m 0755 /etc/resolver
          /usr/bin/install -m 0644 ${resolverFile} ${lib.escapeShellArg resolverPath}
          /usr/bin/killall -HUP mDNSResponder 2>/dev/null || :
        '')
      ];
    };

  # --- [NIXOS] --------------------------------------------------------------------------

  flake.modules.nixos.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (lib)
        mkDefault
        mkEnableOption
        mkIf
        mkOption
        types
        ;
      cfg = config.local.docker;
      dockerPkg =
        if cfg.rootless then
          config.virtualisation.docker.rootless.package
        else
          config.virtualisation.docker.package;
      # Merge via optionalAttrs so disabling gc stays valid freeform JSON
      gcSettings = lib.optionalAttrs cfg.gc.enable {
        builder.gc = {
          enabled = true;
          inherit (cfg.gc) defaultReservedSpace defaultMaxUsedSpace defaultMinFreeSpace;
        };
      };
    in
    {

      # --- [OPTIONS]

      options.local.docker = {
        enable = mkEnableOption "Docker 29.9+ container runtime";
        role = mkOption {
          type = types.enum [
            "server"
            "runner"
            "workstation"
          ];
          default = "workstation";
        };
        rootless = mkOption {
          type = types.bool;
          default = false;
        };
        firewallBackend = mkOption {
          type = types.enum [
            "nftables"
            "iptables"
          ];
          default = if config.networking.nftables.enable then "nftables" else "iptables";
        };
        logDriver = mkOption {
          type = types.str;
          default = "local";
        };
        liveRestore = mkOption {
          type = types.bool;
          default = cfg.role != "workstation";
        };
        autoPrune = {
          enable = mkOption {
            type = types.bool;
            default = true;
          };
          dates = mkOption {
            type = types.str;
            default = "Sun 04:00";
          };
          randomizedDelaySec = mkOption {
            type = types.str;
            default = "15m";
          };
        };
        gc = {
          enable = mkOption {
            type = types.bool;
            default = true;
          };
          defaultReservedSpace = mkOption {
            type = types.str;
            default = "2GB";
          };
          defaultMaxUsedSpace = mkOption {
            type = types.str;
            default = "20GB";
          };
          defaultMinFreeSpace = mkOption {
            type = types.str;
            default = "10GB";
          };
        };
      };

      # --- [DOCKER]

      config = mkIf cfg.enable {
        assertions = [
          {
            assertion =
              cfg.gc.enable
              -> !lib.any (lib.hasSuffix "%") [
                cfg.gc.defaultReservedSpace
                cfg.gc.defaultMaxUsedSpace
                cfg.gc.defaultMinFreeSpace
              ];
            message = "local.docker.gc: Docker daemon.json parses space limits via units.RAMInBytes and rejects '%' suffixes";
          }
          {
            assertion = !(cfg.rootless && config.virtualisation.docker.enable);
            message = "local.docker: rootless = true is mutually exclusive with rootful virtualisation.docker.enable";
          }
          {
            assertion = !(cfg.rootless && cfg.role == "runner");
            message = "local.docker: rootless = true is incompatible with role = \"runner\"";
          }
          {
            assertion =
              (!cfg.rootless && cfg.firewallBackend == "nftables")
              -> (
                config.networking.nftables.enable
                && !config.networking.nftables.flushRuleset
                && lib.versionAtLeast dockerPkg.version "29.0.0"
              );
            message = "local.docker: firewallBackend = \"nftables\" requires networking.nftables.enable, flushRuleset = false, and Docker >= 29.0";
          }
        ];

        virtualisation.docker = lib.mkMerge [
          (mkIf (!cfg.rootless) {
            enable = true;
            # Upstream enableOnBoot defaults to true; only disable on workstations for socket activation
            enableOnBoot = mkIf (cfg.role == "workstation") (mkDefault false);
            inherit (cfg) logDriver;
            extraPackages = lib.optional (cfg.firewallBackend == "nftables") pkgs.nftables;
            # Omitting storageDriver activates Docker 29.9 native containerd overlayfs (nftables backend calls `nft`)
            daemon.settings = {
              live-restore = cfg.liveRestore;
              userland-proxy = false;
              firewall-backend = cfg.firewallBackend;
            }
            // gcSettings;
            autoPrune = {
              inherit (cfg.autoPrune) enable dates randomizedDelaySec;
            };
          })
          (mkIf cfg.rootless {
            rootless = {
              enable = true;
              setSocketVariable = true;
              daemon.settings = {
                log-driver = cfg.logDriver;
              }
              // gcSettings;
            };
          })
        ];

        systemd.user = mkIf (cfg.rootless && cfg.autoPrune.enable) {
          services.docker-prune = {
            description = "Prune unused rootless Docker resources";
            environment.DOCKER_HOST = "unix://%t/docker.sock";
            serviceConfig = {
              Type = "oneshot";
              ExecStart = "${lib.getExe' dockerPkg "docker"} system prune -f";
            };
          };
          timers.docker-prune = {
            wantedBy = [ "timers.target" ];
            timerConfig = {
              OnCalendar = cfg.autoPrune.dates;
              RandomizedDelaySec = cfg.autoPrune.randomizedDelaySec;
              Persistent = true;
            };
          };
        };
      };
    };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.dev =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      inherit (config.local) host;

      # --- [PATHS]

      dockerDir = "${config.xdg.configHome}/docker";
      dockerCfg = "${dockerDir}/config.json";
      colimaHome = "${config.xdg.stateHome}/colima";
      containerAppRoot = "${config.home.homeDirectory}/Library/Application Support/com.apple.container";
      containerExe = lib.getExe containerPkg;
      colimaExe = lib.getExe pkgs.local.colima;
      tartExe = lib.getExe pkgs.tart;
      jqExe = lib.getExe pkgs.jq;

      # --- [CONFIG_DATA]

      tomlFormat = pkgs.formats.toml { };
      dockerPatch = {
        cliPluginsExtraDirs = [ "${pkgs.docker-buildx}/libexec/docker/cli-plugins" ];
      }
      // lib.optionalAttrs isDarwin { credsStore = "osxkeychain"; };
      containerCfg = tomlFormat.generate "container-config.toml" {
        build = {
          cpus = 4;
          memory = "4gb";
        };
        container.memory = "2gb";
        dns.domain = dnsDomain;
      };

      # --- [CONTAINER_PACKAGE]

      # CONTAINER_INSTALL_ROOT supplies immutable defaults without blocking user ~/.config overrides
      containerPkg =
        pkgs.runCommandLocal "container-configured"
          {
            nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
            meta.mainProgram = "container";
          }
          ''
            mkdir -p "$out/bin" "$out/etc/container"
            ln -s ${pkgs.container}/libexec "$out/libexec"
            ln -s ${pkgs.container}/share "$out/share"
            ln -s ${containerCfg} "$out/etc/container/config.toml"
            for bin in container container-apiserver; do
              makeBinaryWrapper "${pkgs.container}/bin/.$bin-wrapped" "$out/bin/$bin" \
                --set-default CONTAINER_INSTALL_ROOT "$out"
            done
          '';

      # --- [COLIMA_IDLE_STOP]

      # Stops default Colima profile after 30 min with zero running containers
      colimaIdleStop = pkgs.writeShellApplication {
        name = "colima-idle-stop";
        runtimeInputs = [
          pkgs.local.colima
          pkgs.docker-client
        ];
        runtimeEnv.COLIMA_HOME = colimaHome;
        text = ''
          enable -f rm rm 2>/dev/null || :
          sock=${lib.escapeShellArg "${colimaHome}/default/docker.sock"}
          state=${lib.escapeShellArg "${colimaHome}/idle-checks"}
          reset_exit() { rm -f -- "$state"; exit 0; }
          [[ -S $sock ]] || reset_exit
          colima status >/dev/null 2>&1 || reset_exit
          running=''${ docker --host "unix://$sock" ps -q 2>/dev/null; } || exit 0
          [[ -z $running ]] || reset_exit
          prev=0
          [[ ! -f $state ]] || IFS= read -r prev <"$state" || prev=0
          [[ $prev =~ ^[0-9]+$ ]] || prev=0
          checks=$(( prev + 1 ))
          (( checks >= 6 )) || { printf '%d\n' "$checks" >"$state"; exit 0; }
          rm -f -- "$state"
          exec colima stop
        '';
      };
    in
    {

      # --- [PACKAGES]

      home.packages = [
        pkgs.docker-client
      ]
      ++ lib.optionals isDarwin [
        containerPkg
        pkgs.docker-credential-helpers
        pkgs.local.lima
        pkgs.tart
      ];

      # --- [SESSION_VARIABLES]

      home.sessionVariables = {
        DOCKER_CONFIG = dockerDir;
      }
      // lib.optionalAttrs isDarwin {
        COLIMA_SAVE_CONFIG = "false";
        TESTCONTAINERS_DOCKER_SOCKET_OVERRIDE = "/var/run/docker.sock";
        TART_HOME = "${config.xdg.cacheHome}/tart";
      };

      # --- [DOCKER_CLI]

      local.jsonPatches.dockerCli = {
        file = dockerCfg;
        create = true;
        mode = "0600";
        patch = dockerPatch;
      };

      # --- [COLIMA]

      # Immutable /nix/store colima.yaml with zero always-on LaunchAgent
      services.colima = lib.mkIf isDarwin {
        enable = true;
        package = pkgs.local.colima;
        colimaHomeDir = colimaHome;
        profiles.default = {
          setDockerHost = true;
          settings = {
            cpu = 4;
            memory = 8;
            disk = 40;
            vmType = "vz";
            mountType = "virtiofs";
            rosetta = true;
            nestedVirtualization = true;
            portForwarder = "grpc";
            sshConfig = false;
            docker = {
              log-driver = "local";
              builder.gc = {
                enabled = true;
                defaultReservedSpace = "2GB";
                defaultMaxUsedSpace = "8GB";
                defaultMinFreeSpace = "4GB";
              };
            };
            provision = [
              {
                mode = "system";
                script = ''
                  #!/bin/sh
                  set -eu
                  dev=$(findmnt -nvo SOURCE -T /var/lib/docker 2>/dev/null || true)
                  dev=''${dev%%"["*}
                  if [ -b "$dev" ]; then
                    tune2fs -o discard "$dev"
                    mount -o remount,discard /var/lib/docker
                  fi
                '';
              }
            ];
          };
        };
      };

      launchd.agents.colima-idle-stop = lib.mkIf (isDarwin && config.services.colima.enable) {
        enable = true;
        config = launchdJob {
          name = "colima-idle-stop";
          argv = [ (lib.getExe colimaIdleStop) ];
          logDir = "${host.logDir}/launchd";
          extra.StartInterval = 300;
        };
      };

      # --- [APPLE_CONTAINER]

      home.activation.containerApiserverSync = lib.mkIf isDarwin (
        lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          plist=${lib.escapeShellArg "${containerAppRoot}/apiserver/apiserver.plist"}
          [[ ! -f $plist ]] || /usr/bin/grep -qF ${lib.escapeShellArg "${containerPkg}"} "$plist" || run ${containerExe} system stop || :
        ''
      );
      local.activationStamps.containerApiserverSync = lib.mkIf isDarwin {
        paths = [ (lib.escapeShellArg "${containerAppRoot}/apiserver/apiserver.plist") ];
      };

      # --- [CLEANERS]

      local.redeploy.cleaners = lib.mkIf isDarwin (
        {
          container = {
            tier = "deep";
            command = ''
              ${containerExe} system status >/dev/null 2>&1 || exit 0
              ids=''${ ${containerExe} ls --format json 2>/dev/null; } || ids=""
              [[ -z $ids ]] || {
                mapfile -t running < <(${jqExe} -r '.[] | select(.status == "running") | .configuration.id' <<<"$ids")
                (( ! ''${#running[@]} )) || ${containerExe} clean "''${running[@]}" >/dev/null 2>&1 || :
              }
              ${containerExe} builder stop >/dev/null 2>&1 || :
              ${containerExe} builder delete --force >/dev/null 2>&1 || :
              ${containerExe} prune >/dev/null 2>&1 || :
              ${containerExe} image prune --all >/dev/null 2>&1 || :
              ${containerExe} volume prune >/dev/null 2>&1 || :
              ${containerExe} network prune >/dev/null 2>&1 || :
              ids=''${ ${containerExe} ls --format json 2>/dev/null; } || exit 0
              [[ -n $ids ]] || exit 0
              ${jqExe} -e 'all(.status != "running")' <<<"$ids" >/dev/null 2>&1 || exit 0
              ${containerExe} system stop >/dev/null 2>&1 || :
            '';
          };
          tart = {
            tier = "deep";
            unlessRunning = "tart";
            command = ''
              export TART_HOME=${lib.escapeShellArg "${config.xdg.cacheHome}/tart"}
              ${tartExe} prune --gc --entries=caches --space-budget=40 >/dev/null 2>&1 || :
              vms=''${ ${tartExe} list --source local --format json 2>/dev/null; } || exit 0
              mapfile -t stale < <(${jqExe} -r '.[] | select((.Running | not) and (.Name | startswith("ephemeral-"))) | .Name' <<<"$vms")
              (( ! ''${#stale[@]} )) || ${tartExe} delete "''${stale[@]}" >/dev/null 2>&1 || :
            '';
          };
        }
        // lib.optionalAttrs config.services.colima.enable {
          colima = {
            tier = "deep";
            command = ''
              export COLIMA_HOME=${lib.escapeShellArg colimaHome}
              if ${colimaExe} status >/dev/null 2>&1; then
                ${lib.getExe pkgs.docker-client} --host ${lib.escapeShellArg "unix://${colimaHome}/default/docker.sock"} system prune -f >/dev/null 2>&1 || :
              else
                ${colimaExe} prune --all --force >/dev/null 2>&1 || :
              fi
            '';
          };
        }
      );
    };
}
