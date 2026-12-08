{
  config,
  lib,
  localPkgDeps,
  self,
  ...
}:
let

  # --- [RUNNERS] ------------------------------------------------------------------------

  ciRunners = {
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

  # --- [CHAINS] -------------------------------------------------------------------------

  mkCiChains =
    system: packages:
    let
      inherit (ciRunners.${system}) runner maxBins;
      platform = lib.systems.elaborate system;
      inherit (platform) isDarwin;
      depsByName = lib.mapAttrs (n: _: localPkgDeps packages n) packages;
      buildable = lib.mapAttrs (
        n: p: lib.meta.availableOn platform p && lib.all (m: buildable.${m}) depsByName.${n}
      ) packages;
      # Upstream-cached and never-substituted packages leave the plan after the closure walk, so their dependents keep a chain
      isCached = p: (p.meta.hydraPlatforms or null) != [ ] && p.allowSubstitutes or true;
      available = lib.filterAttrs (n: p: buildable.${n} && isCached p) packages;
      retainedDeps = lib.mapAttrs (
        _: deps:
        lib.concatMap (m: if available ? ${m} then [ m ] else retainedDeps.${m}) deps |> lib.uniqueStrings
      ) depsByName;
      depsOf = n: retainedDeps.${n};
      weightOf = n: available.${n}.passthru.ciWeight or 2;
      names = lib.attrNames available;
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
    bins
    |> lib.filter (bin: bin.packages != [ ])
    |> map (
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
          outputs = map (o: available.${p}.${o}.outPath) (available.${p}.meta.outputsToInstall or [ "out" ]);
        }) bin.packages;
      }
    );

  # --- [HOSTS] --------------------------------------------------------------------------

  # Each VPS deploy profile and install test builds after the chains upload the local packages they substitute
  hostRows = lib.mapAttrsToList (
    name: host:
    let
      check = "install-${name}";
      test = self.checks.${host.system}.${check} or null;
    in
    {
      inherit name;
      inherit (host) system;
      inherit (ciRunners.${host.system}) runner;
      timeout = 60;
      installables = [
        ".#deploy.nodes.${name}.profiles.system.path"
      ]
      ++ lib.optional (test != null) ".#checks.${host.system}.${check}";
      outputs = [
        self.deploy.nodes.${name}.profiles.system.path.outPath
      ]
      ++ lib.optional (test != null) test.outPath;
    }
  ) (lib.filterAttrs (_: host: host.isVps) config.local.hosts);
in
{

  # --- [OUTPUTS] ------------------------------------------------------------------------

  flake.lib.ciPlan = {
    chains = lib.concatMap (system: mkCiChains system self.packages.${system}) config.systems;
    hosts = hostRows;
  };
}
