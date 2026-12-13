{
  config,
  deployHealthOf,
  lib,
  localPackageNames,
  mkDeployNode,
  mkHost,
  self,
  ...
}:
let
  inherit (config.local) hosts network users;

  # --- [DRV_PATHS] ----------------------------------------------------------------------

  drvPathOf = drv: builtins.unsafeDiscardStringContext drv.drvPath;
  drvPathsOf = lib.concatMapAttrs (
    name: configuration:
    let
      inherit (configuration.config.local) host;
    in
    {
      ${name} = drvPathOf configuration.config.system.build.toplevel;
    }
    // lib.optionalAttrs host.deploy {
      "${name}-deploy" = drvPathOf (mkDeployNode host configuration).profiles.system.path;
    }
  );

  # --- [SERVICE_DETECTORS] --------------------------------------------------------------

  isEnabled = path: cfg: (lib.attrByPath path { } cfg).enable or false;
  hasEnabledAttrs =
    path: cfg: lib.any (v: v.enable or true) (lib.attrValues (lib.attrByPath path { } cfg));
  serviceDetectors =
    lib.genAttrs
      [
        "atuin"
        "niks3"
        "niks3-auto-upload"
        "openssh"
        "postgresql"
        "rustfs"
        "tailscale"
        "traefik"
      ]
      (
        name:
        isEnabled [
          "services"
          name
        ]
      )
    // {
      docker = cfg: cfg.virtualisation.docker.enable || cfg.virtualisation.docker.rootless.enable;
      github-runner = hasEnabledAttrs [
        "services"
        "github-runners"
      ];
      nx-cache = cfg: cfg.systemd.services ? nx-cache;
    };

  # --- [INVENTORY] ----------------------------------------------------------------------

  projectRoute =
    siteNetwork: name: r:
    let
      inherit (r) allowlist paths;
      tailnetCidrs = siteNetwork.tailnet.cidrs;
    in
    {
      inherit (siteNetwork.services.${name}) host;
      inherit (r) port;
      inherit paths allowlist;
      # With no path split, every subrouter inherits the base allowlist.
      tailnetOnly =
        paths == [ ]
        && tailnetCidrs != [ ]
        &&
          lib.sort builtins.lessThan (lib.unique allowlist)
          == lib.sort builtins.lessThan (lib.unique tailnetCidrs);
      subroutes = lib.mapAttrs (_: sr: { inherit (sr) port paths allowlist; }) r.subroutes;
    };

  nixosHostInventory =
    _: cfg:
    let
      nixosCfg = cfg.config;
      localCfg = nixosCfg.local;
      runners = localCfg.runners or { };
    in
    {
      routes = lib.optionalAttrs nixosCfg.services.traefik.enable (
        lib.mapAttrs (projectRoute localCfg.site.network) localCfg.routes
      );
      storage = lib.mapNullable (s: {
        buckets = lib.mapAttrs (_: b: {
          expireDays = b.expireDays or null;
          abortDays = b.abortDays or null;
        }) (s.buckets or { });
        accounts = lib.attrNames (s.accounts or { });
      }) (localCfg.storage or null);
      runners = lib.mapAttrs (name: r: {
        inherit (r) repository labels docker;
        tempDir = "${nixosCfg.services.github-runners.${name}.workDir}/_temp";
      }) runners;
      services = lib.attrNames (lib.filterAttrs (_: pred: pred nixosCfg) serviceDetectors);
      oidcPinRepos =
        (nixosCfg.services.niks3.oidc.providers.github.rules or [ ])
        |> lib.filter (r: (r.pins or [ ]) != [ ])
        |> lib.concatMap (
          r:
          map (repo: {
            inherit repo;
            inherit (r) pins;
          }) (r.boundClaims.repository or [ ])
        );
      secretRefs = lib.sort builtins.lessThan (
        lib.unique (lib.mapAttrsToList (_: s: s.ref) (localCfg.machineSecrets.secrets or { }))
      );
      ports = localCfg.ports or { };
      niks3Priority =
        if nixosCfg.services.niks3.enable or false then nixosCfg.services.niks3.priority or null else null;
    }
    // lib.optionalAttrs localCfg.host.deploy { deploymentHealth = deployHealthOf nixosCfg; };

  managedHosts = lib.filterAttrs (_: h: h.class == "darwin" || h.class == "nixos") hosts;
in
{
  # --- [OUTPUTS] ------------------------------------------------------------------------

  config.flake.lib = {
    drvPaths = {
      hosts = drvPathsOf (self.darwinConfigurations // self.nixosConfigurations);
      probes = drvPathsOf (lib.mapAttrs (_: mkHost) config.local.probes);
      packages = lib.genAttrs config.systems (
        system: lib.mapAttrs (_: drvPathOf) self.packages.${system}
      );
      devShells = lib.genAttrs config.systems (
        system: lib.mapAttrs (_: drvPathOf) self.devShells.${system}
      );
    };

    # Strictly flake-level (<0.15 s cold, 0 perSystem, 0 nixpkgs, 0 OS/HM eval, 0 context)
    inventory = {
      hosts = lib.mapAttrs (_: host: {
        inherit (host)
          class
          system
          modalities
          roles
          aspects
          deploy
          homeManager
          lockFromBootstrapping
          user
          fqdn
          address
          addresses
          stateVersion
          builder
          launchHost
          sshPort
          ;
      }) hosts;
      network = {
        inherit (network) domain github tailnet;
        services = lib.mapAttrs (_: s: {
          inherit (s)
            host
            url
            health
            owner
            tailnetPort
            tailnetAuthority
            ;
        }) network.services;
        caches = lib.mapAttrs (_: c: {
          inherit (c)
            host
            priority
            url
            readHost
            authRead
            workstationOnly
            ;
        }) network.caches;
      };
      users = lib.mapAttrs (_: u: {
        inherit (u) username flakeRepository flakeAlias;
        repositories = lib.mapAttrs (_: r: {
          inherit (r) doppler gitEmail;
          ciCache = r.ciCache.enable;
        }) u.repositories;
      }) users;
      applications = lib.mapAttrs (_: a: {
        inherit (a)
          id
          path
          copyApp
          localCask
          greedy
          mas
          utis
          extensions
          schemes
          ;
        cask = if builtins.isAttrs a.cask then a.cask.name else a.cask;
        bins = lib.attrNames a.appBins;
      }) (config.local.applications or { });
      packages = {
        local = localPackageNames;
        releases = lib.attrNames config.local.manifest.packages;
        tools = lib.mapAttrs (_: lib.attrNames) config.local.manifest.tools;
        inherit (config.local) devShells;
      };
      ci = {
        cacheUrl = network.caches.private.url;
        serverUrl = network.services.nix-cache.url;
        inherit (network.caches.private) authRead;
        inherit (config.local.ci) runners;
        hosts = lib.attrNames managedHosts;
      };
    };

    # Lazy NixOS-evaluated projection; forced only by checks.eval and Wave G verification
    nixosInventory = lib.mapAttrs nixosHostInventory self.nixosConfigurations;
  };
}
