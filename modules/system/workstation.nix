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
      programs.fuse.enable = mkDefault true;
      systemd.network.wait-online.enable = mkDefault false;
      nix.daemonCPUSchedPolicy = mkDefault "idle";
    };
}
