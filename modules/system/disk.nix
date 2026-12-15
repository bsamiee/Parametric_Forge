{
  config,
  inputs,
  lib,
  mkDerived,
  ...
}:
let
  inherit (config.local.secrets) refs;
  item = name: suffix: "${lib.toUpper name}_${suffix}";
  # Initrd sshd answers unlock prompts on its own port, so clients keep a separate known-hosts entry
  initrdSshPort = 2222;
  # Disk key reaches a waiting initrd over sshd, pinned to the public half of the 1Password initrd host key, both read in one op inject
  diskUnlock =
    name: host:
    let
      port = toString initrdSshPort;
      # ASCII form feed between op inject bundle values, since op strips other control characters
      separator = builtins.fromJSON ''"\u000c"'';
      tpl = "{{ ${refs.${item name "DISK_KEY"}.ref} }}${separator}{{ ${
        refs.${item name "INITRD_SSH_HOST_KEY"}.ref
      } }}${separator}";
    in
    lib.concatStringsSep " && " [
      "mapfile -d $'\\f' -t _du < <(printf ${lib.escapeShellArg tpl} | op inject)"
      "wait \"$!\""
      "known=$(printf '%s\\n' \"\${_du[1]}\" | ssh-keygen -y -f /dev/stdin)"
      "printf '%s' \"\${_du[0]}\" | ssh -p ${port} -o StrictHostKeyChecking=yes -o UserKnownHostsFile=<(printf '[%s]:%s %s\\n' ${host.address} ${port} \"$known\") root@${host.address} luks-unlock"
    ];
