{
  config,
  lib,
  mkHost,
  self,
  ...
}:
let
  inherit (config.local) hosts network users;

  # --- [RUNNERS] ------------------------------------------------------------------------

  # Hosted runner label and job timeout in minutes by Nix system
  runners = {
    aarch64-linux = {
      runner = "ubuntu-26.04-arm";
      timeout = 60;
    };
    x86_64-linux = {
      runner = "ubuntu-26.04";
      timeout = 60;
    };
    # A cold Darwin build ran 127 minutes, and each finished path uploads, so a rerun resumes
    aarch64-darwin = {
      runner = "xcode-27";
      timeout = 120;
    };
  };

  # --- [CACHED_TOOLS] -------------------------------------------------------------------

  # Tools project shells fetch from the private cache beyond this flake's shells and exported packages, as a missing one builds in every consumer lane
  extraPackages = [
    "app-store-connect"
    "blender-daily-linux"
    "blender-ext"
    "cargo-dylint"
    "cargo-nextest"
    "cargo-zigbuild"
    "codelldb"
    "dncdbg"
    "docker-client"
    "dotnet-sdk"
    "extendscript-debug"
    "fontspector"
    "jscpd"
    "mq"
    "oxfmt"
    "pkl"
    "pnpm"
    "pulumi"
    "rclone"
    "rhino-sdk-cpp"
    "ruff"
    "ryl"
    "sparkle-tools"
    "ty"
    "uv"
    "yak"
  ];

  # --- [JOBS] ---------------------------------------------------------------------------

  onSystem = system: lib.filterAttrs (name: _: hosts.${name}.system == system);
  nixosOn = system: onSystem system self.nixosConfigurations;
in
{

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
    # Job phases the plan schedules, as probe hosts only evaluate
    phases = lib.attrNames (removeAttrs config.flake.hydraJobs [ "probes" ]);
    # Repositories whose pinned platform revision follows each release
    downstream =
      lib.attrValues users
      |> lib.concatMap (user: lib.attrNames (removeAttrs user.repositories [ user.flakeRepository ]))
      |> lib.uniqueStrings;
  };

  config.perSystem =
    { pkgs, self', ... }:
    {
      # Evaluates every job and prints the workflow outputs: phase matrices of the rows missing from the caches
      legacyPackages.ci-plan = pkgs.writeShellApplication {
        name = "ci-plan";
        runtimeInputs = [
          pkgs.jq
          pkgs.nix-eval-jobs
        ];
        # Probe hosts never build, so they evaluate apart from the cache queries of the other jobs
        text = ''
          {
            nix-eval-jobs --flake .#hydraJobs --select 'jobs: removeAttrs jobs [ "probes" ]' --force-recurse --check-cache-status --workers 4 --max-memory-size 3072 &
            nix-eval-jobs --flake .#hydraJobs.probes --force-recurse --no-instantiate --workers 2 --max-memory-size 3072
            wait $!
          } | jq -nr --argjson plan ${lib.escapeShellArg (builtins.toJSON config.flake.lib.ciPlan)} '
                [inputs] as $jobs
                | ($jobs | map(select(has("error")) | "\(.attr): \(.error)\n") | add | values | halt_error(1)),
                  ($jobs | map(select(.cacheStatus != "cached") | .attrPath[0:2] | select(.[0] | IN($plan.phases[]))) | unique
                    | map({phase: .[0], system: .[1], attr: "hydraJobs.\(join("."))"} + $plan.runners[.[1]])
                    | $plan.phases[] as $phase | "\($phase)=\(map(select(.phase == $phase)) | tojson)"),
                  "owner=\($plan.owner)", "downstream=\($plan.downstream | tojson)"
              '
        '';
      };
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
