{
  config,
  lib,
  nixFor,
  pythonFor,
  self,
  ...
}:
let
  inherit (config.local.network.caches) private;
  inherit (config.local.nix) transfer;
  publicCaches = lib.attrValues config.local.network.caches |> lib.filter (cache: !cache.authRead);

  # --- [HOSTS] --------------------------------------------------------------------------

  managedHosts = lib.filterAttrs (_: h: h.class == "darwin" || h.class == "nixos") config.local.hosts;
  hostAttr =
    host:
    if host.class == "darwin" then
      "darwinConfigurations.${host.name}.system"
    else
      "nixosConfigurations.${host.name}.config.system.build.toplevel";
in
{

  # --- [OUTPUTS] ------------------------------------------------------------------------

  perSystem =
    { pkgs, system, ... }:
    let

      # --- [BENCH_HOST]

      benchHost =
        managedHosts |> lib.attrValues |> lib.findFirst (h: h.system == system && h.homeManager) null;
      benchCfg = lib.mapNullable (h: self."${h.class}Configurations".${h.name}) benchHost;
      hm = lib.mapNullable (cfg: cfg.config.home-manager.users.${benchHost.user}) benchCfg;
      starshipPkg = if hm != null then hm.programs.starship.package else pkgs.starship;

      # --- [SHELL_BUNDLE]

      benchShellBundle = lib.mapNullable (
        userCfg:
        let
          inherit (userCfg.lib.zsh) dotDirRel;
        in
        (
          lib.attrValues userCfg.home.file
          |> lib.filter (f: f.enable && lib.hasPrefix "${dotDirRel}/" f.target)
          |> map (f: {
            name = "zsh/${lib.removePrefix "${dotDirRel}/" f.target}";
            path = f.source;
          })
        )
        ++ [
          {
            name = "starship.toml";
            path = userCfg.home.file.${userCfg.programs.starship.configPath}.source;
          }
        ]
        |> pkgs.linkFarm "bench-shell-${benchHost.name}"
      ) hm;

      # --- [TARGETS]

      hostTargets = lib.mapAttrs' (
        name: host: lib.nameValuePair "${host.class}.${name}" (hostAttr host)
      ) managedHosts;
      evalTargets = hostTargets // {
        "devShell.default" = "devShells.${system}.default";
      };
      closureTargets =
        hostTargets
        // lib.mapAttrs' (name: _: lib.nameValuePair "devShell.${name}" "devShells.${system}.${name}") (
          self.devShells.${system} or { }
        );

      # --- [CONFIG_FILES]

      benchConfig = pkgs.writeText "bench-config.json" (
        builtins.toJSON {
          inherit evalTargets closureTargets;
          inherit (config.local.ci) maxWorkers;
          inherit (transfer) httpConnections connectTimeout;
          redeployHosts = lib.mapAttrs (_: hostAttr) managedHosts;
          workerMemoryMib = config.local.ci.workerMemoryMiB;
          privateStore = private.store;
          extraSubstituters = map (cache: cache.readUrl) publicCaches;
          extraPublicKeys = map (cache: cache.publicKey) publicCaches;
          substitutionAttr = "packages.${system}.flakenv";
          shellBundle = benchShellBundle;
          shellStripEnv = if hm != null then hm.local.shell.nonInteractiveEnvVars else [ ];
        }
      );

      # --- [BENCH_APP]

      # Upstream check suites for these Python 3.15 packages fail on 3.15 or pull pandas
      python =
        ((pythonFor pkgs).override {
          packageOverrides =
            _: prev:
            lib.genAttrs [ "anyio" "cyclopts" "httpcore" "markdown-it-py" "rich" ] (
              name: prev.${name}.overridePythonAttrs { doCheck = false; }
            );
        }).withPackages
          (p: [
            p.anyio
            p.cyclopts
            p.expression
            p.h2
            p.httpx
            p.msgspec
            p.numpy
            p.scipy
          ]);
      benchApp =
        pkgs.runCommandLocal "bench"
          {
            nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
            meta = {
              description = "Statistically gated Nix eval, CI plan, binary cache, shell PTY, and redeploy benchmark harness";
              mainProgram = "bench";
              hydraPlatforms = [ ];
            };
          }
          ''
            makeBinaryWrapper ${lib.getExe python} "$out/bin/bench" \
              --add-flag ${./bench.py} --add-flag --config --add-flag ${benchConfig} \
              --prefix PATH : ${
                lib.makeBinPath [
                  (nixFor pkgs)
                  pkgs.coreutils
                  pkgs.curl
                  pkgs.git
                  pkgs.inferno
                  pkgs.local.flakenv
                  pkgs.nix-eval-jobs
                  starshipPkg
                  pkgs.zsh
                ]
              }
          '';
    in
    {
      local.apps.bench = benchApp;
    };
}
