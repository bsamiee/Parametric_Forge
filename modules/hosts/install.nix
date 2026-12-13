{
  config,
  lib,
  nixFor,
  self,
  ...
}:
let
  deployHosts = lib.filterAttrs (_: host: host.deploy) config.local.hosts;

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
          inherit (os.local.user.onePassword) ref serviceAccountRef;
          item = suffix: ref "${lib.toUpper name}_${suffix}";
          built = lib.mapAttrs (_: drv: builtins.unsafeDiscardStringContext drv.outPath) {
            inherit (os.system.build) diskoScript toplevel;
          };
          booted = "test /run/booted-system -ef ${built.toplevel} -a /run/current-system -ef ${built.toplevel}";
          files = {
            host_key_file =
              (lib.findFirst (
                key: key.type == "ed25519"
              ) (throw "${name} has no Ed25519 host key") os.services.openssh.hostKeys).path;
            op_sa = os.local.machineSecrets.opServiceAccount;
            root_pw_file = os.users.users.root.hashedPasswordFile;
            auth_key_file = os.services.tailscale.authKeyFile;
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
                ready = "${booted} && ${deploySettle} && tailscale status --json --peers=false";
                known_hosts = "${pkgs.writeText "${name}-known-hosts" "${host.address} ${host.hostKey}\n"}";
                expected_public_key = host.hostKey;
                host_key = item "SSH_HOST_KEY/token";
                root_pw = item "ROOT_PASSWORD/password";
                sa_ref = serviceAccountRef;
                dirs = lib.unique (map dirOf (lib.attrValues files));
                tags = lib.optionals (lib.elem "server" host.roles) os.local.site.network.tailnet.serverTags;
              }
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
            op read "$host_key" >"$root$host_key_file"
            ssh-keygen -y -f "$root$host_key_file" >"$root$host_key_file.pub"
            [[ $(<"$root$host_key_file.pub") == "$expected_public_key"* ]] || die "$host key in 1Password differs from its configured identity"
            op read --no-newline "$sa_ref" >"$root$op_sa"
            op read "$root_pw" | mkpasswd --method=yescrypt --stdin >"$root$root_pw_file"
            rom --platform nix build -- --no-update-lock-file --out-link "$scratch/result" \
              ${lib.escapeShellArg "path:${self.outPath}"}#nixosConfigurations."$host".config.system.build.{diskoScript,toplevel}
            # Auth key expires an hour after minting, so minting follows the build
            tailnet-key "install $host" "''${tags[@]}" >"$root$auth_key_file"
            nixos-anywhere ${lib.escapeShellArgs (flags "--ssh-option" sshOptions)} --target-host "root@$address" \
              --build-on local --no-use-machine-substituters --store-paths "$disko_script" "$toplevel" --extra-files "$root" "$@"
          }

          # Connection attempts span the reboot, and the settle holds until tailscaled-autoconnect reports Running
          id=''${ "''${installed_ssh[@]}" -o ConnectionAttempts=90 "root@$address" "$ready" | jq -er .Self.ID; } ||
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
