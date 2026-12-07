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
        nixStoreUuid = "DF3F5213-C3A9-46FB-8795-8F6AD98351A3";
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
  imports = [ inputs.nix-darwin.flakeModules.default ];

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
            { config, ... }:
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
                tools = {
                  darwin-uninstaller.enable = false;
                  darwin-option.enable = false;
                };
              };

              programs = {
                info.enable = false;
                zsh = {
                  enableCompletion = false;
                  enableBashCompletion = false;
                  promptInit = "";
                  histSize = 50000;
                  histFile = "${config.local.env.sharedEnv.XDG_STATE_HOME}/zsh/history";
                };
                bash.interactiveShellInit = "HISTFILE=${config.local.env.sharedEnv.XDG_STATE_HOME}/bash/history";
              };

              users.users.${host.user.name}.home = host.user.home;

              home-manager = {
                useGlobalPkgs = true;
                useUserPackages = true;
                sharedModules = [ inputs.nix-index-database.homeModules.nix-index ];
                extraSpecialArgs = {
                  inherit host;
                  manifest = import ../overlays/manifest.nix;
                };
                users.${host.user.name} = {
                  imports = [ (inputs.import-tree ../home) ];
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
