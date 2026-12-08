{
  config,
  inputs,
  lib,
  self,
  withSystem,
  ...
}:
let
  inherit (lib) mkOption types;
  inherit (config.local)
    network
    users
    profiles
    hosts
    ;
  inherit (config.flake.modules)
    generic
    darwin
    nixos
    homeManager
    ;
  flakeSystems = config.systems;

  # --- [HOST_SCHEMA] --------------------------------------------------------------------

  modulesOfPrefix =
    prefix:
    nixos
    |> lib.filterAttrs (name: _: lib.hasPrefix prefix name)
    |> lib.mapAttrs' (name: lib.nameValuePair (lib.removePrefix prefix name));
  vmGuests = modulesOfPrefix "vm-";
  vpsProviders = modulesOfPrefix "vps-";
  derived =
    type: default:
    mkOption {
      inherit type default;
      readOnly = true;
    };
  moduleList = mkOption {
    type = types.listOf types.deferredModule;
    default = [ ];
  };
  hostType = types.submodule (
    { name, config, ... }:
    let
      isDarwin = config.kind == "darwin";
      isVm = config.kind == "nixos-vm";
      isVps = config.kind == "nixos-vps";
      isExternal = config.kind == "external-linux";
      memberOf =
        names:
        mkOption (
          {
            type = (if isExternal then types.nullOr else lib.id) (types.enum names);
          }
          // lib.optionalAttrs isExternal { default = null; }
        );
      kindSystems = lib.filter (lib.hasSuffix (if isDarwin then "-darwin" else "-linux")) flakeSystems;
      homeDir =
        if config.user == null then null else "${if isDarwin then "/Users" else "/home"}/${config.user}";
      devRoot = lib.mapNullable (home: "${home}/${if isDarwin then "Developer" else "dev"}") homeDir;
    in
    {
      options = {
        name = derived types.str name;
        kind = mkOption {
          type = types.enum [
            "darwin"
            "nixos-vm"
            "nixos-vps"
            "external-linux"
          ];
        };
        # Required, since a default from the flake's systems list changes with its order
        system = mkOption { type = types.enum kindSystems; };
        profile = memberOf (lib.attrNames profiles);
        user = memberOf (lib.attrNames users);
        label = mkOption {
          type = types.str;
          default = name;
        };
        nixStoreUuid = mkOption {
          type = types.nullOr (
            types.strMatching "[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}"
          );
          default = null;
        };
        rcloneSftp = mkOption {
          type = types.bool;
          default = false;
        };
        # Static uplink of a host whose provider serves no DHCP
        uplink = mkOption {
          type = types.nullOr (
            types.submodule {
              options = {
                mac = mkOption { type = types.strMatching "[[:xdigit:]]{2}(:[[:xdigit:]]{2}){5}"; };
                addresses = mkOption {
                  type = types.nonEmptyListOf (types.strMatching "[[:xdigit:].:]+/[0-9]{1,3}");
                };
                gateways = mkOption { type = types.nonEmptyListOf (types.strMatching "[[:xdigit:].:]+"); };
              };
            }
          );
          default = null;
        };
        # Public ed25519 host key, whose private half an install places at /etc/ssh for sshd and Tailscale SSH alike
        hostKey = mkOption {
          type = types.nullOr (types.strMatching "ssh-ed25519 [A-Za-z0-9+/]{68}");
          default = null;
        };
        vps = {
          provider = mkOption (
            {
              type = (if isVps then lib.id else types.nullOr) (types.enum (lib.attrNames vpsProviders));
            }
            // lib.optionalAttrs (!isVps) { default = null; }
          );
          id = mkOption {
            type = types.nullOr types.ints.positive;
            default = null;
          };
        };
        # Remote builder rows other hosts derive nix.buildMachines from
        builder = mkOption {
          type = types.nullOr (
            types.submodule {
              options = {
                maxJobs = mkOption { type = types.ints.positive; };
                speedFactor = mkOption {
                  type = types.ints.positive;
                  default = 1;
                };
                # VM tests request kvm and nixos-test, which belong only to a builder exposing /dev/kvm
                features = mkOption {
                  type = types.listOf (
                    types.enum [
                      "benchmark"
                      "big-parallel"
                      "nixos-test"
                      "kvm"
                    ]
                  );
                  default = [
                    "benchmark"
                    "big-parallel"
                  ];
                };
              };
            }
          );
          default = null;
        };
        vm = {
          driver = mkOption {
            type = types.enum (lib.attrNames vmGuests);
            default = "vz";
          };
          # Only the vz driver forwards a host port to guest sshd
          sshPort = mkOption {
            type = types.nullOr (types.ints.between 1 65535);
            default = if isVm && config.vm.driver == "vz" then 2222 else null;
          };
        };
        os = moduleList;
        hm = moduleList;

        isDarwin = derived types.bool isDarwin;
        isVm = derived types.bool isVm;
        isVps = derived types.bool isVps;
        homeDir = derived (types.nullOr types.str) homeDir;
        devRoot = derived (types.nullOr types.str) devRoot;
        flakeRoot = derived (types.nullOr types.str) (
          lib.mapNullable (root: "${root}/${users.${config.user}.flakeRepository}") devRoot
        );
        shell = derived types.str "/run/current-system/sw/bin/zsh";
        fqdn = derived types.str "${name}.${network.tailnet.magicDnsSuffix}";
        # First uplink address without its prefix length, which public OpenSSH and installs reach
        address = derived (types.nullOr types.str) (
          lib.mapNullable (uplink: lib.head (lib.splitString "/" (lib.head uplink.addresses))) config.uplink
        );
        # 1Password items an install reads, named for the host
        secretItems = derived (types.attrsOf types.str) (
          lib.mapAttrs (_: suffix: "${lib.toUpper name}_${suffix}") {
            hostKey = "SSH_HOST_KEY/token";
            rootPassword = "ROOT_PASSWORD/password";
          }
        );
        # VPS logins land in the user's Home Manager shell, and deploy-rs reaches root through sudo
        sshUser = derived types.str (if config.user == null then "root" else config.user);
        logDir = derived (types.nullOr types.str) (
          if isDarwin then lib.mapNullable (home: "${home}/Library/Logs") homeDir else null
        );
      };
    }
  );

  # --- [PROFILE_SCHEMA] -----------------------------------------------------------------

  profileType = types.submodule {
    options = {
      os = moduleList;
      hm = moduleList;
    };
  };

  # --- [HOST_BUILDER] -------------------------------------------------------------------

  platforms = {
    darwin = {
      eval = inputs.nix-darwin.lib.darwinSystem;
      os = [
        inputs.home-manager.darwinModules.home-manager
        darwin.base
      ];
      hm = [ homeManager.darwin ];
    };
    nixos = {
      eval = inputs.nixpkgs.lib.nixosSystem;
      os = [
        inputs.nixpkgs.nixosModules.readOnlyPkgs
        inputs.home-manager.nixosModules.home-manager
        nixos.base
      ];
      hm = [ ];
    };
  };

  mkHost =
    host:
    let
      platform = platforms.${if host.isDarwin then "darwin" else "nixos"};
      profile = profiles.${host.profile};
      identity = {
        options.local = {
          host = derived types.raw host;
          user = derived types.raw users.${host.user};
        };
      };
    in
    withSystem host.system (
      { pkgs, ... }:
      platform.eval {
        modules = [
          identity
          generic.base
          {
            nixpkgs.pkgs = pkgs;
            networking.hostName = host.name;
            system.configurationRevision = self.rev or self.dirtyRev or null;
            home-manager = {
              useGlobalPkgs = true;
              useUserPackages = true;
              sharedModules = [ identity ];
              users.${host.user}.imports = [ homeManager.base ] ++ profile.hm ++ platform.hm ++ host.hm;
            };
          }
        ]
        ++ platform.os
        ++ lib.optional host.isVm vmGuests.${host.vm.driver}
        ++ lib.optional host.isVps vpsProviders.${host.vps.provider}
        ++ profile.os
        ++ host.os;
      }
    );
  hostsWhere = predicate: lib.filterAttrs (_: predicate) hosts;

  # --- [DEPLOY_NODE] --------------------------------------------------------------------

  mkDeployNode =
    host: configuration:
    withSystem host.system (
      { pkgs, ... }:
      let
        # The input's activators read deploy-rs from `final`, so they reuse this package set and its deploy-rs build
        deployLib =
          (inputs.deploy-rs.overlays.default (pkgs // { deploy-rs.deploy-rs = pkgs.local.deploy-rs; }) pkgs)
          .deploy-rs.lib;
      in
      {
        # Tailscale SSH sessions live in the tailscaled unit an activation can restart, and OpenSSH sessions survive it
        hostname = if host.address != null then host.address else host.fqdn;
        sshUser = "root";
        # The host substitutes its system from the caches CI fills in place of a copy over the uplink
        remoteBuild = true;
        confirmTimeout = 60;
        profiles.system = {
          user = "root";
          path = deployLib.activate.nixos configuration;
        };
      }
    );
  deployHosts = hostsWhere (host: host.isVps);

  # --- [VM_RUNNER] ----------------------------------------------------------------------

  # Upstream vz-vm.nix asserts this host platform
  vzSystem = "aarch64-darwin";
  # The runner writes its disks into $VZVM_STATE_DIR, else into the caller's working directory
  mkVmRunner =
    host:
    withSystem vzSystem (
      { pkgs, ... }:
      let
        runner = self.nixosConfigurations.${host.name}.config.system.build.vm;
      in
      pkgs.runCommandLocal "vm-${host.name}"
        {
          nativeBuildInputs = [ pkgs.makeShellWrapper ];
          meta = {
            inherit (runner.meta) mainProgram;
            hydraPlatforms = [ ];
          };
        }
        ''
          makeShellWrapper ${lib.getExe runner} "$out/bin/${runner.meta.mainProgram}" \
            --run 'export VZVM_STATE_DIR="''${VZVM_STATE_DIR:-''${XDG_STATE_HOME:-$HOME/.local/state}/vzvm/${host.name}}"'
        ''
    );
in
{
  imports = [ inputs.nix-darwin.flakeModules.default ];

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local = {
    hosts = mkOption { type = types.attrsOf hostType; };
    # Probe hosts keep fleet scaffolding evaluated in checks and never become configurations
    probes = mkOption { type = types.attrsOf hostType; };
    profiles = mkOption { type = types.attrsOf profileType; };
  };

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  config = {
    _module.args = { inherit mkHost mkDeployNode vzSystem; };
  };

  # --- [DEFINITIONS] --------------------------------------------------------------------

  config.local.profiles = {
    workstation.hm = [
      homeManager.dev
      homeManager.media
    ];
    sandbox.hm = [ homeManager.dev ];
    server.os = [ nixos.server ];
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config.flake = {
    darwinConfigurations = lib.mapAttrs (_: mkHost) (hostsWhere (host: host.isDarwin));
    nixosConfigurations = lib.mapAttrs (_: mkHost) (hostsWhere (host: host.isVm || host.isVps));
    packages.${vzSystem} = lib.mapAttrs' (
      name: host: lib.nameValuePair "vm-${name}" (mkVmRunner host)
    ) (hostsWhere (host: host.isVm && host.vm.driver == "vz"));
    # disko partitions, installs, and reboots each VPS disk layout in a KVM guest before an install touches the disk
    checks = lib.foldlAttrs (
      checks: name: host:
      lib.recursiveUpdate checks {
        ${host.system}."install-${name}" = self.nixosConfigurations.${name}.config.system.build.installTest;
      }
    ) { } (hostsWhere (host: host.isVps));
  }
  // lib.optionalAttrs (deployHosts != { }) {
    deploy.nodes = lib.mapAttrs (
      name: host: mkDeployNode host self.nixosConfigurations.${name}
    ) deployHosts;
  };
}
