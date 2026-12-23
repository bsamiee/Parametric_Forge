{
  config,
  lib,
  self,
  webPorts,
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
  publisher = lib.findSingle (_: true) (throw "Missing publisher") (throw "Multiple publishers") (
    lib.uniqueStrings (lib.catAttrs "flakeRepository" (lib.attrValues users))
  );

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
            "proxied"
          ]
        ) config.local.routes
      );
      runners = config.local.runnerGroups or { };
      ingress =
        if config.services.traefik.enable then
          {
            port = webPorts.websecure;
            alpn = [
              "h3"
              "h2"
            ];
          }
        else
          null;
      docker = config.virtualisation.docker.enable;
      tailscaleServices = config.services.tailscale.serve.services;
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
          homeManager
          user
          devRoot
          fqdn
          addresses
          stateVersion
          builder
          launchHost
          dockerHost
          ;
      }) hosts;
      workers =
        lib.attrValues hosts
        |> lib.groupBy (host: host.system)
        |> lib.mapAttrs (
          _: peers:
          let
            dedicated = lib.filter (host: lib.elem "agent-host" host.roles) peers;
            workstations = lib.filter (host: host.class == "darwin" && lib.elem "workstation" host.roles) peers;
          in
          lib.catAttrs "name" (
            if dedicated == [ ] && lib.length workstations == 1 then workstations else dedicated
          )
        )
        |> lib.filterAttrs (_: names: names != [ ]);
      network = {
        inherit (network)
          caches
          domain
          github
          services
          tailnet
          ;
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
      inherit (network.tailnet) serverTags;
      tailscaleServices = lib.concatMapAttrs (
        _: machine: lib.mapAttrs (_: service: lib.attrNames service.endpoints) machine.tailscaleServices
      ) machines;
      publicServices =
        network.services
        |> lib.mapAttrs' (
          _: service:
          lib.nameValuePair service.host {
            target = "${service.owner}.${network.domain}";
            inherit (service) proxied;
          }
        );
      docker = {
        inherit (network) preview;
        engines = lib.attrNames (lib.filterAttrs (_: machine: machine.docker) machines);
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
      }) (lib.filterAttrs (name: _: machines.${name}.ingress or null != null) hosts);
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
      nxCacheUrl = network.services.nx-cache-ci.url;
    };
  };
}
