{
  flake.modules.nixos.role-server =
    {
      config,
      lib,
      modulesPath,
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
      cfg = config.local.server;
      ed25519Key = lib.findFirst (key: key.type == "ed25519") null config.services.openssh.hostKeys;

      # --- [PANIC_SYSCTL] ---------------------------------------------------------------

      panicConf = pkgs.writeText "99-panic-hardening.conf" ''
        kernel.panic_on_oops = 1
        kernel.softlockup_panic = 1
        -kernel.hardlockup_panic = 1
        kernel.panic = 1
      '';
    in
    {
      imports = [ (modulesPath + "/profiles/minimal.nix") ];

      # --- [OPTIONS] --------------------------------------------------------------------

      options.local.server = {
        persistMachineId = mkOption {
          type = types.enum [
            "bind-mount"
            "firmware"
            "ephemeral"
          ];
          default = "bind-mount";
        };
        elevation = mkOption {
          type = types.enum [
            "run0"
            "sudo-rs"
          ];
          default = "run0";
        };
      };

      # --- [IMMUTABLE_INIT] -------------------------------------------------------------

      config = {
        system.nixos-init.enable = true;
        system.etc.overlay = {
          enable = true;
          mutable = false;
        };
        system.disableInstallerTools = true;
        system.tools.nixos-version.enable = true;
        services.userborn = {
          enable = true;
          importLegacyState = false;
        };
        users.mutableUsers = false;

        # --- [SWITCH_CHECKS] ------------------------------------------------------------

        system.preSwitchChecks = {
          update-diff = ''
            if [[ -e /run/current-system ]]; then
              current=''${ ${lib.getExe' pkgs.coreutils "readlink"} -f /run/current-system; }
              incoming=''${ ${lib.getExe' pkgs.coreutils "readlink"} -f "$1"; }
              if [[ $current != "$incoming" ]]; then
                ${lib.getExe pkgs.dix} diff "$current" "$incoming" || true
              fi
            fi
          '';
          sshHostKeyPresent = lib.mkIf (config.services.openssh.enable && ed25519Key != null) ''
            if [[ -e /run/booted-system && ! -s ${lib.escapeShellArg ed25519Key.path} ]]; then
              printf 'error: %s missing; aborting switch to prevent sshd lockout\n' ${lib.escapeShellArg ed25519Key.path} >&2
              exit 1
            fi
          '';
        };
        # Block accidental cross-host deploys cleanly without hanging non-interactive deploy-rs
        system.switch.inhibitors.hostName = config.networking.hostName;

        # --- [MACHINE_ID] ---------------------------------------------------------------

        boot.kernelParams = [
          "panic=10"
        ]
        ++ lib.optional (cfg.persistMachineId == "firmware") "systemd.machine_id=firmware";

        # /sysroot tmpfiles run in systemd-tmpfiles-setup-sysroot.service (after initrd-fs.target, before initrd.target)
        boot.initrd.systemd = mkIf (cfg.persistMachineId == "bind-mount") {
          tmpfiles.settings."10-machine-id" = {
            "/sysroot/var/lib/nixos".d = {
              mode = "0755";
              user = "root";
              group = "root";
            };
            "/sysroot/var/lib/nixos/machine-id".f = {
              mode = "0644";
              user = "root";
              group = "root";
              argument = "uninitialized\n";
            };
          };
          mounts = [
            {
              what = "/sysroot/var/lib/nixos/machine-id";
              where = "/sysroot/etc/machine-id";
              type = "none";
              options = "bind";
              requires = [
                "sysroot-etc.mount"
                "systemd-tmpfiles-setup-sysroot.service"
              ];
              after = [
                "sysroot-etc.mount"
                "systemd-tmpfiles-setup-sysroot.service"
              ];
              requiredBy = [ "initrd.target" ];
              before = [
                "initrd.target"
                "initrd-switch-root.target"
              ];
              unitConfig = {
                DefaultDependencies = false;
                RequiresMountsFor = [
                  "/sysroot/var/lib/nixos"
                  "/sysroot/etc"
                ];
              };
            }
          ];
        };

        # --- [PRIVILEGE_ESCALATION] -----------------------------------------------------

        security = {
          sudo.enable = false;
          run0 = mkIf (cfg.elevation == "run0") {
            enable = true;
            wheelNeedsPassword = false;
            sudo-shim.enable = true;
          };
          sudo-rs = mkIf (cfg.elevation == "sudo-rs") {
            enable = true;
            wheelNeedsPassword = false;
            execWheelOnly = true;
          };
        };

        # --- [HEADLESS_AND_TOOLING] -----------------------------------------------------

        fonts.fontconfig.enable = false;
        xdg.menus.enable = false;
        time.timeZone = mkDefault "UTC";
        virtualisation.vmVariant.virtualisation.graphics = mkDefault false;
        programs.starship.enable = true;
        environment.systemPackages = with pkgs; [
          bat
          bottom
          dua
          eza
          fd
          gitMinimal
          jq
          ripgrep
        ];

        # --- [KERNEL_AND_NETWORK] -------------------------------------------------------

        boot.kernelModules = [
          "softdog"
          "tcp_bbr"
        ];
        boot.tmp.cleanOnBoot = true;
        boot.loader = {
          systemd-boot.configurationLimit = mkDefault 5;
          grub.configurationLimit = mkDefault 5;
        };
        # RPF stays delegated to networking.firewall.checkReversePath (default "loose", Tailscale-safe)
        boot.kernel.sysctl = lib.mapAttrs (_: lib.mkOverride 900) {
          "net.core.default_qdisc" = "fq";
          "net.ipv4.tcp_congestion_control" = "bbr";
          # Overrides sysctl.nix:114 mkDefault 1
          "kernel.kptr_restrict" = 2;
          # Overrides systemd 50-default.conf (16) on headless VPS
          "kernel.sysrq" = 0;
          # Admin-only ptrace (kernel default is 1)
          "kernel.yama.ptrace_scope" = 2;
          "kernel.unprivileged_bpf_disabled" = 1;
          "net.core.bpf_jit_harden" = 2;
          # Tightens 50-default.conf (1)
          "fs.protected_fifos" = 2;
          "fs.protected_regular" = 2;
          # Overrides 50-coredump.conf (2) on zero-coredump servers
          "fs.suid_dumpable" = 0;
          "dev.tty.ldisc_autoload" = 0;
          "net.ipv4.conf.all.accept_redirects" = 0;
          "net.ipv4.conf.default.accept_redirects" = 0;
          "net.ipv4.conf.all.secure_redirects" = 0;
          "net.ipv4.conf.default.secure_redirects" = 0;
          "net.ipv6.conf.all.accept_redirects" = 0;
          "net.ipv6.conf.default.accept_redirects" = 0;
          "net.ipv4.conf.all.send_redirects" = 0;
          "net.ipv4.conf.default.send_redirects" = 0;
          "net.ipv4.tcp_rfc1337" = 1;
        };

        services.resolved.settings.Resolve = {
          LLMNR = false;
          MulticastDNS = false;
        };

        systemd = {
          enableEmergencyMode = false;
          network.wait-online = {
            anyInterface = true;
            timeout = 15;
          };
          sleep.settings.Sleep = {
            AllowSuspend = "no";
            AllowHibernation = "no";
          };
          coredump.settings.Coredump = {
            Storage = lib.mkOverride 900 "none";
            ProcessSizeMax = lib.mkOverride 900 0;
          };
          settings.Manager = {
            RuntimeWatchdogSec = mkDefault "30s";
            RebootWatchdogSec = mkDefault "30s";
            KExecWatchdogSec = mkDefault "1m";
          };
          services.panic-hardening-arm = {
            description = "Arm production kernel panic sysctls after boot stabilizes";
            serviceConfig = {
              Type = "oneshot";
              ExecStart = "${config.systemd.package}/lib/systemd/systemd-sysctl ${panicConf}";
            };
          };
          timers.panic-hardening-arm = {
            wantedBy = [ "timers.target" ];
            timerConfig.OnBootSec = "5m";
          };
        };
      };
    };
}
