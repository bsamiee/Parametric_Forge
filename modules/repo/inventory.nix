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

  serviceDetectors =
    lib.genAttrs [ "atuin" "openssh" "tailscale" "traefik" ] (name: os: os.services.${name}.enable)
    // {
      docker = os: os.virtualisation.docker.enable || os.virtualisation.docker.rootless.enable;
      github-runner = os: lib.any (runner: runner.enable) (lib.attrValues os.services.github-runners);
      nx-cache = os: os.systemd.services ? nx-cache;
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
          _: runner: {
            inherit (runner) repository extraLabels;
            tempDir = "${runner.workDir}/_temp";
          }
        );
      services = lib.attrNames (lib.filterAttrs (_: enabled: enabled config) serviceDetectors);
      secretRefs =
        lib.attrValues config.services.onepassword-secrets.secrets
        |> lib.catAttrs "reference"
        |> lib.uniqueStrings;
      inherit (config.local) ports;
    };
in
{

  # --- [DEFINITIONS] --------------------------------------------------------------------

  # Tailnet webhook signing secret the infrastructure stack copies from Tailscale
  config.local.secrets.refs.TAILSCALE_WEBHOOK_SECRET.field = "password";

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
        local = localPackageNames;
        releases = lib.attrNames config.local.manifest.packages;
        tools = lib.mapAttrs (_: lib.attrNames) config.local.manifest.tools;
        devShells = lib.mapAttrs (_: lib.attrNames) config.flake.devShells;
      };
    };

    nixosInventory = lib.mapAttrs nixosHostInventory self.nixosConfigurations;

    infrastructure = {
      inherit (network) domain cloudflare chromeWebStore;
      inherit (network.tailnet) serverTags;
      platform =
        lib.attrValues users
        |> lib.catAttrs "flakeRepository"
        |> lib.uniqueStrings
        |> lib.head;
      tokenVault = config.local.secrets.vault;
      # Item titles and fields the stack writes and every op caller reads
      secrets = lib.mapAttrs (_: row: { inherit (row) item field ref; }) config.local.secrets.refs;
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
      ciRunners = self.lib.ciPlan.runners;
      repositories = lib.mergeAttrsList (lib.catAttrs "repositories" (lib.attrValues users));
      nxCache = network.services.nx-cache.url;
    };
  };
}
