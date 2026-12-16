{
  aspects,
  nixFor,
  publicNixSettings,
  sshAuthorizedKeys,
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
      inherit (config.local.site.network) caches;
      authorizedKeys = sshAuthorizedKeys config.local;
      inherit (pkgs.local) vzvm;
      guest = linux-builder.package.nixosConfig;
      privateCache = caches.private;
    in
    {

      # --- [OPTIONS]

      # Address on vmnet's shared network, where the Mac holds the first one
      options.local.linuxBuilder.address = lib.mkOption {
        type = lib.types.str;
        default = "192.168.64.2";
      };

      # --- [LINUX_BUILDER]

      config = {
        launchd.daemons.linux-builder = {
          # Each step execs the next, so vzvm becomes the job's process and macOS charges the guest's requests to it, never to a shell
          script = lib.mkForce ''
            export TMPDIR=$PWD/run
            rm -rf "$TMPDIR"
            mkdir -p "$TMPDIR/keys"
            ${lib.optionalString linux-builder.ephemeral "rm -f ${lib.escapeShellArg guest.virtualisation.vz.diskImage}"}
            # Runner creates the data disk once, so a larger declared size grows the sparse file before the guest boots
            ${lib.getExe' pkgs.coreutils "truncate"} --no-create -s '>${toString guest.virtualisation.diskSize}M' ${lib.escapeShellArg guest.virtualisation.vz.diskImage}
            ${lib.getExe linux-builder.package.add-keys}
            # Guest reads the public key alone
            install -m 0444 keys/*.pub "$TMPDIR/keys/"
            KEYS=$TMPDIR/keys exec ${lib.getExe guest.system.build.vm}
          '';
          serviceConfig = {
            # Virtualization.framework reads and writes shared folders as the VM process's user, so files containers write in the owner's folders stay the owner's
            UserName = user.username;
            # Runner presses the guest's power button and waits 30 s before forcing it off, past launchd's 20 s default
            ExitTimeOut = lib.mkDefault 45;
          };
        };
        # nix-darwin creates the builder's folder as root
        system.activationScripts.preActivation.text = lib.mkAfter ''
          /usr/sbin/chown -R ${lib.escapeShellArg user.username} ${lib.escapeShellArg linux-builder.workingDirectory}
        '';
        # Guest image's static host key, which nix-darwin hands only to Nix, so SSH clients and the Docker relay verify it under its host key alias
        programs.ssh.knownHosts.linux-builder.publicKeyFile =
          guest.environment.etc."ssh/ssh_host_ed25519_key.pub".source;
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
          ${guest.networking.hostName} 1 ${guest.virtualisation.vz.extraConfig.macAddress} ${config.local.linuxBuilder.address}
        '';
        nix.linux-builder = {
          enable = true;
          package = pkgs.darwin.linux-builder-vz;
          maxJobs = lib.mkDefault 2;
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
              # Bind mounts of the owner's projects resolve at the same path in the guest's engine
              virtualisation.sharedDirectories.developer = {
                source = lib.escapeShellArg host.devRoot;
                target = host.devRoot;
              };
              nix.settings = publicNixSettings // {
                max-jobs = lib.mkDefault linux-builder.maxJobs;
                cores = lib.mkDefault config.virtualisation.cores;
                extra-substituters = lib.unique (
                  (publicNixSettings.extra-substituters or [ ]) ++ [ privateCache.readUrl ]
                );
                extra-trusted-public-keys = lib.unique (
                  (publicNixSettings.extra-trusted-public-keys or [ ]) ++ [ privateCache.publicKey ]
                );
              };
              nix.package = nixFor pkgs;
              virtualisation = {
                cores = lib.mkDefault 6;
                darwin-builder = {
                  memorySize = lib.mkDefault (12 * 1024);
                  diskSize = lib.mkDefault (32 * 1024);
                  min-free = lib.mkDefault (16 * 1024 * 1024 * 1024);
                  max-free = lib.mkDefault (26 * 1024 * 1024 * 1024);
                };
                vz = {
                  # Local runner carries the read-only share, fixed MAC and busy probe patches the guest modules write
                  package = vzvm;
                  # Builder profile's 10-minute idle stop waits while a container runs
                  extraConfig.busyVsockPort = 1024;
                  # M3 or newer under macOS 15 boots the guest at EL2 with a working /dev/kvm
                  nestedVirtualization = true;
                };
                docker = {
                  enable = true;
                  # Each boot serves builds first; the engine starts on the first Docker call
                  enableOnBoot = false;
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
              # Persistent timers keep their last run on the data disk (vz-guest), so a pass due while the guest slept runs on its next boot
              nix.gc = {
                automatic = true;
                dates = "daily";
              };
              services.fstrim.interval = "daily";
              systemd.services = lib.mkMerge [
                # Passes yield to the builds that woke the guest
                (lib.genAttrs [ "nix-gc" "docker-prune" "fstrim" ] (_: {
                  serviceConfig = {
                    Nice = 19;
                    CPUSchedulingPolicy = "idle";
                    IOSchedulingClass = "idle";
                  };
                }))
                {
                  # Answers the idle probe with running container IDs, and with nothing while the engine is down
                  "container-busy@".serviceConfig = {
                    ExecStart = "${lib.getExe' config.systemd.package "systemctl"} list-units --type=scope --state=running --plain --no-legend docker-*.scope";
                    StandardOutput = "socket";
                    StandardError = "journal";
                  };
                }
              ];
              systemd.sockets.container-busy = {
                wantedBy = [ "sockets.target" ];
                socketConfig = {
                  ListenStream = "vsock::${toString config.virtualisation.vz.extraConfig.busyVsockPort}";
                  Accept = true;
                };
              };
              # vzvm stops the guest through the ACPI power button, which logind handles without polkit
              security.polkit.enable = lib.mkForce false;
              users.users.builder.extraGroups = [ config.users.groups.docker.name ];
              users.users.${user.username} = {
                isNormalUser = true;
                extraGroups = [ config.users.groups.docker.name ];
                openssh.authorizedKeys.keys = authorizedKeys;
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
        IdentityFile = config.local.ssh.identityFile;
        ConnectTimeout = 60;
      };
      # Testcontainers otherwise dials published ports on the Mac's loopback
      home.sessionVariables.TESTCONTAINERS_HOST_OVERRIDE = osConfig.local.linuxBuilder.address;
    };

  # --- [NIXOS] --------------------------------------------------------------------------

  flake.modules.nixos = {

    # --- [VZ]

    # Builder guest's clock, stable lease, console, disk growth, container storage, and Rosetta's translation cache
    vz-guest =
      { config, lib, ... }:
      let
        inherit (config.virtualisation) rosetta vz;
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
        fileSystems."/nix" = lib.mkVMOverride {
          autoResize = true;
          options = [ "noatime" ];
        };
        services.fstrim.enable = true;
        # util-linux's timer spreads its run over 100 random minutes and coalesces within an hour, past the uptime of a guest that stops when idle
        systemd.timers.fstrim.timerConfig = {
          RandomizedDelaySec = 0;
          AccuracySec = "1s";
        };
        # Root is tmpfs, so a container engine keeps images and volumes, and persistent timers their last run, on the data disk
        virtualisation.docker.daemon.settings.data-root = "/nix/var/lib/docker";
        systemd.tmpfiles.settings.vz-guest = {
          "/nix/var/lib/systemd/timers".d = { };
          "/var/lib/systemd/timers"."L+".argument = "/nix/var/lib/systemd/timers";
          # rosettad creates its cache directory without parents and aborts on a fresh disk
          ${cache}.d = { };
        };
        # Data disk keeps the path database while each guest update boots a new store image, so the first boot of an image, before the daemon serves builds, drops rows of paths only the old image held
        systemd.services.register-nix-paths.postStart = ''
          [[ $(</proc/cmdline) =~ regInfo=([^ ]*) ]] || exit 0
          regInfo=''${BASH_REMATCH[1]} stamp=/nix/var/nix/db/reg-info
          if [[ ! -e $stamp || $(<"$stamp") != "$regInfo" ]] && ${lib.getExe' config.nix.package.out "nix-store"} --verify; then
            printf '%s' "$regInfo" >"$stamp"
          fi
        '';
        # Rosetta's ahead-of-time cache answers on the socket the runner's caching option names, kept on the data disk
        systemd.services.rosettad = lib.mkIf rosetta.enable {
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
        nix.settings.extra-sandbox-paths = lib.optionals rosetta.enable [
          "/run/rosettad"
          "${cache}/uds"
        ];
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
}
