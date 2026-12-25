{ config, lib, ... }:
let
  inherit (config.local) theme;
  inherit (theme) roles;
  palette = colors: lib.concatMapStringsSep ";" (color: color.bare) colors;
in
{
  flake.modules.nixos = {

    # --- [BOOT_LOADER] ------------------------------------------------------------------

    base =
      { config, ... }:
      let
        inherit (config.boot.loader.limine) efiSupport;
      in
      {
        boot.loader = {
          timeout = 1;
          efi.canTouchEfiVariables = efiSupport;
          limine = {
            enable = true;
            enableNg = true;
            enableEditor = true;
            maxGenerations = 1;
            validateChecksums = false;
            biosDevice = config.disko.devices.disk.main.device;
            style = {
              wallpapers = [ ];
              interface = {
                brandingColor = roles.accent.primary.bare;
                helpColor = roles.state.success.bare;
              };
              graphicalTerminal = {
                palette = palette theme.ansi.normal;
                brightPalette = palette theme.ansi.bright;
                foreground = roles.text.primary.bare;
                background = "00${roles.surface.base.bare}";
              };
            };
          };
        };
      };

    # --- [BARE_METAL] -------------------------------------------------------------------

    modality-bare-metal =
      { modulesPath, ... }:
      {
        imports = [ (modulesPath + "/installer/scan/not-detected.nix") ];
        services.fwupd.enable = true;
        systemd.timers.fwupd-refresh.timerConfig.OnCalendar = [
          ""
          "weekly"
        ];
      };

    # --- [HOSTINGER] --------------------------------------------------------------------

    modality-vps-hostinger =
      { modulesPath, pkgs, ... }:
      {
        imports = [ (modulesPath + "/profiles/qemu-guest.nix") ];
        powerManagement.enable = false;
        services = {
          qemuGuest.enable = true;
          udev.extraRules = ''
            ACTION=="add|change", SUBSYSTEM=="block", KERNEL!="zram*", ENV{DEVTYPE}=="disk", ATTR{queue/rotational}=="0", ATTR{queue/scheduler}="none"
          '';
        };
        systemd.services.qemu-guest-agent.path = [
          pkgs.shadow
          pkgs.util-linux
          pkgs.procps
        ];
        boot.loader.limine = {
          efiSupport = false;
          extraConfig = "serial: yes";
        };
        boot.kernelParams = [
          "console=tty0"
          "console=ttyS0,115200n8"
        ];
      };
  };
}
