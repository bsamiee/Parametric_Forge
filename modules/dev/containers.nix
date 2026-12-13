{ aspects, ... }:
let

  # --- [CONTAINER] ----------------------------------------------------------------------

  dnsDomain = "test";
  containerFor =
    pkgs:
    pkgs.local.container.override {
      settings = {
        build = {
          cpus = 4;
          memory = "4gb";
        };
        container.memory = "2gb";
        dns.domain = dnsDomain;
      };
    };
in
{

  # --- [DARWIN] -------------------------------------------------------------------------

  flake.modules.darwin.base =
    { lib, pkgs, ... }:
    {
      system.activationScripts.postActivation.text = lib.mkOrder 1240 ''
        if [[ ! -e /etc/resolver/containerization.${dnsDomain} && ! -L /etc/resolver/containerization.${dnsDomain} ]]; then
          ${lib.getExe (containerFor pkgs)} system dns create ${dnsDomain}
        fi
      '';
    };

  # --- [NIXOS] --------------------------------------------------------------------------

  flake.modules.nixos.base.imports = [ aspects.nixos.docker ];

  flake.modules.nixos.docker =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.virtualisation) docker;
      nftables = (docker.daemon.settings.firewall-backend or "iptables") == "nftables";

      # --- [BUILDKIT]

      gc = lib.mapAttrs (_: lib.mkDefault) {
        defaultReservedSpace = "2GB";
        defaultMaxUsedSpace = "20GB";
        defaultMinFreeSpace = "10GB";
      };
    in
    {

      # --- [DOCKER]

      virtualisation.docker = lib.mkMerge [
        (lib.mkIf (pkgs ? local.docker) {
          package = lib.mkDefault pkgs.local.docker;
          rootless.package = lib.mkDefault docker.package;
        })
        (lib.mkIf docker.enable {
          logDriver = lib.mkDefault "local";
          extraPackages = lib.optional nftables pkgs.nftables;
          daemon.settings = {
            userland-proxy = lib.mkDefault false;
            firewall-backend = lib.mkDefault (
              if config.networking.nftables.enable then "nftables" else "iptables"
            );
            builder.gc = gc;
          };
        })
        (lib.mkIf docker.rootless.enable {
          rootless = {
            setSocketVariable = lib.mkIf (!docker.enable) (lib.mkDefault true);
            daemon.settings = {
              log-driver = lib.mkDefault "local";
              builder.gc = gc;
            };
          };
        })
      ];

      assertions = [
        {
          assertion =
            (docker.enable && nftables)
            -> (
              config.networking.nftables.enable
              && !config.networking.nftables.flushRuleset
              && lib.versionAtLeast docker.package.version "29.0.0"
            );
          message = "Docker nftables requires Docker 29+, networking.nftables.enable, and flushRuleset = false";
        }
      ];
    };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.dev =
    {
      config,
      lib,
      pkgs,
      pkgFor,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin;

      # --- [PATHS]

      inherit (config.services) colima;
      colimaHome = config.home.sessionVariables.COLIMA_HOME;
      colimaTemplate = "${colimaHome}/_templates/default.yaml";
      colimaProfile = colima.profiles.default.name;
      tartHome = "${config.xdg.stateHome}/tart";
      container = containerFor pkgs;
      docker = pkgFor "docker-client";
      tart = pkgFor "tart";
      jqExe = lib.getExe pkgs.jq;

      # --- [CONFIG_DATA]

      colimaDefaults = (pkgs.formats.yaml { }).generate "colima.yaml" {
        cpu = 4;
        memory = 8;
        disk = 40;
        vmType = "vz";
        rosetta = true;
        nestedVirtualization = true;
        portForwarder = "grpc";
        sshConfig = false;
        docker = {
          log-driver = "local";
          builder.gc = {
            defaultReservedSpace = "2GB";
            defaultMaxUsedSpace = "8GB";
            defaultMinFreeSpace = "4GB";
          };
        };
      };

    in
    {

      # --- [PACKAGES]

      home.packages = [
        docker
      ]
      ++ lib.optionals isDarwin [
        container
        pkgs.docker-credential-helpers
        pkgs.local.lima
        tart
      ];

      # --- [SESSION_VARIABLES]

      home.sessionVariables = {
        DOCKER_CONFIG = "${config.xdg.configHome}/docker";
      }
      // lib.optionalAttrs isDarwin { TART_HOME = tartHome; };

      # --- [COLIMA]

      services.colima = lib.mkIf isDarwin {
        enable = true;
        package = pkgs.local.colima;
        dockerPackage = docker;
        colimaHomeDir = "${config.xdg.stateHome}/colima";
        profiles.default = { };
      };
      local.initialFiles.colimaDefaults = lib.mkIf (isDarwin && colima.enable) {
        target = colimaTemplate;
        source = colimaDefaults;
      };

      # --- [CLEANERS]

      local.redeploy.cleaners = lib.mkIf isDarwin {
        container = {
          tier = "deep";
          command = ''
            container=${lib.getExe container}
            status=''${ "$container" system status --format json; } || {
              ${jqExe} -e '.status == "unregistered"' <<<"$status" >/dev/null && exit 0
              printf '%s\n' "$status" >&2
              exit 1
            }
            "$container" list --quiet | /usr/bin/xargs -r "$container" clean --
            "$container" image prune
          '';
        };
        tart = {
          tier = "deep";
          unlessRunning = "tart";
          command = ''
            export TART_HOME=${lib.escapeShellArg tartHome}
            ${lib.getExe tart} prune --gc --entries=caches --space-budget=40
            # Match Tart's F_SETLK on config.json before removing listeners left by stopped guests.
            ${lib.getExe pkgs.zsh} -ef <<'ZSH'
            zmodload zsh/system
            for vm in "$TART_HOME"/vms/*(N/); do
              [[ -f $vm/config.json && ! -L $vm/config.json ]] || continue
              zsystem flock -f lock -t 0.01 "$vm/config.json" || { (( $? == 2 )) && continue; exit 1; }
              rm -f -- "$vm"/(control|vsock-<->).sock(N=)
              zsystem flock -u "$lock"
            done
            ZSH
          '';
        };
        colima = lib.mkIf (colima.enable && colima.package != null && colima.profiles ? default) {
          tier = "deep";
          command = ''
            socket=${lib.escapeShellArg "${colimaHome}/${colimaProfile}/docker.sock"}
            [[ -S $socket ]] || exit 0
            export COLIMA_HOME=${lib.escapeShellArg colimaHome}
            export LIMA_HOME=${
              lib.escapeShellArg (
                lib.optionalString (colima.limaHomeDir != null) config.home.sessionVariables.LIMA_HOME
              )
            }
            vm=(${lib.getExe colima.package} --profile ${lib.escapeShellArg colimaProfile})
            profiles=''${ "''${vm[@]}" list --json; }
            ${jqExe} -es 'any(.[]; .status == "Running" and (.runtime | IN("docker", "docker+k3s")))' \
              <<<"$profiles" >/dev/null || case $? in 1) exit 0 ;; *) exit "$?" ;; esac
            # Address the embedded builder directly, independent of CLI contexts and selected builders.
            ${lib.getExe colima.curlPackage} --disable --silent --show-error --fail-with-body \
              --noproxy '*' --unix-socket "$socket" --request POST http://localhost/build/prune
            "''${vm[@]}" ssh -- sudo fstrim -a
          '';
        };
      };
    };
}
