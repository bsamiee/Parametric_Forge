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
    lib.mapAttrsToList (name: pkg: {
      inherit name;
      inherit (pkg) drvPath;
      outputs = map (o: pkg.${o}.outPath) (pkg.meta.outputsToInstall or [ "out" ]);
      deps = retainedDeps.${name};
      weight = pkg.passthru.ciWeight or 2;
    }) available;

  downstreamRepos =
    (lib.head (lib.attrValues users)).repositories
    |> lib.filterAttrs (name: repo: (repo.ciCache.enable or false) && name != pinPrefix)
    |> lib.mapAttrsToList (name: _: "${network.github.owner}/${name}");

  # --- [HOSTS] --------------------------------------------------------------------------

  # Scope jobs.hosts to deployable hosts so CI skips building workstation llm-agents; all 4 hosts stay in reachabilityRoots
  deployHosts = lib.filterAttrs (_: h: h.deploy) hosts;
  hostRows = lib.mapAttrsToList (
    name: host:
    let
      nixosBuild = self.nixosConfigurations.${name}.config.system.build;
      deployPath = self.deploy.nodes.${name}.profiles.system.path;
      entries = [
        {
          installable = ".#deploy.nodes.${name}.profiles.system.path";
          output = deployPath.outPath;
        }
      ]
      ++
        lib.concatMap
          (
            attr:
            let
              drv = nixosBuild.${attr} or null;
            in
            lib.optional (drv != null) {
              installable = ".#nixosConfigurations.${name}.config.system.build.${attr}";
              output = drv.outPath;
            }
          )
          [
            "diskoScript"
            "installTest"
          ];
    in
    {
      inherit name;
      inherit (host) system;
      inherit (runners.${host.system}) runner;
      pinName = "host-${name}";
      pinOutput = deployPath.outPath;
      timeout = 60;
      installables = map (e: e.installable) entries;
      outputs = map (e: e.output) entries;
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
        aarch64-darwin = {
          runner = "xcode-27";
          maxBins = 5;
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
      default = [
        "blender-daily-linux"
        "blender-ext"
        "cargo-dylint"
        "cargo-nextest"
        "cargo-zigbuild"
        "clangsharp"
        "codelldb"
        "deploy-rs"
        "dncdbg"
        "dotnet-counters"
        "dotnet-dump"
        "dotnet-stack"
        "dotnet-trace"
        "extendscript-debug"
        "fontspector"
        "ghidra"
        "icu4x-datagen"
        "ilspycmd"
        "javac-plugins"
        "jscpd"
        "llvm23-sysroot"
        "mq"
        "oxfmt"
        "pnpm"
        "ryl"
        "svg_to_ico"
        "vcpkg"
        "yak"
      ];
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
      inherit downstreamRepos runners;
      reachabilityRoots =
        lib.mapAttrsToList (n: _: ".#darwinConfigurations.${n}.system") self.darwinConfigurations
        ++ lib.mapAttrsToList (
          n: _: ".#nixosConfigurations.${n}.config.system.build.toplevel"
        ) self.nixosConfigurations
        ++ map (s: ".#lib.ciEnvRoots.${s}") config.systems;
      packages = lib.genAttrs config.systems (system: mkCacheablePackages system self.packages.${system});
      hosts = hostRows;
      devShellRoots = map (system: {
        name = "${pinPrefix}-env-${system}";
        inherit system;
        inherit (runners.${system}) runner;
        pinName = "${pinPrefix}-env-${system}";
        pinOutput = self.lib.ciEnvRoots.${system}.outPath;
        installables = [ ".#lib.ciEnvRoots.${system}" ];
        outputs = [ self.lib.ciEnvRoots.${system}.outPath ];
        timeout = 45;
      }) config.systems;
    };
  };
}
