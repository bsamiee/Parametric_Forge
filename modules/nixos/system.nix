{ config, ... }:
let
  inherit (config.local.lib) angrrPolicy;
in
{
  flake.modules = {
    nixos.base =
      { config, lib, ... }:
      let
        inherit (config.local) host;
      in
      {
        # --- [NIX_LINUX]
        nix.settings = {
          experimental-features = [
            "auto-allocate-uids"
            "cgroups"
          ];
          trusted-users = [ "@wheel" ];
          auto-allocate-uids = true;
          use-cgroups = true;
          auto-optimise-store = true;
        };

        # Upstream NixOS/nix nix-daemon.service ships Delegate= empty; required for use-cgroups.
        systemd.services = {
          nix-daemon.serviceConfig.Delegate = true;
          nh-clean.after = [ "angrr.service" ];
        };

        # --- [GC_AND_MEMORY]
        services = {
          angrr = {
            enable = true;
            timer.enable = true;
            settings = angrrPolicy;
          };
          earlyoom.enable = true;
          envfs.enable = true;
          journald.settings.Journal = {
            SystemMaxUse = "500M";
            RuntimeMaxUse = "100M";
            MaxRetentionSec = "1month";
          };
          openssh.settings = {
            PasswordAuthentication = lib.mkDefault false;
            KbdInteractiveAuthentication = lib.mkDefault false;
          };
        };

        zramSwap.enable = true;
        documentation.nixos.enable = lib.mkDefault false;

        # --- [COMPAT_AND_SHELL]
        programs = {
          nh.clean = {
            enable = true;
            dates = "03:15";
            extraArgs = "--keep 3 --keep-since 3d --no-gcroots";
          };
          nix-ld.enable = true;
          zsh = {
            enable = true;
            enableLsColors = false;
          };
        };

        environment = {
          localBinInPath = true;
          etc."dotnet/install_location" = lib.mkIf (host.kind != "nixos-vps") {
            text = "${config.local.env.dotnetRoot}\n";
          };
        };
      };

    homeManager.base =
      {
        config,
        lib,
        osConfig,
        pkgs,
        ...
      }:
      lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
        systemd.user.sessionVariables =
          osConfig.local.env.sharedEnv
          // lib.optionalAttrs (osConfig.local.host.sshAgentSocketRel != null) {
            SSH_AUTH_SOCK = "${config.home.homeDirectory}/${osConfig.local.host.sshAgentSocketRel}";
          };
      };
  };
}
