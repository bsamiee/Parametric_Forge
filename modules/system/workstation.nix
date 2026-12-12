{
  flake.modules.nixos.role-workstation =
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
      cfg = config.local.workstation;
    in
    {

      # --- [OPTIONS] --------------------------------------------------------------------

      options.local.workstation = {
        useBbr3Kernel = mkOption {
          type = types.bool;
          default = false;
        };
        # Auto-select zswap whenever physical or file swapDevices exist; diskless hosts stay on zramSwap
        useZswap = mkOption {
          type = types.bool;
          default = config.swapDevices != [ ];
        };
        scheduler = mkOption {
          type = types.nullOr (
            types.enum [
              "scx_lavd"
              "scx_bpfland"
              "scx_rusty"
              "scx_flash"
              "scx_cosmos"
            ]
          );
          default = null;
        };
        schedulerMode = mkOption {
          type = types.enum [
            "Auto"
            "Gaming"
            "PowerSave"
            "LowLatency"
            "Server"
          ];
          default = "Auto";
        };
        elevation = mkOption {
          type = types.enum [
            "sudo-rs"
            "run0"
          ];
          default = "sudo-rs";
        };
      };

      # --- [ASSERTIONS] -----------------------------------------------------------------

      config = {
        assertions = [
          {
            assertion = !(cfg.useBbr3Kernel && pkgs.stdenv.hostPlatform.isAarch64);
            message = "local.workstation.useBbr3Kernel (linuxPackages_xanmod_latest) is unsupported on aarch64-linux";
          }
          {
            assertion =
              (cfg.scheduler != null)
              -> (
                (config.boot.kernel.sysctl."net.core.bpf_jit_enable" or 1) != 0
                && (config.boot.kernel.sysctl."net.core.bpf_jit_enable" or true) != false
              );
            message = "local.workstation.scheduler requires net.core.bpf_jit_enable != 0/false (sched_ext uses eBPF JIT)";
          }
        ];

        # --- [KERNEL_AND_MEMORY] --------------------------------------------------------

        boot = {
          kernelPackages = mkIf cfg.useBbr3Kernel (mkDefault pkgs.linuxPackages_xanmod_latest);
          kernelModules = [
            "tcp_bbr"
            "sch_cake"
          ];
          kernel.sysctl = {
            "net.core.default_qdisc" = mkDefault "cake";
            "net.ipv4.tcp_congestion_control" = mkDefault "bbr";
            "kernel.yama.ptrace_scope" = mkDefault 0;
          };
          zswap.enable = mkIf cfg.useZswap (mkDefault true);
        };
        zramSwap.enable = mkIf cfg.useZswap (lib.mkOverride 900 false);

        # --- [PRIVILEGE_ESCALATION] -----------------------------------------------------

        security = {
          sudo.enable = false;
          sudo-rs = mkIf (cfg.elevation == "sudo-rs") {
            enable = true;
            wheelNeedsPassword = false;
            execWheelOnly = true;
          };
          run0 = mkIf (cfg.elevation == "run0") {
            enable = true;
            wheelNeedsPassword = false;
            persistentAuth.enable = true;
            sudo-shim.enable = true;
          };
          rtkit.enable = mkDefault true;
        };

        # --- [SCHEDULER_AND_DESKTOP_RUNTIME] --------------------------------------------

        services = {
          scx-loader = mkIf (cfg.scheduler != null) {
            enable = true;
            config = {
              default_sched = cfg.scheduler;
            }
            // lib.optionalAttrs (cfg.schedulerMode != "Auto") {
              default_mode = cfg.schedulerMode;
            };
          };
          envfs.enable = mkDefault true;
          pipewire = {
            enable = mkDefault true;
            alsa.enable = mkDefault true;
            pulse.enable = mkDefault true;
          };
          resolved.settings.Resolve.DNSOverTLS = mkDefault "opportunistic";
        };
        # Provides /run/wrappers/bin/fusermount3 for on-demand rclone-mount on Linux workstations
        programs.fuse.enable = mkDefault true;
        systemd.network.wait-online.enable = mkDefault false;
        nix.daemonCPUSchedPolicy = mkDefault "idle";
      };
    };
}
