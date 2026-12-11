{
  config,
  inputs,
  lib,
  self,
  withSystem,
  ...
}:
let
  inherit (config.local) hosts network users;
  deployHosts = lib.filterAttrs (_: host: host.deploy) hosts;

  # --- [DEPLOY_NODE] --------------------------------------------------------------------

  deploySshOpts = [
    "-o"
    "ControlMaster=no"
    "-o"
    "ControlPath=none"
    "-o"
    "CanonicalizeHostname=no"
    "-o"
    "ConnectTimeout=10"
    "-o"
    "ServerAliveInterval=5"
    "-o"
    "ServerAliveCountMax=3"
  ];
  mkDeployNode =
    host: configuration:
    withSystem host.system (
      { pkgs, ... }:
      let
        # Activators read deploy-rs from `final`, reusing this package set and pkgs.local.deploy-rs lazily
        deployLib =
          (inputs.deploy-rs.overlays.default (pkgs // { deploy-rs.deploy-rs = pkgs.local.deploy-rs; }) pkgs)
          .deploy-rs.lib;
      in
      {
        # Tailscale SSH sessions live in the tailscaled unit an activation can restart, and OpenSSH sessions survive it
        hostname = if host.address != null then host.address else host.fqdn;
        sshUser = "root";
        sshOpts = deploySshOpts;
        confirmTimeout = 60;
        groups = lib.unique (host.roles ++ host.modalities ++ host.aspects);
        profiles.system = {
          user = "root";
          path = deployLib.activate.nixos configuration;
        };
      }
    );
in
{

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  _module.args = {
    inherit deploySshOpts mkDeployNode;
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  flake.deploy.nodes = lib.mapAttrs (
    name: host: mkDeployNode host self.nixosConfigurations.${name}
  ) deployHosts;

  perSystem =
    { pkgs, ... }:
    let

      # --- [INSTALL_ROWS]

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

      # --- [INSTALL]

      install = pkgs.writeShellApplication {
        name = "install";
        runtimeInputs = [
          pkgs._1password-cli
          pkgs.coreutils
          pkgs.git
          pkgs.jq
          pkgs.mkpasswd
          pkgs.nixos-anywhere
          pkgs.openssh
          pkgs.local.tscli
        ];
        text = ''
          usage=${lib.escapeShellArg "usage: install [--flake PATH] {${lib.concatStringsSep "|" (lib.attrNames deployHosts)}} [nixos-anywhere args]"}
          flake_root=$(git rev-parse --show-toplevel 2>/dev/null || printf '.')
          if [[ ''${1-} == --flake ]]; then
            (($# >= 2)) || { printf '%s\n' "$usage" >&2; exit 2; }
            flake_root=$2
            shift 2
          fi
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

          nixos-anywhere --flake "$flake_root#$host" --target-host "root@$address" \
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

      # --- [APPS]

      local.apps.install = install;
    };
}
