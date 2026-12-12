{
  config,
  lib,
  pythonFor,
  self,
  ...
}:
let
  flakeConfig = config;

  # --- [HOSTS] --------------------------------------------------------------------------

  managedHosts = lib.filterAttrs (
    _: h: h.class == "darwin" || h.class == "nixos"
  ) flakeConfig.local.hosts;
in
{
  perSystem =
    {
      pkgs,
      system,
      ...
    }:
    let

      # --- [BENCH_HOST] -----------------------------------------------------------------

      benchHost =
        managedHosts |> lib.attrValues |> lib.findFirst (h: h.system == system && h.homeManager) null;
      benchCfg =
        if benchHost.class == "darwin" then
          self.darwinConfigurations.${benchHost.name}
        else
          self.nixosConfigurations.${benchHost.name};
      hm = benchCfg.config.home-manager.users.${benchHost.user};

      # --- [BENCH_SHELL_BUNDLE] ---------------------------------------------------------

      benchShellBundle =
        let
          relative = lib.removePrefix "${hm.home.homeDirectory}/";
          zdotdir = relative hm.programs.zsh.dotDir;
        in
        (
          lib.attrValues hm.home.file
          |> lib.filter (f: f.enable && lib.hasPrefix "${zdotdir}/" f.target)
          |> map (f: {
            name = "zsh/${lib.removePrefix "${zdotdir}/" f.target}";
            path = f.source;
          })
        )
        ++ [
          {
            name = "starship.toml";
            path = pkgs.wrapped.starship.config;
          }
        ]
        |> pkgs.linkFarm "bench-shell-${benchHost.name}";

      # --- [BENCH] ----------------------------------------------------------------------

      benchApp = pkgs.writeShellApplication {
        name = "bench";
        meta.description = "Benchmark shell startup, cold Nix evaluation, and repository size, then save and compare reports";
        runtimeInputs = [
          pkgs.git
          pkgs.hyperfine
          pkgs.inferno
          (pythonFor pkgs)
          pkgs.tokei
          pkgs.wrapped.starship
        ]
        # bench.py runs zsh under script for a PTY, which Linux takes from util-linux and macOS ships in /usr/bin
        ++ lib.optional pkgs.stdenv.hostPlatform.isLinux pkgs.util-linux
        ++ [
          (if benchHost == null then pkgs.zsh else hm.programs.zsh.package)
        ];
        text = ''
          exec python3 ${./bench.py} --targets ${
            builtins.toFile "bench-eval-targets.json" (
              builtins.toJSON (
                lib.mapAttrs' (
                  name: host:
                  lib.nameValuePair "${host.class}.${name}" ".#${host.class}Configurations.${name}.config.system.build.toplevel.drvPath"
                ) managedHosts
              )
            )
          } ${
            lib.escapeShellArgs (
              lib.optionals (benchHost != null) [
                "--shell-bundle"
                "${benchShellBundle}"
                "--host-target"
                ".#${benchHost.class}Configurations.${benchHost.name}.config.system.build.toplevel"
              ]
            )
          } "$@"
        '';
      };
    in
    {

      # --- [OUTPUTS] --------------------------------------------------------------------

      local.apps.bench = benchApp;
    };
}
