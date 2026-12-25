{
  flake.modules.nixos = {
    base =
      { lib, pkgs, ... }:
      let
        inherit (pkgs.bashInteractive) shellPath;
        socketBufferMax = 16 * 1024 * 1024;
        openFiles.DefaultLimitNOFILE = "65536:524288";
      in
      {

        # --- [KERNEL] -------------------------------------------------------------------

        boot.kernelPackages = pkgs.linuxPackages_latest;
        boot.kernelParams = [ "sysctl.vm.mem_profiling=never" ];
        boot.kernel.sysctl = {
          "fs.inotify.max_queued_events" = 32768;
          "kernel.yama.ptrace_scope" = 0;
          "net.ipv4.tcp_congestion_control" = "bbr";
          "net.core.rmem_max" = socketBufferMax;
          "net.core.wmem_max" = socketBufferMax;
          "net.ipv4.tcp_rmem" = "4096 131072 ${toString socketBufferMax}";
          "net.ipv4.tcp_wmem" = "4096 16384 ${toString socketBufferMax}";
          "net.ipv4.tcp_slow_start_after_idle" = 0;
          "net.ipv4.tcp_fastopen" = 3;
          "net.ipv4.tcp_mtu_probing" = 1;
          "vm.page-cluster" = 0;
          "vm.swappiness" = 180;
          "vm.watermark_boost_factor" = 0;
          "vm.watermark_scale_factor" = 125;
        };
        systemd.settings.Manager = openFiles;
        systemd.user.settings.Manager = openFiles;

        # --- [MEMORY] -------------------------------------------------------------------

        systemd.oomd = {
          enableRootSlice = true;
          enableSystemSlice = true;
          enableUserSlices = true;
          settings.OOM.DefaultMemoryPressureDurationSec = "20s";
        };
        systemd.slices."-".sliceConfig.ManagedOOMSwap = "kill";
        zramSwap = {
          enable = true;
          memoryPercent = 100;
        };

        # --- [INIT_AND_USERS] -----------------------------------------------------------

        system.nixos-init.enable = true;
        system.etc.overlay.enable = true;
        services.userborn = {
          enable = true;
          importLegacyState = false;
        };

        # --- [JOURNAL_AND_COREDUMPS] ----------------------------------------------------

        services.journald.settings.Journal = {
          SystemMaxUse = lib.mkDefault "500M";
          MaxRetentionSec = lib.mkDefault "1month";
        };
        systemd.coredump.settings.Coredump = {
          MaxUse = lib.mkDefault "512M";
          ExternalSizeMax = lib.mkDefault "256M";
        };

        # --- [COMPAT_AND_XDG] -----------------------------------------------------------

        environment.etc.NIXOS = {
          text = "";
          mode = "0444";
        };
        environment.etc."tmpfiles.d/credstore.conf".text = "";
        systemd.tmpfiles.settings.bash.${shellPath}.L.argument = "/run/current-system/sw${shellPath}";
        xdg.directories.enable = true;
        programs.nix-ld.enable = true;
      };

    # --- [AGENT_HOST] -------------------------------------------------------------------

    role-agent-host =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        inherit (config.users.users.${config.local.user.username}) uid;
        inherit (config.local.host) threads;
        session.MemoryLow = "2G";
        reserve = lib.optionalAttrs (threads != null) {
          AllowedCPUs =
            let
              cores = threads / 2;
              kept = cores - lib.max 1 (cores / 8);
            in
            lib.concatMapStringsSep "," (first: "${toString first}-${toString (first + kept - 1)}") [
              0
              cores
            ];
        };
        dropin = settings: settings // { overrideStrategy = "asDropin"; };
      in
      {

        # --- [BROWSERS]

        boot.kernel.sysctl."net.ipv6.conf.default.addr_gen_mode" = 1;
        programs.nix-ld.libraries =
          let
            inherit (pkgs.playwright-driver.components) chromium chromium-headless-shell firefox;
            dependencies = lib.closePropagation (
              chromium.buildInputs
              ++ chromium-headless-shell.buildInputs
              ++ firefox.buildInputs
              ++ firefox.runtimeDependencies
            );
          in
          map (package: package.lib or package.out or package) dependencies
          ++ [
            pkgs.ffmpeg.lib
            pkgs.pipewire
            pkgs.vulkan-loader
          ];
        environment.sessionVariables.PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS = "1";
        fonts = {
          fontconfig.enable = true;
          enableDefaultPackages = true;
        };

        # --- [MEMORY_AND_CPU]

        systemd = {
          slices = {
            user.sliceConfig = session;
            "user-${toString uid}" = dropin { sliceConfig = session // reserve; };
            batch.sliceConfig = reserve;
          };
          services."user@${toString uid}" = dropin {
            serviceConfig = session // {
              OOMScoreAdjust = -900;
            };
          };
          user = {
            settings.Manager.DefaultOOMScoreAdjust = 200;
            slices.app.sliceConfig = session;
            units."init.scope" = dropin { text = lib.generators.toINI { } { Scope.MemoryLow = "256M"; }; };
          };
        };
      };
  };
}
