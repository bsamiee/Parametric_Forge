{
  config,
  lib,
  self,
  ...
}:
let
  inherit (config.local) hosts network users;
  deployHosts = lib.filterAttrs (_: host: host.isVps) hosts;
in
{
  perSystem =
    { mkApp, pkgs, ... }:
    let

      # --- [INSTALL_ROWS] ---------------------------------------------------------------

      # Paths, ids, and items come from each host's own configuration, so an install places files where the system reads them
      installRows = lib.mapAttrs (
        name: host:
        let
          os = self.nixosConfigurations.${name}.config;
          inherit (os.local.env) machineSecrets;
          inherit (users.${host.user}.onePassword) ref serviceAccountItem;
          secretsDir = os.systemd.tmpfiles.settings.secrets.${machineSecrets.dir}.d;
        in
        {
          inherit (host) address fqdn;
          hostKey = ref host.secretItems.hostKey;
          rootPassword = ref host.secretItems.rootPassword;
          serviceAccount = ref serviceAccountItem;
          hostKeyFile = (lib.findFirst (key: key.type == "ed25519") null os.services.openssh.hostKeys).path;
          secretsDir = machineSecrets.dir;
          secretsMode = secretsDir.mode;
          secretsOwner = "${toString os.users.users.${secretsDir.user}.uid}:${
            toString os.users.groups.${secretsDir.group}.gid
          }";
          inherit (machineSecrets) opServiceAccount;
          inherit (os.services.tailscale) authKeyFile;
          rootPasswordFile = os.users.users.root.hashedPasswordFile;
        }
      ) deployHosts;

      # --- [INSTALL] --------------------------------------------------------------------

      install = pkgs.writeShellApplication {
        name = "install";
        runtimeInputs = [
          pkgs._1password-cli
          pkgs.coreutils
          pkgs.jq
          pkgs.mkpasswd
          pkgs.nixos-anywhere
          pkgs.openssh
          pkgs.local.tscli
        ];
        text = ''
          usage=${lib.escapeShellArg "usage: install {${lib.concatStringsSep "|" (lib.attrNames deployHosts)}} [nixos-anywhere args]"}
          (($#)) || { printf '%s\n' "$usage" >&2; exit 2; }
          host=$1
          shift
          row=''${ jq -ec --arg host "$host" '.[$host]' ${pkgs.writeText "install-rows.json" (builtins.toJSON installRows)}; } \
            || { printf '%s\n' "$usage" >&2; exit 2; }
          field() { jq -er --arg field "$1" '.[$field]' <<<"$row"; }
          address=''${ field address; }
          fqdn=''${ field fqdn; }
          secrets=''${ field secretsDir; }

          root=''${ mktemp -d; }
          trap 'rm -rf -- "$root"' EXIT
          key=$root''${ field hostKeyFile; }
          install -d -m 0755 "''${key%/*}"
          install -d -m "''${ field secretsMode; }" "$root$secrets"
          op read --no-newline --out-file "$key" "''${ field hostKey; }" >/dev/null
          chmod 0600 "$key"
          ssh-keygen -y -f "$key" >"$key.pub"
          op read --no-newline --out-file "$root''${ field opServiceAccount; }" "''${ field serviceAccount; }" >/dev/null
          op read --no-newline "''${ field rootPassword; }" | mkpasswd --method=yescrypt --stdin >"$root''${ field rootPasswordFile; }"

          # A one-hour single-use key joins the node, and removing the old node first lets the new one take its name
          mapfile -t stale < <(tscli list devices -o json | jq -r --arg host "$host" '.[] | select(.hostname == $host) | .nodeId')
          tscli create key --type authkey --description "install $host" --expiry 1h --preauthorized \
            ${lib.concatMapStringsSep " " (tag: "--tags ${tag}") network.tailnet.serverTags} -o json \
            | jq -jer .key >"$root''${ field authKeyFile; }"
          chmod 0640 "$root$secrets"/*
          for node in "''${stale[@]}"; do tscli delete device --device "$node"; done

          nixos-anywhere --flake ${lib.escapeShellArg "${self}"}"#$host" --target-host "root@$address" \
            --extra-files "$root" --chown "$secrets" "''${ field secretsOwner; }" "$@"

          deadline=$((SECONDS + 900))
          until ssh -o ConnectTimeout=5 -o BatchMode=yes "root@$fqdn" true 2>/dev/null; do
            ((SECONDS < deadline)) || { printf 'install: %s joined no tailnet within 15 minutes\n' "$fqdn" >&2; exit 1; }
            sleep 10
          done
          ssh "root@$fqdn" nixos-version
        '';
        meta.description = "Reinstall a VPS host through nixos-anywhere, wiping its disk";
      };
    in
    lib.mkIf (deployHosts != { }) {

      # --- [OUTPUTS] --------------------------------------------------------------------

      apps.install = mkApp install;
    };
}
