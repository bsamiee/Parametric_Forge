{
  config,
  lib,
  mkHost,
  self,
  ...
}:
let
  inherit (lib) mkOption types;
  inherit (config.local) hosts network users;
  inherit (config.local.ci) runners;

  # --- [CACHED_TOOLS] -------------------------------------------------------------------

  # Tools project shells fetch from the private cache beyond this flake's own shells
  extraPackages = [
    "blender-daily-linux"
    "blender-ext"
    "cargo-dylint"
    "cargo-nextest"
    "cargo-zigbuild"
    "clangsharp"
    "codelldb"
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

  # --- [JOBS] ---------------------------------------------------------------------------

  onSystem = system: lib.filterAttrs (name: _: hosts.${name}.system == system);
  nixosOn = system: onSystem system self.nixosConfigurations;
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.ci.runners = mkOption {
    type = types.attrsOf (
      types.submodule {
        options = {
          runner = mkOption { type = types.str; };
          timeout = mkOption { type = types.ints.positive; };
        };
      }
    );
    default = {
      aarch64-linux = {
        runner = "ubuntu-26.04-arm";
        timeout = 60;
      };
      x86_64-linux = {
        runner = "ubuntu-26.04";
        timeout = 60;
      };
      aarch64-darwin = {
        runner = "xcode-27";
        timeout = 90;
      };
    };
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  # Build jobs hold packages, tools, NixOS hosts and builder guests; assemble jobs hold the Darwin hosts made from them
  config.flake.hydraJobs = {
    build = lib.mapAttrs (system: _: {
      inherit (self.legacyPackages.${system}) ci-env;
      packages = lib.filterAttrs (
        _: pkg:
        (pkg.meta.available or true)
        && (pkg.meta.hydraPlatforms or null) != [ ]
        && (pkg.allowSubstitutes or true)
      ) self.packages.${system};
      hosts = lib.mapAttrs (_: os: os.config.system.build.toplevel) (nixosOn system);
      disks = lib.mapAttrs (_: os: os.config.system.build.diskoScript) (
        lib.filterAttrs (_: os: os.config.local.host.deploy) (nixosOn system)
      );
      # Darwin hosts substitute their Linux builder guests, which a Linux runner of the guest's system builds first
      builders =
        lib.mapAttrs (_: darwin: darwin.config.nix.linux-builder) self.darwinConfigurations
        |> lib.filterAttrs (
          _: guest: guest.enable && guest.package.nixosConfig.nixpkgs.hostPlatform.system == system
        )
        |> lib.mapAttrs (_: guest: guest.package.nixosConfig.system.build.toplevel);
    }) runners;
    assemble = lib.mapAttrs (
      system: _: lib.mapAttrs (_: darwin: darwin.system) (onSystem system self.darwinConfigurations)
    ) runners;
    # Future-fleet probe hosts evaluate with every plan and never build
    probes = lib.mapAttrs (_: host: (mkHost host).config.system.build.toplevel) config.local.probes;
  };

  config.flake.lib.ciPlan = {
    inherit runners;
    inherit (network.github) owner;
    # Repositories whose pinned platform revision follows each release
    downstream =
      lib.attrValues users
      |> lib.concatMap (user: lib.attrNames (removeAttrs user.repositories [ user.flakeRepository ]))
      |> lib.uniqueStrings;
  };

  config.perSystem =
    { pkgs, self', ... }:
    {
      # Plan and build jobs evaluate and publish through this shell
      devEnvs.slices.jobs.packages = [
        pkgs.nix-eval-jobs
        pkgs.nix-fast-build
      ];
      legacyPackages.ci-env =
        lib.mapAttrsToList (name: path: {
          name = "shell-${name}";
          inherit path;
        }) self'.devShells
        ++ lib.concatMap (
          name:
          let
            pkg = pkgs.local.${name} or pkgs.${name};
          in
          lib.optionals (lib.meta.availableOn pkgs.stdenv.hostPlatform pkg) (
            map (output: {
              name = "pkg-${name}-${output}";
              path = pkg.${output};
            }) (pkg.outputs or [ "out" ])
          )
        ) extraPackages
        |> pkgs.linkFarm "ci-env";
    };
}
