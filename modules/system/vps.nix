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
            local.postgresql.profile = "minimal";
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
            ${lib.optionalString config.services.postgresql.enable ''
              machine.wait_for_unit("postgresql.target")
              machine.succeed("lsattr -d ${config.services.postgresql.dataDir} | cut -d' ' -f1 | grep -q C")
              machine.succeed("su -s /bin/sh postgres -c 'psql -At' <<<'SHOW io_method' | grep -qx io_uring")
              machine.succeed("su -s /bin/sh postgres -c 'psql -At' <<<'SHOW data_checksums' | grep -qx on")
              machine.succeed("su -s /bin/sh postgres -c 'psql -At' <<<'SHOW wal_compression' | grep -qx zstd")
              machine.succeed("su -s /bin/sh postgres -c 'psql -At' <<<'SHOW jit' | grep -qx off")
              machine.succeed("test -z \"$(su -s /bin/sh postgres -c 'psql -At' <<<'SHOW listen_addresses')\"")
              machine.succeed("su -s /bin/sh postgres -c 'psql -d postgres -At' <<<\"SELECT extname FROM pg_extension WHERE extname='pg_stat_statements'\" | grep -qx pg_stat_statements")
              machine.succeed("su -s /bin/sh postgres -c 'psql -d template1 -At' <<<\"SELECT extname FROM pg_extension WHERE extname='pg_stat_statements'\" | grep -qx pg_stat_statements")
              ${
                let
                  dbs = config.services.postgresql.ensureDatabases;
                  role = lib.findFirst (d: config.users.users ? ${d}) (lib.elemAt dbs 0) dbs;
                  otherDb = lib.findFirst (d: d != role) (lib.elemAt dbs 1) dbs;
                in
                lib.optionalString (lib.length dbs >= 2) ''
                  machine.fail("su -s /bin/sh ${role} -c 'psql -d ${otherDb} -At' <<<'SELECT 1'")
                ''
              }
              machine.succeed("test \"$(cat /proc/$(systemctl show -p MainPID --value postgresql.service)/oom_score_adj)\" = -900")
              machine.succeed("su -s /bin/sh postgres -c 'psql -At' <<<\"COPY (SELECT 1) TO PROGRAM 'grep -qx 0 /proc/self/oom_score_adj'\"")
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
