{
  flake.modules.nixos.role-workstation =
    { config, lib, ... }:
    let
      inherit (lib) mkDefault;
    in
    {

      # --- [KERNEL_AND_MEMORY] ----------------------------------------------------------

      boot = {
        kernel.sysctl = {
          "net.core.default_qdisc" = mkDefault "cake";
          "kernel.yama.ptrace_scope" = mkDefault 0;
        };
        # zswap needs a backing swap device; zram covers hosts without one
        zswap.enable = mkDefault (config.swapDevices != [ ] || config.boot.zswap.dynamicSwap);
      };

      # --- [DESKTOP_RUNTIME] ------------------------------------------------------------

      security.rtkit.enable = mkDefault true;

      services = {
        envfs.enable = mkDefault true;
        pipewire = {
          enable = mkDefault true;
          alsa.enable = mkDefault true;
          pulse.enable = mkDefault true;
        };
        resolved.settings.Resolve.DNSOverTLS = mkDefault "opportunistic";
      };
      # FUSE wrapper /run/wrappers/bin/fusermount3 serves on-demand rclone mount on Linux workstations
      programs.fuse.enable = mkDefault true;
      systemd.network.wait-online.enable = mkDefault false;
      nix.daemonCPUSchedPolicy = mkDefault "idle";
    };
}
