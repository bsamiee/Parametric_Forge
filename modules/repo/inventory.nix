{
  config,
  lib,
  self,
  tailnetServices,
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
    lib.genAttrs [ "atuin" "openssh" "tailscale" "traefik" ] (name: os: os.services.${name}.enable)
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
            # workDir holds systemd specifiers, which a single-instance runner expands in system cache unit github-runner-<name>
            tempDir = lib.replaceStrings [ "%C" "%N" ] [ "/var/cache" "github-runner-${name}" ] "${runner.workDir}/_temp";
          }
        );
      services = lib.attrNames (lib.filterAttrs (_: enabled: enabled config) serviceDetectors);
      secretRefs =
        lib.attrValues config.services.onepassword-secrets.secrets
        |> lib.catAttrs "reference"
        |> lib.uniqueStrings;
      inherit (config.local) ports;
      # Tailscale Services the host serves, keyed by name, with their tcp:<port> keys and the host's tailnet device name
      tailnetServices = lib.mapAttrs (_: service: {
        ports = lib.attrNames service.endpoints;
        hosts = [ config.local.host.fqdn ];
      }) (tailnetServices config.services.tailscale);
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
            readUrl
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
      flakeRepository =
        lib.attrValues users
        |> lib.catAttrs "flakeRepository"
        |> lib.uniqueStrings
        |> lib.head;
      onePasswordVault = config.local.secrets.vault;
      # Item titles and fields the stack writes and every op caller reads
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
      # A Service several hosts serve joins their ports and device names
      tailnetServices =
        lib.catAttrs "tailnetServices" (lib.attrValues self.lib.nixosInventory)
        |> lib.zipAttrsWith (_: lib.zipAttrsWith (_: values: lib.unique (lib.concatLists values)));
      repositories = lib.mergeAttrsList (lib.catAttrs "repositories" (lib.attrValues users));
      nxCacheUrl = network.services.nx-cache.url;
      # Port servers serve Tang advertisements on, which encrypted peers fetch over the tailnet at boot
      tangPort =
        lib.attrValues self.nixosConfigurations
        |> lib.filter (host: host.config.local ? disk)
        |> lib.concatMap (host: host.config.services.tang.listenStream)
        |> map (listener: lib.last (lib.splitString ":" listener))
        |> lib.uniqueStrings
        |> lib.findSingle (_: true) (throw "No Tang listener configured") (
          throw "The tailnet policy requires one shared Tang port"
        );
    };
  };
}
