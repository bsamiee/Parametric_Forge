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

  vmGuests =
    nixos
    |> lib.filterAttrs (name: _: lib.hasPrefix "vm-" name)
    |> lib.mapAttrs' (name: lib.nameValuePair (lib.removePrefix "vm-" name));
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
        system = mkOption {
          type = types.enum kindSystems;
          default = lib.head kindSystems;
        };
        profile = memberOf (lib.attrNames profiles);
        user = memberOf (lib.attrNames users);
        label = mkOption {
          type = types.str;
          default = name;
        };
        nixStoreUuid = mkOption {
          type = types.nullOr types.str;
          default = null;
        };
        rcloneSftp = mkOption {
          type = types.bool;
          default = false;
        };
        vm = {
          driver = mkOption {
            type = types.enum (lib.attrNames vmGuests);
            default = "vz";
          };
          # Only the vz driver forwards a host port to guest sshd
          sshPort = mkOption {
            type = types.nullOr types.port;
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
        sshUser = derived types.str (if config.user == null || isVps then "root" else config.user);
        sshAgentSocket = derived (types.nullOr types.str) (
          if isDarwin then
            "${homeDir}/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"
          else
            null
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
      {
        hostname = host.fqdn;
        inherit (host) sshUser;
        profiles.system = {
          user = "root";
          path =
            (pkgs.appendOverlays [
              inputs.deploy-rs.overlays.default
              (_: prev: {
                deploy-rs = prev.deploy-rs // {
                  inherit (pkgs) deploy-rs;
                };
              })
            ]).deploy-rs.lib.activate.nixos
              configuration;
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
      homeManager.terminal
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
  }
  // lib.optionalAttrs (deployHosts != { }) {
    deploy.nodes = lib.mapAttrs (
      name: host: mkDeployNode host self.nixosConfigurations.${name}
    ) deployHosts;
  };
}
