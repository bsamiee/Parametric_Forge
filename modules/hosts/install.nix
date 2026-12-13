{
  config,
  diskUnlock,
  lib,
  nixFor,
  self,
  ...
}:
let
  inherit (config.local.secrets) refs vault;
  deployHosts = lib.filterAttrs (_: host: host.deploy) config.local.hosts;
  item = name: suffix: "${lib.toUpper name}_${suffix}";
  # ASCII record separator between the values of one op inject bundle
  separator = builtins.fromJSON ''"\u001e"'';

  # --- [SSH] ----------------------------------------------------------------------------

  flags =
    flag:
    lib.concatMap (value: [
      flag
      value
    ]);
  sshOptions = [
    "ControlPath=none"
    "ServerAliveInterval=5"
    "BatchMode=yes"
  ];
  deploySshOpts = flags "-o" sshOptions;
  # Oneshot units start without a timeout, so the boot wait carries its own bound
  deployBootTimeout = 300;
  deploySettle = "{ timeout ${toString deployBootTimeout} systemctl is-system-running --wait >/dev/null || { systemctl --failed --no-legend >&2; false; }; }";
in
{

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  _module.args = { inherit deployBootTimeout deploySettle deploySshOpts; };

  # --- [DEFINITIONS] --------------------------------------------------------------------

  local.secrets.refs = lib.concatMapAttrs (name: _: {
    ${item name "SSH_HOST_KEY"} = { };
    ${item name "ROOT_PASSWORD"}.field = "password";
  }) deployHosts;

  # --- [OUTPUTS] ------------------------------------------------------------------------

  perSystem =
    { pkgs, ... }:
    let

      # --- [INSTALL_ROWS]

      # Paths, refs, and tags come from each host's configuration, so files land where the system reads them
      renderRow =
        name: host:
        let
          os = self.nixosConfigurations.${name}.config;
          built = lib.mapAttrs (_: drv: builtins.unsafeDiscardStringContext drv.outPath) {
            inherit (os.system.build) diskoScript toplevel;
          };
          booted = "test /run/booted-system -ef ${built.toplevel} -a /run/current-system -ef ${built.toplevel}";
          disk = os.local.disk;
          # Encrypted rows generate their two 1Password items once and hand the installer the disk key and each Tang advertisement
          encryption = lib.optionalAttrs host.encrypted {
            generate = {
              ${item name "DISK_KEY"} = "password";
              ${item name "INITRD_SSH_HOST_KEY"} = "ssh";
            };
            encryption_files = {
              ${refs.${item name "DISK_KEY"}.ref} = "disk.key";
              ${refs.${item name "INITRD_SSH_HOST_KEY"}.ref} = "root${disk.initrdHostKey}";
            };
            advertisements = lib.mapAttrs' (
              peer: path: lib.nameValuePair config.local.hosts.${peer}.fqdn (lib.removePrefix "/tmp/" path)
            ) disk.advertisements;
            disk_keys = {
              ${disk.keyFile} = "disk.key";
            }
            // lib.mapAttrs' (
              _: path: lib.nameValuePair path (lib.removePrefix "/tmp/" path)
            ) disk.advertisements;
            tang_port = disk.tangPort;
            unlock = diskUnlock name host;
          };
          files = {
            host_key_file =
              (lib.findFirst (
                key: key.type == "ed25519"
              ) (throw "${name} has no Ed25519 host key") os.services.openssh.hostKeys).path;
            op_sa = os.local.machineSecrets.opServiceAccount;
            root_pw_file = os.users.users.root.hashedPasswordFile;
            auth_key_file = os.local.machineSecrets.tailscaleAuthKey;
          };
        in
        assert lib.assertMsg (
          host.address != null && host.hostKey != null
        ) "${name} deploys without uplink.addresses and hostKey";
        ''
          ${lib.escapeShellArg name})
            ${lib.toShellVars (
              files
              // {
                inherit (host) address fqdn;
                inherit booted;
                inherit (built) toplevel;
                disko_script = built.diskoScript;
                ready = "${booted} && ${deploySettle} && tailscale wait --timeout=${toString deployBootTimeout}s && tailscale status --json --peers=false";
                known_hosts = "${pkgs.writeText "${name}-known-hosts" "${host.address} ${host.hostKey}\n"}";
                expected_public_key = host.hostKey;
                # Host key, service account token, and root password resolve in one op inject
                bundle = lib.concatMapStrings (row: "{{ ${refs.${row}.ref} }}${separator}") [
                  (item name "SSH_HOST_KEY")
                  "OP_SERVICE_ACCOUNT_TOKEN"
                  (item name "ROOT_PASSWORD")
                ];
                dirs = lib.unique (
                  map dirOf (lib.attrValues files ++ lib.optional host.encrypted disk.initrdHostKey)
                );
                tags = lib.optionals (lib.elem "server" host.roles) os.local.site.network.tailnet.serverTags;
                generate = { };
                encryption_files = { };
                advertisements = { };
                disk_keys = { };
                tang_port = "";
                unlock = "";
              }
              // encryption
            )}
            ;;
        '';

      # --- [INSTALL]

      nix = nixFor pkgs;
      install = pkgs.writeShellApplication {
        name = "install";
        runtimeInputs = [
          pkgs._1password-cli
          pkgs.coreutils
          pkgs.findutils
          pkgs.jq
          pkgs.mkpasswd
          nix
          (pkgs.nixos-anywhere.override { inherit nix; })
          pkgs.openssh
          pkgs.local.tailnet-key
          pkgs.local.tscli
          pkgs.rom
        ];
        text = ''
          usage=${lib.escapeShellArg "usage: install [--force-wipe] {${lib.concatStringsSep "|" (lib.attrNames deployHosts)}} [nixos-anywhere options]"}
          die() { printf 'install: %s\n' "$*" >&2; exit 1; }
          create_password() { op item create --vault ${vault} --category password --title "$1" --generate-password=64,letters,digits >/dev/null; }
          create_ssh() {
            ssh-keygen -q -t ed25519 -N "" -C "$1" -f "$scratch/$1"
            op item create --vault ${vault} --category "API Credential" --title "$1" "token[concealed]=$(<"$scratch/$1")" >/dev/null
          }
          force_wipe=0
          [[ ''${1-} != --force-wipe ]] || { force_wipe=1; shift; }
          case ''${1-} in
            ${lib.concatMapAttrsStringSep "\n" renderRow deployHosts}
            *) printf '%s\n' "$usage" >&2; exit 2 ;;
          esac
          host=$1
          shift
          installed_ssh=(ssh ${lib.escapeShellArgs deploySshOpts} -o StrictHostKeyChecking=yes -o "UserKnownHostsFile=$known_hosts")

          # Exit 255 means no session under the configured host key, as on a provider image or installer
          "''${installed_ssh[@]}" "root@$address" "$booted" 2>/dev/null || {
            case $?:$force_wipe in
              255:* | *:1) ;;
              *) die "$host runs another system; pass --force-wipe to reinstall it" ;;
            esac
            umask 077
            scratch=''${ mktemp -d; }
            trap 'rm -rf -- "$scratch"' EXIT
            root=$scratch/root
            mkdir -p "''${dirs[@]/#/$root}"
            mapfile -d $'\x1e' -t vault < <(printf '%s' "$bundle" | op inject)
            wait "$!"
            printf '%s\n' "''${vault[0]}" >"$root$host_key_file"
            ssh-keygen -y -f "$root$host_key_file" >"$root$host_key_file.pub"
            [[ $(<"$root$host_key_file.pub") == "$expected_public_key"* ]] || die "$host key in 1Password differs from its configured identity"
            printf '%s' "''${vault[1]}" >"$root$op_sa"
            printf '%s\n' "''${vault[2]}" | mkpasswd --method=yescrypt --stdin >"$root$root_pw_file"
            for item in "''${!generate[@]}"; do
              op item get "$item" --vault ${vault} >/dev/null 2>&1 || "create_''${generate[$item]}" "$item"
            done
            for ref in "''${!encryption_files[@]}"; do op read --out-file "$scratch/''${encryption_files[$ref]}" "$ref" >/dev/null; done
            # Advertisements come over each server's verified SSH, so the binding trusts no first answer from plain HTTP
            for fqdn in "''${!advertisements[@]}"; do
              mkdir -p "$scratch/''${advertisements[$fqdn]%/*}"
              ssh "root@$fqdn" curl -sf "http://127.0.0.1:$tang_port/adv" >"$scratch/''${advertisements[$fqdn]}" ||
                die "$fqdn serves no Tang advertisement; deploy it with $host in the fleet first"
            done
            encryption_args=()
            for target in "''${!disk_keys[@]}"; do encryption_args+=(--disk-encryption-keys "$target" "$scratch/''${disk_keys[$target]}"); done
            rom --platform nix build -- --no-update-lock-file --out-link "$scratch/result" \
              ${lib.escapeShellArg "path:${self.outPath}"}#nixosConfigurations."$host".config.system.build.{diskoScript,toplevel}
            # Auth key expires an hour after minting, so minting follows the build
            tailnet-key "install $host" "''${tags[@]}" >"$root$auth_key_file"
            nixos-anywhere ${lib.escapeShellArgs (flags "--ssh-option" sshOptions)} --target-host "root@$address" \
              --build-on local --no-use-machine-substituters --store-paths "$disko_script" "$toplevel" --extra-files "$root" "''${encryption_args[@]}" "$@"
          }

          # Connection attempts span the reboot, and tailscale wait holds until the config-file auth key logs the node in
          joined() { id=''${ "''${installed_ssh[@]}" -o ConnectionAttempts=90 "root@$address" "$ready" | jq -er .Self.ID; }; }
          # Encrypted host whose Tang and TPM pins stay silent takes its disk key through the initrd sshd
          joined || { [[ -n $unlock ]] && eval "$unlock" && joined; } ||
            die "$host did not boot $toplevel, settle, and join the tailnet"
          # Reinstall joins as a new device, which takes the host's tailnet name from the old one
          tscli list devices -o json |
            jq -r --arg id "$id" --arg fqdn "$fqdn" '.[] | select(.nodeId != $id and .name == $fqdn).nodeId' |
            xargs -r -I{} tscli delete device --device {}
          tscli set device name --device "$id" --name "$host"
          printf 'install: %s runs %s\n' "$host" "$toplevel" >&2
        '';
        meta.description = "Install a deployable NixOS host from this flake";
      };
    in
    lib.mkIf (deployHosts != { }) {

      # --- [APPS]

      local.apps.install = install;
    };
}
