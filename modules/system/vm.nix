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
      inherit (lib) mkOption types;
      inherit (config.nix) linux-builder;
      inherit (config.local) user;
      inherit (config.local.site.network) caches;
      inherit (pkgs.local) vzvm;
      cfg = config.local.linuxBuilder;
      guest = linux-builder.package.nixosConfig;
      option = type: default: mkOption { inherit type default; };
      privateCache = caches.private;
      privateSubstituter = privateCache.readUrl;
    in
    {

      # --- [OPTIONS]

      options.local.linuxBuilder = {
        maxJobs = option types.ints.positive 2;
        cores = option types.ints.positive 6;
        memorySize = option types.ints.positive (12 * 1024);
        diskSize = option types.ints.positive (32 * 1024);
        minFree = option types.ints.positive (16 * 1024 * 1024 * 1024);
        maxFree = option types.ints.positive (26 * 1024 * 1024 * 1024);
        busyPort = option types.port 1024;
        # Address on vmnet's shared network, where the Mac holds the first one
        address = option types.str "192.168.64.2";
        exitTimeout = option types.ints.positive 45;
      };

      # --- [LINUX_BUILDER]

      config = {
        launchd.daemons.linux-builder = {
          # Grow the sparse disk and drop any stale SSH master before create-builder launches vzvm
          script = lib.mkBefore ''
            /usr/bin/ssh -O exit linux-builder 2>/dev/null || :
            ${growDisk pkgs (lib.escapeShellArg linux-builder.workingDirectory) guest}
          '';
          # Runner presses the guest's power button and waits 30 s before forcing it off, past launchd's 20 s default
          serviceConfig.ExitTimeOut = cfg.exitTimeout;
        };
        # Precedes nix-darwin's 100-linux-builder.conf: the IPv4 loopback skips a refused ::1 dial, and AES-GCM moves 1.5x the bytes ChaCha20 does
        environment.etc."ssh/ssh_config.d/095-linux-builder.conf".text = ''
          Host linux-builder
            Hostname 127.0.0.1
            Ciphers ^aes128-gcm@openssh.com
        '';
        # Docker clients find the guest engine at their default socket: launchd runs one SSH relay per connection with the builder's root-only key, which boots the guest on demand
        launchd.daemons.docker-socket.serviceConfig = {
          ProgramArguments = [
            "/usr/bin/ssh"
            "-T"
            # Reuses the builds' shared connection without starting one that outlives the client
            "-oControlMaster=no"
            "-oConnectionAttempts=30"
            "-oConnectTimeout=5"
            "linux-builder"
            "docker"
            "system"
            "dial-stdio"
          ];
          inetdCompatibility.Wait = false;
          Sockets.Listeners = {
            SockPathName = "/var/run/docker.sock";
            # Property lists take the mode in decimal, 0666 here
            SockPathMode = 438;
          };
          StandardErrorPath = "/var/log/docker-socket.log";
        };
        # macOS DHCP server reserves the guest's address by MAC, so published container ports keep one address across boots
        environment.etc.bootptab.text = ''
          %%
          ${guest.networking.hostName} 1 ${guest.virtualisation.vz.extraConfig.macAddress} ${cfg.address}
        '';
        nix.linux-builder = {
          enable = true;
          package = pkgs.darwin.linux-builder-vz;
          maxJobs = lib.mkDefault cfg.maxJobs;
          # Keep default native system (aarch64-linux) so x86_64-linux Nix builds route natively to derby; Rosetta stays enabled in guest for docker --platform linux/amd64
          supportedFeatures =
            guest.nix.settings.system-features ++ guest.nix.settings.extra-system-features or [ ];
          config =
            {
              config,
              modulesPath,
              pkgs,
              ...
            }:
            {
              # Guest evaluates on plain nixpkgs, so the Docker aspect falls back to upstream Docker
              imports = [
                (modulesPath + "/profiles/headless.nix")
              ]
              ++ (with aspects.nixos; [
                docker
                kernel
                memory
                vz-guest
              ]);
              networking.hostName = "linux-builder";
              nix.settings = publicNixSettings // {
                max-jobs = lib.mkDefault cfg.maxJobs;
                cores = lib.mkDefault cfg.cores;
                extra-substituters = lib.unique (
                  (publicNixSettings.extra-substituters or [ ]) ++ [ privateSubstituter ]
                );
                extra-trusted-public-keys = lib.unique (
                  (publicNixSettings.extra-trusted-public-keys or [ ]) ++ [ privateCache.publicKey ]
                );
              };
              nix.package = nixFor pkgs;
              virtualisation = {
                cores = lib.mkDefault cfg.cores;
                darwin-builder = {
                  inherit (cfg) memorySize diskSize;
                  min-free = cfg.minFree;
                  max-free = cfg.maxFree;
                };
                vz = {
                  # Local runner carries the read-only share, fixed MAC and busy probe patches the guest modules write
                  package = vzvm;
                  # Builder profile's 10-minute idle stop waits while a container runs
                  extraConfig.busyVsockPort = cfg.busyPort;
                  # M3 or newer under macOS 15 boots the guest at EL2 with a working /dev/kvm
                  nestedVirtualization = true;
                };
                docker = {
                  enable = true;
                  # Each boot serves builds first; the engine starts on the first Docker call
                  enableOnBoot = false;
                  # Maintenance unit runs stamped Docker prune + GC + fstrim within the 10-minute idle window
                  autoPrune.enable = lib.mkForce false;
                  daemon.settings.builder.gc.policy = [
                    {
                      all = true;
                      reservedSpace = "512MB";
                      maxUsedSpace = "4GB";
                      minFreeSpace = "8GB";
                    }
                  ];
                };
              };
              # Maintenance unit owns GC, prune, fstrim, and verify on a 10-minute idle-stop VM
              services.fstrim.enable = lib.mkForce false;
              systemd.timers.nix-store-verify.enable = lib.mkForce false;
              systemd.services.linux-builder-maintenance = {
                description = "Stamped daily GC, Docker prune, fstrim, and weekly store verification";
                after = [
                  "chronyd.service"
                  "network-online.target"
                ];
                wants = [ "network-online.target" ];
                path = [
                  config.nix.package
                  config.virtualisation.docker.package
                  pkgs.coreutils
                  pkgs.util-linux
                ];
                serviceConfig = {
                  Type = "oneshot";
                  Nice = 19;
                  CPUSchedulingPolicy = "idle";
                  IOSchedulingClass = "idle";
                };
                script = ''
                  set -Eeuo pipefail
                  shopt -s array_expand_once inherit_errexit
                  enable mkdir
                  stamp_dir=/nix/var/lib/systemd/timers
                  mkdir -p -- "$stamp_dir"
                  run_if_due() {
                    local file=$stamp_dir/$1 age=$2 last=0
                    shift 2
                    [[ ! -r $file ]] || last=$(<"$file")
                    [[ $last =~ ^[0-9]+$ ]] || last=0
                    (( EPOCHSECONDS - last >= age )) || return 0
                    "$@"
                    printf '%s\n' "$EPOCHSECONDS" >"$file"
                  }
                  daily_maintenance() {
                    nix store gc
                    docker system prune -af --filter until=24h
                    docker volume prune -f
                    fstrim /nix
                  }
                  run_if_due linux-builder-maintenance.stamp 86400 daily_maintenance
                  run_if_due nix-store-verify.stamp 604800 nix-store --verify
                '';
              };
              systemd.timers.linux-builder-maintenance = {
                wantedBy = [ "timers.target" ];
                timerConfig = {
                  OnStartupSec = "2min";
                  OnUnitActiveSec = "24h";
                  AccuracySec = "1s";
                  RandomizedDelaySec = 0;
                };
              };
              # Answers the idle probe with running container IDs, and with nothing while the engine is down
              systemd.sockets.container-busy = {
                wantedBy = [ "sockets.target" ];
                socketConfig = {
                  ListenStream = "vsock::${toString cfg.busyPort}";
                  Accept = true;
                };
              };
              systemd.services."container-busy@" = {
                serviceConfig = {
                  ExecStart = "${lib.getExe' config.systemd.package "systemctl"} list-units --type=scope --state=running --plain --no-legend docker-*.scope";
                  StandardOutput = "socket";
                  StandardError = "journal";
                };
              };
              # vzvm stops the guest through the ACPI power button, which logind handles without polkit
              security.polkit.enable = lib.mkForce false;
              # Allow redeploy clean on the host to trim /nix over the user SSH session when the VM is already running
              security.sudo.extraRules = [
                {
                  users = [
                    user.username
                    "builder"
                  ];
                  commands = [
                    {
                      command = "/run/current-system/sw/bin/fstrim /nix";
                      options = [ "NOPASSWD" ];
                    }
                  ];
                }
              ];
              users.users.builder.extraGroups = [ config.users.groups.docker.name ];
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
      # nix-darwin's ssh_config.d entry supplies the address and host key alias; its root-only key stays untried, and a first connection waits out the boot
      programs.ssh.settings.linux-builder = {
        User = config.home.username;
        IdentitiesOnly = true;
        IdentityFile = "${config.xdg.configHome}/ssh/id_ed25519.pub";
        ConnectTimeout = 60;
      };
      # Testcontainers otherwise dials published ports on the Mac's loopback
      home.sessionVariables.TESTCONTAINERS_HOST_OVERRIDE = osConfig.local.linuxBuilder.address;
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
        # Locally administered MAC from the hostname, sent as the DHCP client ID, keeps one host lease per guest across boots
        virtualisation.vz.extraConfig.macAddress = lib.concatStringsSep ":" (
          [ "02" ] ++ map (i: builtins.substring (2 * i) 2 hash) (lib.range 0 4)
        );
        # vmnet NAT answers DHCP at once and gives each guest its own MAC, so networkd skips dhcpcd's address probes and link-local duplicate detection
        networking.useNetworkd = true;
        systemd.network.networks."99-ethernet-default-dhcp" = lib.mkIf config.networking.useDHCP {
          networkConfig.IPv6DuplicateAddressDetection = 0;
          # Default client ID derives from a machine ID that a tmpfs root regenerates every boot
          dhcpV4Config.ClientIdentifier = "mac";
        };
        # Generator socket otherwise pauses accepts for 30 s after 50 connections, which a burst of remote builds reaches
        systemd.sockets.sshd-vsock = {
          overrideStrategy = "asDropin";
          socketConfig = {
            PollLimitIntervalSec = 0;
            PollLimitBurst = 0;
          };
        };
        # Static ed25519 key alone: root is tmpfs, so any other type regenerates on the boot path
        services.openssh = {
          hostKeys = lib.mkDefault [
            {
              path = "/etc/ssh/ssh_host_ed25519_key";
              type = "ed25519";
            }
          ];
          # Docker clients multiplex every API call over one master connection
          settings.MaxSessions = 64;
        };
        # Headless consoles answer no terminal size probe, which systemd otherwise waits on
        boot.kernelParams = lib.optionals (vz.console != "stdio") [
          "systemd.tty.term.console=linux"
          "systemd.tty.rows.console=24"
          "systemd.tty.columns.console=80"
        ];
        # Runner creates the data disk once, so a larger declared size reaches the filesystem at boot; weekly fstrim reclaims sparse blocks off the write path
        fileSystems."/nix" = lib.mkIf persistent (
          lib.mkVMOverride {
            autoResize = true;
            options = [ "noatime" ];
          }
        );
        services.fstrim.enable = lib.mkIf persistent true;
        # Root is tmpfs, so a container engine keeps images and volumes, and persistent timers their last run, on the data disk
        virtualisation.docker.daemon.settings.data-root = lib.mkIf persistent "/nix/var/lib/docker";
        systemd.tmpfiles.settings.vz-guest = lib.mkIf persistent {
          "/nix/var/lib/systemd/timers".d = { };
          "/var/lib/systemd/timers"."L+".argument = "/nix/var/lib/systemd/timers";
          # rosettad creates its cache directory without parents and aborts on a fresh disk
          ${cache}.d = { };
        };
        # Verify the persistent path database weekly in the background instead of blocking every guest wake-up
        systemd.services.nix-store-verify = lib.mkIf persistent {
          description = "Verify Nix store path database";
          serviceConfig = {
            Type = "oneshot";
            ExecStart = "${lib.getExe' config.nix.package.out "nix-store"} --verify";
            Nice = 15;
            IOSchedulingClass = "idle";
          };
        };
        systemd.timers.nix-store-verify = lib.mkIf persistent {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnCalendar = "weekly";
            Persistent = true;
          };
        };
        # Rosetta's ahead-of-time cache answers on the socket the runner's caching option names, kept on the data disk
        systemd.services.rosettad = lib.mkIf (rosetta.enable && persistent) {
          wantedBy = [ "multi-user.target" ];
          before = [ "nix-daemon.service" ];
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
            enable chmod ln sleep
            until [[ -S ${cache}/uds/rosetta.sock ]]; do
              [[ -n ''${MAINPID-} ]] && kill -0 "$MAINPID" 2>/dev/null || exit 1
              sleep 0.1
            done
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
        # Allow VZ guest toplevels (e.g. sandbox) to substitute directly from R2 instead of rebuilding locally
        config.system.systemBuilderArgs.allowSubstitutes = true;
        # Ephemeral tmpfs store resets on exit, so skip scheduled store GC, dedupe, and trim timers
        config.programs.nh.clean.enable = lib.mkIf config.virtualisation.writableStoreUseTmpfs (
          lib.mkForce false
        );
        config.nix.optimise.automatic = lib.mkIf config.virtualisation.writableStoreUseTmpfs (
          lib.mkForce false
        );
        config.services.fstrim.enable = lib.mkIf config.virtualisation.writableStoreUseTmpfs (
          lib.mkForce false
        );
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
