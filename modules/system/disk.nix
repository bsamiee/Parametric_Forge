{
  bracket,
  config,
  injectBundle,
  inputs,
  lib,
  mkDerived,
  self,
  ...
}:
let
  inherit (config.local.secrets) refs;
  item = name: suffix: "${lib.toUpper name}_${suffix}";
  initrdSshPort = 2222;
  diskUnlock =
    name: host:
    let
      port = toString initrdSshPort;
      tpl = injectBundle [
        (item name "DISK_KEY")
        (item name "INITRD_SSH_HOST_KEY")
      ];
    in
    lib.concatStringsSep " && " [
      "mapfile -d $'\\f' -t _du < <(printf ${lib.escapeShellArg tpl} | op inject --no-warning)"
      "wait \"$!\""
      "known=$(printf '%s\\n' \"\${_du[1]}\" | ssh-keygen -y -f /dev/stdin)"
      "printf '%s' \"\${_du[0]}\" | ssh -p ${port} -o StrictHostKeyChecking=yes -o UserKnownHostsFile=<(printf '[%s]:%s %s\\n' ${host.address} ${port} \"$known\") root@${host.address} luks-unlock"
    ];
in
{

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  _module.args = { inherit diskUnlock; };

  # --- [DEFINITIONS] --------------------------------------------------------------------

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

  flake.modules.nixos.disko =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) host;
      inherit (config.local.site) hosts network;
      cfg = config.local.disk;
      inherit (self.lib.infrastructure) tangPort;
      reachable = removeAttrs hosts [ host.name ] |> lib.filterAttrs (_: peer: peer.uplink != null);
      tangServers = lib.filterAttrs (_: peer: lib.elem "server" peer.roles) reachable;
      tangClients = lib.filterAttrs (_: peer: peer.encrypted) reachable;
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

      luksBind = pkgs.writeShellApplication {
        name = "luks-bind";
        runtimeInputs = [
          pkgs.clevis
          pkgs.jq
        ];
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

      options.local.disk = {
        keyFile = mkDerived lib.types.str "/tmp/disk.key";
        advertisementDir = mkDerived lib.types.str "/tmp/tang";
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

          services.lvm.enable = lib.mkDefault false;
          boot.bcache.enable = false;

          disko.devices.disk.main = {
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
            script = ''
              ${lib.optionalString (tangServers != { }) ''
                curl --parallel --parallel-immediate -sSf --retry 10 --retry-all-errors --retry-delay 5 ${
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
