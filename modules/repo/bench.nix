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
      pkgs,
      system,
      ...
    }:
    let

      # --- [BENCH_HOST] -----------------------------------------------------------------

      benchHost =
        lib.findFirst
          (h: h.value.config.local.host.system == system && h.value.config.local.host.homeManager)
          null
          (
            lib.concatLists (
              lib.mapAttrsToList (
                kind: cfgs:
                lib.mapAttrsToList (name: value: {
                  inherit kind name value;
                }) cfgs
              ) configurations
            )
          );
      hm = benchHost.value.config.home-manager.users.${benchHost.value.config.local.host.user};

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
                "--host-target"
                ".#${benchHost.kind}Configurations.${benchHost.name}.config.system.build.toplevel"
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