in
{

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  _module.args = { inherit diskUnlock; };

  # --- [DEFINITIONS] --------------------------------------------------------------------

  # Encrypted rows read their disk key and initrd host key from 1Password
  local.secrets.refs =
    config.local.hosts
    |> lib.filterAttrs (_: host: host.encrypted)
    |> lib.concatMapAttrs (
      name: _: {
        ${item name "DISK_KEY"}.field = "password";
        ${item name "INITRD_SSH_HOST_KEY"} = { };
      }
    );

  # --- [NIXOS] --------------------------------------------------------------------------

  # Whole-disk GPT layout nixos-anywhere partitions, LUKS-wrapped on encrypted rows that unlock through Clevis in the initrd
  flake.modules.nixos.disko =
    {
      config,
      lib,
      options,
      pkgs,
      ...
    }:
    let
      inherit (config.local) host;
      inherit (config.local.site) hosts network;
      cfg = config.local.disk;
      tangPort = lib.head options.services.tang.listenStream.default;
      bracket =
        address: { "true" = "[${address}]"; }.${lib.boolToString (lib.hasInfix ":" address)} or address;
      reachable = removeAttrs hosts [ host.name ] |> lib.filterAttrs (_: peer: peer.uplink != null);
      tangServers = lib.filterAttrs (_: peer: lib.elem "server" peer.roles) reachable;
      tangClients = lib.filterAttrs (_: peer: peer.encrypted) reachable;
      # Initrd reaches each server over its public uplink, so every pin names an address
      tangPins = lib.concatLists (
        lib.mapAttrsToList (
          name: peer:
          map (address: {
            inherit name;
            url = "http://${bracket address}:${tangPort}";
          }) peer.addresses
        ) tangServers
      );
      root = config.disko.devices.disk.main.content.partitions.root.device;

      # --- [LUKS_BIND]

      # Any one pin unlocks, tpm2 joins where the machine exposes one, and a policy no pin can satisfy refuses to encrypt
      luksBind = pkgs.writeShellApplication {
        name = "luks-bind";
        runtimeInputs = [
          pkgs.clevis
          pkgs.jq
        ];
        # Slot list reads current when an sss binding already has the policy's shape, else names every stale sss slot
        text = ''
          set -Eeuo pipefail
          shopt -s array_expand_once inherit_errexit lastpipe nullglob varredir_close
          device=$1 key=$2
          tpm=false
          [[ ! -e /dev/tpmrm0 ]] || tpm=true
          policy=''${ jq -cn --arg device "$device" --arg dir "$3" --argjson tpm "$tpm" --argjson pins ${lib.escapeShellArg (builtins.toJSON tangPins)} '
            {t: 1, pins: ([(select($tpm) | {tpm2: {}}), (select($pins != []) | {tang: [$pins[] | {url, adv: "\($dir)/\(.name).jws"}]})] | add // {})}
            | (select(.pins == {}) | "luks-bind: no tang server and no TPM can unlock \($device)\n" | halt_error(1)), .'; }
          mapfile -t stale < <(clevis luks list -d "$device" | jq -nRr --argjson policy "$policy" '
            def shape: {tpm2: (.pins | has("tpm2")), tang: ([.pins.tang[]?.url] | sort)};
            [inputs | capture("^(?<slot>[0-9]+): sss \u0027(?<cfg>.*)\u0027$") | .cfg |= fromjson]
            | (select(any(.[]; .cfg | shape == ($policy | shape))) | "current") // .[].slot')
          wait "$!"
          [[ ''${stale[0]-} != current ]] || exit 0
          clevis luks bind -y -d "$device" -k "$key" sss "$policy"
          for slot in "''${stale[@]}"; do clevis luks unbind -f -d "$device" -s "$slot"; done
        '';
      };

      # --- [LAYOUT]

      btrfs = {
        type = "btrfs";
        extraArgs = [ "-f" ];
        # Compression and discard are filesystem-wide, weekly fstrim replaces online discard, and noatime applies to each mount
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
      luks = {
        type = "luks";
        name = "root";
        passwordFile = cfg.keyFile;
        # Discards pass through for the weekly fstrim, and SSD queues skip dm-crypt's workqueues
        settings = {
          allowDiscards = true;
          bypassWorkqueues = true;
        };
        postCreateHook = "${lib.getExe luksBind} ${root} ${cfg.keyFile} ${cfg.advertisementDir}";
        content = btrfs;
      };
    in
    {
      imports = [ inputs.disko.nixosModules.disko ];

      # --- [OPTIONS]

      # Installer paths nixos-anywhere --disk-encryption-keys writes and the LUKS format reads
      options.local.disk = {
        keyFile = mkDerived lib.types.str "/tmp/disk.key";
        advertisementDir = mkDerived lib.types.str "/tmp/tang";
        tangPort = mkDerived lib.types.str tangPort;
        # Tang server name to the advertisement install fetches from it over verified SSH
        advertisements = mkDerived (lib.types.attrsOf lib.types.str) (
          lib.mapAttrs (name: _: "${cfg.advertisementDir}/${name}.jws") tangServers
        );
        initrdHostKey = mkDerived lib.types.str "${config.local.machineSecrets.dir}/initrd-ssh-host-key";
      };

      config = lib.mkMerge [
        {
          assertions = [
            {
              assertion = host.encrypted -> host.uplink != null;
              message = "${host.name} encrypts its disk without the static uplink its initrd unlocks over";
            }
          ];

          # Layout holds no bcache volume, and LUKS rows take the device-mapper LVM rules
          services.lvm.enable = lib.mkDefault false;
          boot.bcache.enable = false;

          disko.devices.disk.main = {
            type = "disk";
            content = {
              type = "gpt";
              partitions = {
                # SeaBIOS boots the EF02 partition, and UEFI firmware skips it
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
                  content =
                    {
                      "true" = luks;
                      "false" = btrfs;
                    }
                    .${lib.boolToString host.encrypted};
                };
              };
            };
          };
        }

        # --- [UNLOCK]

        (lib.mkIf host.encrypted {
          # Initrd brings the uplink up for Tang, and sshd takes the passphrase when no pin answers
          boot.initrd = {
            network = {
              enable = true;
              ssh = {
                enable = true;
                port = initrdSshPort;
                hostKeys = [ cfg.initrdHostKey ];
              };
            };
            systemd = {
              network.networks."10-uplink" = config.systemd.network.networks."10-uplink";
              # Each pending LUKS prompt takes the passphrase arriving on stdin, at the socket its ask file names
              extraBin.luks-unlock = lib.getExe (
                pkgs.writeShellApplication {
                  name = "luks-unlock";
                  text = ''
                    shopt -s array_expand_once nullglob
                    IFS= read -r key || [[ -n $key ]]
                    socket=$'(^|\n)Socket=([^\n]+)'
                    for ask in /run/systemd/ask-password/ask.*; do
                      [[ ! $(<"$ask") =~ $socket ]] ||
                        printf '%s' "$key" | ${config.systemd.package}/lib/systemd/systemd-reply-password 1 "''${BASH_REMATCH[2]}"
                    done
                  '';
                }
              );
            };
            clevisLuksAskpass = {
              enable = true;
              useTang = tangPins != [ ];
            };
          };

          # Bindings follow the declared hosts: a changed server list rebinds before the old slot leaves
          services.onepassword-secrets.secrets.diskKey = {
            reference = refs.${item host.name "DISK_KEY"}.ref;
            path = "${config.services.onepassword-secrets.outputDir}/disk-key";
          };
          systemd.services.luks-bind = {
            wantedBy = [ "multi-user.target" ];
            wants = [ "network-online.target" ];
            after = [
              "network-online.target"
              "tailscaled.service"
              "opnix-secrets.service"
            ];
            restartTriggers = [ (builtins.toJSON tangPins) ];
            path = [ pkgs.curl ];
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
              RuntimeDirectory = "luks-bind";
            };
            # Advertisements travel the authenticated tailnet in parallel, while the bound URLs stay on the uplinks the initrd reaches
            script = ''
              ${lib.optionalString (tangServers != { }) ''
                curl --parallel --parallel-immediate -sf --retry 10 --retry-all-errors --retry-delay 5 ${
                  lib.concatMapAttrsStringSep " " (
                    name: peer: ''-o "$RUNTIME_DIRECTORY/${name}.jws" http://${peer.fqdn}:${tangPort}/adv''
                  ) tangServers
                }
              ''}
              ${lib.getExe luksBind} ${root} ${config.services.onepassword-secrets.secrets.diskKey.path} "$RUNTIME_DIRECTORY"
            '';
          };
        })

        # --- [TANG]

        # Servers answer Tang only for encrypted peers' uplinks, the tailnet, and loopback for install's verified fetch
        (lib.mkIf (lib.elem "server" host.roles && tangClients != { }) {
          services.tang = {
            enable = true;
            ipAddressAllow =
              lib.concatMap (peer: peer.addresses) (lib.attrValues tangClients)
              ++ network.tailnet.cidrs
              ++ [
                "127.0.0.0/8"
                "::1/128"
              ];
          };
          local.ports.${tangPort} = "tang";
          networking.firewall.allowedTCPPorts = [ (lib.toInt tangPort) ];
        })
      ];
    };
}
