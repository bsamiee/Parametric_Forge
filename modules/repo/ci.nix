{
  config,
  lib,
  mkHost,
  self,
  withSystem,
  ...
}:
let
  inherit (lib) mkOption types;
  inherit (config.local) hosts network users;
  inherit (config.local.ci) extraPackages runners;

  # --- [TARGETS] ------------------------------------------------------------------------

  target = installable: drv: {
    inherit installable;
    paths = map (output: drv.${output}.outPath) (drv.outputs or [ "out" ]);
  };
  packageTargets =
    system:
    self.packages.${system}
    |> lib.filterAttrs (
      _: pkg:
      (pkg.meta.available or true)
      && (pkg.meta.hydraPlatforms or null) != [ ]
      && (pkg.allowSubstitutes or true)
    )
    |> lib.mapAttrsToList (name: target ".#packages.${system}.\"${name}\"^*");
  nixosTargets =
    system:
    lib.filterAttrs (name: _: hosts.${name}.system == system) self.nixosConfigurations
    |> lib.mapAttrsToList (
      name: os:
      let
        build =
          attr:
          target ".#nixosConfigurations.${name}.config.system.build.${attr}" os.config.system.build.${attr};
      in
      [ (build "toplevel") ] ++ lib.optional os.config.local.host.deploy (build "diskoScript")
    )
    |> lib.concatLists;
  # Darwin hosts substitute their Linux builder guests, which a Linux runner of the guest's system builds first
  builderTargets =
    system:
    lib.filterAttrs (
      _: darwin:
      darwin.config.nix.linux-builder.enable
      && darwin.config.nix.linux-builder.package.nixosConfig.nixpkgs.hostPlatform.system == system
    ) self.darwinConfigurations
    |> lib.mapAttrsToList (
      name: darwin:
      target ".#darwinConfigurations.${name}.config.nix.linux-builder.package.nixosConfig.system.build.toplevel" darwin.config.nix.linux-builder.package.nixosConfig.system.build.toplevel
    );
  darwinTargets =
    system:
    lib.filterAttrs (name: _: hosts.${name}.system == system) self.darwinConfigurations
    |> lib.mapAttrsToList (name: darwin: target ".#darwinConfigurations.${name}.system" darwin.system);

  # --- [PLAN] ---------------------------------------------------------------------------

  # Phase 1 builds packages, tools, NixOS hosts and builder guests, phase 2 assembles Darwin hosts from them
  rows =
    lib.mapAttrsToList (
      system: runner:
      lib.filter (row: row.targets != [ ]) [
        {
          name = system;
          phase = 1;
          targets = [
            (target ".#lib.ciEnvRoots.${system}" self.lib.ciEnvRoots.${system})
          ]
          ++ packageTargets system
          ++ nixosTargets system
          ++ builderTargets system;
        }
        {
          name = "${system}-hosts";
          phase = 2;
          targets = darwinTargets system;
        }
      ]
      |> map (row: row // runner // { inherit system; })
    ) runners
    |> lib.concatLists;
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.ci = {
    runners = mkOption {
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
    # Tools project shells fetch from the private cache beyond Forge's own shells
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
    ciEnvRoots = lib.genAttrs (lib.attrNames runners) (
      system:
      withSystem system (
        { pkgs, self', ... }:
        lib.mapAttrsToList (name: env: {
          name = "shell-${name}";
          path = env.passthru.tools or env;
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
        |> pkgs.linkFarm "env-${system}"
      )
    );
    ciPlan = {
      inherit rows;
      # Repositories whose pinned platform revision follows each release
      downstream =
        lib.attrValues users
        |> lib.concatMap (
          user:
          lib.attrNames (
            lib.filterAttrs (name: repo: repo.ciCache && name != user.flakeRepository) user.repositories
          )
        )
        |> lib.uniqueStrings;
      inherit (network.github) owner;
      # Future-fleet probe hosts stay evaluated with every plan
      probes = lib.mapAttrs (
        _: host: builtins.unsafeDiscardStringContext (mkHost host).config.system.build.toplevel.drvPath
      ) config.local.probes;
    };
  };
}
