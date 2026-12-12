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

  # Upstream vz-vm.nix asserts this host platform
  vzSystem = "aarch64-darwin";
  vzHosts = lib.filterAttrs (
    _: h: h.class == "nixos" && lib.elem "vm-vz" h.modalities
  ) config.local.hosts;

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
        enable -f mktemp mktemp
        enable -f rm rm
        cfg=$1
        shift
        port="''${VZVM_SSH_PORT:-''${SANDBOX_SSH_PORT:-}}"
        ws_raw="''${VZVM_WORKSPACE:-''${SANDBOX_WORKSPACE:-}}"
        ws_ro="''${VZVM_WORKSPACE_RO:-''${SANDBOX_WORKSPACE_RO:-0}}"
        if [[ -n $port || -n $ws_raw ]]; then
          if [[ -n $port ]] && { [[ $port != +([0-9]) ]] || (( port < 1 || port > 65535 )); }; then
            printf 'vzvm: invalid VZVM_SSH_PORT: %s\n' "$port" >&2
            exit 2
          fi
          ws=""
          if [[ -n $ws_raw ]]; then
            # GNU realpath -e -- guards leading-dash paths; Bash loadable realpath lacks -e
            ws=''${ realpath -e -- "$ws_raw"; }
          fi
          tmp=''${ mktemp "''${cfg}.XXXXXX"; }
          trap 'rm -f -- "''${tmp:-}"' EXIT
          jq --arg port "$port" --arg ws "$ws" --arg ro "$ws_ro" '
            (if $port != "" then
              .vsock.forwards |= map(if .vsockPort == 22 then .listen = "127.0.0.1:\($port)" else . end)
            else . end)
            | (if $ws != "" then
                .shares = ((.shares // []) | map(select(.tag != "workspace"))) + [{ tag: "workspace", path: $ws, readOnly: ($ro == "1") }]
              else . end)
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
      buildStoreImage = pkgs.writeShellScript "build-vz-store" ''
        set -eu
        target=$1
        [ -f "$target" ] && exit 0
        tmp="$target.tmp.$$"
        trap 'rm -f "$tmp"' EXIT
        ${import "${inputs.nixpkgs}/nixos/lib/erofs-store-image.nix" {
          hostPkgs = pkgs;
          storePaths = "${storeClosureInfo}/store-paths";
          label = "nix-store";
          destination = ''"$tmp"'';
        }}
        mv -f "$tmp" "$target"
        trap - EXIT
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
        enable -f mktemp mktemp
        enable -f rm rm
        base_cache="''${XDG_CACHE_HOME:-$HOME/.cache}/vzvm"
        cache_dir="$base_cache/stores"
        store_name=${lib.escapeShellArg storeName}
        cached="$cache_dir/$store_name"
        [[ -d $cache_dir ]] || mkdir -p "$cache_dir"

        ${
          if isEphemeral then
            ''
              runs_dir="$base_cache/runs"
              ephemeral_dir=""
              if [[ -n ''${VZVM_STATE_DIR:-} ]]; then
                state_dir="$VZVM_STATE_DIR"
                [[ -d $state_dir ]] || mkdir -p "$state_dir"
              elif [[ ''${VZVM_PERSIST_STATE:-''${SANDBOX_PERSIST_STATE:-0}} != 1 ]]; then
                # Same APFS volume as cache_dir guarantees 0-byte clonefile(2) via /bin/cp -c
                [[ -d $runs_dir ]] || mkdir -p "$runs_dir"
                ephemeral_dir=''${ mktemp -d "$runs_dir/${name}.XXXXXX"; }
                state_dir="$ephemeral_dir"
              else
                state_dir="''${XDG_STATE_HOME:-$HOME/.local/state}/vzvm/${name}"
                [[ -d $state_dir ]] || mkdir -p "$state_dir"
              fi
            ''
          else
            ''
              state_dir="''${VZVM_STATE_DIR:-''${XDG_STATE_HOME:-$HOME/.local/state}/vzvm/${name}}"
              [[ -d $state_dir ]] || mkdir -p "$state_dir"
            ''
        }

        if [[ ''${VZVM_SSH_PORT:-''${SANDBOX_SSH_PORT:-}} == auto ]]; then
          VZVM_SSH_PORT=''${ /usr/bin/perl -MSocket -e 'socket(my $s,PF_INET,SOCK_STREAM,0) or die $!; bind($s,pack_sockaddr_in(0,inet_aton("127.0.0.1"))) or die $!; print((unpack_sockaddr_in(getsockname($s)))[0])'; }
          SANDBOX_SSH_PORT=$VZVM_SSH_PORT
          export VZVM_SSH_PORT SANDBOX_SSH_PORT
          printf 'vzvm(%s): ssh on 127.0.0.1:%s\n' ${lib.escapeShellArg name} "$VZVM_SSH_PORT" >&2
        fi

        target="$state_dir/$store_name"
        if [[ ! -f $cached ]]; then
          # -k keeps the lockfile inode intact so concurrent launches serialize on one inode
          /usr/bin/lockf -k "$cache_dir/.lock" ${buildStoreImage} "$cached"
        fi
        touch "$cached"
        if [[ ! -f $target ]]; then
          /bin/cp -c "$cached" "$target" 2>/dev/null || /bin/cp "$cached" "$target"
          shopt -s nullglob
          for old in "$state_dir"/store-*.img; do
            [[ ''${old##*/} == "$store_name" ]] || rm -f -- "$old"
          done
          shopt -u nullglob
        fi

        export VZVM_STATE_DIR="$state_dir"
        ${lib.optionalString isEphemeral ''
          if [[ -n $ephemeral_dir ]]; then
            child=""
            cleanup() {
              trap - EXIT INT TERM
              if [[ -n $child ]] && kill -0 "$child" 2>/dev/null; then
                kill -TERM "$child" 2>/dev/null || true
                wait "$child" 2>/dev/null || true
              fi
              rm -rf -- "$ephemeral_dir"
            }
            trap cleanup EXIT INT TERM
            # Explicit <&0 overrides non-interactive background /dev/null redirection
            ${lib.getExe runner} "$@" <&0 &
            child=$!
            rc=0
            wait "$child" || rc=$?
            cleanup
            exit "$rc"
          fi
        ''}
        exec ${lib.getExe runner} "$@"
      '';
    };
in
{

  # --- [DARWIN] -------------------------------------------------------------------------

  flake.modules.darwin.linux-builder =
    { pkgs, ... }:
    {
      # Override darwin-builder sizes rather than virtualisation.{memorySize,diskSize} for cache hits
      nix.linux-builder = {
        enable = true;
        package = pkgs.darwin.linux-builder-vz;
        systems = [
          "aarch64-linux"
          "x86_64-linux"
        ];
        supportedFeatures = [
          "kvm"
          "nixos-test"
          "benchmark"
          "big-parallel"
          "uid-range"
          "devnet"
        ];
        config.virtualisation = {
          cores = 4;
          darwin-builder = {
            memorySize = 8192;
            diskSize = 30720;
          };
          vz = {
            idleTimeout = 300;
            nestedVirtualization = true;
          };
        };
      };
    };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.darwin =
    { config, lib, ... }:
    lib.mkIf (vzHosts != { }) {
      local.redeploy.cleaners.vzvm = {
        tier = "fast";
        unlessRunning = "vzvm";
        # Preserve stores/.lock so concurrent /usr/bin/lockf -k launches serialize on one inode
        command = ''
          vz_cache=${lib.escapeShellArg "${config.xdg.cacheHome}/vzvm"}
          if [[ -d "$vz_cache/stores" ]]; then
            fd --no-ignore --type f --glob 'store-*.img' --changed-before 14d . "$vz_cache/stores" -X rm -f || :
          fi
          if [[ -d "$vz_cache/runs" ]]; then
            fd --hidden --no-ignore --type f --changed-before 1d . "$vz_cache/runs" -X rm -f || :
            fd --hidden --no-ignore --type d --type e . "$vz_cache/runs" -X rmdir 2>/dev/null || :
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
        inherit (config.local.vm) sshPort;
      in
      {
        imports = [ (modulesPath + "/virtualisation/vz-vm.nix") ];

        # --- [OPTIONS]

        options.local.vm = {
          sshPort = lib.mkOption {
            type = lib.types.nullOr lib.types.port;
            default = config.local.host.sshPort;
          };
          ephemeral = lib.mkOption {
            type = lib.types.bool;
            default = false;
            description = "Run with null data disk and tmpfs writable store overlay.";
          };
        };

        # --- [VIRTUALISATION]

        config.virtualisation = {
          host.pkgs = hostPkgs;
          writableStoreUseTmpfs = lib.mkDefault config.local.vm.ephemeral;
          vz = {
            package = mkVzvmWrapper hostPkgs;
            nestedVirtualization = lib.mkDefault true;
            diskImage = lib.mkIf config.local.vm.ephemeral (lib.mkDefault null);
            forwardPorts = lib.optional (sshPort != null) {
              host.port = sshPort;
              guest.port = lib.head config.services.openssh.ports;
            };
          };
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
        local.vm.ephemeral = lib.mkDefault true;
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
        fileSystems."/workspace" = {
          device = "workspace";
          fsType = "virtiofs";
          options = [
            "nofail"
            "x-systemd.automount"
            "x-systemd.device-timeout=2s"
          ];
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
              type = types.enum [
                "intel"
                "amd"
              ];
              default =
                if
                  lib.any (c: (c.vendor_name or "") == "GenuineIntel") (
                    config.hardware.facter.report.hardware.cpu or [ ]
                  )
                then
                  "intel"
                else
                  "amd";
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
            security.pam.loginLimits = [
              {
                domain = "@kvm";
                type = "soft";
                item = "memlock";
                value = "unlimited";
              }
              {
                domain = "@kvm";
                type = "hard";
                item = "memlock";
                value = "unlimited";
              }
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
    lib.mkIf (system == vzSystem) {
      local.apps = lib.mapAttrs' (name: _: lib.nameValuePair "vm-${name}" (mkVzRunner pkgs name)) vzHosts;
    };
}
