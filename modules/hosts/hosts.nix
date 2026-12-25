{
  config,
  inputs,
  self,
  lib,
  withSystem,
  ...
}:
let
  inherit (lib) mkOption types;
  inherit (config) systems;
  identities = lib.importJSON ./identities.json;
  sshKey = types.strMatching "ssh-ed25519 [A-Za-z0-9+/]{68}";
  inherit (config.local)
    hosts
    network
    users
    ;

  # --- [ASPECTS] ------------------------------------------------------------------------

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
      userGroup = "staff";
      logSubdir = "Library/Logs";
      versionType = types.ints.positive;
      eval = inputs.nix-darwin.lib.darwinSystem;
      imports = [ ];
    };
    nixos = {
      kernel = "linux";
      homePrefix = "/home";
      userGroup = "users";
      logSubdir = null;
      versionType = types.str;
      eval = inputs.nixpkgs.lib.nixosSystem;
      imports = [ inputs.nixpkgs.nixosModules.readOnlyPkgs ];
    };
    windows = {
      kernel = "windows";
      homePrefix = "C:/Users";
      userGroup = null;
      logSubdir = null;
      versionType = types.nullOr types.str;
      eval = null;
      imports = [ ];
      modalities = [ "vm-parallels" ];
    };
  };
  kernelClass = lib.mapAttrs' (class: spec: lib.nameValuePair spec.kernel class) classSpec;
  parse = lib.systems.parse.mkSystemFromString;
  guestSystems = map (system: "${(parse system).cpu.name}-windows") systems |> lib.unique;
  launchers.vm-parallels = "darwin";

  # --- [HOST_SCHEMA] --------------------------------------------------------------------

  hostType = types.submodule (
    { name, config, ... }:
    let
      spec = classSpec.${config.class};
      directory = types.strMatching (if config.class == "windows" then "[A-Za-z]:/.+" else "/.+");
      userNames = lib.attrNames users;
      dockerPeers =
        lib.attrValues hosts
        |> lib.filter (peer: peer.name != name && peer.class == "nixos" && lib.elem "agent-host" peer.roles)
        |> lib.sort (a: b: (a.builder.speedFactor or 0) > (b.builder.speedFactor or 0))
        |> lib.catAttrs "name";
    in
    {
      options = {
        name = mkDerived types.str name;
        system = mkOption { type = types.enum (systems ++ guestSystems); };
        class = mkDerived (types.enum (
          lib.attrNames classSpec
        )) kernelClass.${(parse config.system).kernel.name};
        user =
          mkOption { type = types.enum userNames; }
          // lib.optionalAttrs (lib.length userNames == 1) { default = lib.head userNames; };
        modality = nullable (types.enum (modalityNames config.class));
        install = nullable (record {
          disk = mkOption { type = types.nonEmptyStr; };
          homeDisk = nullable types.nonEmptyStr;
        });
        activate = defaultOption types.bool false;
        roles = listOption (types.enum (roleNames config.class true));
        tags = defaultOption (types.listOf types.str) (
          lib.optionals (lib.elem "server" config.roles) network.tailnet.serverTags
        );
        homeManager = defaultOption types.bool (
          spec.eval != null && (lib.elem "agent-host" config.roles || !lib.elem "server" config.roles)
        );
        aspects = listOption (types.enum (selectableAspectsFor config.class config.homeManager));
        dockerHost =
          nullable (types.enum dockerPeers)
          // lib.optionalAttrs (config.class != "nixos") {
            default = lib.findFirst (_: true) null dockerPeers;
          };
        dockerUrl = mkDerived (types.nullOr types.str) (
          lib.mapNullable (
            peer: "tcp://${hosts.${peer}.fqdn}:${toString network.tailnet.dockerPort}"
          ) config.dockerHost
        );
        dockerContexts = mkDerived (types.attrsOf types.raw) (
          lib.genAttrs (lib.remove null [ config.dockerHost ]) (peer: {
            Endpoints.docker.Host = "ssh://${hosts.${peer}.user}@${hosts.${peer}.fqdn}";
          })
        );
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
          interface = mkOption { type = types.nonEmptyStr; };
          addresses = mkOption {
            type = types.nonEmptyListOf (types.strMatching "[[:xdigit:].:]+/[0-9]{1,3}");
          };
          gateways = mkOption { type = types.nonEmptyListOf (types.strMatching "[[:xdigit:].:]+"); };
        });
        threads = nullable types.ints.positive;
        cores = nullable types.ints.positive;
        jobs = defaultOption types.ints.positive 1;
        guest = nullable (
          record (lib.genAttrs [ "cores" "memory" "disk" ] (_: mkOption { type = types.ints.positive; }))
        );
        keys =
          let
            generated = [ "user" ] ++ lib.optional (config.install != null || config.class == "windows") "host";
          in
          mkDerived
            (record {
              host = mkOption { type = types.nullOr sshKey; };
              user = mkOption { type = types.nullOr sshKey; };
              items = mkOption { type = types.attrsOf types.str; };
              identityFile = mkDerived directory "${config.homeDir}/.ssh/id_ed25519";
            })
            {
              host = identities.${name}.host or null;
              user = identities.${name}.user or null;
              items = lib.genAttrs generated (kind: "${lib.toUpper name}_SSH_${lib.toUpper kind}_KEY");
            };
        builder = nullable (record {
          speedFactor = defaultOption types.ints.positive 1;
        });
        sandboxes = nullable (
          types.submodule (sandboxes: {
            options = {
              startSeconds = defaultOption types.ints.positive 360;
              account = mkOption {
                type = types.attrsOf types.anything;
                default = { };
                apply = lib.recursiveUpdate {
                  account.machine = name;
                  defaults = {
                    machine = "large";
                    max_sandboxes = 200;
                    idle_minutes = 30;
                    acquire_wait_seconds = 240;
                    starts_per_hour = 60;
                    spares = 1;
                    min_thread_mib_per_second = 1536;
                  };
                };
              };
              timeoutMs = mkDerived types.ints.positive (
                1000 * (sandboxes.config.account.defaults.acquire_wait_seconds + sandboxes.config.startSeconds)
              );
            };
          })
        );
        launchHost =
          nullable (types.enum (lib.attrNames hosts))
          // lib.optionalAttrs (launchers ? ${toString config.modality}) {
            default = lib.findSingle (
              peer:
              hosts.${peer}.class == launchers.${config.modality}
              && (parse hosts.${peer}.system).cpu.name == (parse config.system).cpu.name
            ) null null (lib.attrNames hosts);
          };
        os = listOption types.deferredModule;
        hm = listOption types.deferredModule;

        homeDir = defaultOption directory "${spec.homePrefix}/${config.user}";
        userGroup = mkDerived (types.nullOr types.str) spec.userGroup;
        devRoot = defaultOption directory "${config.homeDir}/Developer";
        flakeRoot = mkDerived types.str "${config.devRoot}/${users.${config.user}.flakeRepository}";
        shell = mkDerived types.str "/run/current-system/sw/bin/zsh";
        fqdn = mkDerived types.str "${name}.${network.tailnet.magicDnsSuffix}";
        peers = mkDerived (types.listOf types.str) (lib.remove name (lib.attrNames hosts));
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

  site = { inherit (config.local) applications hosts network; };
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
      identity = lib.mapAttrs (_: mkDerived types.raw) {
        inherit host site;
        user = users.${host.user};
      };
    in
    withSystem host.system (
      { pkgs, ... }:
      spec.eval {
        modules =
          spec.imports
          ++ [
            {
              key = "local:host-identity:${host.name}";
              options.local = identity;
              config = {
                nixpkgs.pkgs = pkgs;
                networking.hostName = host.name;
                system.configurationRevision = self.lib.revision;
                system.stateVersion = host.stateVersion.os;
              };
            }
          ]
          ++ lib.optionals host.homeManager [
            inputs.home-manager."${host.class}Modules".home-manager
            {
              home-manager = {
                useGlobalPkgs = true;
                useUserPackages = true;
                users.${host.user}.imports = [
                  {
                    options.local = identity;
                    config.home.stateVersion = host.stateVersion.hm;
                  }
                ]
                ++ select "homeManager"
                ++ host.hm;
              };
            }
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
    inherit aspects mkDerived;
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config.flake = {
    lib.revision = self.rev or self.dirtyRev or self.narHash;
    darwinConfigurations = configurations "darwin";
    nixosConfigurations = configurations "nixos";
  };
}
