{
  aspects,
  config,
  inputs,
  lib,
  self,
  ...
}:
let
  inherit (config.local) theme;
  inherit (theme) roles;
  bare = map (color: color.bare);
in
{

  # --- [NIXOS] --------------------------------------------------------------------------

  flake.modules.nixos = {

    # --- [LIMINE]

    limine.boot.loader = {
      timeout = 1;
      limine = {
        enable = true;
        enableNg = true;
        enableEditor = true;
        validateChecksums = false;
        style = {
          wallpapers = [ ];
          interface = {
            brandingColor = roles.accent.primary.bare;
            helpColor = roles.state.success.bare;
          };
          graphicalTerminal = {
            palette = lib.concatStringsSep ";" (bare theme.ansi.normal);
            brightPalette = lib.concatStringsSep ";" (bare theme.ansi.bright);
            foreground = roles.text.primary.bare;
            background = "00${roles.surface.base.bare}";
          };
        };
      };
    };

    # --- [BARE_METAL]

    modality-bare-metal =
      { config, lib, ... }:
      let
        inherit (config.hardware.facter) report;
        uefi = config.hardware.facter.detected.uefi.supported;
        nvidia = lib.any (card: card.vendor.value or null == 4318) (report.hardware.graphics_card or [ ]);
      in
      {
        imports = [
          aspects.nixos.disko
          aspects.nixos.limine
          aspects.nixos.tailscale
        ];
        assertions = [
          {
            assertion = config.hardware.facter.enable;
            message = "bare-metal host ${config.networking.hostName} needs hardware.facter.reportPath from nixos-anywhere --generate-hardware-config nixos-facter";
          }
        ];
        boot.loader = {
          efi.canTouchEfiVariables = uefi;
          limine = {
            efiSupport = uefi;
            biosSupport = !uefi;
            biosDevice = config.disko.devices.disk.main.device;
          };
        };
        networking.wireless.iwd.enable = lib.any (iface: iface.sub_class.name or null == "WLAN") (
          report.hardware.network_interface or [ ]
        );
        services.fwupd.enable = true;
        services.power-profiles-daemon.enable = lib.elem "workstation" config.local.host.roles;
        hardware.nvidia.open = lib.mkIf nvidia true;
        services.xserver.videoDrivers = lib.mkIf nvidia [ "nvidia" ];
      };

    # --- [APPLE_SILICON]

    modality-apple-silicon =
      { lib, pkgs, ... }:
      {
        imports = [
          inputs.nixos-apple-silicon.nixosModules.apple-silicon-support
          aspects.nixos.limine
          aspects.nixos.tailscale
        ];
        hardware.asahi = {
          enable = true;
          overlay = null;
          pkgs = lib.mkForce (pkgs.extend inputs.nixos-apple-silicon.overlays.default);
          avd = {
            vaapi-support = true;
            codecs = [ "all" ];
          };
        };
        networking.wireless.iwd.enable = true;
        hardware.bluetooth.enable = true;
        services.udev.extraRules = ''
          ACTION=="add", SUBSYSTEM=="power_supply", KERNEL=="macsmc-battery", ATTR{charge_control_end_threshold}="80"
        '';
        environment.systemPackages = [ pkgs.asahi-bless ];
      };

    # --- [WSL]

    modality-wsl =
      { config, ... }:
      {
        imports = [ inputs.nixos-wsl.nixosModules.default ];
        wsl = {
          enable = true;
          defaultUser = config.local.user.username;
          useWindowsDriver = true;
          startMenuLaunchers = true;
          ssh-agent.enable = true;
        };
        system.nixos-init.enable = false;
        system.etc.overlay.enable = false;
        services.userborn.enable = false;
        networking = {
          useNetworkd = false;
          nftables.enable = false;
          firewall.enable = false;
        };
        services.openssh.enable = false;
        services.pipewire.enable = false;
        zramSwap.enable = false;
      };
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  perSystem =
    { system, ... }:
    {
      local.apps =
        config.local.hosts
        |> lib.filterAttrs (_: host: host.modality == "wsl" && host.system == system)
        |> lib.mapAttrs' (
          name: _:
          lib.nameValuePair "wsl-${name}" self.nixosConfigurations.${name}.config.system.build.tarballBuilder
        );
    };
}
