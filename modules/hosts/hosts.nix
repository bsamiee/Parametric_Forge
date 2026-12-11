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
    hosts
    network
    roles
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
  # Composable site contract supporting multi-module consumer merging + host leaf overrides
  siteOptions = {
    key = "local:site-options";
    options.local.site = {
      network = mkOption {
        type = types.submodule {
          freeformType = types.lazyAttrsOf types.anything;
          options = {
            services = mkOption {
              type = types.lazyAttrsOf types.anything;
              default = { };
            };
            caches = mkOption {
              type = types.lazyAttrsOf types.anything;
              default = { };
            };
            tailnet = mkOption {
              type = types.lazyAttrsOf types.anything;
              default = { };
            };
          };
        };
        default = { };
      };
      users = mkOption {
        type = types.lazyAttrsOf types.anything;
        default = { };
      };
      hosts = mkOption {
        type = types.lazyAttrsOf types.anything;
        default = { };
      };
      applications = mkOption {
        type = types.lazyAttrsOf types.anything;
        default = { };
      };
    };
  };
  modalityNames =
    config.flake.modules.nixos or { }
    |> lib.attrNames
    |> lib.filter (lib.hasPrefix "modality-")
    |> map (lib.removePrefix "modality-");
  reservedAspect =
    name:
    lib.elem name [
      "base"
      "darwin"
    ]
    || lib.hasPrefix "modality-" name
    || lib.hasPrefix "role-" name;
  selectableAspectsFor =
    spec: withHm:
    [
      "generic"
      spec.osClass
    ]
    ++ lib.optional withHm "homeManager"
    |> lib.filter (c: c != null)
    |> lib.concatMap (c: lib.attrNames (config.flake.modules.${c} or { }))
    |> lib.uniqueStrings
    |> lib.filter (n: !reservedAspect n);

  # --- [CLASS_SPEC] ---------------------------------------------------------------------

  classSpec = {
    darwin = {
      osClass = "darwin";
      suffix = "-darwin";
      homePrefix = "/Users";
      devDir = "Developer";
      logSubdir = "Library/Logs";
      managed = true;
      eval = inputs.nix-darwin.lib.darwinSystem;
      baseAspects = [ "base" ];
      hmBaseAspects = [ "darwin" ];
      hmModule = inputs.home-manager.darwinModules.home-manager;
      extraOsImports = [ ];
    };
    nixos = {
      osClass = "nixos";
      suffix = "-linux";
      homePrefix = "/home";
      devDir = "dev";
      logSubdir = null;
      managed = true;
      eval = inputs.nixpkgs.lib.nixosSystem;
      baseAspects = [ "base" ];
      hmBaseAspects = [ ];
      hmModule = inputs.home-manager.nixosModules.home-manager;
      extraOsImports = [ inputs.nixpkgs.nixosModules.readOnlyPkgs ];
    };
    external = {
      osClass = null;
      suffix = "-linux";
      homePrefix = "/home";
      devDir = "dev";
      logSubdir = null;
      managed = false;
      eval = null;
      baseAspects = [ ];
      hmBaseAspects = [ ];
      hmModule = null;
      extraOsImports = [ ];
    };
  };

  # --- [HOST_SCHEMA] --------------------------------------------------------------------

  moduleList = mkOption {
    type = types.listOf types.deferredModule;
    default = [ ];
  };
  hostType = types.submodule (
    { name, config, ... }:
    let
      spec = classSpec.${config.class};
      isDarwin = config.class == "darwin";
      kindSystems = lib.filter (lib.hasSuffix spec.suffix) flakeSystems;
      homeDir = lib.mapNullable (user: "${spec.homePrefix}/${user}") config.user;
      devRoot = lib.mapNullable (home: "${home}/${spec.devDir}") homeDir;
      scalarVersion = types.either types.int types.str;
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
            type = (if spec.managed then lib.id else types.nullOr) (types.enum (lib.attrNames users));
          }
          // lib.optionalAttrs (!spec.managed) { default = null; }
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
          type = types.listOf (types.enum (lib.attrNames roles));
          default = [ ];
        };
        aspects = mkOption {
          type = types.listOf (types.enum (selectableAspectsFor spec config.homeManager));
          default = [ ];
        };
        homeManager = mkOption {
          type = types.bool;
          default = spec.managed && !lib.elem "server" config.roles;
        };
        deploy = mkOption {
          type = types.bool;
          default = lib.elem "vps" config.modalities;
        };
        lockFromBootstrapping = mkOption {
          type = types.bool;
          default = config.deploy;
        };
        stateVersion = mkOption (
          {
            type = (if spec.managed then lib.id else types.nullOr) (
              types.coercedTo scalarVersion (v: {
                os = v;
                hm = if config.homeManager then toString v else null;
              }) versionPair
            );
          }
          // lib.optionalAttrs (!spec.managed) { default = null; }
        );
        # Temporary Wave A bridge for legacy environment.nix sftpRemotes; retired in Wave B
        rcloneSftp = mkOption {
          type = types.bool;
          default = false;
        };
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
        sshPort = mkOption {
          type = types.nullOr types.port;
          default = if lib.elem "vm-vz" config.modalities then 2222 else null;
        };
        os = moduleList;
        hm = moduleList;

        isDarwin = mkDerived types.bool isDarwin;
        isVm = mkDerived types.bool (lib.any (lib.hasPrefix "vm-") config.modalities);
        isVps = mkDerived types.bool (lib.elem "vps" config.modalities);
        homeDir = mkDerived (types.nullOr types.str) homeDir;
        devRoot = mkDerived (types.nullOr types.str) devRoot;
        flakeRoot = mkDerived (types.nullOr types.str) (
          lib.mapNullable (root: "${root}/${users.${config.user}.flakeRepository}") devRoot
        );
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
        fqdn = mkDerived types.str "${name}.${network.tailnet.magicDnsSuffix}";
        address = mkDerived (types.nullOr types.str) (
          lib.mapNullable (uplink: lib.head (lib.splitString "/" (lib.head uplink.addresses))) config.uplink
        );
        addresses = mkDerived (types.listOf types.str) (
          if config.uplink == null then
            [ ]
          else
            map (cidr: lib.head (lib.splitString "/" cidr)) config.uplink.addresses
        );
        secretItems = mkDerived (types.attrsOf types.str) (
          lib.mapAttrs (_: suffix: "${lib.toUpper name}_${suffix}") {
            hostKey = "SSH_HOST_KEY/token";
            rootPassword = "ROOT_PASSWORD/password";
          }
        );
        sshUser = mkDerived types.str (if config.user == null then "root" else config.user);
        logDir = mkDerived (types.nullOr types.str) (
          lib.mapNullable (home: lib.mapNullable (sub: "${home}/${sub}") spec.logSubdir) homeDir
        );
      };
    }
  );

  # --- [HOST_BUILDER] -------------------------------------------------------------------

  mkHost =
    host:
    let
      spec = classSpec.${host.class};
      activeClasses = [
        "generic"
        spec.osClass
      ]
      ++ lib.optional host.homeManager "homeManager";
      hasAspect = name: lib.any (c: (aspects.${c} or { }) ? ${name}) activeClasses;
      roleModules = lib.concatMap (r: roles.${r}.aspects) host.roles;
      required =
        spec.baseAspects
        ++ lib.optionals host.homeManager spec.hmBaseAspects
        ++ map (m: "modality-${m}") host.modalities
        ++ roleModules
        ++ host.aspects;
      optionalRoleHooks = map (r: "role-${r}") host.roles |> lib.filter hasAspect;
      requested = lib.uniqueStrings (required ++ optionalRoleHooks);
      deadAspects = lib.filter (n: !hasAspect n) required;
      deadRoles = lib.filter (r: roles.${r}.aspects == [ ] && !hasAspect "role-${r}") host.roles;
      select =
        class: names:
        names |> lib.filter (n: (aspects.${class} or { }) ? ${n}) |> map (n: aspects.${class}.${n});
      identity = {
        key = "local:host-identity:${host.name}";
        imports = [ siteOptions ];
        options.local = {
          # defaultText prevents nixosOptionsDoc from serializing host.{os,hm} _file store paths into local-{system,home}-options.json
          host = mkOption {
            type = types.raw;
            default = host;
            defaultText = lib.literalMD "derived host identity";
            readOnly = true;
          };
          user = mkOption {
            type = types.raw;
            default = users.${host.user};
            defaultText = lib.literalMD "derived user identity";
            readOnly = true;
          };
        };
        config.local.site = {
          network =
            lib.mapAttrs (_: lib.mkDefault) (
              removeAttrs network [
                "_module"
                "services"
                "caches"
                "tailnet"
              ]
            )
            // {
              services = lib.mapAttrs (_: lib.mkDefault) network.services;
              caches = lib.mapAttrs (_: lib.mkDefault) network.caches;
              tailnet = lib.mapAttrs (_: lib.mkDefault) network.tailnet;
            };
          users = lib.mapAttrs (_: lib.mkDefault) users;
          hosts = lib.mapAttrs (_: lib.mkDefault) hosts;
          applications = lib.mapAttrs (_: lib.mkDefault) (config.local.applications or { });
        };
      };
    in
    assert lib.assertMsg (
      host.class == "nixos" || host.modalities == [ ]
    ) "host ${host.name}: modalities require class = nixos";
    assert lib.assertMsg (
      !host.homeManager || host.stateVersion.hm != null
    ) "host ${host.name}: stateVersion.hm required when homeManager = true";
    assert lib.assertMsg (
      deadAspects == [ ]
    ) "host ${host.name}: aspects match no active class: ${toString deadAspects}";
    assert lib.assertMsg (
      deadRoles == [ ]
    ) "host ${host.name}: roles match neither role-<name> nor non-empty aspects: ${toString deadRoles}";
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
          ++ lib.optional host.homeManager {
            home-manager = {
              useGlobalPkgs = true;
              useUserPackages = true;
              sharedModules = [ identity ];
              users.${host.user}.imports = [
                { home.stateVersion = host.stateVersion.hm; }
              ]
              ++ select "homeManager" requested
              ++ host.hm;
            };
          }
          ++ select "generic" requested
          ++ select spec.osClass requested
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
    roles = mkOption {
      type = types.attrsOf (
        types.submodule {
          options.aspects = mkOption {
            type = types.listOf types.str;
            default = [ ];
          };
        }
      );
      default = { };
    };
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

  # --- [DEFINITIONS] --------------------------------------------------------------------

  config.local.roles = {
    workstation.aspects = [
      "dev"
      "media"
    ];
    server.aspects = [ ];
    agent-sandbox.aspects = [ "dev" ];
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  # options.flake.* (including darwinConfigurations) are declared solely in modules/repo/exports.nix
  config.flake = {
    darwinConfigurations = hostsWhere (h: h.class == "darwin") |> lib.mapAttrs (_: mkHost);
    nixosConfigurations = hostsWhere (h: h.class == "nixos") |> lib.mapAttrs (_: mkHost);
    # Zero-eval check key enumeration: never forces nixosConfigurations during nix flake show
    checks =
      hostsWhere (h: h.deploy)
      |> lib.foldlAttrs (
        acc: name: host:
        lib.recursiveUpdate acc {
          ${host.system}."install-${name}" = self.nixosConfigurations.${name}.config.system.build.installTest;
        }
      ) { };
  };
}
