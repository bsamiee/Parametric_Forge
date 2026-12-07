{
  flake.modules.nixos.base =
    { config, lib, ... }:
    let
      inherit (config.local) host;
    in
    {
      # --- [MEMORY_AND_LOGS] ------------------------------------------------------------
      services = {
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

      # --- [COMPAT_AND_SHELL] -----------------------------------------------------------
      programs = {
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
}
