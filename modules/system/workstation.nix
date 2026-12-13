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
      bpfJit = config.boot.kernel.sysctl."net.core.bpf_jit_enable" or true;
    in
    {

      # --- [OPTIONS] --------------------------------------------------------------------

      options.local.workstation = {
        useBbr3Kernel = mkOption {
          type = types.bool;
          default = false;
        };
        useZswap = mkOption {
          type = types.bool;
          default = config.swapDevices != [ ] || config.boot.zswap.dynamicSwap;
          defaultText = lib.literalExpression "config.swapDevices != [ ] || config.boot.zswap.dynamicSwap";
        };
        scheduler = mkOption {
          type = types.nullOr types.nonEmptyStr;
          default = null;
          description = "Default sched_ext scheduler supplied by services.scx-loader.schedsPackages.";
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
              config.services.scx-loader.enable
              -> !(lib.elem bpfJit [
                false
                0
                "0"
              ]);
            message = "services.scx-loader requires the kernel's eBPF JIT to be enabled";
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
          scx-loader = {
            enable = mkIf (cfg.scheduler != null) (mkDefault true);
            config = {
              default_sched = mkIf (cfg.scheduler != null) (mkDefault cfg.scheduler);
              default_mode = mkIf (cfg.schedulerMode != "Auto") (mkDefault cfg.schedulerMode);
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
