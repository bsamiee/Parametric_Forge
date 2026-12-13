{
  config,
  inputs,
  lib,
  self,
  ...
}:
let
  wslHosts = lib.filterAttrs (_: h: lib.elem "wsl" h.modalities) config.local.hosts;
in
{

  # --- [NIXOS] --------------------------------------------------------------------------

  flake.modules.nixos = {

    # --- [BARE_METAL]

    modality-bare-metal =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        inherit (lib)
          mkDefault
          mkIf
          mkOption
          types
          ;
        cfg = config.local.hardware;
        gpuInitrdModules = {
          intel-xe = [ "xe" ];
          intel-i915 = [ "i915" ];
        };
      in
      {
        imports = lib.optional (inputs ? lanzaboote) inputs.lanzaboote.nixosModules.lanzaboote;

        # --- [OPTIONS]

        options.local.hardware = {
          bootloader = mkOption {
            type = types.enum [
              "systemd-boot"
              "limine"
              "lanzaboote"
            ];
            default = "systemd-boot";
          };
          secureBoot = lib.mkEnableOption "Secure Boot with the selected loader";
          measuredBoot = lib.mkEnableOption "Lanzaboote's measured boot";
          ssd = mkOption {
            type = types.bool;
            default = true;
          };
          gpu = mkOption {
            type = types.enum [
              "auto"
              "amd"
              "intel-xe"
              "intel-i915"
              "nvidia"
            ];
            default = "auto";
          };
        };

        # --- [ASSERTIONS]

        config = {
          assertions = [
            {
              assertion = (cfg.bootloader == "lanzaboote") -> (inputs ? lanzaboote);
              message = "local.hardware.bootloader = \"lanzaboote\" requires flake input inputs.lanzaboote";
            }
            {
              assertion =
                cfg.secureBoot
                -> (
                  (cfg.bootloader == "lanzaboote" && (config.boot.lanzaboote.enable or false))
                  || (
                    cfg.bootloader == "limine"
                    && config.boot.loader.limine.enable
                    && config.boot.loader.limine.secureBoot.enable
                  )
                );
              message = "local.hardware.secureBoot requires an enabled Secure Boot loader";
            }
            {
              assertion =
                cfg.measuredBoot
                -> (
                  cfg.bootloader == "lanzaboote"
                  && (config.boot.lanzaboote.enable or false)
                  && (config.boot.lanzaboote.measuredBoot.enable or false)
                );
              message = "local.hardware.measuredBoot requires Lanzaboote measured boot to be enabled";
            }
          ];

          # --- [FIRMWARE_AND_INIT]

          hardware.enableRedistributableFirmware = mkDefault true;
          # services.fstrim.enable defaults to true upstream; only override when ssd = false
          services.fstrim.enable = mkIf (!cfg.ssd) (mkDefault false);
          services.fwupd.enable = mkDefault true;

          system = {
            nixos-init.enable = mkDefault true;
            etc.overlay.enable = mkDefault true;
          };
          services.userborn = {
            enable = mkDefault true;
            importLegacyState = mkDefault false;
          };

          # --- [BOOTLOADER]

          boot.loader = {
            efi.canTouchEfiVariables = mkDefault true;
            systemd-boot = {
              enable = mkDefault (cfg.bootloader == "systemd-boot");
              # Upstream defaults true, allowing physical init=/bin/sh root bypass
              editor = mkDefault false;
            };
            limine = mkIf (cfg.bootloader == "limine") {
              enable = mkDefault true;
              enableNg = mkDefault true;
              # Zero-input Secure Boot auto-enables enrollConfig, validateChecksums, and panicOnChecksumMismatch
              secureBoot = mkIf cfg.secureBoot {
                enable = true;
                autoGenerateKeys = mkDefault true;
              };
            };
          };

          # --- [GPU]

          hardware.amdgpu.initrd.enable = mkIf (cfg.gpu == "amd") (mkDefault true);
          hardware.graphics = mkIf (cfg.gpu != "auto") {
            enable = mkDefault true;
            enable32Bit = mkIf pkgs.stdenv.hostPlatform.isx86_64 (mkDefault true);
          };
          boot.initrd.kernelModules = gpuInitrdModules.${cfg.gpu} or [ ];
          services.xserver.videoDrivers = mkIf (cfg.gpu == "nvidia") (mkDefault [ "nvidia" ]);
          hardware.nvidia.open = mkIf (cfg.gpu == "nvidia") (mkDefault true);
        }
        // lib.optionalAttrs (inputs ? lanzaboote) {
          boot.lanzaboote = mkIf (cfg.bootloader == "lanzaboote") {
            enable = true;
            pkiBundle = mkDefault "/var/lib/sbctl";
            autoGenerateKeys.enable = mkDefault true;
            measuredBoot = mkIf cfg.measuredBoot {
              enable = true;
              pcrs = mkDefault [
                0
                2
                4
                7
              ];
            };
          };
        };
      };
  }
  // lib.optionalAttrs (inputs ? nixos-apple-silicon) {

    # --- [APPLE_SILICON]

    modality-apple-silicon =
      { lib, pkgs, ... }:
      {
        imports = [ inputs.nixos-apple-silicon.nixosModules.apple-silicon-support ];
        # Upstream boot-m1n1/default.nix calls lib.mkForce on system.extraDependencies
        hardware.asahi = {
          enable = true;
          # readOnlyPkgs forbids module-level nixpkgs.overlays; supply extended pkgs locally
          overlay = null;
          pkgs = lib.mkForce (pkgs.extend inputs.nixos-apple-silicon.overlays.default);
          avd = {
            vaapi-support = true;
            # Upstream default ["all_free"] omits H.264/HEVC hardware decoding
            codecs = lib.mkDefault [ "all" ];
          };
        };
      };
  }
  // lib.optionalAttrs (inputs ? nixos-wsl) {

    # --- [WSL]

    modality-wsl =
      { config, lib, ... }:
      {
        imports = [ inputs.nixos-wsl.nixosModules.default ];
        wsl = {
          enable = true;
          defaultUser = config.local.host.user;
          useWindowsDriver = true;
          interop.register = true;
          ssh-agent.enable = lib.mkDefault true;
        };
        # envfs automatically disables wsl.populateBin and forwards wsl.extraBin
        services.envfs.enable = lib.mkDefault true;
        # WSL manages /etc/resolv.conf directly
        services.resolved.enable = lib.mkOverride 900 false;
        networking.useNetworkd = lib.mkOverride 900 false;
        networking.nftables.enable = lib.mkOverride 900 false;
        zramSwap.enable = lib.mkOverride 900 false;
        services.openssh.enable = lib.mkOverride 900 false;
      };
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  flake.packages = lib.mkIf (inputs ? nixos-wsl) (
    lib.attrValues wslHosts
    |> lib.groupBy (host: host.system)
    |> lib.mapAttrs (
      _: hosts:
      lib.listToAttrs (
        map (host: {
          name = "wsl-${host.name}";
          value = self.nixosConfigurations.${host.name}.config.system.build.tarballBuilder;
        }) hosts
      )
    )
  );
}
