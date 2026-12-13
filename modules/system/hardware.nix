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

    # Limine boots every installed fleet machine through its Rust installer, and its menu takes the fleet palette
    limine.boot.loader = {
      # One-second menu is the console's only recovery path when a single generation is kept
      timeout = 1;
      limine = {
        enable = true;
        enableNg = true;
        enableEditor = true;
        # Headless hosts never stall on the key press a checksum mismatch waits for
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
            # Leading 00 is opaque
            background = "00${roles.surface.base.bare}";
          };
        };
      };
    };

    # --- [BARE_METAL]

    # nixos-anywhere installs the disko layout and writes the facter report that owns every hardware fact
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
        # Firmware the report measured picks the Limine stage, and BIOS machines boot the layout's EF02 partition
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
        # Facter loads open GPU drivers and leaves NVIDIA to the open kernel module
        hardware.nvidia.open = lib.mkIf nvidia true;
        services.xserver.videoDrivers = lib.mkIf nvidia [ "nvidia" ];
      };

    # --- [APPLE_SILICON]

    # Asahi installer lays down m1n1 and U-Boot beside macOS, then the upstream installer ISO runs nixos-install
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
          # readOnlyPkgs refuses module overlays, so the Asahi kernel and U-Boot come from a local extension
          overlay = null;
          pkgs = lib.mkForce (pkgs.extend inputs.nixos-apple-silicon.overlays.default);
          avd = {
            vaapi-support = true;
            codecs = [ "all" ];
          };
        };
        # Broadcom Wi-Fi and Bluetooth take the vendor firmware the initrd extracts from the ESP
        networking.wireless.iwd.enable = true;
        hardware.bluetooth.enable = true;
        # SMC holds the charge at 80 percent, as macOS optimized charging does
        services.udev.extraRules = ''
          ACTION=="add", SUBSYSTEM=="power_supply", KERNEL=="macsmc-battery", ATTR{charge_control_end_threshold}="80"
        '';
        environment.systemPackages = [ pkgs.asahi-bless ];
      };

    # --- [WSL]

    # Tarball builder app installs through wsl --install --from-file, and Windows owns network, DNS, firewall, and audio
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
        # WSL init runs activation scripts without an initrd, which nixos-init, the etc overlay, and userborn need
        system.nixos-init.enable = false;
        system.etc.overlay.enable = false;
        services.userborn.enable = false;
        networking = {
          useNetworkd = false;
          nftables.enable = false;
          firewall.enable = false;
        };
        services.openssh.enable = false;
        # WSLg serves PulseAudio at PULSE_SERVER
        services.pipewire.enable = false;
        zramSwap.enable = false;
      };
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  # Builder runs as root on a Linux host and writes the nixos.wsl image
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
