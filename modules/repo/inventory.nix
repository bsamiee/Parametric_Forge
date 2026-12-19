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
      runners =
        lib.filterAttrs (_: runner: runner.enable) config.services.github-runners
        |> lib.mapAttrs (
          name: runner: {
            inherit (runner) repository extraLabels;
            tempDir =
              lib.replaceStrings [ "%C" "%N" ] [ "/var/cache" "github-runner-${name}" ]
                "${runner.workDir}/_temp";
          }
        );
      services = lib.attrNames (lib.filterAttrs (_: enabled: enabled config) serviceDetectors);
      tailscaleServices = lib.optionalAttrs config.services.tailscale.enable (
        lib.mapAttrs (_: service: lib.attrNames service.endpoints) (config.local.tailscale.services or { })
      );
      secretRefs =
        lib.attrValues config.services.onepassword-secrets.secrets
        |> lib.catAttrs "reference"
        |> lib.uniqueStrings;
      inherit (config.local) ports;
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

    infrastructure = {
      inherit (network) domain cloudflare chromeWebStore;
      inherit (network.tailnet) serverTags;
      tailscaleServices =
        self.lib.nixosInventory
        |> lib.attrValues
        |> lib.catAttrs "tailscaleServices"
        |> lib.zipAttrsWith (_: endpoints: lib.unique (lib.concatLists endpoints));
      flakeRepository =
        lib.attrValues users
        |> lib.catAttrs "flakeRepository"
        |> lib.uniqueStrings
        |> lib.head;
      onePasswordVault = config.local.secrets.vault;
      secretReferences = lib.mapAttrs (_: row: {
        inherit (row) item field ref;
      }) config.local.secrets.refs;
      hosts = lib.mapAttrs (name: host: {
        records =
          lib.partition (lib.hasInfix ":") host.addresses
          |> (split: {
            A = split.wrong;
            AAAA = split.right;
          });
        cnames = lib.unique (lib.catAttrs "host" (lib.attrValues self.lib.nixosInventory.${name}.routes));
      }) (lib.filterAttrs (_: host: host.deploy) hosts);
      selfHostedRunners = lib.mapAttrs (_: runner: { inherit (runner) repository tempDir; }) (
        lib.mergeAttrsList (lib.catAttrs "runners" (lib.attrValues self.lib.nixosInventory))
      );
      ciRunners = self.lib.ciPlan.runners;
      repositories = lib.mergeAttrsList (lib.catAttrs "repositories" (lib.attrValues users));
      nixCacheUrl = network.caches.private.store;
      nxCacheUrl = network.services.nx-cache.url;
    };
  };
}
