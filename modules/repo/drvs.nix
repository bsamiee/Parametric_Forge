{
  config,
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
  serviceDetectors = {
    atuin = isEnabled [
      "services"
      "atuin"
    ];
    docker = isEnabled [
      "virtualisation"
      "docker"
    ];
    github-runner = hasEnabledAttrs [
      "services"
      "github-runners"
    ];
    niks3 = isEnabled [
      "services"
      "niks3"
    ];
    niks3-auto-upload = isEnabled [
      "services"
      "niks3-auto-upload"
    ];
    nx-cache = cfg: cfg.systemd.services ? nx-cache;
    openssh = isEnabled [
      "services"
      "openssh"
    ];
    postgresql = isEnabled [
      "services"
      "postgresql"
    ];
    rustfs = isEnabled [
      "services"
      "rustfs"
    ];
    tailscale = isEnabled [
      "services"
      "tailscale"
    ];
    traefik = isEnabled [
      "services"
      "traefik"
    ];
  };

  # --- [INVENTORY] ----------------------------------------------------------------------

  projectRoute =
    name: r:
    let
      allowlist = r.allowlist or [ ];
      paths = r.paths or [ ];
    in
    {
      host = (network.services.${name} or { }).host or null;
      inherit (r) port;
      inherit paths allowlist;
      tailnetOnly = paths == [ ] && allowlist != [ ];
      subroutes = lib.mapAttrs (_: sr: {
        inherit (sr) port;
        paths = sr.paths or [ ];
        allowlist = sr.allowlist or [ ];
      }) (r.subroutes or { });
    };

  nixosHostInventory =
    _: cfg:
    let
      nixosCfg = cfg.config;
      localCfg = nixosCfg.local;
      runners =
        localCfg.runners or (lib.optionalAttrs (localCfg ? runner) {
          default = {
            inherit (localCfg.runner) repository;
            labels = [ "default" ];
          };
        });
    in
    {
      routes = lib.mapAttrs projectRoute (localCfg.routes or { });
      storage = lib.mapNullable (s: {
        buckets = lib.mapAttrs (_: b: {
          expireDays = b.expireDays or null;
          abortDays = b.abortDays or null;
        }) (s.buckets or { });
        accounts = lib.attrNames (s.accounts or { });
      }) (localCfg.storage or null);
      runners = lib.mapAttrs (_: r: {
        inherit (r) repository;
        labels = r.labels or [ ];
        docker = r.docker or true;
        prePullImages = if (r.prePull or null) != null then r.prePull.images or [ ] else [ ];
      }) runners;
      services = lib.attrNames (lib.filterAttrs (_: pred: pred nixosCfg) serviceDetectors);
      backups = lib.attrNames (nixosCfg.services.restic.backups or { });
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
    };

  managedHosts = lib.filterAttrs (_: h: h.class == "darwin" || h.class == "nixos") hosts;
in
{
  # options.flake.lib is declared solely in modules/repo/exports.nix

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
          ;
      }) hosts;
      network = {
        inherit (network) domain github tailnet;
        backup = network.backup or null;
        services = lib.mapAttrs (_: s: {
          inherit (s) host url;
          health = s.health or null;
        }) network.services;
        caches = lib.mapAttrs (_: c: {
          inherit (c) host priority url;
          readHost = c.readHost or null;
          authRead = c.authRead or false;
          workstationOnly = c.workstationOnly or false;
        }) network.caches;
      };
      users = lib.mapAttrs (_: u: {
        inherit (u) username flakeRepository flakeAlias;
        repositories = lib.mapAttrs (_: r: {
          doppler = r.doppler or null;
          ciCache = r.ciCache.enable or false;
          gitEmail = r.gitEmail or null;
        }) u.repositories;
      }) users;
      applications = lib.mapAttrs (_: a: {
        inherit (a) id;
        path = a.path or null;
        copyApp = a.copyApp or null;
        cask = if builtins.isAttrs (a.cask or null) then a.cask.name else a.cask or null;
        localCask = a.localCask or false;
        greedy = a.greedy or false;
        mas = a.mas or null;
        bins = lib.attrNames (a.appBins or a.bins or { });
        utis = a.utis or [ ];
        extensions = a.extensions or [ ];
        schemes = a.schemes or [ ];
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
        authRead = network.caches.private.authRead or false;
        runners = (config.local.ci or { }).runners or { };
        hosts = lib.attrNames managedHosts;
      };
    };

    # Lazy NixOS-evaluated projection; forced only by checks.eval and Wave G verification
    nixosInventory = lib.mapAttrs nixosHostInventory self.nixosConfigurations;
  };
}
