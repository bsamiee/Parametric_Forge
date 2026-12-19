{
  config,
  lib,
  self,
  ...
}:
let
  inherit (config.local)
    hosts
    manifest
    network
    users
    ;

  machines = self.lib.nixosInventory;
  tagsOf =
    predicate:
    hosts
    |> lib.filterAttrs (_: host: predicate host)
    |> lib.attrValues
    |> lib.concatMap (host: host.tags)
    |> lib.uniqueStrings;
  publisher = lib.findSingle (_: true) (throw "Missing publisher") (throw "Multiple publishers") (
    lib.uniqueStrings (lib.catAttrs "flakeRepository" (lib.attrValues users))
  );
  engine = lib.findSingle (
    host: host.class == "nixos" && lib.elem "agent-host" host.roles
  ) null (throw "Select one preview engine") (lib.attrValues hosts);

  # --- [SERVICE_DETECTORS] --------------------------------------------------------------

  serviceDetectors =
    lib.genAttrs [
      "atuin"
      "grafana"
      "openssh"
      "opentelemetry-collector"
      "tailscale"
      "traefik"
      "victorialogs"
      "victoriametrics"
      "victoriatraces"
    ] (name: os: os.services.${name}.enable)
    // {
      docker = os: os.virtualisation.docker.enable || os.virtualisation.docker.rootless.enable;
      github-runner = os: lib.any (runner: runner.enable) (lib.attrValues os.services.github-runners);
      nx-cache = os: os.services.nx-cache.enable or false;
    };

  # --- [INVENTORY] ----------------------------------------------------------------------

  nixosHostInventory =
    _:
    { config, ... }:
    {
      routes = lib.optionalAttrs config.services.traefik.enable (
        lib.mapAttrs (
          _:
          lib.getAttrs [
            "host"
            "port"
          ]
        ) config.local.routes
      );
      runners = config.local.runnerGroups or { };
      ingress = lib.mapNullable (entry: {
        port = entry.ports.websecure;
        alpn = lib.optional entry.http3 "h3" ++ [ "h2" ];
      }) (if config.services.traefik.enable then config.local.traefik else null);
      services = lib.attrNames (lib.filterAttrs (_: enabled: enabled config) serviceDetectors);
      tailscaleServices = lib.optionalAttrs (
        config.services.tailscale.enable && config.local.host.manageServices
      ) (config.local.tailscale.services or { });
      userListeners =
        lib.optionalAttrs config.local.host.homeManager
          config.home-manager.users.${config.local.host.user}.local.listeners;
      secretRefs =
        lib.attrValues config.services.onepassword-secrets.secrets
        |> lib.catAttrs "reference"
        |> lib.uniqueStrings;
      inherit (config.local) listeners;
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
          install
          activate
          publicDns
          homeManager
          user
          fqdn
          addresses
          stateVersion
          builder
          launchHost
          dockerHost
          ;
      }) hosts;
      network = {
        inherit (network) domain github tailnet;
        services = lib.mapAttrs (_: s: {
          inherit (s)
            host
            url
            owner
            ;
        }) network.services;
        caches = lib.mapAttrs (_: c: {
          inherit (c)
            store
            priority
            readUrl
            workstationOnly
            ;
        }) network.caches;
      };
      users = lib.mapAttrs (_: u: {
        inherit (u) username flakeRepository repositories;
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
        cask = a.cask.name or a.cask;
        bins = lib.attrNames a.appBins;
      }) config.local.applications;
      packages = {
        local = lib.attrNames manifest.recipes;
        releases = lib.attrNames manifest.packages;
        tools = lib.mapAttrs (_: lib.attrNames) manifest.tools;
        devShells = lib.mapAttrs (_: lib.attrNames) config.flake.devShells;
      };
    };

    nixosInventory = lib.mapAttrs nixosHostInventory self.nixosConfigurations;

    deployment = lib.mapAttrs (
      name: host:
      let
        os = self."${host.class}Configurations".${name}.config;
      in
      {
        inherit (host) system activate;
        revision = os.system.configurationRevision;
        path = os.system.build.toplevel.outPath;
      }
    ) (lib.filterAttrs (_: host: host.class != "windows") hosts);

    infrastructure = {
      inherit (network) domain chromeWebStore;
      cloudflare = { inherit (network.cloudflare) accountId buckets; };
      serverTags = tagsOf (host: lib.elem "server" host.roles);
      relayTags = tagsOf (host: host.relay);
      exitTags = tagsOf (host: host.advertiseExitNode);
      tailscaleServices =
        machines
        |> lib.mapAttrsToList (
          host: machine:
          lib.mapAttrs (_: placement: {
            ${host} = {
              inherit (placement) advertised;
              inherit (hosts.${host}) tags;
            };
          }) machine.tailscaleServices
        )
        |> lib.zipAttrsWith (
          name: placements: {
            hosts = lib.mergeAttrsList placements;
            ports = lib.mapAttrsToList (
              _: entry: "${entry.transport}:${toString entry.port}"
            ) network.tailnet.services.${name}.endpoints;
          }
        );
      publicServices =
        network.services
        |> lib.mapAttrs' (_: service: lib.nameValuePair service.host "${service.owner}.${network.domain}");
      docker = {
        inherit (network) preview;
        engine = lib.mapNullable (host: host.name) engine;
      };
      flakeRepository = publisher;
      onePasswordVault = config.local.secrets.vault;
      secretReferences =
        lib.genAttrs
          [
            "NIX_CACHE_R2_ACCESS_KEY"
            "NX_CACHE_S3_ACCESS_KEY"
            "CLOUDFLARE_DNS_TOKEN"
            "NIKS3_TOKEN"
            "PREVIEW_CA"
          ]
          (name: {
            inherit (config.local.secrets.refs.${name}) item;
          });
      hosts = lib.mapAttrs (name: host: {
        records =
          lib.partition (lib.hasInfix ":") host.addresses
          |> (split: {
            A = split.wrong;
            AAAA = split.right;
          });
        inherit (machines.${name}) ingress;
      }) (lib.filterAttrs (_: host: host.publicDns) hosts);
      selfHostedRunners = lib.zipAttrsWith (
        name: placements:
        lib.findSingle (
          _: true
        ) null (throw "Runner group ${name} needs distinct placement labels") placements
      ) (lib.catAttrs "runners" (lib.attrValues machines));
      ciRunners = self.lib.ciPlan.runners;
      repositories = lib.concatMapAttrs (
        _: user:
        user.repositories
        |> lib.filterAttrs (_: repo: repo.cloud)
        |> lib.mapAttrs (_: repo: { inherit (repo) owner doppler; })
      ) users;
      nixCacheUrl = network.caches.private.store;
      nxCacheUrl = network.services.nx-cache.url;
    };
  };
}
