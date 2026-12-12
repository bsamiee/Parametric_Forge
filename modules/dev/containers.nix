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
          rootless.daemon.settings = {
            log-driver = lib.mkDefault "local";
            builder.gc = gc;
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

      dockerDir = "${config.xdg.configHome}/docker";
      dockerCfg = "${dockerDir}/config.json";
      colimaHome = "${config.xdg.stateHome}/colima";
      colimaTemplate = "${config.home.sessionVariables.COLIMA_HOME}/_templates/default.yaml";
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
        DOCKER_CONFIG = dockerDir;
      }
      // lib.optionalAttrs isDarwin { TART_HOME = tartHome; };

      # --- [DOCKER_CLI]

      local.jsonPatches.dockerCli = lib.mkIf isDarwin {
        file = dockerCfg;
        create = true;
        mode = "0600";
        expr = "$patch + .";
        patch.credsStore = "osxkeychain";
      };

      # --- [COLIMA]

      services.colima = lib.mkIf isDarwin {
        enable = true;
        package = pkgs.local.colima;
        dockerPackage = docker;
        colimaHomeDir = colimaHome;
        profiles.default = { };
      };
      home.activation.colimaDefaults = lib.mkIf (isDarwin && config.services.colima.enable) (
        lib.hm.dag.entryAfter [ "linkGeneration" ] ''
          (
            template=${lib.escapeShellArg colimaTemplate}
            [[ ! -e $template && ! -L $template ]] || exit 0
            if [[ -v DRY_RUN ]]; then
              printf 'seed %s\n' "$template"
              exit 0
            fi
            install -d -m 0700 -- "''${template%/*}"
            seed=$(mktemp -- "$template.XXXXXX")
            trap 'rm -f -- "$seed"' EXIT
            install -m 0600 -- ${colimaDefaults} "$seed"
            ln -T -- "$seed" "$template" || [[ -e $template || -L $template ]]
          )
        ''
      );

      # --- [CLEANERS]

      local.redeploy.cleaners = lib.mkIf isDarwin (
        {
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
        }
        // lib.optionalAttrs config.services.colima.enable {
          colima = {
            tier = "deep";
            command = ''
              export COLIMA_HOME=${lib.escapeShellArg config.home.sessionVariables.COLIMA_HOME}
              [[ -S $COLIMA_HOME/default/docker.sock ]] || exit 0
              ${lib.getExe docker} --host "unix://$COLIMA_HOME/default/docker.sock" builder prune --force
            '';
          };
        }
      );
    };
}
