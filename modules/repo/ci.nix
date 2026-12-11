{
  config,
  lib,
  localPkgDeps,
  self,
  withSystem,
  ...
}:
let
  inherit (lib) mkOption types;
  inherit (config.local) hosts network users;
  inherit (config.local.ci) extraPackages pinPrefix runners;

  # --- [PACKAGES] -----------------------------------------------------------------------

  mkCacheablePackages =
    system: packages:
    let
      platform = lib.systems.elaborate system;
      depsByName = lib.mapAttrs (n: _: localPkgDeps packages n) packages;
      buildable = lib.mapAttrs (
        n: p: lib.meta.availableOn platform p && lib.all (m: buildable.${m}) depsByName.${n}
      ) packages;
      isCached = p: (p.meta.hydraPlatforms or null) != [ ] && p.allowSubstitutes or true;
      available = lib.filterAttrs (n: p: buildable.${n} && isCached p) packages;
      retainedDeps = lib.mapAttrs (
        _: deps:
        lib.concatMap (m: if available ? ${m} then [ m ] else retainedDeps.${m}) deps |> lib.uniqueStrings
      ) depsByName;
    in
    lib.mapAttrs (name: p: {
      inherit name;
      weight = p.passthru.ciWeight or 2;
      deps = retainedDeps.${name};
      outputs = map (o: p.${o}.outPath) (p.meta.outputsToInstall or [ "out" ]);
    }) available;

  # --- [CHAINS] -------------------------------------------------------------------------

  mkCiChains =
    system: packages:
    let
      inherit (runners.${system}) runner maxBins;
      inherit (lib.systems.elaborate system) isDarwin;
      cacheable = mkCacheablePackages system packages;
      names = lib.attrNames cacheable;
      depsOf = n: cacheable.${n}.deps;
      weightOf = n: cacheable.${n}.weight;
      neighbors = lib.genAttrs names (n: depsOf n ++ lib.filter (m: lib.elem n (depsOf m)) names);
      componentOf =
        n:
        builtins.genericClosure {
          startSet = [ { key = n; } ];
          operator = { key }: map (key: { inherit key; }) neighbors.${key};
        }
        |> map (c: c.key);
      components =
        names
        |> lib.groupBy (n: lib.foldl' lib.min n (componentOf n))
        |> lib.mapAttrsToList (
          _: members: {
            topo = (lib.toposort (a: b: lib.elem a (depsOf b)) members).result;
            weight = lib.foldl' (sum: m: sum + weightOf m) 0 members;
          }
        )
        |> lib.sortOn (component: [
          (-component.weight)
          (lib.head component.topo)
        ]);
      bins =
        lib.foldl'
          (
            bins: comp:
            let
              minWeight = lib.foldl' lib.min (lib.head bins).weight (map (bin: bin.weight) bins);
              lightest = lib.lists.findFirstIndex (bin: bin.weight == minWeight) 0 bins;
              bin = lib.elemAt bins lightest;
            in
            lib.lists.replaceElemAt bins lightest {
              packages = bin.packages ++ comp.topo;
              weight = bin.weight + comp.weight;
            }
          )
          (lib.replicate (lib.min maxBins (lib.length components)) {
            packages = [ ];
            weight = 0;
          })
          components;
    in
    map (
      bin:
      let
        count = lib.length bin.packages;
        maxWeight = lib.foldl' lib.max 0 (map weightOf bin.packages);
      in
      {
        name = "${if isDarwin then "darwin" else system}/${lib.head bin.packages}${
          lib.optionalString (count > 1) "+${toString (count - 1)}"
        }";
        inherit system runner;
        inherit (bin) weight;
        max_jobs =
          if count == 1 || maxWeight >= 20 then
            1
          else if maxWeight >= 8 then
            2
          else
            3;
        reclaim = isDarwin && maxWeight >= 20;
        timeout = lib.min 90 (bin.weight + 25);
        packages = map (p: {
          name = p;
          inherit (cacheable.${p}) outputs;
        }) bin.packages;
      }
    ) bins;

  # --- [HOSTS] --------------------------------------------------------------------------

  # Scoped strictly to deployable hosts (derby, lucky) so jobs.hosts never builds workstation llm-agents from source;
  # all 4 managed hosts remain in reachabilityRoots and dix eval targets
  deployHosts = lib.filterAttrs (_: h: h.deploy) hosts;
  hostRows = lib.mapAttrsToList (
    name: host:
    let
      nixosBuild = self.nixosConfigurations.${name}.config.system.build;
      diskoScript = nixosBuild.diskoScript or null;
      installTest = nixosBuild.installTest or null;
      deployPath = self.deploy.nodes.${name}.profiles.system.path;
    in
    {
      inherit name;
      inherit (host) system;
      inherit (runners.${host.system}) runner;
      pinName = "host-${name}";
      pinOutput = deployPath.outPath;
      timeout = 60;
      installables = [
        ".#deploy.nodes.${name}.profiles.system.path"
      ]
      ++ lib.optional (
        diskoScript != null
      ) ".#nixosConfigurations.${name}.config.system.build.diskoScript"
      ++ lib.optional (
        installTest != null
      ) ".#nixosConfigurations.${name}.config.system.build.installTest";
      outputs = [
        deployPath.outPath
      ]
      ++ lib.optional (diskoScript != null) diskoScript.outPath
      ++ lib.optional (installTest != null) installTest.outPath;
    }
  ) deployHosts;
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.ci = {
    runners = mkOption {
      type = types.attrsOf (
        types.submodule {
          options = {
            runner = mkOption { type = types.str; };
            maxBins = mkOption { type = types.ints.positive; };
          };
        }
      );
      default = {
        # Retained at 7 in Wave A (matching live ci.nix); Phase 09 lowers to 5 alongside the xcode-27 5-slot concurrency cap
        aarch64-darwin = {
          runner = "xcode-27";
          maxBins = 7;
        };
        aarch64-linux = {
          runner = "ubuntu-26.04-arm";
          maxBins = 3;
        };
        x86_64-linux = {
          runner = "ubuntu-26.04";
          maxBins = 3;
        };
      };
    };
    pinPrefix = mkOption {
      type = types.str;
      default = (lib.head (lib.attrValues users)).flakeRepository;
    };
    extraPackages = mkOption {
      type = types.listOf types.str;
      default = [ ];
    };
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config.flake.lib = {
    ciEnvRoots = lib.genAttrs config.systems (
      system:
      withSystem system (
        { pkgs, self', ... }:
        let
          resolvePkg = n: pkgs.local.${n} or pkgs.${n} or null;
          availableExtra =
            extraPackages
            |> map (n: {
              name = "pkg-${n}";
              path = resolvePkg n;
            })
            |> lib.filter (e: e.path != null && lib.meta.availableOn pkgs.stdenv.hostPlatform e.path);
          shellEntries = lib.mapAttrsToList (name: env: {
            name = "shell-${name}";
            path = env.passthru.tools or env;
          }) self'.devShells;
        in
        pkgs.linkFarm "${pinPrefix}-env-${system}" (shellEntries ++ availableExtra)
      )
    );
    ciPlan = {
      cacheUrl = network.caches.private.url;
      cachePublicKey = network.caches.private.publicKey;
      serverUrl = network.services.nix-cache.url;
      authRead = network.caches.private.authRead;
      inherit runners;
      reachabilityRoots =
        lib.mapAttrsToList (n: _: ".#darwinConfigurations.${n}.system") self.darwinConfigurations
        ++ lib.mapAttrsToList (
          n: _: ".#nixosConfigurations.${n}.config.system.build.toplevel"
        ) self.nixosConfigurations
        ++ map (s: ".#lib.ciEnvRoots.${s}") config.systems;
      # Retained alongside packages/hosts/devShellRoots so live .github/cache.jq stays green until Phase 09 retires chains
      chains = lib.concatMap (system: mkCiChains system self.packages.${system}) config.systems;
      packages = lib.genAttrs config.systems (system: mkCacheablePackages system self.packages.${system});
      hosts = hostRows;
      devShellRoots = map (system: {
        name = "${pinPrefix}-env-${system}";
        inherit system;
        inherit (runners.${system}) runner;
        pinName = "${pinPrefix}-env-${system}";
        installables = [ ".#lib.ciEnvRoots.${system}" ];
        outputs = [ self.lib.ciEnvRoots.${system}.outPath ];
        timeout = 45;
      }) config.systems;
    };
  };
}
