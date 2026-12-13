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
    system: packages:
    let
      platform = lib.systems.elaborate system;
      buildable = lib.mapAttrs (
        name: pkg:
        lib.meta.availableOn platform pkg
        && lib.all (dependency: buildable.${dependency}) (localPkgDeps packages name)
      ) packages;
      available = lib.filterAttrs (
        name: pkg:
        buildable.${name} && (pkg.meta.hydraPlatforms or null) != [ ] && (pkg.allowSubstitutes or true)
      ) packages;
      dependencies = lib.concatMap (localPkgDeps available) (lib.attrNames available);
    in
    lib.mapAttrsToList (
      name: pkg:
      let
        installable = ".#packages.\"${system}\".\"${name}\"";
        outputs = pkg.meta.outputsToInstall or [ pkg.outputName ];
        # Build inputs can require headers that the install profile excludes.
        headers = pkg ? dev && lib.elem name dependencies && !(lib.elem pkg.dev.outputName outputs);
      in
      {
        inherit name;
        inherit (pkg) drvPath;
        targets =
          map (output: {
            installable = "${installable}^${output}";
            path = pkg.${output}.outPath;
          }) outputs
          ++ lib.optional headers (
            target pkg.dev "${installable}^${pkg.dev.outputName}" "${pinPrefix}-${name}-dev-${system}"
          );
      }
    ) available;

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
  target = drv: installable: pinName: {
    inherit (drv) drvPath;
    inherit installable pinName;
    path = drv.outPath;
  };
  flakeRepositories =
    lib.attrValues hosts
    |> lib.filter (host: host.class != "external")
    |> map (host: users.${host.user}.flakeRepository)
    |> lib.uniqueStrings;
  nixosRows = lib.mapAttrsToList (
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
  ) self.nixosConfigurations;

  darwinRows =
    lib.mapAttrsToList (
      name: host:
      let
        builder = host.config.nix.linux-builder;
        guest = builder.package.nixosConfig;
      in
      [
        {
          inherit name;
          inherit (hosts.${name}) system;
          targets = [ (target host.system ".#darwinConfigurations.${name}.system" "host-${name}-darwin") ];
        }
      ]
      ++ lib.optional builder.enable {
        name = "${name}-linux-builder";
        inherit (guest.nixpkgs.hostPlatform) system;
        prerequisiteFor = name;
        targets = [
          (target guest.system.build.toplevel
            ".#darwinConfigurations.${name}.config.nix.linux-builder.package.nixosConfig.system.build.toplevel"
            "${pinPrefix}-linux-builder-${name}"
          )
        ];
      }
    ) self.darwinConfigurations
    |> lib.concatLists;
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
    ciPlan = {
      cacheUrl = network.caches.private.url;
      cachePublicKey = network.caches.private.publicKey;
      serverUrl = network.services.nix-cache.url;
      authRead = network.caches.private.authRead;
      inherit downstreamRepos;
      owner = network.github.owner;
      reachabilityRoots =
        self.lib.ciPlan.hosts ++ self.lib.ciPlan.devShellRoots
        |> lib.concatMap (row: map (root: root.drvPath) row.targets)
        |> lib.unique;
      packages = lib.mapAttrs mkCacheablePackages (lib.getAttrs config.systems self.packages);
      hosts = nixosRows ++ darwinRows;
      devShellRoots = map (
        system:
        let
          name = "${pinPrefix}-env-${system}";
        in
        {
          inherit name system;
          targets = [
            (target self.lib.ciEnvRoots.${system} ".#lib.ciEnvRoots.${system}" name)
          ];
        }
      ) config.systems;
    };
  };
}
