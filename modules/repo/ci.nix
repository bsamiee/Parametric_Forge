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
  inherit (config.local.ci) extraPackages pinPrefix;

  # --- [PACKAGES] -----------------------------------------------------------------------

  mkCacheablePackages =
    names: system: packages:
    let
      platform = lib.systems.elaborate system;
      buildable = lib.mapAttrs (
        name: pkg:
        lib.meta.availableOn platform pkg
        && lib.all (dependency: buildable.${dependency}) (localPkgDeps packages name)
      ) packages;
      cacheable =
        name: pkg:
        buildable.${name} && (pkg.meta.hydraPlatforms or null) != [ ] && (pkg.allowSubstitutes or true);
      available = lib.filterAttrs cacheable packages;
      selected =
        if names == null then
          available
        else
          lib.filterAttrs cacheable (builtins.intersectAttrs names packages);
      dependencies = lib.genAttrs (lib.concatMap (localPkgDeps available) (lib.attrNames available)) (
        _: true
      );
    in
    lib.mapAttrsToList (
      name: pkg:
      let
        installable = ".#packages.\"${system}\".\"${name}\"";
        outputs = pkg.meta.outputsToInstall or [ pkg.outputName ];
        # Build inputs can require headers that the install profile excludes.
        headers = pkg ? dev && !(lib.elem pkg.dev.outputName outputs) && dependencies ? ${name};
      in
      {
        inherit name;
        inherit (pkg) drvPath;
        targets =
          map (output: outputTarget pkg.${output} installable) outputs
          ++ lib.optional headers (target pkg.dev installable "${pinPrefix}-${name}-dev-${system}");
      }
    ) selected;

  downstreamRepos =
    lib.attrValues users
    |> lib.concatMap (
      user: lib.attrNames (lib.filterAttrs (_: repo: repo.ciCache.enable) user.repositories)
    )
    |> lib.uniqueStrings
    |> lib.filter (name: name != pinPrefix)
    |> map (name: "${network.github.owner}/${name}");

  # --- [HOSTS] --------------------------------------------------------------------------

  isEfiGuest =
    host: host.class == "nixos" && host.launchHost != null && lib.elem "vm-efi" host.modalities;
  outputTarget = drv: installable: {
    installable = "${installable}^${drv.outputName}";
    path = drv.outPath;
  };
  target =
    drv: installable: pinName:
    outputTarget drv installable
    // {
      inherit (drv) drvPath;
      inherit pinName;
    };
  flakeRepositories =
    lib.attrValues hosts
    |> lib.filter (host: host.class != "external")
    |> map (host: users.${host.user}.flakeRepository)
    |> lib.uniqueStrings;
  nixosRows =
    selected:
    lib.mapAttrsToList (
      name: os:
      let
        host = hosts.${name};
        systemTarget =
          attr: role:
          target os.config.system.build.${attr} ".#nixosConfigurations.${name}.config.system.build.${attr}"
            "host-${name}-${role}";
        iso = "${name}-iso";
      in
      {
        inherit name;
        inherit (host) system;
        targets = [
          (systemTarget "toplevel" "nixos")
        ]
        ++ lib.optionals host.deploy [
          (
            (target self.deploy.nodes.${name}.profiles.system.path ".#deploy.nodes.${name}.profiles.system.path"
              "host-${name}"
            )
            // {
              closureDiff = true;
            }
          )
          (systemTarget "diskoScript" "disko")
        ]
        ++ lib.optional (isEfiGuest host) (
          target self.packages.${host.system}.${iso} ".#packages.${host.system}.${iso}" "host-${name}-iso"
        );
      }
    ) (lib.filterAttrs (name: _: selected name) self.nixosConfigurations);

  darwinRows =
    selected:
    lib.mapAttrsToList
      (
        name: host:
        let
          builder = host.config.nix.linux-builder;
          guest = builder.package.nixosConfig;
          prerequisite = "${name}-linux-builder";
        in
        lib.optional (selected name || builder.enable) {
          inherit name;
          inherit (hosts.${name}) system;
          targets = lib.optional (selected name) (
            target host.system ".#darwinConfigurations.${name}.system" "host-${name}-darwin"
          );
        }
        ++ lib.optional builder.enable {
          name = prerequisite;
          inherit (guest.nixpkgs.hostPlatform) system;
          prerequisiteFor = name;
          targets = [
            (target guest.system.build.toplevel
              ".#darwinConfigurations.${name}.config.nix.linux-builder.package.nixosConfig.system.build.toplevel"
              "${pinPrefix}-linux-builder-${name}"
            )
          ];
        }
      )
      (
        lib.filterAttrs (
          name: _: selected name || selected "${name}-linux-builder"
        ) self.darwinConfigurations
      )
    |> lib.concatLists;

  # --- [PLAN] ---------------------------------------------------------------------------

  devShellRows = map (
    system:
    let
      name = "${pinPrefix}-env-${system}";
    in
    {
      inherit name system;
      targets = [ (target self.lib.ciEnvRoots.${system} ".#lib.ciEnvRoots.${system}" name) ];
    }
  ) config.systems;

  ciPlanFor =
    { name, seeds }:
    let
      full = name == "";
      selected = candidate: full || candidate == name;
      names =
        system: if full then null else lib.genAttrs ([ name ] ++ (seeds.${system} or [ ])) (_: true);
      hosts = nixosRows selected ++ darwinRows selected;
      devShellRoots = lib.filter (row: selected row.name) devShellRows;
    in
    {
      cacheUrl = network.caches.private.url;
      cachePublicKey = network.caches.private.publicKey;
      serverUrl = network.services.nix-cache.url;
      authRead = network.caches.private.authRead;
      inherit downstreamRepos hosts devShellRoots;
      owner = network.github.owner;
      reachabilityRoots =
        hosts ++ devShellRoots |> lib.concatMap (row: map (root: root.drvPath) row.targets) |> lib.unique;
      packages = lib.mapAttrs (system: mkCacheablePackages (names system) system) (
        lib.getAttrs config.systems self.packages
      );
    };
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.ci = {
    pinPrefix = mkOption {
      type = types.str;
      default =
        if lib.length flakeRepositories == 1 then
          lib.head flakeRepositories
        else
          throw "Set local.ci.pinPrefix when the configured hosts do not share one flake repository";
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
        "pnpm_12"
        "ruff"
        "ryl"
        "svg_to_ico"
        "tombi"
        "ty"
        "uv"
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
          availableExtra = lib.concatMap (
            name:
            let
              pkg = resolvePkg name;
            in
            lib.optional (pkg != null && lib.meta.availableOn pkgs.stdenv.hostPlatform pkg) {
              name = "pkg-${name}";
              path = pkg;
            }
          ) extraPackages;
          shellEntries = lib.mapAttrsToList (name: env: {
            name = "shell-${name}";
            path = env.passthru.tools or env;
          }) self'.devShells;
        in
        pkgs.linkFarm "${pinPrefix}-env-${system}" (shellEntries ++ availableExtra)
      )
    );
    inherit ciPlanFor;
    ciPlan = ciPlanFor {
      name = "";
      seeds = { };
    };
  };
}
