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
        # Guest clock stops while the Mac sleeps, and timesyncd steps the offset only at its next poll
        config.services.timesyncd.settings.Time.PollIntervalMaxSec = 64;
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
      { modulesPath, ... }:
      {
        imports = [ (modulesPath + "/profiles/qemu-guest.nix") ];
        services.qemuGuest.enable = true;
        # Hypervisor schedules the virtual disk, so each guest queue skips its own elevator
        services.udev.extraRules = ''
          ACTION=="add|change", SUBSYSTEM=="block", ENV{DEVTYPE}=="disk", ATTR{queue/rotational}=="0", ATTR{queue/scheduler}="none"
        '';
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

    # Aspect merges with the modality-bare-metal definition in hardware.nix, and a host passes devices with vfio-pci.ids
    modality-bare-metal =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      lib.mkIf config.virtualisation.libvirtd.enable {
        # OVMF ships inside qemu_kvm, firewallBackend tracks networking.nftables.enable, and both IOMMUs default on
        virtualisation.libvirtd = {
          onBoot = "ignore";
          onShutdown = "shutdown";
          qemu = {
            package = pkgs.qemu_kvm;
            swtpm.enable = true;
            vhostUserPackages = [ pkgs.virtiofsd ];
          };
        };
        programs.virt-manager.enable = lib.elem "workstation" config.local.host.roles;
        users.users.${config.local.user.username}.extraGroups = [
          "libvirtd"
          "kvm"
        ];
        boot.kernelParams = [ "iommu=pt" ];
        # mkBefore binds vfio_pci ahead of GPU drivers in initrd
        boot.initrd.kernelModules = lib.mkBefore [
          "vfio_pci"
          "vfio"
          "vfio_iommu_type1"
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
