{
  aspects,
  config,
  inputs,
  lib,
  nixFor,
  publicNixSettings,
  self,
  withSystem,
  ...
}:
let
  # Runner creates a VZ guest's data disk once, so a larger declared size grows the sparse file before the guest boots
  growDisk =
    pkgs: dir: guest:
    let
      inherit (guest.virtualisation) diskSize vz;
    in
    lib.optionalString (vz.diskImage != null) ''
      disk=${dir}/${lib.removePrefix "./" vz.diskImage}
      [[ ! -e $disk ]] || ${lib.getExe' pkgs.coreutils "truncate"} -s '>${toString diskSize}M' "$disk"
    '';
in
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
      inherit (pkgs.local) vzvm;
      guest = linux-builder.package.nixosConfig;
    in
    {
      # Runner presses the guest's power button and waits 30 s before forcing it off, past launchd's 20 s default
      launchd.daemons.linux-builder.serviceConfig.ExitTimeOut = 45;
      system.activationScripts.preActivation.text = lib.mkAfter (
        growDisk pkgs (lib.escapeShellArg linux-builder.workingDirectory) guest
      );
      nix.linux-builder = {
        enable = true;
        package = pkgs.darwin.linux-builder-vz;
        maxJobs = lib.mkDefault (lib.max 1 (builtins.div guest.virtualisation.cores 2));
        # Guest daemon owns its platforms and features, Rosetta adding x86_64-linux and nested virtualization kvm
        systems = [ guest.nixpkgs.hostPlatform.system ] ++ guest.nix.settings.extra-platforms or [ ];
        supportedFeatures =
          guest.nix.settings.system-features ++ guest.nix.settings.extra-system-features or [ ];
        config =
          { config, pkgs, ... }:
          {
            # Guest evaluates on plain nixpkgs, so the Docker aspect falls back to upstream Docker
            imports = with aspects.nixos; [
              docker
              kernel
              memory
              vz-guest
            ];
            nix.package = nixFor pkgs;
            nix.settings = publicNixSettings // {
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
              vz = {
                # Local runner carries the read-only share and fixed MAC patches the shared guest module writes
                package = vzvm;
                # Detached containers outlive forwarded connections, so the guest stays up
                idleTimeout = null;
                # M3 or newer under macOS 15 boots the guest at EL2 with a working /dev/kvm
                nestedVirtualization = true;
              };
              docker.enable = true;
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

    # Guest shared by every VZ runner: clock, stable lease, console, disk growth, container storage, and Rosetta's translation cache
    vz-guest =
      { config, lib, ... }:
      let
        inherit (config.virtualisation) rosetta vz;
        persistent = vz.diskImage != null && !config.virtualisation.writableStoreUseTmpfs;
        hash = builtins.hashString "sha256" config.networking.hostName;
        cache = "/nix/var/cache/rosettad";
      in
      {
        # Guest clock stops while the Mac sleeps and vm-base trusts the host, so chrony steps to the PL031 clock chip that follows host wall time
        services.chrony = {
          enable = true;
          enableRTCTrimming = false;
          makestep = {
            threshold = 1;
            limit = -1;
          };
          extraConfig = "refclock RTC /dev/rtc0:utc poll 2";
        };
        # Locally administered MAC from the hostname keeps one host DHCP lease per guest across boots
        virtualisation.vz.extraConfig.macAddress = lib.concatStringsSep ":" (
          [ "02" ] ++ map (i: builtins.substring (2 * i) 2 hash) (lib.range 0 4)
        );
        # Headless consoles answer no terminal size probe, which systemd otherwise waits on
        boot.kernelParams = lib.optionals (vz.console != "stdio") [
          "systemd.tty.term.console=linux"
          "systemd.tty.rows.console=24"
          "systemd.tty.columns.console=80"
        ];
        # Runner creates the data disk once, so a larger declared size reaches the filesystem at boot
        fileSystems."/nix" = lib.mkIf persistent (lib.mkVMOverride { autoResize = true; });
        # Root is tmpfs, so a container engine keeps images and volumes on the data disk
        virtualisation.docker.daemon.settings.data-root = lib.mkIf persistent "/nix/var/lib/docker";
        # Data disk keeps the path database while each boot brings its own store image, so rows of paths the old image held go
        systemd.services.register-nix-paths.postStart = lib.mkIf persistent "${lib.getExe' config.nix.package.out "nix-store"} --verify || :";
        # Rosetta's ahead-of-time cache answers on the socket the runner's caching option names, kept on the data disk
        systemd.services.rosettad = lib.mkIf (rosetta.enable && persistent) {
          wantedBy = [ "multi-user.target" ];
          unitConfig.RequiresMountsFor = [
            rosetta.mountPoint
            "/nix"
          ];
          serviceConfig = {
            ExecStart = "${rosetta.mountPoint}/rosettad daemon ${cache}";
            RuntimeDirectory = "rosettad";
            RuntimeDirectoryMode = "0755";
          };
          # Build users reach the root-owned socket through the sandbox paths below
          postStart = ''
            until [[ -S ${cache}/uds/rosetta.sock ]]; do sleep 0.1; done
            chmod 0666 ${cache}/uds/rosetta.sock
            ln -sf ${cache}/uds/rosetta.sock /run/rosettad/rosetta.sock
          '';
        };
        nix.settings.extra-sandbox-paths = lib.optionals (rosetta.enable && persistent) [
          "/run/rosettad"
          "${cache}/uds"
        ];
      };

    modality-vm-vz =
      {
        config,
        lib,
        modulesPath,
        ...
      }:
      let
        inherit (config.local) host;
        persistent = host.disk != null;
        persist = "/nix/persist";
      in
      {
        imports = [
          (modulesPath + "/virtualisation/vz-vm.nix")
          aspects.nixos.vz-guest
          inputs.preservation.nixosModules.default
        ];
        # Guest with a data disk keeps homes, service state, journal, host key, and machine id there while root stays tmpfs
        config.preservation = lib.mkIf persistent {
          enable = true;
          preserveAt.${persist}.directories = [
            "/home"
            "/var/lib"
            "/var/log"
          ];
        };
        config.services.openssh.hostKeys = lib.mkIf persistent [
          {
            path = "${persist}/ssh/ssh_host_ed25519_key";
            type = "ed25519";
          }
        ];
        config.boot.kernelParams = lib.optional persistent "systemd.machine_id=${
          builtins.substring 0 32 (builtins.hashString "sha256" config.networking.hostName)
        }";
        # Writable store shares guest RAM through a tmpfs the kernel caps at half of it
        config.nix.settings = lib.mkIf config.virtualisation.writableStoreUseTmpfs {
          min-free = "${toString (config.virtualisation.memorySize / 16)}M";
          max-free = "${toString (config.virtualisation.memorySize / 4)}M";
        };
        # Row's cores, memory, and data disk size the guest, and a row without a disk keeps its store in guest RAM
        config.virtualisation = {
          # vz-vm.nix asserts an aarch64-darwin launcher
          host.pkgs = withSystem config.local.site.hosts.${host.launchHost}.system ({ pkgs, ... }: pkgs);
          cores = lib.mkIf (host.cores != null) host.cores;
          memorySize = lib.mkIf (host.memory != null) host.memory;
          diskSize = lib.mkIf persistent host.disk;
          writableStoreUseTmpfs = !persistent;
          # Caller's directory, or VZVM_WORKSPACE, expands when the runner starts
          sharedDirectories.workspace = {
            source = ''"''${VZVM_WORKSPACE:-$PWD}"'';
            target = "/workspace";
          };
          vz = {
            package = config.virtualisation.host.pkgs.local.vzvm;
            # Upstream runner writes shares without access modes, so the patched vzvm opens the workspace read-only by tag
            extraConfig.readOnlyShares = [ config.virtualisation.sharedDirectories.workspace.tag ];
            rosetta.enable = lib.mkDefault false;
            diskImage = lib.mkIf (!persistent) null;
            # systemd-ssh-generator serves SSH on the guest's vsock port 22
            forwardPorts = lib.optional (host.sshPort != null) {
              host.port = host.sshPort;
              guest.port = 22;
            };
          };
        };
      };

    # --- [QEMU]

    modality-vm-qemu =
      { modulesPath, ... }:
      {
        imports = [
          (modulesPath + "/profiles/qemu-guest.nix")
          aspects.nixos.limine
        ];
        services.qemuGuest.enable = true;
        # Hypervisor schedules the virtual disk, so each guest queue skips its own elevator
        services.udev.extraRules = ''
          ACTION=="add|change", SUBSYSTEM=="block", KERNEL!="zram*", ENV{DEVTYPE}=="disk", ATTR{queue/rotational}=="0", ATTR{queue/scheduler}="none"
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
        virtualisation.spiceUSBRedirection.enable = config.programs.virt-manager.enable;
        users.users.${config.local.user.username}.extraGroups = with config.users.groups; [
          libvirtd.name
          kvm.name
        ];
        boot.kernelParams = [ "iommu=pt" ];
        # vfio_pci loads in initrd and ahead of every GPU driver, so the cards a host names in vfio-pci.ids never reach them
        boot.initrd.kernelModules = lib.mkBefore [
          "vfio_pci"
          "vfio"
          "vfio_iommu_type1"
        ];
        boot.extraModprobeConfig = lib.concatMapStrings (driver: "softdep ${driver} pre: vfio-pci\n") [
          "nvidia"
          "nouveau"
          "amdgpu"
          "i915"
          "xe"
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
          let
            guest = self.nixosConfigurations.${name}.config;
          in
          lib.nameValuePair "vm-${name}" (
            pkgs.writeShellApplication {
              name = "vm-${name}";
              meta = {
                description = "Run the ${name} Virtualization.framework guest";
                hydraPlatforms = [ ];
              };
              text = ''
                export VZVM_STATE_DIR="''${VZVM_STATE_DIR:-''${XDG_STATE_HOME:-$HOME/.local/state}/vzvm/${name}}"
                ${growDisk pkgs ''"$VZVM_STATE_DIR"'' guest}
                exec ${lib.getExe guest.system.build.vm} "$@"
              '';
            }
          )
        );
    };
}
