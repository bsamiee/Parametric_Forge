{
  applicationDefaults,
  applicationOption,
  config,
  inputs,
  lib,
  networkDefaults,
  networkOption,
  self,
  vmLaunchers,
  withSystem,
  ...
}:
let
  inherit (lib) mkOption types;
  inherit (config.local)
    hosts
    network
    users
    ;
  flakeSystems = config.systems;

  # --- [ASPECTS_AND_SITE_OPTIONS] -------------------------------------------------------

  mkDerived =
    type: default:
    mkOption {
      inherit type default;
      readOnly = true;
    };
  aspects = lib.mapAttrs (
    class:
    lib.mapAttrs (
      name: module: {
        key = "aspect:${class}.${name}";
        imports = [ module ];
      }
    )
  ) config.flake.modules;
  identityRows = mkOption {
    type = types.lazyAttrsOf (types.addCheck types.raw builtins.isAttrs);
    default = { };
  };
  siteOptions = {
    key = "local:site-options";
    options.local.site = mkOption {
      type = types.submodule (
        { config, ... }:
        {
          options = {
            network = networkOption;
            # A host's machine identity and a user's credential identity are replaced as a unit.
            users = identityRows;
            hosts = identityRows // {
              apply = lib.mapAttrs (
                name: host: if host ? user && host ? devRoot then host // hostLocation config name host else host
              );
            };
            applications = applicationOption;
          };
        }
      );
      default = { };
    };
  };
  modalityNames = namesWithPrefix "modality-" (lib.attrNames (aspects.nixos or { }));
  roleNames = namesWithPrefix "role-" (lib.concatMap lib.attrNames (lib.attrValues aspects));
  namesWithPrefix =
    prefix: names:
    names
    |> lib.filter (lib.hasPrefix prefix)
    |> map (lib.removePrefix prefix)
    |> lib.uniqueStrings;
  reservedAspect =
    name:
    lib.elem name [
      "base"
      "darwin"
    ]
    || lib.hasPrefix "modality-" name
    || lib.hasPrefix "role-" name;
  classesFor =
    class: withHm:
    [ "generic" ] ++ lib.optional (class != "external") class ++ lib.optional withHm "homeManager";
  selectableAspectsFor =
    class: withHm:
    classesFor class withHm
    |> lib.concatMap (c: lib.attrNames (aspects.${c} or { }))
    |> lib.uniqueStrings
    |> lib.filter (n: !reservedAspect n);

  # --- [CLASS_SPEC] ---------------------------------------------------------------------

  classSpec = rec {
    darwin = {
      suffix = "-darwin";
      homePrefix = "/Users";
      devDir = "Developer";
      logSubdir = "Library/Logs";
      eval = inputs.nix-darwin.lib.darwinSystem;
      hmBaseAspects = [ "darwin" ];
      hmModule = inputs.home-manager.darwinModules.home-manager;
      extraOsImports = [ ];
    };
    nixos = {
      suffix = "-linux";
      homePrefix = "/home";
      devDir = "dev";
      logSubdir = null;
      eval = inputs.nixpkgs.lib.nixosSystem;
      hmBaseAspects = [ ];
      hmModule = inputs.home-manager.nixosModules.home-manager;
      extraOsImports = [ inputs.nixpkgs.nixosModules.readOnlyPkgs ];
    };
    external = nixos;
  };

  # --- [HOST_SCHEMA] --------------------------------------------------------------------

  hostLocation = site: name: host: {
    fqdn = lib.concatStringsSep "." (
      [ name ]
      ++ lib.optional (site.network.tailnet.magicDnsSuffix != null) site.network.tailnet.magicDnsSuffix
    );
    flakeRoot = lib.mapNullable (root: "${root}/${site.users.${host.user}.flakeRepository}") (
      host.devRoot or null
    );
  };
  moduleList = mkOption {
    type = types.listOf types.deferredModule;
    default = [ ];
  };
  hostType = types.submodule (
    { name, config, ... }:
    let
      spec = classSpec.${config.class};
      external = config.class == "external";
      isDarwin = config.class == "darwin";
      kindSystems = lib.filter (lib.hasSuffix spec.suffix) flakeSystems;
      homeDir = lib.mapNullable (user: "${spec.homePrefix}/${user}") config.user;
      devRoot = lib.mapNullable (home: "${home}/${spec.devDir}") homeDir;
      addresses = lib.optionals (config.uplink != null) (
        map (cidr: lib.head (lib.splitString "/" cidr)) config.uplink.addresses
      );
      location = hostLocation { inherit network users; } name config;
      scalarVersion =
        if external then
          types.either types.int types.str
        else if isDarwin then
          types.ints.positive
        else
          types.str;
      versionPair = types.submodule {
        options = {
          os = mkOption { type = scalarVersion; };
          hm = mkOption {
            type = types.nullOr types.str;
            default = null;
          };
        };
      };
    in
    {
      options = {
        name = mkDerived types.str name;
        class = mkOption { type = types.enum (lib.attrNames classSpec); };
        system = mkOption { type = types.enum kindSystems; };
        user = mkOption (
          {
            type = (if external then types.nullOr else lib.id) (types.enum (lib.attrNames users));
          }
          // lib.optionalAttrs external { default = null; }
        );
        label = mkOption {
          type = types.str;
          default = name;
        };
        modalities = mkOption {
          type = types.listOf (types.enum modalityNames);
          default = [ ];
        };
        roles = mkOption {
          type = types.listOf (types.enum roleNames);
          default = [ ];
        };
        aspects = mkOption {
          type = types.listOf (types.enum (selectableAspectsFor config.class config.homeManager));
          default = [ ];
        };
        homeManager = mkOption {
          type = types.bool;
          default = !external && !lib.elem "server" config.roles;
        };
        deploy = mkOption {
          type = types.addCheck types.bool (
            value:
            lib.assertMsg (
              !value || (config.class == "nixos" && lib.elem "vps" config.modalities)
            ) "host ${name}: deploy requires a NixOS VPS installation surface"
          );
          default = lib.elem "vps" config.modalities;
        };
        lockFromBootstrapping = mkOption {
          type = types.bool;
          default = config.deploy;
        };
        stateVersion = mkOption (
          {
            type = (if external then types.nullOr else lib.id) (
              types.coercedTo scalarVersion (v: {
                os = v;
                hm = if config.homeManager then toString v else null;
              }) versionPair
            );
          }
          // lib.optionalAttrs external { default = null; }
        );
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
        hostKey = mkOption {
          type = types.nullOr (types.strMatching "ssh-ed25519 [A-Za-z0-9+/]{68}");
          default = null;
        };
        builder = mkOption {
          type = types.nullOr (
            types.submodule {
              options = {
                maxJobs = mkOption { type = types.ints.positive; };
                speedFactor = mkOption {
                  type = types.ints.positive;
                  default = 1;
                };
                features = mkOption {
                  type = types.listOf (types.strMatching "[^,[:space:]]+");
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
        launchHost = mkOption {
          type =
            let
              launchHosts = lib.filterAttrs (_: host: vmLaunchers ? ${host.system}) hosts;
            in
            types.addCheck (types.nullOr (types.enum (lib.attrNames launchHosts))) (
              launcher:
              launcher == null
              ||
                lib.assertMsg
                  (
                    config.class == "nixos"
                    && lib.any (
                      modality: (vmLaunchers.${launchHosts.${launcher}.system}.${modality} or null) == config.system
                    ) config.modalities
                  )
                  "host ${name}: ${launcher} has no launcher for ${config.system} with modalities ${toString config.modalities}"
            );
          default = null;
          description = "Host that supplies a managed launcher for this VM.";
        };
        sshPort = mkOption {
          type = types.nullOr (types.addCheck types.port (port: port > 0));
          default = null;
          description = "Default host TCP port for VZ SSH forwarding.";
        };
        os = moduleList;
        hm = moduleList;

        isDarwin = mkDerived types.bool isDarwin;
        homeDir = mkDerived (types.nullOr types.str) homeDir;
        devRoot = mkDerived (types.nullOr types.str) devRoot;
        flakeRoot = mkDerived (types.nullOr types.str) location.flakeRoot;
        xdg = mkDerived (types.nullOr (types.attrsOf types.str)) (
          lib.mapNullable (home: {
            configHome = "${home}/.config";
            cacheHome = "${home}/.cache";
            dataHome = "${home}/.local/share";
            stateHome = "${home}/.local/state";
            binHome = "${home}/.local/bin";
          }) homeDir
        );
        profileDir = mkDerived (types.nullOr types.str) (
          if config.homeManager && config.user != null then "/etc/profiles/per-user/${config.user}" else null
        );
        shell = mkDerived types.str "/run/current-system/sw/bin/zsh";
        fqdn = mkDerived types.str location.fqdn;
        address = mkDerived (types.nullOr types.str) (lib.findFirst (_: true) null addresses);
        addresses = mkDerived (types.listOf types.str) addresses;
        secretItems = mkDerived (types.attrsOf types.str) (
          lib.mapAttrs (_: suffix: "${lib.toUpper name}_${suffix}") {
            hostKey = "SSH_HOST_KEY/token";
            rootPassword = "ROOT_PASSWORD/password";
          }
        );
        sshUser = mkDerived types.str (lib.defaultTo "root" config.user);
        logDir = mkDerived (types.nullOr types.str) (
          lib.mapNullable (home: lib.mapNullable (sub: "${home}/${sub}") spec.logSubdir) homeDir
        );
      };
    }
  );

  # --- [HOST_BUILDER] -------------------------------------------------------------------

  identityOptions =
    values:
    lib.mapAttrs (
      name: default:
      mkOption {
        type = types.raw;
        inherit default;
        # The host's modules can carry _file store paths, which must stay out of option docs.
        defaultText = lib.literalMD "derived ${name} identity";
        readOnly = true;
      }
    ) values;
  mkHost =
    host:
    let
      spec = classSpec.${host.class};
      activeClasses = classesFor host.class host.homeManager;
      hasAspect = name: lib.any (c: (aspects.${c} or { }) ? ${name}) activeClasses;
      requested = lib.uniqueStrings (
        [ "base" ]
        ++ lib.optionals host.homeManager spec.hmBaseAspects
        ++ map (m: "modality-${m}") host.modalities
        ++ map (r: "role-${r}") host.roles
        ++ host.aspects
      );
      missing = lib.filter (n: !hasAspect n) requested;
      bootModalities = lib.filter (
        m:
        lib.hasPrefix "vm-" m
        || lib.elem m [
          "bare-metal"
          "vps"
          "wsl"
          "apple-silicon"
        ]
      ) host.modalities;
      select =
        class: names:
        names |> lib.filter (n: (aspects.${class} or { }) ? ${n}) |> map (n: aspects.${class}.${n});
      identity = { config, ... }: {
        key = "local:host-identity:${host.name}";
        imports = [ siteOptions ];
        options.local = identityOptions {
          host = host // hostLocation config.local.site host.name host;
          user = config.local.site.users.${host.user} // {
            username = host.user;
          };
        };
        config.local.site = {
          network = networkDefaults;
          users = lib.mapAttrs (_: lib.mkDefault) users;
          hosts = lib.mapAttrs (_: lib.mkDefault) hosts;
          applications = applicationDefaults;
        };
      };
    in
    assert lib.assertMsg (
      host.class != "external"
    ) "host ${host.name}: external peers cannot be evaluated as systems";
    assert lib.assertMsg (
      host.class == "nixos" || host.modalities == [ ]
    ) "host ${host.name}: modalities require class = nixos";
    assert lib.assertMsg (
      !host.homeManager || host.stateVersion.hm != null
    ) "host ${host.name}: stateVersion.hm required when homeManager = true";
    assert lib.assertMsg (
      missing == [ ]
    ) "host ${host.name}: modules match no active class: ${toString missing}";
    assert lib.assertMsg (
      lib.length bootModalities <= 1
      && (!lib.elem "vps-hostinger" host.modalities || lib.elem "vps" bootModalities)
    ) "host ${host.name}: incompatible boot modalities: ${toString host.modalities}";
    assert lib.assertMsg (
      host.sshPort == null || (host.launchHost != null && lib.elem "vm-vz" bootModalities)
    ) "host ${host.name}: sshPort requires a vm-vz launchHost";
    assert lib.assertMsg (
      host.sshPort == null
      || !(lib.any (
        peer: peer.name != host.name && peer.launchHost == host.launchHost && peer.sshPort == host.sshPort
      ) (lib.attrValues hosts))
    ) "host ${host.name}: SSH port ${toString host.sshPort} is shared on ${host.launchHost}";
    withSystem host.system (
      { pkgs, ... }:
      spec.eval {
        modules =
          spec.extraOsImports
          ++ lib.optional host.homeManager spec.hmModule
          ++ [
            identity
            {
              nixpkgs.pkgs = pkgs;
              networking.hostName = host.name;
              system.stateVersion = host.stateVersion.os;
            }
          ]
          ++ lib.optional host.homeManager (
            { config, ... }: {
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
                ++ select "homeManager" requested
                ++ host.hm;
              };
            }
          )
          ++ select "generic" requested
          ++ select host.class requested
          ++ host.os;
      }
    );
  hostsWhere = predicate: lib.filterAttrs (_: predicate) hosts;
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local = {
    hosts = mkOption { type = types.attrsOf hostType; };
    # Probe hosts keep fleet scaffolding evaluated in checks and never become configurations
    probes = mkOption { type = types.attrsOf hostType; };
  };

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  config._module.args = {
    inherit
      aspects
      mkDerived
      mkHost
      siteOptions
      ;
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config.flake = {
    modules.homeManager = {
      role-workstation.imports = [ aspects.homeManager.dev ];
      role-agent-sandbox.imports = [ aspects.homeManager.dev ];
    };
    darwinConfigurations = hostsWhere (h: h.class == "darwin") |> lib.mapAttrs (_: mkHost);
    nixosConfigurations = hostsWhere (h: h.class == "nixos") |> lib.mapAttrs (_: mkHost);
    # Zero-eval check key enumeration: never forces nixosConfigurations during nix flake show
    checks =
      hostsWhere (h: h.deploy)
      |> lib.attrValues
      |> lib.groupBy (host: host.system)
      |> lib.mapAttrs (
        _: rows:
        lib.listToAttrs (
          map (
            host:
            lib.nameValuePair "install-${host.name}"
              self.nixosConfigurations.${host.name}.config.system.build.installTest
          ) rows
        )
      );
  };
}
