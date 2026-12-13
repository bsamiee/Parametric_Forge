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
  bare = map (color: color.bare);

in
{

  # --- [NIXOS] --------------------------------------------------------------------------

  flake.modules.nixos = {

    # --- [LIMINE]

    # Limine boots every fleet machine through its Rust installer, and the terminal takes the fleet palette
    limine.boot.loader.limine = {
      enable = true;
      enableNg = true;
      style = {
        wallpapers = [ ];
        graphicalTerminal = {
          palette = lib.concatStringsSep ";" (bare theme.ansi.normal);
          brightPalette = lib.concatStringsSep ";" (bare theme.ansi.bright);
          foreground = theme.palette.foreground.bare;
          # Leading 00 is opaque
          background = "00${theme.palette.background.bare}";
        };
      };
    };

    # --- [BARE_METAL]

    # nixos-anywhere installs the disko layout and writes the facter report that owns every hardware fact
    modality-bare-metal =
      { config, lib, ... }:
      let
        inherit (config.hardware.facter) report;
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
        boot.loader.efi.canTouchEfiVariables = true;
        services.fwupd.enable = true;
        services.power-profiles-daemon.enable = true;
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
        # SMC holds the charge at 80 percent, as macOS optimized charging does
        services.udev.extraRules = ''
          ACTION=="add", SUBSYSTEM=="power_supply", KERNEL=="macsmc-battery", ATTR{charge_control_end_threshold}="80"
        '';
        environment.systemPackages = [ pkgs.asahi-bless ];
      };

    # --- [WSL]

    # Tarball builder output installs through wsl --install --from-file, and Windows owns network, DNS, and firewall
    modality-wsl =
      { config, ... }:
      let
        inherit (config.local) user;
      in
      {
        imports = [ inputs.nixos-wsl.nixosModules.default ];
        wsl = {
          enable = true;
          defaultUser = user.username;
          useWindowsDriver = true;
          startMenuLaunchers = true;
          ssh-agent.enable = true;
          wslConf.automount.options = "metadata,uid=${toString user.uid},gid=${toString config.users.groups.users.gid}";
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
        services.resolved.enable = false;
        services.openssh.enable = false;
        zramSwap.enable = false;
      };
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  flake.packages =
    lib.attrValues config.local.hosts
    |> lib.filter (host: host.modality == "wsl")
    |> lib.groupBy (host: host.system)
    |> lib.mapAttrs (
      _: hosts:
      lib.listToAttrs (
        map (
          host:
          lib.nameValuePair "wsl-${host.name}"
            self.nixosConfigurations.${host.name}.config.system.build.tarballBuilder
        ) hosts
      )
    );
}
