{
  lib,
  pythonFor,
  self,
  ...
}:
let

  # --- [CONFIGURATIONS] -----------------------------------------------------------------

  configurations = {
    darwin = self.darwinConfigurations;
    nixos = self.nixosConfigurations;
  };
in
{
  perSystem =
    {
      mkApp,
      pkgs,
      system,
      ...
    }:
    let

      # --- [BENCH_HOST] -----------------------------------------------------------------

      benchHost = lib.findFirst (h: h.value.config.local.host.system == system) null (
        lib.concatMap lib.attrsToList (lib.attrValues configurations)
      );
      hm = benchHost.value.config.home-manager.users.${benchHost.value.config.local.host.user};

      # --- [BENCH_SHELL_BUNDLE] ---------------------------------------------------------

      benchShellBundle =
        let
          relative = lib.removePrefix "${hm.home.homeDirectory}/";
          zdotdir = relative hm.programs.zsh.dotDir;
          starship = relative hm.programs.starship.configPath;
        in
        lib.attrValues hm.home.file
        |> lib.filter (f: f.enable && (lib.hasPrefix "${zdotdir}/" f.target || f.target == starship))
        |> map (f: {
          name =
            if f.target == starship then "starship.toml" else "zsh/${lib.removePrefix "${zdotdir}/" f.target}";
          path = f.source;
        })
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
        ]
        # bench.py runs zsh under script for a PTY, which Linux takes from util-linux and macOS ships in /usr/bin
        ++ lib.optional pkgs.stdenv.hostPlatform.isLinux pkgs.util-linux
        ++ (
          if benchHost == null then
            [
              pkgs.starship
              pkgs.zsh
            ]
          else
            [
              hm.programs.starship.package
              hm.programs.zsh.package
            ]
        );
        text = ''
          exec python3 ${./bench.py} --targets ${
            builtins.toFile "bench-eval-targets.json" (
              builtins.toJSON (
                lib.concatMapAttrs (
                  kind:
                  lib.mapAttrs' (
                    name: _:
                    lib.nameValuePair "${kind}.${name}" ".#${kind}Configurations.${name}.config.system.build.toplevel.drvPath"
                  )
                ) configurations
              )
            )
          } ${
            lib.escapeShellArgs (
              lib.optionals (benchHost != null) [
                "--shell-bundle"
                "${benchShellBundle}"
              ]
            )
          } "$@"
        '';
      };
    in
    {

      # --- [OUTPUTS] --------------------------------------------------------------------

      apps.bench = mkApp benchApp;
    };
}
