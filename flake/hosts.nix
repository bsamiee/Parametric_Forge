{
  inputs,
  lib,
  self,
  withSystem,
  ...
}:
let
  hosts = {
    macbook =
      let
        home = "/Users/bardiasamiee";
        name = "macbook";
        domain = "tailec0014.ts.net";
      in
      {
        inherit name;
        label = "Bardia's MacBook Pro";
        system = "aarch64-darwin";
        stateVersion = {
          system = 7;
          home = "26.11";
        };
        user = {
          name = "bardiasamiee";
          inherit home;
          shell = "/run/current-system/sw/bin/zsh";
        };
        flakeRoot = "${home}/Developer/Parametric_Forge";
        ssh.publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJ13xqqm/BVTzJNN/V0Cukvk4xAentt3qqE525URRqwS Bardia SSH Key";
        tailnet = {
          node = "${name}.${domain}";
          range = [
            "100.64.0.0/10"
            "fd7a:115c:a1e0::/48"
          ];
          servers = [
            "derby"
            "lucky"
          ];
        };
      };
  };
in
{
  systems = lib.unique (lib.mapAttrsToList (_: host: host.system) hosts);

  flake.darwinConfigurations = lib.mapAttrs (
    _: host:
    withSystem host.system (
      { pkgs, ... }:
      inputs.nix-darwin.lib.darwinSystem {
        specialArgs = {
          inherit inputs host;
        };
        modules = [
          inputs.home-manager.darwinModules.home-manager
          (inputs.import-tree ../darwin)
          (
            { toolchainEnv, ... }:
            {
              nixpkgs.pkgs = pkgs;
              documentation.enable = false;

              networking = {
                hostName = host.name;
                computerName = host.label;
              };

              system = {
                configurationRevision = self.rev or self.dirtyRev or null;
                stateVersion = host.stateVersion.system;
                primaryUser = host.user.name;
                tools.darwin-uninstaller.enable = false;
              };

              programs.zsh = {
                enableCompletion = false;
                enableBashCompletion = false;
                promptInit = "";
                histFile = "${toolchainEnv.sharedEnv.XDG_STATE_HOME}/zsh/history";
              };

              programs.bash.interactiveShellInit = "HISTFILE=${toolchainEnv.sharedEnv.XDG_STATE_HOME}/bash/history";

              users.users.${host.user.name} = {
                home = host.user.home;
                shell = pkgs.zsh;
              };

              home-manager = {
                useGlobalPkgs = true;
                useUserPackages = true;
                extraSpecialArgs = {
                  inherit host toolchainEnv;
                };
                users.${host.user.name} = {
                  imports = [
                    inputs.nix-index-database.homeModules.nix-index
                    (inputs.import-tree ../home)
                  ];
                  home.stateVersion = host.stateVersion.home;
                  manual.manpages.enable = false;
                  news.display = "silent";
                };
              };
            }
          )
        ];
      }
    )
  ) hosts;
}
