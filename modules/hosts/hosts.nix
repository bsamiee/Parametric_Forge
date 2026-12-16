{
  applicationDefaults,
  applicationOption,
  config,
  inputs,
  lib,
  networkDefaults,
  networkOption,
  withSystem,
  ...
}:
let
  inherit (lib) mkOption types;
  inherit (config) systems;
  # Public halves the identity app records, while 1Password holds each private half it generates
  identities = lib.importJSON ./identities.json;
  sshKey = types.strMatching "ssh-ed25519 [A-Za-z0-9+/]{68}";
  inherit (config.local)
    hosts
    network
    users
    ;

  # --- [ASPECTS_AND_SITE_OPTIONS] -------------------------------------------------------

  defaultOption = type: default: mkOption { inherit type default; };
  nullable = type: defaultOption (types.nullOr type) null;
  listOption = type: defaultOption (types.listOf type) [ ];
  record = options: types.submodule { inherit options; };
  mkDerived = type: default: defaultOption type default // { readOnly = true; };
  aspects = lib.mapAttrs (
    class:
    lib.mapAttrs (
      name: module: {
        key = "aspect:${class}.${name}";
        imports = [ module ];
      }
    )
  ) config.flake.modules;
  siteOptions = {
    key = "local:site-options";
    options.local.site = defaultOption (record {
      network = networkOption;
      # Host rows replace as whole records
      hosts = defaultOption (types.lazyAttrsOf types.raw) { };
      applications = applicationOption;
    }) { };
  };
  namesWithPrefix =
    prefix: names: names |> lib.filter (lib.hasPrefix prefix) |> map (lib.removePrefix prefix);
  classesFor =
    class: withHm:
    [
      "generic"
      class
    ]
    ++ lib.optional withHm "homeManager";
  aspectNames =
    classes: lib.uniqueStrings (lib.concatMap (class: lib.attrNames aspects.${class} or { }) classes);
  modalityNames =
    class: namesWithPrefix "modality-" (aspectNames [ class ]) ++ classSpec.${class}.modalities or [ ];
  roleNames = class: withHm: namesWithPrefix "role-" (aspectNames (classesFor class withHm));
  # mkHost imports base and the aspect named for the host's class on every host
  reservedAspect =
    name:
    lib.elem name ([ "base" ] ++ lib.attrNames classSpec)
    || lib.any (prefix: lib.hasPrefix prefix name) [
      "modality-"
      "role-"
    ];
  selectableAspectsFor =
    class: withHm: lib.filter (name: !reservedAspect name) (aspectNames (classesFor class withHm));

  # --- [CLASS_SPEC] ---------------------------------------------------------------------

  classSpec = {
    darwin = {
      kernel = "darwin";
      homePrefix = "/Users";
      logSubdir = "Library/Logs";
      versionType = types.ints.positive;
      eval = inputs.nix-darwin.lib.darwinSystem;
      imports = [ ];
    };
    nixos = {
      kernel = "linux";
      homePrefix = "/home";
      logSubdir = null;
      versionType = types.str;
      eval = inputs.nixpkgs.lib.nixosSystem;
      imports = [ inputs.nixpkgs.nixosModules.readOnlyPkgs ];
    };
    # Foreign guest OS its launch host's apply command configures, with no evaluation or state version of its own
    windows = {
      kernel = "windows";
      homePrefix = "C:/Users";
      logSubdir = null;
      versionType = types.nullOr types.str;
      eval = null;
      imports = [ ];
      modalities = [ "vm-parallels" ];
    };
  };
  kernelClass = lib.mapAttrs' (class: spec: lib.nameValuePair spec.kernel class) classSpec;
  parse = lib.systems.parse.mkSystemFromString;
  # Guest OSes without a Nix system of their own run on the CPUs of the declared hosts
  guestSystems = map (system: "${(parse system).cpu.name}-windows") systems |> lib.unique;
  # Hypervisor modalities and the class of host that launches their guests
  launchers = {
    vm-vz = "darwin";
    vm-parallels = "darwin";
  };

  # --- [HOST_SCHEMA] --------------------------------------------------------------------

  hostType = types.submodule (
    { name, config, ... }:
    let
      spec = classSpec.${config.class};
      directory = types.strMatching (if config.class == "windows" then "[A-Za-z]:/.+" else "/.+");
      userNames = lib.attrNames users;
      inherit (network.tailnet) magicDnsSuffix;
      simulatorPeers =
        hosts
        |> lib.filterAttrs (
          peer: machine:
          peer != name
          && peer != "local"
          && builtins.match "[a-zA-Z0-9][a-zA-Z0-9_-]{0,127}" peer != null
          && machine.iosSimulator
        )
        |> lib.attrNames;
    in
    {
      options = {
        name = mkDerived types.str name;
        system = mkOption { type = types.enum (systems ++ guestSystems); };
        class = mkDerived (types.enum (
          lib.attrNames classSpec
        )) kernelClass.${(parse config.system).kernel.name};
        # Sole declared user owns every host that names no other
        user =
          mkOption { type = types.enum userNames; }
          // lib.optionalAttrs (lib.length userNames == 1) { default = lib.head userNames; };
        # One substrate per machine, and a provider adapter imports the substrate it extends
        modality = nullable (types.enum (modalityNames config.class));
        # Static public uplink is what install and deploy reach
        deploy = mkDerived types.bool (config.uplink != null);
        roles = defaultOption (types.listOf (types.enum (roleNames config.class true))) (
          lib.optional config.deploy "server"
        );
        # A server agents work on carries the same home as a workstation
        homeManager = defaultOption types.bool (
          spec.eval != null && (lib.elem "agent-host" config.roles || !lib.elem "server" config.roles)
        );
        aspects = listOption (types.enum (selectableAspectsFor config.class config.homeManager));
        iosSimulator =
          defaultOption (if config.class == "darwin" then types.bool else types.enum [ false ]) false
          // {
            description = "This Mac provides a local iOS Simulator.";
          };
        # An agent host reaches the sole peer Mac providing a Simulator
        iosSimulatorSsh =
          nullable (types.enum simulatorPeers)
          // lib.optionalAttrs (lib.elem "agent-host" config.roles) {
            default = lib.findSingle (_: true) null null simulatorPeers;
          };
        stateVersion =
          mkOption {
            type =
              types.coercedTo spec.versionType
                (os: {
                  inherit os;
                  hm = toString os;
                })
                (record {
                  os = mkOption { type = spec.versionType; };
                  hm = nullable types.str;
                });
          }
          // lib.optionalAttrs (spec.eval == null) {
            default = {
              os = null;
              hm = null;
            };
          };
        uplink = nullable (record {
          addresses = mkOption {
            type = types.nonEmptyListOf (types.strMatching "[[:xdigit:].:]+/[0-9]{1,3}");
          };
          gateways = mkOption { type = types.nonEmptyListOf (types.strMatching "[[:xdigit:].:]+"); };
        });
        # CPU cores each build may use
        cores = nullable types.ints.positive;
        jobs = defaultOption types.ints.positive 1;
        # Memory and persistent data disk in MiB a guest's launcher allocates, and a guest without a disk keeps no state
        memory = nullable types.ints.positive;
        disk = nullable types.ints.positive;
        # The identity app generates a deployed host's keys, since neither it nor a host without Home Manager reaches an agent to sign with
        keys =
          let
            generated =
              lib.optional config.deploy "host"
              ++ lib.optional (spec.eval != null && (config.deploy || !config.homeManager)) "user";
          in
          mkDerived
            (record {
              host = mkOption { type = types.nullOr sshKey; };
              user = mkOption { type = sshKey; };
              items = mkOption { type = types.attrsOf types.str; };
            })
            {
              host = identities.${name}.host or null;
              user = identities.${name}.user or users.${config.user}.signingKey;
              items = lib.genAttrs generated (kind: "${lib.toUpper name}_SSH_${lib.toUpper kind}_KEY");
            };
        # Root partition LUKS state the install wrote, which only a reinstall changes
        encrypted = defaultOption types.bool config.deploy;
        builder = nullable (record {
          speedFactor = defaultOption types.ints.positive 1;
          features = defaultOption (types.listOf (types.strMatching "[^,[:space:]]+")) [
            "benchmark"
            "big-parallel"
          ];
        });
        # Sole host of the launcher class and the guest's CPU launches a hypervisor guest that names none
        launchHost =
          nullable (types.enum (lib.attrNames hosts))
          // lib.optionalAttrs (launchers ? ${toString config.modality}) {
            default = lib.findSingle (
              peer:
              hosts.${peer}.class == launchers.${config.modality}
              && (parse hosts.${peer}.system).cpu.name == (parse config.system).cpu.name
            ) null null (lib.attrNames hosts);
          };
        # Launch host port forwarded to the guest's SSH
        sshPort = nullable (types.ints.between 1 65535);
        os = listOption types.deferredModule;
        hm = listOption types.deferredModule;

        homeDir = defaultOption directory "${spec.homePrefix}/${config.user}";
        devRoot = defaultOption directory "${config.homeDir}/Developer";
        flakeRoot = mkDerived types.str "${config.devRoot}/${users.${config.user}.flakeRepository}";
        t3Environment = mkDerived (types.nullOr types.str) (identities.${name}.t3Environment or null);
        shell = mkDerived types.str "/run/current-system/sw/bin/zsh";
        fqdn = mkDerived types.str (
          name + lib.optionalString (magicDnsSuffix != null) ".${magicDnsSuffix}"
        );
        peers = mkDerived (types.listOf types.str) (
          removeAttrs hosts [ name ]
          |> lib.filterAttrs (_: peer: lib.elem "server" peer.roles)
          |> lib.attrNames
        );
        address = mkDerived (types.nullOr types.str) (lib.findFirst (_: true) null config.addresses);
        addresses = mkDerived (types.listOf types.str) (
          map (cidr: lib.head (lib.splitString "/" cidr)) (config.uplink.addresses or [ ])
        );
        logDir = mkDerived (types.nullOr types.str) (
          lib.mapNullable (sub: "${config.homeDir}/${sub}") spec.logSubdir
        );
      };
    }
  );

  # --- [HOST_BUILDER] -------------------------------------------------------------------

  # Host modules carry _file store paths, so option docs show a placeholder
  identityOptions = lib.mapAttrs (
    name: default:
    mkOption {
      type = types.raw;
      inherit default;
      defaultText = lib.literalMD "derived ${name} identity";
      readOnly = true;
    }
  );
  mkHost =
    _: host:
    let
      spec = classSpec.${host.class};
      requested = [
        "base"
        host.class
      ]
      ++ lib.optional (host.modality != null) "modality-${host.modality}"
      ++ map (role: "role-${role}") host.roles
      ++ host.aspects;
      select =
        class: lib.attrVals (lib.filter (lib.flip lib.hasAttr aspects.${class}) requested) aspects.${class};
      unmatchedRoles = lib.subtractLists (roleNames host.class host.homeManager) host.roles;
    in
    withSystem host.system (
      { pkgs, ... }:
      spec.eval {
        modules =
          spec.imports
          ++ [
            {
              key = "local:host-identity:${host.name}";
              imports = [ siteOptions ];
              options.local = identityOptions {
                inherit host;
                user = users.${host.user};
              };
              config = {
                local.site = {
                  network = networkDefaults;
                  hosts = lib.mapAttrs (_: lib.mkDefault) hosts;
                  applications = applicationDefaults;
                };
                nixpkgs.pkgs = pkgs;
                networking.hostName = host.name;
                system.stateVersion = host.stateVersion.os;
                assertions = [
                  {
                    assertion = unmatchedRoles == [ ];
                    message = "host ${host.name}: roles without a module of an active class: ${toString unmatchedRoles}";
                  }
                ];
              };
            }
          ]
          ++ lib.optionals host.homeManager [
            inputs.home-manager."${host.class}Modules".home-manager
            (
              { config, ... }:
              {
                home-manager = {
                  useGlobalPkgs = true;
                  useUserPackages = true;
                  sharedModules = [
                    {
                      disabledModules = [ siteOptions ];
                      options.local = identityOptions { inherit (config.local) host user site; };
                    }
                  ];
                  users.${host.user}.imports = [
                    { home.stateVersion = host.stateVersion.hm; }
                  ]
                  ++ select "homeManager"
                  ++ host.hm;
                };
              }
            )
          ]
          ++ select "generic"
          ++ select host.class
          ++ host.os;
      }
    );
  configurations = class: lib.filterAttrs (_: host: host.class == class) hosts |> lib.mapAttrs mkHost;
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local = {
    hosts = mkOption { type = types.attrsOf hostType; };
  };

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  config._module.args = {
    bracket =
      address: if lib.hasInfix ":" address && !lib.hasPrefix "[" address then "[${address}]" else address;
    inherit
      aspects
      mkDerived
      siteOptions
      ;
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config.flake = {
    darwinConfigurations = configurations "darwin";
    nixosConfigurations = configurations "nixos";
  };
}
