{
  aspects,
  nhCleanArgs,
  nixFor,
  publicNixSettings,
  sshLoginKeys,
  ...
}:
{

  # --- [DARWIN] -------------------------------------------------------------------------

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
      inherit (config.local.site.network) tailnet;
      authorizedKeys = sshLoginKeys config.local;
      inherit (pkgs.local) vzvm;
      guest = linux-builder.package.nixosConfig;
    in
    {

      # --- [OPTIONS]

      options.local.linuxBuilder = {
        address = lib.mkOption {
          type = lib.types.str;
          default = "192.168.64.2";
        };
        connectTimeout = lib.mkOption {
          type = lib.types.ints.positive;
          default = 90;
        };
      };

      # --- [LINUX_BUILDER]

      config = {
        launchd.daemons.linux-builder = {
          script = lib.mkForce ''
            export TMPDIR=$PWD/run
            rm -rf "$TMPDIR"
            mkdir -p "$TMPDIR/keys"
            ${lib.optionalString linux-builder.ephemeral "rm -f ${lib.escapeShellArg guest.virtualisation.vz.diskImage}"}
            ${lib.getExe' pkgs.coreutils "truncate"} --no-create -s '>${toString guest.virtualisation.diskSize}M' ${lib.escapeShellArg guest.virtualisation.vz.diskImage}
            ${lib.getExe linux-builder.package.add-keys}
            install -m 0444 keys/*.pub "$TMPDIR/keys/"
            KEYS=$TMPDIR/keys exec ${lib.getExe guest.system.build.vm}
          '';
          serviceConfig = {
            UserName = user.username;
            ExitTimeOut = lib.mkDefault 45;
          };
        };
        system.activationScripts.preActivation.text = lib.mkAfter ''
          /usr/sbin/chown -R ${lib.escapeShellArg user.username} ${lib.escapeShellArg linux-builder.workingDirectory}
        '';
        environment.etc."ssh/ssh_config.d/095-linux-builder.conf".text = ''
          Host linux-builder
            Hostname 127.0.0.1
            ConnectTimeout ${toString config.local.linuxBuilder.connectTimeout}
            Ciphers ^aes128-gcm@openssh.com
        '';
        environment.etc.bootptab.text = ''
          %%
          ${guest.networking.hostName} 1 ${guest.virtualisation.vz.extraConfig.macAddress} ${config.local.linuxBuilder.address}
        '';
        nix.linux-builder = {
          enable = true;
          package = pkgs.darwin.linux-builder-vz;
          maxJobs = lib.mkDefault 2;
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
              networking.search = lib.optional (tailnet.magicDnsSuffix != null) tailnet.magicDnsSuffix;
              virtualisation.sharedDirectories.developer = {
                source = lib.escapeShellArg host.devRoot;
                target = host.devRoot;
              };
              nix.settings = publicNixSettings // {
                max-jobs = lib.mkDefault linux-builder.maxJobs;
                cores = lib.mkDefault config.virtualisation.cores;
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
                  package = vzvm;
                  extraConfig.busyVsockPort = 1024;
                  nestedVirtualization = true;
                };
                docker = {
                  enable = true;
                  daemon.settings.dns-search = config.networking.search;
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
              services.fstrim.interval = "daily";
              systemd.services = lib.mkMerge [
                (lib.genAttrs [ "docker-prune" "fstrim" ] (_: {
                  serviceConfig = {
                    Nice = 19;
                    CPUSchedulingPolicy = "idle";
                    IOSchedulingClass = "idle";
                  };
                }))
                {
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
              security.polkit.enable = lib.mkForce false;
              users.users.builder.extraGroups = [ config.users.groups.docker.name ];
              users.users.${user.username} = {
                isNormalUser = true;
                extraGroups = [ config.users.groups.docker.name ];
                openssh.authorizedKeys.keys = authorizedKeys;
              };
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
      programs.ssh.settings.linux-builder = {
        User = config.home.username;
        IdentitiesOnly = true;
        IdentityFile = config.local.ssh.identityFile;
      };
      home.sessionVariables.TESTCONTAINERS_HOST_OVERRIDE = osConfig.local.linuxBuilder.address;
    };

  # --- [NIXOS] --------------------------------------------------------------------------

  flake.modules.nixos = {

    # --- [VZ]

    vz-guest =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        inherit (config.virtualisation) rosetta vz;
        hash = builtins.hashString "sha256" config.networking.hostName;
        cache = "/nix/var/cache/rosettad";
        runtimeDirectory = "rosettad";
        runtimePath = "/run/${runtimeDirectory}";
        socket = "${cache}/uds/rosetta.sock";
      in
      {
        services.chrony = {
          enable = true;
          enableRTCTrimming = false;
          makestep = {
            threshold = 1;
            limit = -1;
          };
          extraConfig = "refclock RTC /dev/rtc0:utc poll 2";
        };
        virtualisation.vz.extraConfig.macAddress = lib.concatStringsSep ":" (
          [ "02" ] ++ map (i: builtins.substring (2 * i) 2 hash) (lib.range 0 4)
        );
        networking.useNetworkd = true;
        systemd.network.networks."99-ethernet-default-dhcp" = lib.mkIf config.networking.useDHCP {
          networkConfig.IPv6DuplicateAddressDetection = 0;
          dhcpV4Config.ClientIdentifier = "mac";
        };
        systemd.sockets.sshd-vsock = {
          overrideStrategy = "asDropin";
          socketConfig = {
            PollLimitIntervalSec = 0;
            PollLimitBurst = 0;
          };
        };
        services.openssh.hostKeys = lib.mkDefault [
          {
            path = "/etc/ssh/ssh_host_ed25519_key";
            type = "ed25519";
          }
        ];
        boot.kernelParams = lib.optionals (vz.console != "stdio") [
          "systemd.tty.term.console=linux"
          "systemd.tty.rows.console=24"
          "systemd.tty.columns.console=80"
        ];
        fileSystems."/nix" = lib.mkVMOverride {
          autoResize = true;
          options = [ "noatime" ];
        };
        services.fstrim.enable = true;
        systemd.timers.fstrim.timerConfig = {
          RandomizedDelaySec = 0;
          AccuracySec = "1s";
        };
        virtualisation.docker.daemon.settings.data-root = "/nix/var/lib/docker";
        systemd.tmpfiles.settings.vz-guest = {
          "/nix/var/lib/systemd/timers".d = { };
          "/var/lib/systemd/timers"."L+".argument = "/nix/var/lib/systemd/timers";
          ${cache}.d = { };
        };
        systemd.services.register-nix-paths.path = [ config.nix.package ];
        systemd.services.register-nix-paths.postStart = ''
          [[ $(</proc/cmdline) =~ regInfo=([^ ]*) ]] || exit 0
          regInfo=''${BASH_REMATCH[1]} stamp=/nix/var/nix/db/reg-info
          if [[ ! -e $stamp || $(<"$stamp") != "$regInfo" ]] && ${lib.getExe' config.nix.package.out "nix-store"} --verify; then
            ${lib.getExe pkgs.nh} clean all ${lib.escapeShellArgs nhCleanArgs}
            printf '%s' "$regInfo" >"$stamp"
          fi
        '';
        systemd.services.rosettad = lib.mkIf rosetta.enable {
          wantedBy = [ "multi-user.target" ];
          before = [ "nix-daemon.service" ];
          unitConfig.RequiresMountsFor = [
            rosetta.mountPoint
            "/nix"
          ];
          serviceConfig = {
            ExecStart = "${rosetta.mountPoint}/rosettad daemon ${cache}";
            RuntimeDirectory = runtimeDirectory;
            RuntimeDirectoryMode = "0755";
          };
          postStart = ''
            enable chmod ln sleep
            until [[ -S ${socket} ]]; do
              [[ -n ''${MAINPID-} ]] && kill -0 "$MAINPID" 2>/dev/null || exit 1
              sleep 0.1
            done
            chmod 0666 ${socket}
            ln -sf ${socket} ${runtimePath}/${baseNameOf socket}
          '';
        };
        nix.settings.extra-sandbox-paths = lib.optionals rosetta.enable [
          runtimePath
          (dirOf socket)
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
        powerManagement.enable = false;
        services.udev.extraRules = ''
          ACTION=="add|change", SUBSYSTEM=="block", KERNEL!="zram*", ENV{DEVTYPE}=="disk", ATTR{queue/rotational}=="0", ATTR{queue/scheduler}="none"
        '';
      };

    # --- [BARE_METAL]

    modality-bare-metal =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      lib.mkIf config.virtualisation.libvirtd.enable {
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
