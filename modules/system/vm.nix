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
          case ''${1:-} in
            -h | --help) usage; exit ;;
            --fresh-only | --reuse-layout) mode=$1; shift ;;
            *) mode=install ;;
          esac
          if (( EUID != 0 || $# > 1 )); then
            usage >&2
            exit 2
          fi
          disk=''${
            if (( $# )); then
              realpath -e -- "$1"
            else
              lsblk --nodeps --paths --noheadings --raw --output NAME --filter 'TYPE == "disk" && RO == 0'
            fi; }
          if [[ -z $disk || $disk == *$'\n'* ]]; then
            printf 'Select one writable disk with lsblk and pass its path explicitly.\n' >&2
            exit 2
          fi
          disk_type=''${ lsblk --nodeps --noheadings --raw --output TYPE,RO -- "$disk"; }
          if [[ $disk_type != "disk 0" ]]; then
            printf 'Select an entire writable disk with lsblk: %s\n' "$disk" >&2
            exit 2
          fi
          exec {install_lock}>/run/lock/install-${guest.name}.lock
          flock --nonblock "$install_lock"

          mount_root=${lib.escapeShellArg rootMountPoint}
          mounts=''${ lsblk --noheadings --raw --output MOUNTPOINTS -- "$disk"; }
          if mountpoint -q -- "$mount_root" || [[ $mounts == *[![:space:]]* ]]; then
            printf 'Unmount %s and mounted partitions of %s before installing.\n' "$mount_root" "$disk" >&2
            exit 1
          fi

          partitions=(${lib.escapeShellArgs partitions})
          signatures=''${ wipefs --noheadings --output TYPE -- "$disk"; }
          install_device=""
          trap '
            if [[ -n $install_device ]]; then rm -f -- "$install_device"; fi
            if mountpoint -q -- "$mount_root"; then umount --recursive -- "$mount_root"; fi
          ' EXIT
          contents=""
          [[ -n $signatures ]] || contents=''${ lsblk --noheadings --raw --output TYPE -- "$disk"; }
          if [[ $contents == disk ]]; then
            if [[ $mode == --reuse-layout ]]; then
              printf 'Recovery requires existing partitions on %s.\n' "$disk" >&2
              exit 1
            fi
            for part in "''${partitions[@]}"; do
              if [[ -e $part ]]; then
                printf 'Partition already exists on an attached disk: %s\n' "$part" >&2
                exit 1
              fi
            done
            ln -sT -- "$disk" ${lib.escapeShellArg device}
            install_device=${lib.escapeShellArg device}
            ${target.system.build.formatMount}/bin/disko-format-mount
          elif [[ $mode == --fresh-only ]]; then
            printf 'Unattended installation requires an empty disk: %s\n' "$disk" >&2
            exit 1
          else
            for part in "''${partitions[@]}"; do
              parent=""
              [[ ! -b $part ]] || parent=''${ lsblk --nodeps --noheadings --output PKNAME -- "$part"; }
              if [[ $parent != "''${disk##*/}" ]]; then
                printf 'Refusing to format %s with existing signatures (%s).\n' "$disk" "$signatures" >&2
                exit 1
              fi
            done
            ${target.system.build.mount}/bin/disko-mount
          fi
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
                    if ${lib.getExe install} --fresh-only >"$handoff/install.log" 2>&1; then
                      touch "$handoff/installed"
                    fi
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

  # --- [TART_INSTALLER] ------------------------------------------------------------------

  tartEnvironment = ''export TART_HOME="''${TART_HOME:-''${XDG_STATE_HOME:-$HOME/.local/state}/tart}"'';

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
          --recover)
            mode=recover
            shift
            tart get "$name" --format json | jq -e '.OS == "linux" and .State == "stopped"' >/dev/null || {
              printf 'Recovery requires %s to be a stopped Linux VM.\n' "$name" >&2
              exit 1
            }
            ;;
          --unattended)
            if (( $# != 1 )); then
              usage >&2
              exit 2
            fi
            mode=unattended
            ;;
          *) mode=manual ;;
        esac
        if [[ $mode != recover ]]; then
          # Disko needs an empty disk. Tart initializes ASIF with an APFS partition.
          tart create "$name" --linux --disk-size ${toString resources.diskGB}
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
        exec tart run ${lib.escapeShellArg name} --no-graphics --vsock-socket ${toString sshVsockPort} "$@"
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
        port="''${VZVM_SSH_PORT:-''${SANDBOX_SSH_PORT:-}}"
        ws_raw="''${VZVM_WORKSPACE:-''${SANDBOX_WORKSPACE:-}}"
        ws_ro="''${VZVM_WORKSPACE_RO:-''${SANDBOX_WORKSPACE_RO:-0}}"
        if [[ -n $port || -n $ws_raw ]]; then
          if [[ $port == auto ]]; then
            port=0
          elif [[ -n $port ]] && { [[ ! $port =~ ^[0-9]{1,5}$ ]] || (( 10#$port < 1 || 10#$port > 65535 )); }; then
            printf 'vzvm: invalid VZVM_SSH_PORT: %s\n' "$port" >&2
            exit 2
          fi
          ws=""
          # GNU realpath -e -- guards leading-dash paths; Bash loadable realpath lacks -e
          [[ -z $ws_raw ]] || ws=''${ realpath -e -- "$ws_raw"; }
          if [[ -n $ws && ! -d $ws ]]; then
            printf 'vzvm: workspace is not a directory: %s\n' "$ws" >&2
            exit 2
          fi
          if [[ -n $ws && $ws_ro != 0 && $ws_ro != 1 ]]; then
            printf 'vzvm: workspace read-only flag must be 0 or 1\n' >&2
            exit 2
          fi
          tmp=''${ mktemp "''${cfg}.XXXXXX"; }
          trap 'rm -f -- "$tmp"' EXIT
          jq --arg port "$port" --arg ws "$ws" --arg ro "$ws_ro" --argjson sshPort ${toString sshVsockPort} '
            (select($port != "") | .vsock.forwards) |=
              (map(select(.vsockPort != $sshPort)) + [{vsockPort: $sshPort, listen: "127.0.0.1:\($port | tonumber)"}])
            | (select($ws != "") | .shares) |=
              (map(select(.tag != "workspace")) + [{tag: "workspace", path: $ws, readOnly: ($ro == "1")}])
          ' "$cfg" >"$tmp"
          mv -f "$tmp" "$cfg"
          trap - EXIT
        fi
        exec ${lib.getExe hostPkgs.local.vzvm} "$cfg" "$@"
      '';
    };

  # --- [VZ_RUNNER] ----------------------------------------------------------------------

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
        if [[ ! -f $cached ]]; then
          tmp="$cached.tmp.$$"
          trap 'rm -f -- "$tmp"' EXIT
          ${import "${inputs.nixpkgs}/nixos/lib/erofs-store-image.nix" {
            hostPkgs = pkgs;
            storePaths = "${storeClosureInfo}/store-paths";
            label = "nix-store";
            destination = ''"$tmp"'';
          }}
          mv -f -- "$tmp" "$cached"
        fi
        touch -- "$cached"
        if [[ ! -f $target ]]; then
          tmp="$target.tmp.$$"
          trap 'rm -f -- "$tmp"' EXIT
          /bin/cp -c "$cached" "$tmp" 2>/dev/null || cp -- "$cached" "$tmp"
          mv -f -- "$tmp" "$target"
        fi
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
        base_cache="''${XDG_CACHE_HOME:-$HOME/.cache}/vzvm"
        cache_dir="$base_cache/stores"
        store_name=${lib.escapeShellArg storeName}
        cached="$cache_dir/$store_name"
        [[ -d $cache_dir ]] || mkdir -p "$cache_dir"

        state_dir="''${VZVM_STATE_DIR:-''${XDG_STATE_HOME:-$HOME/.local/state}/vzvm/${name}}"
        ${lib.optionalString isEphemeral ''
          ephemeral_dir=""
          if [[ -z ''${VZVM_STATE_DIR:-} && ''${VZVM_PERSIST_STATE:-''${SANDBOX_PERSIST_STATE:-0}} != 1 ]]; then
            # Keep transient images on the cache volume for APFS clones.
            runs_dir="$base_cache/runs"
            mkdir -p -- "$runs_dir"
            ephemeral_dir=''${ mktemp -d "$runs_dir/${name}.XXXXXX"; }
            state_dir="$ephemeral_dir"
          fi
        ''}
        mkdir -p -- "$state_dir"
        # The launcher and its exec'd VM retain the same open directory descriptor.
        exec {state_lock}<"$state_dir"
        /usr/bin/lockf -t 0 "$state_lock"
        export VZVM_STATE_DIR="$state_dir"
        ${lib.optionalString isEphemeral ''
          if [[ -n $ephemeral_dir ]]; then
            child=""
            cleanup() {
              trap - EXIT INT TERM
              if [[ -n $child ]] && kill -0 "$child" 2>/dev/null; then
                kill -TERM "$child" 2>/dev/null || :
                wait "$child" 2>/dev/null || :
              fi
              rm -rf -- "$ephemeral_dir"
            }
            trap cleanup EXIT
            trap 'exit 130' INT
            trap 'exit 143' TERM
          fi
        ''}
        /usr/bin/lockf -k "$cache_dir/.lock" ${prepareStoreImage} "$cached" "$state_dir/$store_name"
        shopt -s nullglob
        for old in "$state_dir"/store-*.img; do
          [[ ''${old##*/} == "$store_name" ]] || rm -f -- "$old"
        done
        ${lib.optionalString isEphemeral ''
          if [[ -n $ephemeral_dir ]]; then
            # Explicit <&0 overrides non-interactive background /dev/null redirection
            ${lib.getExe runner} "$@" <&0 &
            child=$!
            wait "$child"
            exit
          fi
        ''}
        exec ${lib.getExe runner} "$@"
      '';
    };
in
{

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  _module.args = { inherit vmLaunchers; };

  # --- [DARWIN] -------------------------------------------------------------------------

  flake.modules.darwin.linux-builder =
    { pkgs, ... }:
    let
      idleTimeout = 300;
    in
    {
      # Override darwin-builder sizes rather than virtualisation.{memorySize,diskSize} for cache hits
      nix.linux-builder = {
        enable = true;
        package = pkgs.darwin.linux-builder-vz;
        supportedFeatures = [
          "benchmark"
          "big-parallel"
          "uid-range"
        ];
        # Trim the sparse disk before idle shutdown, off the boot path.
        config.systemd.timers.fstrim.timerConfig = {
          OnStartupSec = builtins.div idleTimeout 2;
          AccuracySec = 1;
          RandomizedDelaySec = 0;
        };
        config.virtualisation = {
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
              fd --no-ignore --type f --max-depth 1 --glob --changed-before 14d 'store-*.img' "$stores" -X rm -f --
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
          default = false;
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
        config.fileSystems."/workspace" = {
          device = "workspace";
          fsType = "virtiofs";
          options = [
            "nofail"
            "x-systemd.automount"
            "x-systemd.device-timeout=2s"
          ];
        };
      };

    # --- [EFI]

    modality-vm-efi =
      { config, lib, ... }:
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
          loader = {
            efi.canTouchEfiVariables = lib.mkDefault true;
            systemd-boot.enable = true;
          };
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
        config.fileSystems."/exchange" = {
          device = "exchange";
          fsType = "virtiofs";
          options = [
            "nofail"
            "x-systemd.automount"
            "x-systemd.mount-timeout=2s"
          ];
        };

        # Use the native Parallels share daemon only under its advertised hypervisor.
        config.hardware.parallels.enable = lib.mkDefault true;
        config.services.timesyncd.enable = lib.mkIf config.hardware.parallels.enable (
          lib.mkOverride 900 true
        );
        config.systemd.services = lib.mkIf config.hardware.parallels.enable {
          systemd-timesyncd.unitConfig.ConditionVirtualization = "!parallels";
          prltoolsd.unitConfig.ConditionVirtualization = "parallels";
          prlshprint.unitConfig.ConditionVirtualization = "parallels";
        };
        config.systemd.user.services = lib.mkIf config.hardware.parallels.enable {
          prlcc.unitConfig.ConditionVirtualization = "parallels";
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
