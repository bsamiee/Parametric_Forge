{
  aspects,
  inputs,
  ...
}:
{
  flake.modules.nixos = {

    # --- [VPS] --------------------------------------------------------------------------

    modality-vps =
      { config, lib, ... }:
      let
        pg = config.services.postgresql;
        pgDir = lib.escapeShellArg pg.dataDir;
        inherit (config.local.postgresql) socket;
        psql = [
          "runuser"
          "-u"
          config.systemd.services.postgresql-setup.serviceConfig.User
          "--"
          "psql"
          "-XAtw"
          "-U"
          pg.superUser
          "-p"
          (toString pg.settings.port)
        ]
        ++ lib.optionals (socket != null) [
          "-h"
          socket
        ];
      in
      {
        imports = [
          aspects.nixos.secrets
          aspects.nixos.tailscale
          inputs.disko.nixosModules.disko
        ];

        # --- [DISKO]

        # The provider module names the whole disk, by stable id since virtio-scsi and virtio-blk name it differently
        disko.devices = {
          disk.main = {
            type = "disk";
            content = {
              type = "gpt";
              partitions = {
                bios = {
                  size = "1M";
                  type = "EF02";
                };
                esp = {
                  size = "512M";
                  type = "EF00";
                  content = {
                    type = "filesystem";
                    format = "vfat";
                    mountpoint = "/boot";
                    mountOptions = [ "umask=0077" ];
                  };
                };
                root = {
                  size = "100%";
                  content = {
                    type = "btrfs";
                    extraArgs = [ "-f" ];
                    # btrfs applies compress, noatime, and nodiscard filesystem-wide from the first mount
                    subvolumes =
                      lib.mapAttrs
                        (_: mountpoint: {
                          inherit mountpoint;
                          mountOptions = [
                            "compress=zstd:1"
                            "noatime"
                            "nodiscard"
                          ];
                        })
                        {
                          "@root" = "/";
                          "@home" = "/home";
                          "@nix" = "/nix";
                          "@log" = "/var/log";
                        };
                  };
                };
              };
            };
          };
        };
        disko.tests = {
          extraConfig = lib.mkIf config.services.postgresql.enable {
            local.postgresql.tunedForRamMB = lib.mkForce 512;
          };
          extraChecks = ''
            machine.succeed("findmnt -no OPTIONS /nix | grep -q 'compress=zstd:1'")
            machine.fail("findmnt -no OPTIONS /nix | grep -qE '(^|,)discard(=|,|$)'")
            machine.succeed("grep -qx 1 /sys/fs/btrfs/*/allocation/data/dynamic_reclaim")
            machine.fail("systemctl is-enabled fstrim.timer")
            machine.fail("touch /etc/.immutable-probe")
            machine.succeed("${lib.getExe config.local.systemd.securityAudit}")
            machine.succeed("nixos-version")
            machine.succeed("sshd -T | grep -iqx 'passwordauthentication no'")
            machine.succeed("sshd -T | grep -iqx 'kbdinteractiveauthentication no'")
            machine.succeed("systemctl is-active systemd-resolved.service && test -L /etc/resolv.conf")
            machine.succeed("oomctl && systemctl is-active systemd-oomd.service")
            machine.succeed("grep -qx 'ManageForeignRoutingPolicyRules=false' /etc/systemd/networkd.conf")
            machine.succeed("grep -qx 'ManageForeignRoutes=false' /etc/systemd/networkd.conf")
            machine.succeed("grep -qx 'ManageForeignNextHops=false' /etc/systemd/networkd.conf")
            machine.succeed("test -s /etc/systemd/dns-delegate.d/tailscale.dns-delegate")
            machine.succeed("findmnt -no FSTYPE,OPTIONS /run/secrets | grep -qE '^tmpfs .*noswap'")
            machine.succeed("systemctl is-active nix-daemon.socket")
            machine.succeed("nix --version")
            ${lib.optionalString pg.enable ''
              def sql(database, statement):
                  return shlex.join(${builtins.toJSON psql} + ["-d", database, "-v", "ON_ERROR_STOP=1", "-c", statement])

              machine.wait_for_unit("postgresql.target")
              ${lib.optionalString config.local.postgresql.nocow ''
                machine.succeed("findmnt -no FSTYPE --target ${pgDir} | grep -qx btrfs")
                machine.succeed("lsattr -d ${pgDir} | cut -d' ' -f1 | grep -q C")
              ''}
              for db in ("postgres", "template1"):
                  machine.succeed(sql(db, "SELECT count(*) FROM pg_stat_statements"))
              assert not machine.succeed(sql("postgres", "SHOW listen_addresses")).strip()
              machine.succeed("test \"$(cat /proc/$(systemctl show -p MainPID --value postgresql.service)/oom_score_adj)\" = -900")
              machine.succeed(sql("postgres", "COPY (SELECT 1) TO PROGRAM 'grep -qx 0 /proc/self/oom_score_adj'"))
            ''}
            id1 = machine.succeed("cat /etc/machine-id").strip()
            assert len(id1) == 32 and id1 != "uninitialized", f"invalid machine-id: {id1!r}"
            assert machine.succeed("cat /var/lib/nixos/machine-id").strip() == id1
            machine.shutdown()
            machine.start()
            machine.wait_for_unit("local-fs.target")
            assert machine.succeed("cat /etc/machine-id").strip() == id1
          '';
        };
      };

    # --- [HOSTINGER] --------------------------------------------------------------------

    modality-vps-hostinger =
      { lib, pkgs, ... }:
      {
        imports = [ aspects.nixos.modality-vm-qemu ];

        # Hostinger qemu-guest-agent owns TRIM; disable host fstrim.timer and supply guest-agent runtime tools
        services.fstrim.enable = false;
        systemd.services.qemu-guest-agent.path = [
          pkgs.shadow
          pkgs.util-linux
          pkgs.procps
        ];

        # SeaBIOS boots the EF02 partition, and the removable EFI copy survives a firmware switch to OVMF
        boot.loader.grub = {
          enable = lib.mkDefault true;
          efiSupport = lib.mkDefault true;
          efiInstallAsRemovable = lib.mkDefault true;
          extraConfig = ''
            serial --unit=0 --speed=115200
            terminal_input serial console
            terminal_output serial console
          '';
        };
        disko.devices.disk.main.device = "/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi0";
        # The install test boots SeaBIOS like the provider, and the defaults above let its VM drop EFI
        disko.tests.efi = false;
        # The panel's browser terminal reads tty0 and its serial log ttyS0, the last console owning /dev/console
        boot.kernelParams = [
          "console=tty0"
          "console=ttyS0,115200n8"
        ];

        networking.nameservers = [
          "153.92.2.6"
          "1.1.1.1"
          "8.8.4.4"
        ];
      };
  };
}
