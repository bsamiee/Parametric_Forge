{
  aspects,
  config,
  lib,
  nixFor,
  self,
  withSystem,
  ...
}:
{

  # --- [DARWIN] -------------------------------------------------------------------------

  # Persistent guest serves as Nix builder, Docker host, and login shell, booted by nix-darwin
  flake.modules.darwin.linux-builder =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.nix) linux-builder;
      inherit (config.local) host user;
    in
    {
      nix.linux-builder = {
        enable = true;
        package = pkgs.darwin.linux-builder-vz;
        maxJobs = lib.mkDefault (
          lib.max 1 (builtins.div linux-builder.package.nixosConfig.virtualisation.cores 2)
        );
        supportedFeatures = [
          "benchmark"
          "big-parallel"
          "uid-range"
          "devnet"
        ];
        config =
          { config, pkgs, ... }:
          {
            # Guest evaluates on plain nixpkgs, so the aspect falls back to its Docker
            imports = [ aspects.nixos.docker ];
            nix.package = nixFor pkgs;
            nix.settings = {
              max-jobs = lib.mkDefault linux-builder.maxJobs;
              cores = lib.mkDefault (lib.max 1 (builtins.div config.virtualisation.cores linux-builder.maxJobs));
            };
            virtualisation = {
              # Guest takes half the host's build cores
              cores = builtins.div host.cores 2;
              darwin-builder = {
                memorySize = 12 * 1024;
                diskSize = 96 * 1024;
              };
              # Detached containers outlive forwarded connections, so the guest stays up
              vz.idleTimeout = null;
              docker = {
                enable = true;
                # Root is tmpfs, and the data disk mounted at /nix persists
                daemon.settings.data-root = "/nix/var/lib/docker";
              };
            };
            users.users.${user.username} = {
              isNormalUser = true;
              extraGroups = [ config.users.groups.docker.name ];
              openssh.authorizedKeys.keys = [ user.sshPublicKey ];
            };
            # Builder profile forces its staged key file, and declared account keys join it
            services.openssh.authorizedKeysFiles = lib.mkOverride 40 [
              "/run/builder-keys/%u_ed25519.pub"
              "/etc/ssh/authorized_keys.d/%u"
            ];
          };
      };
    };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.darwin =
    {
      config,
      lib,
      osConfig,
      ...
    }:
    lib.mkIf osConfig.nix.linux-builder.enable {
      # nix-darwin's ssh_config.d entry supplies the address and host key alias
      programs.ssh.settings.linux-builder.User = config.home.username;
      home.sessionVariables.DOCKER_HOST = "ssh://linux-builder";
    };

  # --- [NIXOS] --------------------------------------------------------------------------

  flake.modules.nixos = {

    # --- [VZ]

    modality-vm-vz =
      {
        config,
        lib,
        modulesPath,
        ...
      }:
      let
        inherit (config.local.host) sshPort;
        inherit (config.virtualisation) sharedDirectories;
      in
      {
        imports = [ (modulesPath + "/virtualisation/vz-vm.nix") ];
        options.virtualisation.sharedDirectories = lib.mkOption {
          type = lib.types.attrsOf (
            lib.types.submodule {
              options.readOnly = lib.mkEnableOption "a share the host exposes read-only";
            }
          );
        };
        # Writable store shares guest RAM through a tmpfs the kernel caps at half of it
        config.nix.settings = lib.mkIf config.virtualisation.writableStoreUseTmpfs {
          min-free = "${toString (config.virtualisation.memorySize / 16)}M";
          max-free = "${toString (config.virtualisation.memorySize / 4)}M";
        };
        config.virtualisation = {
          # vz-vm.nix asserts an aarch64-darwin launcher
          host.pkgs = withSystem config.local.site.hosts.${config.local.host.launchHost}.system (
            { pkgs, ... }: pkgs
          );
          cores = lib.mkIf (config.local.host.cores != null) config.local.host.cores;
          writableStoreUseTmpfs = lib.mkDefault (config.virtualisation.vz.diskImage == null);
          # Caller's directory, or VZVM_WORKSPACE, expands when the runner starts
          sharedDirectories.workspace = {
            source = ''"''${VZVM_WORKSPACE:-$PWD}"'';
            target = "/workspace";
            readOnly = lib.mkDefault true;
          };
          vz = {
            package = config.virtualisation.host.pkgs.local.vzvm;
            # Upstream runner writes shares without access modes, so the patched vzvm reads them by tag
            extraConfig.readOnlyShares =
              sharedDirectories
              |> lib.filterAttrs (_: share: share.readOnly)
              |> lib.mapAttrsToList (_: share: share.tag);
            rosetta.enable = lib.mkDefault false;
            diskImage = lib.mkDefault null;
            # systemd-ssh-generator serves SSH on the guest's vsock port 22
            forwardPorts = lib.optional (sshPort != null) {
              host.port = sshPort;
              guest.port = 22;
            };
          };
        };
      };

    # --- [QEMU]

    modality-vm-qemu =
      { lib, modulesPath, ... }:
      {
        imports = [ (modulesPath + "/profiles/qemu-guest.nix") ];
        services.qemuGuest.enable = true;
        boot.loader.systemd-boot.consoleMode = lib.mkDefault "0";
      };

    # --- [AGENT_SANDBOX]

    role-agent-sandbox =
      { lib, modulesPath, ... }:
      {
        imports = [ (modulesPath + "/profiles/minimal.nix") ];
        services.envfs.enable = lib.mkDefault true;
        system.etc.overlay.mutable = false;
        services.openssh.hostKeys = [
          {
            path = "/run/ssh/ssh_host_ed25519_key";
            type = "ed25519";
          }
        ];
        services.journald.settings.Journal = {
          Storage = lib.mkOverride 900 "volatile";
          RuntimeMaxUse = lib.mkOverride 900 "64M";
        };
        systemd.coredump.settings.Coredump = {
          Storage = lib.mkOverride 900 "none";
          ProcessSizeMax = lib.mkOverride 900 0;
        };
        boot.tmp.useTmpfs = true;
        virtualisation.memorySize = lib.mkDefault 8192;
      };

    # --- [BARE_METAL]

    # Aspect merges with the modality-bare-metal definition in hardware.nix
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
        inherit (config.local) host;
        inherit (config.virtualisation) libvirtd;
        cfg = config.local.vfio;
      in
      {

        # --- [OPTIONS]

        options.local.vfio = {
          enable = lib.mkEnableOption "IOMMU and VFIO PCI passthrough";
          pciIds = mkOption {
            type = types.listOf (types.strMatching "[[:xdigit:]]{4}:[[:xdigit:]]{4}");
            default = [ ];
          };
          cpuVendor = mkOption {
            type = types.enum [
              "intel"
              "amd"
            ];
            default =
              {
                GenuineIntel = "intel";
                AuthenticAMD = "amd";
              }
              .${(lib.head config.hardware.facter.report.hardware.cpu).vendor_name};
          };
        };

        config = lib.mkMerge [

          # --- [LIBVIRT]

          (mkIf libvirtd.enable {
            # OVMF ships inside qemu_kvm and firewallBackend tracks networking.nftables.enable
            virtualisation.libvirtd = {
              onBoot = mkDefault "ignore";
              onShutdown = mkDefault "shutdown";
              qemu = {
                package = mkDefault pkgs.qemu_kvm;
                runAsRoot = mkDefault false;
                swtpm.enable = mkDefault true;
                vhostUserPackages = [ pkgs.virtiofsd ];
              };
            };
            programs.virt-manager.enable = mkDefault (lib.elem "workstation" host.roles);
            users.users = {
              ${host.user}.extraGroups = [
                "libvirtd"
                "kvm"
              ];
              qemu-libvirtd.extraGroups = [ "kvm" ];
            };
            systemd.services.libvirtd.serviceConfig.LimitMEMLOCK = "infinity";
          })

          # --- [VFIO]

          (mkIf cfg.enable {
            # Linux 6.18+ enables AMD-Vi by default; only Intel requires intel_iommu=on
            boot.kernelParams =
              lib.optional (cfg.cpuVendor == "intel") "intel_iommu=on"
              ++ [ "iommu=pt" ]
              ++ lib.optional (cfg.pciIds != [ ]) "vfio-pci.ids=${lib.concatStringsSep "," cfg.pciIds}";
            # mkBefore binds vfio_pci ahead of GPU drivers in initrd
            boot.initrd.kernelModules = lib.mkBefore [
              "vfio_pci"
              "vfio"
              "vfio_iommu_type1"
            ];
            services.udev.extraRules = ''
              SUBSYSTEM=="vfio", OWNER="root", GROUP="kvm", MODE="0660"
            '';
            security.pam.loginLimits =
              map
                (type: {
                  inherit type;
                  domain = "@kvm";
                  item = "memlock";
                  value = "unlimited";
                })
                [
                  "soft"
                  "hard"
                ];
          })
        ];
      };
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  # Runner keeps each guest's store image in VZVM_STATE_DIR, which upstream defaults to the caller's directory
  perSystem =
    { pkgs, system, ... }:
    {
      local.apps =
        config.local.hosts
        |> lib.filterAttrs (
          _: guest:
          guest.modality == "vm-vz"
          && guest.launchHost != null
          && config.local.hosts.${guest.launchHost}.system == system
        )
        |> lib.mapAttrs' (
          name: _:
          lib.nameValuePair "vm-${name}" (
            pkgs.writeShellApplication {
              name = "vm-${name}";
              meta = {
                description = "Run the ${name} Virtualization.framework guest";
                hydraPlatforms = [ ];
              };
              text = ''
                export VZVM_STATE_DIR="''${VZVM_STATE_DIR:-''${XDG_STATE_HOME:-$HOME/.local/state}/vzvm/${name}}"
                exec ${lib.getExe self.nixosConfigurations.${name}.config.system.build.vm} "$@"
              '';
            }
          )
        );
    };
}
