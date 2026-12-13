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
                    # Compression and discard are filesystem-wide; noatime applies to each mount.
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
            nix_mount = set(machine.succeed("findmnt -no OPTIONS --mountpoint /nix").strip().split(","))
            assert "compress=zstd:1" in nix_mount
            assert "discard" not in {option.partition("=")[0] for option in nix_mount}
            machine.succeed("grep -qx 1 /sys/fs/btrfs/*/allocation/data/dynamic_reclaim")
            machine.fail("touch /etc/.immutable-probe")
            machine.succeed("${lib.getExe config.local.systemd.securityAudit}")
            machine.succeed("nixos-version")
            sshd = set(machine.succeed("sshd -T").lower().splitlines())
            assert {"passwordauthentication no", "kbdinteractiveauthentication no"} <= sshd
            machine.succeed("systemctl is-active systemd-resolved.service && test -L /etc/resolv.conf")
            machine.succeed("oomctl && systemctl is-active systemd-oomd.service")
            networkd = set(machine.succeed("cat /etc/systemd/networkd.conf").splitlines())
            assert {f"ManageForeign{kind}=false" for kind in ("RoutingPolicyRules", "Routes", "NextHops")} <= networkd
            machine.succeed("test -s /etc/systemd/dns-delegate.d/tailscale.dns-delegate")
            machine.succeed("findmnt -no FSTYPE,OPTIONS /run/secrets | grep -qE '^tmpfs .*noswap'")
            machine.succeed("systemctl is-active nix-daemon.socket")
            machine.succeed("nix --version")
            ${lib.optionalString pg.enable ''
              def sql(database, statement):
                  return shlex.join(${builtins.toJSON psql} + ["-d", database, "-v", "ON_ERROR_STOP=1", "-c", statement])

              machine.wait_for_unit("postgresql.target")
              ${lib.optionalString config.local.postgresql.nocow ''
                machine.succeed(${builtins.toJSON "findmnt -no FSTYPE --target ${pgDir} | grep -qx btrfs"})
                machine.succeed(${builtins.toJSON "lsattr -d ${pgDir} | cut -d' ' -f1 | grep -q C"})
              ''}
              for db in ("postgres", "template1"):
                  machine.succeed(sql(db, "SELECT count(*) FROM pg_stat_statements"))
              assert not machine.succeed(sql("postgres", "SHOW listen_addresses")).strip()
              machine.succeed("test \"$(cat /proc/$(systemctl show -p MainPID --value postgresql.service)/oom_score_adj)\" = -900")
              machine.succeed(sql("postgres", "COPY (SELECT 1) TO PROGRAM 'grep -qx 0 /proc/self/oom_score_adj'"))
            ''}
            id1 = machine.succeed("cat /etc/machine-id").strip()
            assert len(id1) == 32 and int(id1, 16) != 0, f"invalid machine-id: {id1!r}"
            machine.wait_until_succeeds("cmp -s /etc/machine-id /var/lib/nixos/machine-id")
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
      let
        baud = "115200";
      in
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
            serial --unit=0 --speed=${baud}
            terminal_input serial console
            terminal_output serial console
          '';
        };
        disko.devices.disk.main.device = "/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi0";
        # The install test boots SeaBIOS like the provider, and the defaults above let its VM drop EFI
        disko.tests = {
          efi = false;
          extraChecks = ''
            machine.fail("systemctl is-enabled fstrim.timer")
          '';
        };
        # The panel's browser terminal reads tty0 and its serial log ttyS0, the last console owning /dev/console
        boot.kernelParams = [
          "console=tty0"
          "console=ttyS0,${baud}n8"
        ];

        networking.nameservers = [
          "153.92.2.6"
          "1.1.1.1"
          "8.8.4.4"
        ];
      };
  };
}
