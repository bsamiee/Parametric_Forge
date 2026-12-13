{
  config,
  inputs,
  lib,
  self,
  withSystem,
  ...
}:
let

  # --- [HOSTS] --------------------------------------------------------------------------

  # Upstream vz-vm.nix asserts this host platform.
  vzSystem = "aarch64-darwin";
  vmLaunchers.${vzSystem} = lib.genAttrs [ "vm-vz" "vm-efi" ] (_: "aarch64-linux");
  guestsFor =
    modality:
    lib.filterAttrs (
      _: host: host.class == "nixos" && lib.elem modality host.modalities
    ) config.local.hosts;
  launched = lib.filterAttrs (_: host: host.launchHost != null);
  vzHosts = launched (guestsFor "vm-vz");
  efiGuests = guestsFor "vm-efi";
  tartGuests = launched efiGuests;
  # systemd-ssh-generator listens on the guest's AF_VSOCK port 22.
  sshVsockPort = 22;

  # --- [SHARES] -------------------------------------------------------------------------

  workspaceTag = "workspace";
  virtiofs = device: {
    inherit device;
    fsType = "virtiofs";
    options = [
      "nofail"
      "x-systemd.automount"
      "x-systemd.mount-timeout=2s"
    ];
  };

  # --- [EFI_INSTALLER] ------------------------------------------------------------------

  installShare = "nixos-install";
  efiConsole = [
    "console=tty0"
    "console=hvc0"
  ];

  mkEfiInstaller =
    guest:
    let
      target = self.nixosConfigurations.${guest.name}.config;
      inherit (target.disko) rootMountPoint;
      device = target.disko.devices.disk.system.device;
      partitions = lib.mapAttrsToList (
        _: part: part.device
      ) target.disko.devices.disk.system.content.partitions;
      mountpoints = [
        "/"
        target.boot.loader.efi.efiSysMountPoint
      ];
      install = target.nixpkgs.pkgs.writeShellApplication {
        name = "install-${guest.name}";
        runtimeInputs = with target.nixpkgs.pkgs; [
          coreutils
          util-linux
          target.nix.package
          target.system.build.nixos-install
        ];
        text = ''
          usage() {
            printf 'Usage: sudo install-${guest.name} [--fresh-only|--reuse-layout] [/dev/DISK]\n'
          }
          refuse() {
            printf '%s\n' "$2" >&2
            exit "$1"
          }
          case ''${1:-} in
            -h | --help) usage; exit ;;
            --fresh-only | --reuse-layout) mode=$1; shift ;;
            *) mode=install ;;
          esac
          if (( EUID != 0 || $# > 1 )); then
            usage >&2
            exit 2
          fi
          disk=''${ case $# in
            1) realpath -e -- "$1" ;;
            0) lsblk --nodeps --paths --noheadings --raw --output NAME --filter 'TYPE == "disk" && RO == 0' ;;
          esac; }
          [[ -n $disk && $disk != *$'\n'* ]] || refuse 2 'Select one writable disk with lsblk and pass its path explicitly.'
          disk_type=''${ lsblk --nodeps --noheadings --raw --output TYPE,RO -- "$disk"; }
          [[ $disk_type == 'disk 0' ]] || refuse 2 "Select an entire writable disk with lsblk: $disk"
          exec {install_lock}>/run/lock/install-${guest.name}.lock
          flock --nonblock "$install_lock"

          mount_root=${lib.escapeShellArg rootMountPoint}
          mounts=''${ lsblk --noheadings --raw --output MOUNTPOINTS -- "$disk"; }
          if mountpoint -q -- "$mount_root" || [[ $mounts == *[![:space:]]* ]]; then
            refuse 1 "Unmount $mount_root and mounted partitions of $disk before installing."
          fi

          partitions=(${lib.escapeShellArgs partitions})
          install_device=
          trap '
            if mountpoint -q -- "$mount_root"; then umount --recursive -- "$mount_root"; fi
            if [[ -n $install_device ]]; then rm -f -- "$install_device"; fi
          ' EXIT
          signatures=''${ wipefs --noheadings --output TYPE -- "$disk"; }
          contents=''${ lsblk --noheadings --raw --output TYPE -- "$disk"; }
          if [[ -z $signatures && $contents == disk ]]; then
            [[ $mode != --reuse-layout ]] || refuse 1 "Recovery requires existing partitions on $disk."
            for part in "''${partitions[@]}"; do
              [[ ! -e $part ]] || refuse 1 "Partition already exists on an attached disk: $part"
            done
            ln -sT -- "$disk" ${lib.escapeShellArg device}
            install_device=${lib.escapeShellArg device}
            ${target.system.build.formatMount}/bin/disko-format-mount
          else
            [[ $mode != --fresh-only ]] || refuse 1 "Unattended installation requires an empty disk: $disk"
            for part in "''${partitions[@]}"; do
              [[ -b $part ]] || refuse 1 "Expected partition $part is missing from $disk."
              parent=''${ lsblk --nodeps --noheadings --raw --output PKNAME -- "$part"; }
              [[ $parent == "''${disk##*/}" ]] || refuse 1 "Partition $part does not belong to $disk."
            done
            ${target.system.build.mount}/bin/disko-mount
          fi
          ${lib.concatMapStringsSep "\n" (mountpoint: ''
            findmnt --mountpoint "$mount_root"${lib.escapeShellArg (lib.removeSuffix "/" mountpoint)} \
              --source ${lib.escapeShellArg target.fileSystems.${mountpoint}.device} >/dev/null \
              || refuse 1 "Expected $disk to back the ${mountpoint} filesystem."
          '') mountpoints}
          nixos-install --root "$mount_root" --no-channel-copy --no-root-password --system ${target.system.build.toplevel}
        '';
      };
      installer = inputs.nixpkgs.lib.nixosSystem {
        modules = [
          (
            { lib, modulesPath, ... }:
            {
              nixpkgs.hostPlatform = guest.system;
              image.modules.iso-installer = {
                imports = [ (modulesPath + "/installer/cd-dvd/installation-cd-minimal.nix") ];
                isoImage.edition = lib.mkForce guest.name;
                system.installer.channel.enable = false;
                boot.kernelModules = [ "virtiofs" ];
                boot.kernelParams = efiConsole;
                environment.systemPackages = [ install ];
                systemd.services."install-${guest.name}" = {
                  description = "Install ${guest.name} on a newly created VM disk";
                  wantedBy = [ "multi-user.target" ];
                  serviceConfig = {
                    Type = "oneshot";
                    RuntimeDirectory = installShare;
                    RuntimeDirectoryMode = "0700";
                  };
                  path = [ target.nixpkgs.pkgs.util-linux ];
                  script = ''
                    handoff="''${RUNTIME_DIRECTORY:?}"
                    mount -t virtiofs -o nosuid,nodev,noexec ${installShare} "$handoff" 2>/dev/null || exit 0
                    trap 'umount -- "$handoff"' EXIT
                    [[ -f $handoff/request ]] || exit 0
                    ${lib.getExe install} --fresh-only >"$handoff/install.log" 2>&1 && touch "$handoff/installed"
                    systemctl poweroff --no-block
                  '';
                };
                services.openssh.settings = {
                  PasswordAuthentication = false;
                  KbdInteractiveAuthentication = false;
                };
                users.users.nixos.openssh.authorizedKeys.keys =
                  target.users.users.${guest.user}.openssh.authorizedKeys.keys;
              };
            }
          )
        ];
      };
    in
    installer.config.system.build.images.iso-installer;

  # --- [TART] ----------------------------------------------------------------------------

  tartEnvironment = ''export TART_HOME="''${TART_HOME:-''${XDG_STATE_HOME:-$HOME/.local/state}/tart}"'';

  # Tart locks individual operations. Hold one lease across the managed create, set and run.
  tartLaunchLock = ''
    /bin/mkdir -p -- "$TART_HOME"
    exec {launch_lock}>>"$TART_HOME/.launch-$name.lock"
    /usr/bin/lockf -t 0 "$launch_lock"
  '';

  # --- [TART_INSTALLER] ------------------------------------------------------------------

  mkTartInstaller =
    pkgs: guest:
    let
      inherit (guest) name;
      image = self.packages.${guest.system}."${name}-iso";
      resources = self.nixosConfigurations.${name}.config.local.vm.tart;
    in
    pkgs.writeShellApplication {
      name = "install-${name}";
      runtimeInputs = [
        pkgs.coreutils
        pkgs.jq
        pkgs.local.tart
      ];
      meta.description = "Provision the ${name} EFI guest from its NixOS installer";
      text = ''
        ${tartEnvironment}
        name=${lib.escapeShellArg name}
        iso=${lib.escapeShellArg "${image}/${image.passthru.filePath}:ro"}
        usage() {
          printf 'Usage: install-%s [--unattended | --recover [Tart run options] | Tart run options]\n' "$name"
        }
        case ''${1:-} in
          -h | --help) usage; exit ;;
          --recover) mode=recover; shift ;;
          --unattended)
            if (( $# != 1 )); then
              usage >&2
              exit 2
            fi
            mode=unattended
            ;;
          *) mode=manual ;;
        esac
        ${tartLaunchLock}
        if [[ $mode == recover ]]; then
          tart get "$name" --format json | jq -e '.OS == "linux" and .State == "stopped"' >/dev/null || {
            printf 'Recovery requires %s to be a stopped Linux VM.\n' "$name" >&2
            exit 1
          }
        else
          # A fresh Disko install needs a blank disk. Tart initializes ASIF with an APFS partition.
          tart create "$name" --linux --disk-format raw --disk-size ${toString resources.diskGB}
          tart set "$name" --cpu ${toString resources.cpus} --memory ${toString resources.memoryMiB}
        fi
        if [[ $mode == unattended ]]; then
          handoff=''${ mktemp -d; }
          trap 'rm -rf -- "$handoff"' EXIT
          touch "$handoff/request"
          tart_status=0
          timeout --foreground --signal=USR2 --kill-after=30s 30m tart run "$name" --no-graphics \
            --dir "$handoff:tag=${installShare}" --disk "$iso" || tart_status=$?
          if [[ -f $handoff/install.log ]]; then cat -- "$handoff/install.log"; fi
          if (( tart_status != 0 )) || [[ ! -f $handoff/installed ]]; then
            printf 'Installation did not complete. Use install-%s --recover for the installer console.\n' "$name" >&2
            exit "$(( tart_status ? tart_status : 1 ))"
          fi
          printf 'Installed %s. Boot with nix run .#vm-%s.\n' "$name" "$name"
          exit
        fi
        if [[ $mode == recover ]]; then
          printf 'Select the attached ISO in the EFI boot menu.\n' >&2
        fi
        printf 'At the installer console run: sudo install-%s\n' "$name" >&2
        exec tart run "$name" --disk "$iso" "$@"
      '';
    };

  # --- [TART_RUNNER] ---------------------------------------------------------------------

  mkTartRunner =
    pkgs: name:
    pkgs.writeShellApplication {
      name = "vm-${name}";
      runtimeInputs = [ pkgs.local.tart ];
      meta.description = "Run the installed ${name} VM without a window";
      text = ''
        ${tartEnvironment}
        name=${lib.escapeShellArg name}
        args=(run "$name" --no-graphics --vsock-socket ${toString sshVsockPort} "$@")
        case ''${1:-} in -h | --help) exec tart "''${args[@]}" ;; esac
        ${tartLaunchLock}
        exec tart "''${args[@]}"
      '';
    };

  # --- [VZ_WRAPPER] ---------------------------------------------------------------------

  mkVzvmWrapper =
    hostPkgs:
    hostPkgs.writeShellApplication {
      name = "vzvm";
      runtimeInputs = [
        hostPkgs.coreutils
        hostPkgs.jq
      ];
      text = ''
        cfg=$1
        shift
        port="''${VZVM_SSH_PORT:-}"
        workspace="''${VZVM_WORKSPACE:-}"
        read_only="''${VZVM_WORKSPACE_RO:-0}"
        [[ -n $port || -n $workspace ]] || exec ${lib.getExe hostPkgs.local.vzvm} "$cfg" "$@"
        case $port in
          auto) port=0 ;;
          "") ;;
          *) [[ $port =~ ^[0-9]{1,5}$ ]] && (( 10#$port >= 1 && 10#$port <= 65535 )) || {
            printf 'vzvm: invalid VZVM_SSH_PORT: %s\n' "$port" >&2
            exit 2
          } ;;
        esac
        if [[ -n $workspace ]]; then
          workspace=''${ ${hostPkgs.coreutils}/bin/realpath -e -- "$workspace"; }
          if [[ ! -d $workspace ]]; then
            printf 'vzvm: workspace is not a directory: %s\n' "$workspace" >&2
            exit 2
          fi
          if [[ $read_only != 0 && $read_only != 1 ]]; then
            printf 'vzvm: workspace read-only flag must be 0 or 1\n' >&2
            exit 2
          fi
        fi
        tmp=''${ mktemp "''${cfg}.XXXXXX"; }
        trap 'rm -f -- "$tmp"' EXIT
        jq --arg port "$port" --arg ws "$workspace" --arg ro "$read_only" \
          --arg tag ${lib.escapeShellArg workspaceTag} --argjson sshPort ${toString sshVsockPort} '
          (select($port != "") | .vsock.forwards) |=
            (map(select(.vsockPort != $sshPort)) + [{vsockPort: $sshPort, listen: "127.0.0.1:\($port | tonumber)"}])
          | (select($ws != "") | .shares) |=
            (map(select(.tag != $tag)) + [{tag: $tag, path: $ws, readOnly: ($ro == "1")}])
        ' "$cfg" >"$tmp"
        mv -fT -- "$tmp" "$cfg"
        trap - EXIT
        exec ${lib.getExe hostPkgs.local.vzvm} "$cfg" "$@"
      '';
    };

  # --- [VZ_RUNNER] ----------------------------------------------------------------------

  vzStoreFile = "^store-[0-9abcdfghijklmnpqrsvwxyz]{32}[.]img([.]tmp([.].*)?)?$";
  mkVzRunner =
    pkgs: name:
    let
      vmCfg = self.nixosConfigurations.${name}.config;
      runner = vmCfg.system.build.vm;
      inherit
        (import "${inputs.nixpkgs}/nixos/lib/store-registration-info.nix" {
          hostPkgs = pkgs;
          rootPaths = vmCfg.virtualisation.additionalPaths;
        })
        regInfo
        ;
      storeClosureInfo = pkgs.closureInfo {
        rootPaths = [
          vmCfg.system.build.toplevel
          regInfo
        ];
      };
      storeName = "store-${lib.head (lib.splitString "-" (baseNameOf (toString storeClosureInfo)))}.img";
      prepareStoreImage = pkgs.writeShellScript "prepare-vz-store" ''
        set -eu
        cached=$1
        target=$2
        tmp=
        trap '[[ -z $tmp ]] || rm -f -- "$tmp"' EXIT
        if [[ ! -f $cached ]]; then
          tmp="$cached.tmp.$$"
          ${import "${inputs.nixpkgs}/nixos/lib/erofs-store-image.nix" {
            hostPkgs = pkgs;
            storePaths = "${storeClosureInfo}/store-paths";
            label = "nix-store";
            destination = ''"$tmp"'';
          }}
          mv -fT -- "$tmp" "$cached"
        fi
        touch -- "$cached"
        [[ ! -f $target ]] || exit 0
        tmp="$target.tmp.$$"
        /bin/cp -c "$cached" "$tmp" 2>/dev/null || cp -- "$cached" "$tmp"
        mv -fT -- "$tmp" "$target"
      '';
      isEphemeral = vmCfg.virtualisation.vz.diskImage == null;
    in
    pkgs.writeShellApplication {
      name = runner.meta.mainProgram;
      runtimeInputs = [ pkgs.coreutils ];
      passthru.vzStoreImageName = storeName;
      # Zero-IFD parity guard fails build if upstream vz-vm.nix changes its storeImageName formula
      derivationArgs.postCheck = ''
        ${pkgs.gnugrep}/bin/grep -qF ${lib.escapeShellArg storeName} ${lib.getExe runner}
      '';
      meta = {
        description = "Run the ${name} Virtualization.framework VM";
        hydraPlatforms = [ ];
      };
      text = ''
        launch() {
          local state_dir=$1 state_lock old
          shift
          [[ $state_dir == /* ]] || state_dir="$PWD/$state_dir"
          mkdir -p -- "$state_dir/tmp" "$cache_dir"
          # The exec'd VM retains the directory lease used by the cleaner.
          exec {state_lock}<"$state_dir"
          /usr/bin/lockf -t 0 "$state_lock"
          export VZVM_STATE_DIR="$state_dir" TMPDIR="$state_dir/tmp"
          /usr/bin/lockf -k "$cache_dir/.lock" ${prepareStoreImage} "$cache_dir/$store_name" "$state_dir/$store_name"
          shopt -s nullglob
          for old in "$state_dir"/store-*.img*; do
            [[ ''${old##*/} != "$store_name" && ''${old##*/} =~ $store_pattern ]] || continue
            rm -f -- "$old"
          done
          exec ${lib.getExe runner} "$@"
        }

        umask 077
        base_cache="''${XDG_CACHE_HOME:-$HOME/.cache}/vzvm"
        cache_dir="$base_cache/stores"
        store_name=${lib.escapeShellArg storeName}
        store_pattern=${lib.escapeShellArg vzStoreFile}
        state_dir="''${VZVM_STATE_DIR:-''${XDG_STATE_HOME:-$HOME/.local/state}/vzvm/${name}}"
        ${lib.optionalString isEphemeral ''
          if [[ -z ''${VZVM_STATE_DIR:-} && ''${VZVM_PERSIST_STATE:-0} != 1 ]]; then
            runs_dir="$base_cache/runs"
            mkdir -p -- "$runs_dir"
            state_dir=''${ mktemp -d "$runs_dir/${name}.XXXXXX"; }
            trap 'rm -rf -- "$state_dir"' EXIT
            trap '
              trap "" HUP INT TERM
              if [[ -n ''${!:-} ]]; then
                kill -TERM "$!" 2>/dev/null || :
                wait "$!" 2>/dev/null || :
              fi
              exit "$((128 + BASH_TRAPSIG))"
            ' HUP INT TERM
            # Explicit <&0 overrides non-interactive background /dev/null redirection
            launch "$state_dir" "$@" <&0 &
            wait "$!"
            exit
          fi
        ''}
        launch "$state_dir" "$@"
      '';
    };
in
{

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  _module.args = { inherit vmLaunchers; };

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
      idleTimeout = 300;
    in
    {
      # Override darwin-builder sizes rather than virtualisation.{memorySize,diskSize} for cache hits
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
        ];
        config =
          { config, pkgs, ... }:
          {
            nix.package = lib.mkDefault pkgs.nixVersions.latest;
            nix.settings = {
              max-jobs = lib.mkDefault linux-builder.maxJobs;
              cores = lib.mkDefault (lib.max 1 (builtins.div config.virtualisation.cores linux-builder.maxJobs));
            };
            # Trim the sparse disk before idle shutdown, off the boot path.
            systemd.timers.fstrim.timerConfig = {
              OnStartupSec = builtins.div idleTimeout 2;
              AccuracySec = 1;
              RandomizedDelaySec = 0;
            };
            virtualisation = {
              cores = 4;
              darwin-builder = {
                memorySize = 8192;
                # A cold workstation build exhausted 30 GiB and collected inputs still in use.
                diskSize = 64 * 1024;
              };
              vz = {
                inherit idleTimeout;
                rosetta.enable = false;
              };
            };
          };
      };
    };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.darwin =
    { config, lib, ... }:
    {
      # The VM directory identifies the guest even when DHCP still returns a previous lease.
      programs.ssh.settings = lib.mapAttrs (name: guest: {
        User = guest.sshUser;
        CanonicalizeHostname = "no";
        ConnectTimeout = 20;
        ProxyCommand = ''/usr/bin/nc -U "''${TART_HOME:-${config.home.sessionVariables.TART_HOME}}/vms/${name}/vsock-${toString sshVsockPort}.sock"'';
      }) (lib.filterAttrs (_: guest: guest.launchHost == config.local.host.name) tartGuests);

      local.redeploy.cleaners.vzvm = lib.mkIf (vzHosts != { }) {
        tier = "fast";
        command = ''
          stores=${lib.escapeShellArg "${config.xdg.cacheHome}/vzvm/stores"}
          runs=${lib.escapeShellArg "${config.xdg.cacheHome}/vzvm/runs"}
          if [[ -d $stores ]]; then
            /usr/bin/lockf -k "$stores/.lock" \
              fd --no-ignore --type f --max-depth 1 --changed-before 14d \
                ${lib.escapeShellArg vzStoreFile} "$stores" -X rm -f --
          fi
          if [[ -d $runs ]]; then
            # The runner holds the directory lock until shutdown. Skip busy guests.
            fd --no-ignore --type d --max-depth 1 --changed-before 1d --print0 . "$runs" |
              while IFS= read -r -d "" run; do
                /usr/bin/lockf -kns -t 0 "$run" rm -rf -- "$run" || (( $? == 75 )) || [[ ! -d $run ]]
              done
          fi
        '';
      };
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
        hostPkgs = withSystem vzSystem ({ pkgs, ... }: pkgs);
        sshPort = config.local.host.sshPort or null;
      in
      {
        imports = [ (modulesPath + "/virtualisation/vz-vm.nix") ];

        # --- [OPTIONS]

        options.local.vm.ephemeral = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Run with null data disk and tmpfs writable store overlay.";
        };

        # --- [VIRTUALISATION]

        config.virtualisation = {
          host.pkgs = hostPkgs;
          writableStoreUseTmpfs = lib.mkDefault config.local.vm.ephemeral;
          vz = {
            package = mkVzvmWrapper hostPkgs;
            rosetta.enable = lib.mkDefault false;
            diskImage = lib.mkIf config.local.vm.ephemeral (lib.mkDefault null);
            forwardPorts = lib.optional (sshPort != null) {
              host.port = sshPort;
              guest.port = sshVsockPort;
            };
          };
        };
        config.fileSystems."/${workspaceTag}" = virtiofs workspaceTag;
      };

    # --- [EFI]

    modality-vm-efi =
      { config, lib, ... }:
      let
        parallelsOnly.unitConfig.ConditionVirtualization = "parallels";
      in
      {
        imports = [ inputs.disko.nixosModules.disko ];

        # --- [OPTIONS]

        options.local.vm.tart = lib.genAttrs [ "cpus" "memoryMiB" "diskGB" ] (
          _:
          lib.mkOption {
            type = lib.types.ints.positive;
          }
        );

        # --- [DISKO]

        config.disko.devices.disk.system = {
          device = "/dev/${config.networking.hostName}-install-disk";
          type = "disk";
          content = {
            type = "gpt";
            partitions = {
              esp = {
                label = "${config.networking.hostName}-esp";
                size = "2G";
                type = "EF00";
                content = {
                  type = "filesystem";
                  format = "vfat";
                  mountpoint = "/boot";
                };
              };
              root = {
                label = "${config.networking.hostName}-root";
                size = "100%";
                content = {
                  type = "filesystem";
                  format = "ext4";
                  mountpoint = "/";
                };
              };
            };
          };
        };

        # --- [BOOT]

        config.boot = {
          growPartition = lib.mkDefault true;
          kernelParams = efiConsole;
          # Install the EFI fallback loader so the disk boots with fresh firmware state.
          loader.systemd-boot.enable = true;
          initrd.availableKernelModules = [
            "ahci"
            "nvme"
            "sd_mod"
            "virtio_blk"
            "virtio_console"
            "virtio_pci"
            "virtio_scsi"
            "virtiofs"
          ];
        };

        # --- [FILESYSTEMS]

        config.fileSystems."/".autoResize = lib.mkDefault config.boot.growPartition;
        config.fileSystems."/exchange" = virtiofs "exchange";

        # The QEMU agent starts only when the host supplies its named virtio port.
        config.services.qemuGuest.enable = lib.mkDefault true;

        # Keep time sync available in the same EFI image on non-Parallels hypervisors.
        config.hardware.parallels.enable = lib.mkDefault true;
        config.services.timesyncd.enable = lib.mkIf config.hardware.parallels.enable (
          lib.mkOverride 99 true
        );
        config.systemd = lib.mkIf config.hardware.parallels.enable {
          services = lib.genAttrs [ "prltoolsd" "prlshprint" ] (_: parallelsOnly) // {
            systemd-timesyncd.unitConfig.ConditionVirtualization = "!parallels";
          };
          user.services.prlcc = parallelsOnly;
        };
      };

    # --- [PARALLELS]

    modality-vm-parallels =
      { lib, ... }:
      {
        # Locked prl-tools is 100% userspace FUSE3 and kernel-independent
        hardware.parallels.enable = true;
        boot.loader.systemd-boot.consoleMode = lib.mkDefault "0";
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
        system.nixos-init.enable = true;
        system.etc.overlay = {
          enable = true;
          mutable = false;
        };
        services.userborn = {
          enable = true;
          importLegacyState = false;
        };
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
        # Leave vz.idleTimeout unset so ephemeral interactive VMs exit cleanly on poweroff
        virtualisation = {
          cores = lib.mkDefault 4;
          memorySize = lib.mkDefault 8192;
        };
      };

    # --- [BARE_METAL]

    # Merges with modules/system/hardware.nix modality-bare-metal via flake-parts deferredModule
    modality-bare-metal =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        inherit (lib)
          mkEnableOption
          mkIf
          mkOption
          types
          ;
        inherit (config.local) host;
        cfg = config.local.virtualisation;
      in
      {

        # --- [OPTIONS]

        options.local.virtualisation = {
          libvirt = {
            enable = mkEnableOption "QEMU/KVM via libvirtd";
            bridgeInterface = mkOption {
              type = types.nullOr types.str;
              default = null;
            };
            swtpm = mkOption {
              type = types.bool;
              default = true;
            };
          };
          vfio = {
            enable = mkEnableOption "IOMMU and VFIO PCI passthrough";
            pciIds = mkOption {
              type = types.listOf (types.strMatching "[[:xdigit:]]{4}:[[:xdigit:]]{4}");
              default = [ ];
            };
            cpuVendor = mkOption {
              type = types.nullOr (
                types.enum [
                  "intel"
                  "amd"
                ]
              );
              default =
                let
                  vendors = {
                    GenuineIntel = "intel";
                    AuthenticAMD = "amd";
                  };
                  cpu = lib.findFirst (cpu: vendors ? "${cpu.vendor_name or ""}") { } (
                    config.hardware.facter.report.hardware.cpu or [ ]
                  );
                in
                vendors."${cpu.vendor_name or ""}" or null;
            };
          };
        };

        config = lib.mkMerge [

          # --- [LIBVIRT]

          (mkIf cfg.libvirt.enable {
            # OVMF ships inside qemu_kvm and firewallBackend auto-tracks networking.nftables.enable
            virtualisation.libvirtd = {
              enable = true;
              onBoot = "ignore";
              onShutdown = "shutdown";
              allowedBridges = mkIf (cfg.libvirt.bridgeInterface != null) [
                "virbr0"
                cfg.libvirt.bridgeInterface
              ];
              qemu = {
                package = pkgs.qemu_kvm;
                runAsRoot = false;
                swtpm.enable = cfg.libvirt.swtpm;
                vhostUserPackages = [ pkgs.virtiofsd ];
              };
            };
            programs.virt-manager.enable = mkIf (lib.elem "workstation" host.roles) true;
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

          (mkIf cfg.vfio.enable {
            assertions = [
              {
                assertion = pkgs.stdenv.hostPlatform.isx86_64 && cfg.vfio.cpuVendor != null;
                message = "VFIO requires a supported x86_64 CPU vendor from Facter or local.virtualisation.vfio.cpuVendor.";
              }
            ];
            # Linux 6.18+ enables AMD-Vi by default; only Intel requires intel_iommu=on
            boot.kernelParams =
              lib.optional (cfg.vfio.cpuVendor == "intel") "intel_iommu=on"
              ++ [ "iommu=pt" ]
              ++ lib.optional (cfg.vfio.pciIds != [ ]) "vfio-pci.ids=${lib.concatStringsSep "," cfg.vfio.pciIds}";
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

  # Pure composable systemd-nspawn builder with zero cost when config.containers is empty
  flake.lib.mkNspawnContainer =
    {
      name,
      privateUsers ? "pick",
      bindMounts ? { },
      networkVeth ? true,
      ephemeral ? true,
      extraConfig ? { },
    }:
    { config, pkgs, ... }:
    {
      containers.${name} = {
        inherit ephemeral privateUsers;
        privateNetwork = networkVeth;
        config = {
          imports = [ extraConfig ];
          nixpkgs.pkgs = pkgs;
          system.stateVersion = lib.mkDefault config.system.stateVersion;
        };
      }
      // lib.optionalAttrs (bindMounts != { }) { inherit bindMounts; };
    };

  perSystem =
    { pkgs, system, ... }:
    {
      packages = lib.mapAttrs' (name: guest: lib.nameValuePair "${name}-iso" (mkEfiInstaller guest)) (
        lib.filterAttrs (_: guest: guest.system == system) efiGuests
      );
      local.apps = lib.mkIf (system == vzSystem) (
        lib.mapAttrs' (name: _: lib.nameValuePair "vm-${name}" (mkVzRunner pkgs name)) vzHosts
        // lib.concatMapAttrs (name: guest: {
          "install-${name}" = mkTartInstaller pkgs guest;
          "vm-${name}" = mkTartRunner pkgs name;
        }) tartGuests
      );
    };
}
