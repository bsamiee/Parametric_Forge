{
  config,
  lib,
  localPackageNames,
  self,
  ...
}:
let
  inherit (config.local) hosts network users;

  # --- [SERVICE_DETECTORS] --------------------------------------------------------------

  isEnabled = path: cfg: (lib.attrByPath path { } cfg).enable or false;
  hasEnabledAttrs =
    path: cfg: lib.any (v: v.enable or true) (lib.attrValues (lib.attrByPath path { } cfg));
  serviceDetectors =
    lib.genAttrs
      [
        "atuin"
        "openssh"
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

  nixosHostInventory =
    _: cfg:
    let
      nixosCfg = cfg.config;
      localCfg = nixosCfg.local;
      runners = lib.filterAttrs (_: r: r.enable) nixosCfg.services.github-runners;
    in
    {
      routes = lib.optionalAttrs nixosCfg.services.traefik.enable (
        lib.mapAttrs (
          _: r:
          lib.getAttrs [
            "host"
            "port"
            "paths"
            "allowlist"
          ] r
        ) localCfg.routes
      );
      runners = lib.mapAttrs (_: r: {
        inherit (r) repository extraLabels;
        tempDir = "${r.workDir}/_temp";
      }) runners;
      services = lib.attrNames (lib.filterAttrs (_: pred: pred nixosCfg) serviceDetectors);
      secretRefs = lib.sort builtins.lessThan (
        lib.unique (lib.mapAttrsToList (_: s: s.ref) (localCfg.machineSecrets.secrets or { }))
      );
      inherit (localCfg) ports;
    };
in
{

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config.flake.lib = {
    inventory = {
      hosts = lib.mapAttrs (_: host: {
        inherit (host)
          class
          system
          modality
          roles
          aspects
          deploy
          homeManager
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
            ;
        }) network.services;
        caches = lib.mapAttrs (_: c: {
          inherit (c)
            store
            priority
            url
            authRead
            workstationOnly
            ;
        }) network.caches;
      };
      users = lib.mapAttrs (_: u: {
        inherit (u) username flakeRepository flakeAlias;
        repositories = lib.mapAttrs (_: r: {
          inherit (r) doppler gitEmail ciCache;
        }) u.repositories;
      }) users;
      applications = lib.mapAttrs (_: a: {
        inherit (a)
          id
          path
          copyApp
          greedy
          mas
          utis
          extensions
          schemes
          ;
        cask = if builtins.isAttrs a.cask then a.cask.name else a.cask;
        bins = lib.attrNames a.appBins;
      }) config.local.applications;
      packages = {
        local = localPackageNames;
        releases = lib.attrNames config.local.manifest.packages;
        tools = lib.mapAttrs (_: lib.attrNames) config.local.manifest.tools;
        devShells = lib.mapAttrs (_: lib.attrNames) config.flake.devShells;
      };
    };

    nixosInventory = lib.mapAttrs nixosHostInventory self.nixosConfigurations;

    infrastructure = {
      inherit (network) domain;
      inherit (network.tailnet) serverTags;
      tokenVault = lib.head (lib.unique (map (user: user.onePassword.tokenVault) (lib.attrValues users)));
      hosts = lib.mapAttrs (name: host: {
        records =
          lib.partition (lib.hasInfix ":") host.addresses
          |> (split: {
            A = split.wrong;
            AAAA = split.right;
          });
        cnames = lib.unique (lib.catAttrs "host" (lib.attrValues self.lib.nixosInventory.${name}.routes));
      }) (lib.filterAttrs (_: host: host.deploy) hosts);
      runners = lib.mapAttrs (_: runner: { inherit (runner) repository tempDir; }) (
        lib.mergeAttrsList (lib.catAttrs "runners" (lib.attrValues self.lib.nixosInventory))
      );
      ciRunners = config.local.ci.runners;
      ciRepositories =
        lib.mergeAttrsList (lib.catAttrs "repositories" (lib.attrValues users))
        |> lib.filterAttrs (_: repo: repo.ciCache)
        |> lib.mapAttrs (_: repo: { inherit (repo) doppler; });
      nxCache = network.services.nx-cache.url;
    };
  };
}
