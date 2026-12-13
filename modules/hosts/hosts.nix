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
  inherit (config) systems;
  inherit (config.local)
    hosts
    network
    users
    ;
  # --- [ASPECTS_AND_SITE_OPTIONS] -------------------------------------------------------

  defaultOption = type: default: mkOption { inherit type default; };
  nullable = type: defaultOption (types.nullOr type) null;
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
  identityRows = defaultOption (types.lazyAttrsOf (types.addCheck types.raw builtins.isAttrs)) { };
  siteOptions = {
    key = "local:site-options";
    options.local.site = defaultOption (types.submodule (
      { config, ... }: {
        options = {
          network = networkOption;
          # Replace machine and credential identities as whole records.
          users = identityRows;
          hosts = identityRows // {
            apply = lib.mapAttrs (
              name: host: if host ? user && host ? devRoot then host // hostLocation config name host else host
            );
          };
          applications = applicationOption;
        };
      }
    )) { };
  };
  modalityNames = namesWithPrefix "modality-" (aspectNames [ "nixos" ]);
  namesWithPrefix =
    prefix: names: names |> lib.filter (lib.hasPrefix prefix) |> map (lib.removePrefix prefix);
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
  aspectNames =
    classes: lib.uniqueStrings (lib.concatMap (class: lib.attrNames (aspects.${class} or { })) classes);
  roleNames =
    class:
    namesWithPrefix "role-" (
      aspectNames (if class == "external" then lib.attrNames aspects else classesFor class true)
    );
  selectableAspectsFor =
    class: withHm: lib.filter (name: !reservedAspect name) (aspectNames (classesFor class withHm));

  # --- [CLASS_SPEC] ---------------------------------------------------------------------

  classSpec = rec {
    darwin = {
      suffix = "-darwin";
      homePrefix = "/Users";
      devDir = "Developer";
      logSubdir = "Library/Logs";
      versionType = types.ints.positive;
      eval = inputs.nix-darwin.lib.darwinSystem;
      hmModule = inputs.home-manager.darwinModules.home-manager;
      extraOsImports = [ ];
    };
    nixos = {
      suffix = "-linux";
      homePrefix = "/home";
      devDir = "dev";
      logSubdir = null;
      versionType = types.str;
      eval = inputs.nixpkgs.lib.nixosSystem;
      hmModule = inputs.home-manager.nixosModules.home-manager;
      extraOsImports = [ inputs.nixpkgs.nixosModules.readOnlyPkgs ];
    };
    external = nixos // {
      versionType = types.either types.int types.str;
    };
  };

  # --- [HOST_SCHEMA] --------------------------------------------------------------------

  hostLocation =
    site: name: host:
    let
      inherit (site.network.tailnet) magicDnsSuffix;
    in
    {
      fqdn = name + lib.optionalString (magicDnsSuffix != null) ".${magicDnsSuffix}";
      flakeRoot = lib.mapNullable (
        root: "${root}/${site.users.${host.user}.flakeRepository}"
      ) host.devRoot;
    };
  listOption = type: defaultOption (types.listOf type) [ ];
  enumList = values: listOption (types.enum values);
  hostType = types.submodule (
    { name, config, ... }:
    let
      spec = classSpec.${config.class};
      external = config.class == "external";
      isDarwin = config.class == "darwin";
      homeDir = lib.mapNullable (user: "${spec.homePrefix}/${user}") config.user;
      devRoot = lib.mapNullable (home: "${home}/${spec.devDir}") homeDir;
      location = hostLocation { inherit network users; } name config;
      versionPair = record {
        os = mkOption { type = spec.versionType; };
        hm = nullable types.str;
      };
      requiredOnManagedHost = type: if external then nullable type else mkOption { inherit type; };
      deployable = config.class == "nixos" && lib.elem "vps" config.modalities;
    in
    {
      options = {
        name = mkDerived types.str name;
        class = mkOption { type = types.enum (lib.attrNames classSpec); };
        system = mkOption { type = types.enum (lib.filter (lib.hasSuffix spec.suffix) systems); };
        user = requiredOnManagedHost (types.enum (lib.attrNames users));
        label = defaultOption types.str name;
        modalities = enumList (lib.optionals (!isDarwin) modalityNames) // {
          # A VPS provider adds its adapter to the common VPS installation surface.
          apply =
            selected:
            lib.optional (!lib.elem "vps" selected && lib.any (lib.hasPrefix "vps-") selected) "vps"
            ++ selected;
        };
        roles = defaultOption (types.listOf (types.enum (roleNames config.class))) (
          lib.optional deployable "server"
        );
        aspects = enumList (selectableAspectsFor config.class config.homeManager);
        homeManager = defaultOption types.bool (!external && !lib.elem "server" config.roles);
        deploy = defaultOption (types.addCheck types.bool (
          value:
          lib.assertMsg (
            !value || deployable
          ) "host ${name}: deploy requires a NixOS VPS installation surface"
        )) deployable;
        lockFromBootstrapping = defaultOption types.bool config.deploy;
        stateVersion = requiredOnManagedHost (
          types.coercedTo spec.versionType (v: {
            os = v;
            hm = if config.homeManager then toString v else null;
          }) versionPair
        );
        uplink = nullable (record {
          mac = mkOption { type = types.strMatching "[[:xdigit:]]{2}(:[[:xdigit:]]{2}){5}"; };
          addresses = mkOption {
            type = types.nonEmptyListOf (types.strMatching "[[:xdigit:].:]+/[0-9]{1,3}");
          };
          gateways = mkOption { type = types.nonEmptyListOf (types.strMatching "[[:xdigit:].:]+"); };
        });
        hostKey = nullable (types.strMatching "ssh-ed25519 [A-Za-z0-9+/]{68}");
        builder = nullable (record {
          maxJobs = mkOption { type = types.ints.positive; };
          speedFactor = defaultOption types.ints.positive 1;
          features = defaultOption (types.listOf (types.strMatching "[^,[:space:]]+")) [
            "benchmark"
            "big-parallel"
          ];
        });
        launchHost =
          nullable (
            types.addCheck (types.enum (lib.attrNames hosts)) (
              launcher:
              lib.assertMsg
                (
                  config.class == "nixos"
                  && lib.any (
                    modality: (vmLaunchers.${hosts.${launcher}.system}.${modality} or null) == config.system
                  ) config.modalities
                )
                "host ${name}: ${launcher} has no launcher for ${config.system} with modalities ${toString config.modalities}"
            )
          )
          // {
            description = "Host that supplies a managed launcher for this VM.";
          };
        sshPort = nullable (types.addCheck types.port (port: port > 0)) // {
          description = "Default host TCP port for VZ SSH forwarding.";
        };
        os = listOption types.deferredModule;
        hm = listOption types.deferredModule;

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
        address = mkDerived (types.nullOr types.str) (lib.findFirst (_: true) null config.addresses);
        addresses = mkDerived (types.listOf types.str) (
          map (cidr: lib.head (lib.splitString "/" cidr)) (config.uplink.addresses or [ ])
        );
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
      requested = lib.uniqueStrings (
        [ "base" ]
        ++ lib.optional (host.homeManager && host.isDarwin) "darwin"
        ++ map (m: "modality-${m}") host.modalities
        ++ map (r: "role-${r}") host.roles
        ++ host.aspects
      );
      missing = lib.subtractLists (aspectNames (classesFor host.class host.homeManager)) requested;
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
        class:
        let
          byName = aspects.${class} or { };
        in
        lib.concatMap (name: lib.optional (byName ? ${name}) byName.${name}) requested;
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
      !host.homeManager || host.stateVersion.hm != null
    ) "host ${host.name}: stateVersion.hm required when homeManager = true";
    assert lib.assertMsg (
      missing == [ ]
    ) "host ${host.name}: modules match no active class: ${toString missing}";
    assert lib.assertMsg (
      lib.length bootModalities <= 1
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
                ++ select "homeManager"
                ++ host.hm;
              };
            }
          )
          ++ select "generic"
          ++ select host.class
          ++ host.os;
      }
    );
  hostsWhere = predicate: lib.filterAttrs (_: predicate) hosts;
  deployHosts = hostsWhere (host: host.deploy);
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
      deployHosts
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
      deployHosts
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
