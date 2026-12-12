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

      refParts = ref: lib.splitString "/" (lib.removePrefix "op://" ref);
      vaultOf = ref: builtins.elemAt (refParts ref) 0;
      itemOf = ref: builtins.elemAt (refParts ref) 1;
      bootstrapSshOpts = deploySshOpts ++ [
        "-o"
        "BatchMode=yes"
        "-o"
        "GlobalKnownHostsFile=/dev/null"
        "-o"
        "UserKnownHostsFile=/dev/null"
        "-o"
        "StrictHostKeyChecking=no"
      ];
      pollSshOpts = deploySshOpts ++ [
        "-o"
        "BatchMode=yes"
      ];
      anywhereSshOpts = lib.concatMap (
        x: if x == "-o" then [ "--ssh-option" ] else [ x ]
      ) bootstrapSshOpts;

      # Paths, ids, and items come from each host's own configuration, so an install places files where the system reads them
      installRows = lib.mapAttrs (
        name: host:
        let
          os = self.nixosConfigurations.${name}.config;
          inherit (os.local) machineSecrets;
          userRow = users.${host.user};
          inherit (userRow.onePassword) ref serviceAccountItem;
          secretsDir = os.systemd.tmpfiles.settings.secrets.${machineSecrets.dir}.d;
          secretRefs = lib.unique (
            [
              (ref host.secretItems.hostKey)
              (ref host.secretItems.rootPassword)
              (ref serviceAccountItem)
            ]
            ++ lib.mapAttrsToList (_: s: s.ref) (os.local.machineSecrets.secrets or { })
          );
        in
        {
          inherit (host) address fqdn;
          locked = host.lockFromBootstrapping;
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
          userPublicKey = userRow.sshPublicKey;
          requiredVaults =
            secretRefs |> lib.groupBy vaultOf |> lib.mapAttrs (_: refs: lib.unique (map itemOf refs));
        }
      ) deployHosts;
      installRowsJson = pkgs.writeText "install-rows.json" (builtins.toJSON installRows);

      # --- [INSTALL]

      nixPkg = pkgs.nixVersions.latest;
      nixosAnywherePkg = pkgs.nixos-anywhere.override { nix = nixPkg; };
      stageSecrets = pkgs.writeShellApplication {
        name = "install-stage-secrets";
        runtimeInputs = [ pkgs.mkpasswd ];
        text = ''
          umask 077
          if [[ ''${HOST_KEY:?} == *$'\n' ]]; then
            printf '%s' "$HOST_KEY" >"''${HOST_KEY_FILE:?}"
          else
            printf '%s\n' "$HOST_KEY" >"''${HOST_KEY_FILE:?}"
          fi
          printf '%s' "''${SA_TOKEN:?}" >"''${SA_FILE:?}"
          mkpasswd --method=yescrypt --stdin <<<"''${ROOT_PW:?}" >"''${PW_FILE:?}"
        '';
      };

      install = pkgs.writeShellApplication {
        name = "install";
        runtimeInputs = [
          pkgs._1password-cli
          pkgs.coreutils
          pkgs.git
          pkgs.jq
          nixPkg
          nixosAnywherePkg
          pkgs.openssh
          pkgs.local.tscli
        ];
        text = ''
          usage=${
            lib.escapeShellArg (
              "usage: install [--force-wipe] [--facter PATH] [--resume-key KEY] [--flake-ref REF] "
              + "{${lib.concatStringsSep "|" (lib.attrNames deployHosts)}} [nixos-anywhere args]"
            )
          }
          force_wipe=0
          facter_path=""
          resume_key=""
          flake_ref=""
          host=""
          extra_args=()

          while (($#)); do
            case $1 in
              --force-wipe) force_wipe=1; shift ;;
              --facter) (($# >= 2)) || { printf '%s\n' "$usage" >&2; exit 2; }; facter_path=$2; shift 2 ;;
              --resume-key) (($# >= 2)) || { printf '%s\n' "$usage" >&2; exit 2; }; resume_key=$2; shift 2 ;;
              --flake-ref) (($# >= 2)) || { printf '%s\n' "$usage" >&2; exit 2; }; flake_ref=$2; shift 2 ;;
              --) shift; (($#)) || { printf '%s\n' "$usage" >&2; exit 2; }; host=$1; shift; extra_args+=("$@"); break ;;
              -*) printf '%s\n' "$usage" >&2; exit 2 ;;
              *) host=$1; shift; extra_args+=("$@"); break ;;
            esac
          done

          [[ -n $flake_ref ]] || flake_ref=$(git rev-parse --show-toplevel 2>/dev/null || printf '.')
          [[ -n $host ]] || { printf '%s\n' "$usage" >&2; exit 2; }
          row_tsv=''${ jq -er --arg host "$host" '
            .[$host]
            | [.address, .fqdn, (.locked | tostring), .hostKey, .rootPassword, .serviceAccount,
               .hostKeyFile, .secretsDir, .secretsMode, .secretsOwner, .opServiceAccount,
               .authKeyFile, .rootPasswordFile, .userPublicKey, (.requiredVaults | tojson)]
            | join("\u001f")
          ' ${installRowsJson}; } || { printf '%s\n' "$usage" >&2; exit 2; }
          IFS=$'\x1f' read -r address fqdn locked host_key root_pw sa_ref host_key_file \
            secrets_dir secrets_mode secrets_owner op_sa auth_key_file root_pw_file user_pubkey \
            required_vaults_json <<<"$row_tsv"

          case "$locked:$force_wipe:''${facter_path:+1}" in
            true:0:)
              printf 'install: %s has lockFromBootstrapping=true; pass --force-wipe to wipe disk\n' "$host" >&2
              exit 1
              ;;
            *) ;;
          esac

          # Declarative pre-wipe 1Password manifest gate: batch-verify every required ref per vault before SSH unmask, tscli delete, or wipe
          if [[ -z $facter_path ]]; then
            mapfile -t vault_entries < <(jq -r 'to_entries[] | [.key, (.value | tojson)] | join("\u001f")' <<<"$required_vaults_json")
            wait "$!"
            vault_tmp=''${ mktemp -d; }
            trap 'rm -rf -- "$vault_tmp"' EXIT
            declare -a vault_pids=() vault_names=() vault_items_jsons=() vault_files=()
            idx=0
            for entry in "''${vault_entries[@]}"; do
              IFS=$'\x1f' read -r vault items_json <<<"$entry"
              out_file="$vault_tmp/$idx.json"
              op item list --vault "$vault" --format json >"$out_file" &
              vault_pids+=("$!")
              vault_names+=("$vault")
              vault_items_jsons+=("$items_json")
              vault_files+=("$out_file")
              idx=$(( idx + 1 ))
            done
            missing_secrets=()
            for i in "''${!vault_pids[@]}"; do
              vault=''${vault_names[$i]}
              if ! wait "''${vault_pids[$i]}"; then
                printf 'install: cannot list 1Password vault %q; aborting before wipe\n' "$vault" >&2
                exit 1
              fi
              while IFS= read -r item; do
                missing_secrets+=("op://$vault/$item")
              done < <(jq -rn --argjson req "''${vault_items_jsons[$i]}" --slurpfile have "''${vault_files[$i]}" '
                ($have[0] | map(.title) | INDEX(.)) as $idx
                | $req[] | select($idx[.] == null)
              ')
              wait "$!"
            done
            rm -rf -- "$vault_tmp"
            trap - EXIT
            if ((''${#missing_secrets[@]} > 0)); then
              printf 'install: missing required 1Password item(s) for %s; aborting before wipe:\n' "$host" >&2
              printf '  - %s\n' "''${missing_secrets[@]}" >&2
              exit 1
            fi
          fi

          # Pre-wipe bootstrap connects to live Ubuntu or kexec keys that differ from pinned /etc/ssh/ssh_known_hosts
          ssh_opts=(${lib.escapeShellArgs bootstrapSshOpts})
          if [[ -n $resume_key ]]; then
            ssh_opts+=(-i "$resume_key" -o IdentitiesOnly=yes)
          fi

          # Probe public SSH; unmask Ubuntu ssh.socket/ssh.service and seed pubkey over tailnet before tscli delete
          ssh "''${ssh_opts[@]}" "root@$address" true 2>/dev/null || {
            [[ -z $resume_key ]] || { printf 'install: resume key %s cannot reach root@%s\n' "$resume_key" "$address" >&2; exit 1; }
            printf 'install: public SSH root@%s unreachable; attempting unmask via tailnet %s\n' "$address" "$fqdn" >&2
            ssh "''${ssh_opts[@]}" "root@$fqdn" '
              set -eu
              systemctl unmask ssh.socket ssh.service
              install -d -m 0700 /root/.ssh
              IFS= read -r key
              touch /root/.ssh/authorized_keys
              chmod 0600 /root/.ssh/authorized_keys
              grep -qxF "$key" /root/.ssh/authorized_keys || printf "%s\n" "$key" >> /root/.ssh/authorized_keys
              systemctl enable --now ssh.service
            ' <<<"$user_pubkey" \
              || { printf 'install: cannot reach %s via public IP or tailnet; aborting before wipe\n' "$host" >&2; exit 1; }
            ssh "''${ssh_opts[@]}" "root@$address" true \
              || { printf 'install: public SSH root@%s still unreachable after unmask; aborting\n' "$address" >&2; exit 1; }
          }

          # Optional atomic hardware report capture (live zero-kexec on NixOS, else kexec with persistent resume key)
          if [[ -n $facter_path ]]; then
            [[ $facter_path == */* ]] && mkdir -p -- "''${facter_path%/*}"
            if ssh "''${ssh_opts[@]}" "root@$address" 'test -d /nix/store' 2>/dev/null; then
              facter_bin=''${ nix build --no-link --print-out-paths "$flake_ref#nixosConfigurations.$host.pkgs.nixos-facter"; }
              NIX_SSHOPTS="''${ssh_opts[*]}" nix copy --no-check-sigs --to "ssh-ng://root@$address" "$facter_bin"
              tmp_facter=''${ mktemp "''${facter_path}.XXXXXX"; }
              trap 'rm -f -- "$tmp_facter"' EXIT
              ssh "''${ssh_opts[@]}" "root@$address" 'IFS= read -r bin && exec "$bin/bin/nixos-facter"' <<<"$facter_bin" >"$tmp_facter"
              mv -f -- "$tmp_facter" "$facter_path"
              printf 'install: captured %s (live, zero kexec); review, git add, and re-run without --facter\n' "$facter_path" >&2
              exit 0
            fi
            key_dir="''${XDG_STATE_HOME:-$HOME/.local/state}/redeploy/install-keys"
            install -d -m 0700 "$key_dir"
            facter_key="$key_dir/$host"
            rm -f -- "$facter_key" "$facter_key.pub"
            ssh-keygen -q -t ed25519 -N "" -C "install-$host" -f "$facter_key"
            nixos-anywhere \
              --flake "$flake_ref#$host" \
              --phases kexec \
              --generate-hardware-config nixos-facter "$facter_path" \
              -i "$facter_key" \
              ${lib.escapeShellArgs anywhereSshOpts} \
              --target-host "root@$address" \
              "''${extra_args[@]}"
            printf 'install: captured %s via kexec; review, git add, then run:\n  redeploy install --force-wipe --resume-key %q %s\n' \
              "$facter_path" "$facter_key" "$host" >&2
            exit 0
          fi

          # Single nix build pre-realizes diskoScript + toplevel before kexec; jq matches store suffix regardless of hash order
          build_json=''${ nix build --no-link --json \
            "$flake_ref#nixosConfigurations.$host.config.system.build.diskoScript" \
            "$flake_ref#nixosConfigurations.$host.config.system.build.toplevel"; }
          paths_tsv=''${ jq -er '
            if length != 2 then error("expected 2 outputs") else
              [ (map(select(.outputs.out | contains("-nixos-system-") | not)) | .[0].outputs.out),
                (map(select(.outputs.out | contains("-nixos-system-"))) | .[0].outputs.out) ]
              | join("\u001f")
            end
          ' <<<"$build_json"; }
          IFS=$'\x1f' read -r disko_script toplevel <<<"$paths_tsv"

          root=''${ mktemp -d; }
          install_env=''${ mktemp; }
          trap 'rm -rf -- "$root" "$install_env"' EXIT
          key="$root$host_key_file"
          sa_file="$root$op_sa"
          pw_file="$root$root_pw_file"
          ts_file="$root$auth_key_file"

          # Provision /var/lib/ssh separately from /var/lib/secrets and chmod explicit files alone (never globbing)
          install -d -m 0755 "''${key%/*}"
          install -d -m "$secrets_mode" "$root$secrets_dir"

          chmod 0600 "$install_env"
          printf 'HOST_KEY=%s\nSA_TOKEN=%s\nROOT_PW=%s\n' "$host_key" "$sa_ref" "$root_pw" >"$install_env"
          HOST_KEY_FILE=$key SA_FILE=$sa_file PW_FILE=$pw_file \
            op run --no-masking --env-file "$install_env" -- ${lib.getExe stageSecrets} >/dev/null
          rm -f -- "$install_env"

          chmod 0600 "$key"
          ssh-keygen -y -f "$key" >"$key.pub"
          chmod 0644 "$key.pub"
          chmod 0400 "$sa_file"
          chmod 0600 "$pw_file"

          stale_json=''${ tscli list devices -o json; }
          mapfile -t stale < <(jq -r --arg host "$host" '.[] | select(.hostname == $host) | .nodeId' <<<"$stale_json")
          wait "$!"
          tscli create key --type authkey --description "install $host" --expiry 1h --preauthorized \
            ${lib.concatMapStringsSep " " (tag: "--tags ${tag}") network.tailnet.serverTags} -o json \
            | jq -jer .key >"$ts_file"
          chmod 0600 "$ts_file"

          for node in "''${stale[@]}"; do
            tscli delete device --device "$node"
          done

          anywhere_args=(
            --store-paths "$disko_script" "$toplevel"
            --no-use-machine-substituters
            ${lib.escapeShellArgs anywhereSshOpts}
            --target-host "root@$address"
            --extra-files "$root"
            --chown "$secrets_dir" "$secrets_owner"
          )
          [[ -z $resume_key ]] || anywhere_args+=(--phases "disko,install,reboot" -i "$resume_key" --ssh-option "IdentityFile=$resume_key")
          nixos-anywhere "''${anywhere_args[@]}" "''${extra_args[@]}"
          [[ -z $resume_key ]] || rm -f -- "$resume_key" "$resume_key.pub"

          poll_opts=(${lib.escapeShellArgs pollSshOpts})
          deadline=$((SECONDS + 900))
          until ssh "''${poll_opts[@]}" "root@$fqdn" true 2>/dev/null; do
            ((SECONDS < deadline)) || { printf 'install: %s joined no tailnet within 15 minutes\n' "$fqdn" >&2; exit 1; }
            sleep 10
          done

          ssh "''${poll_opts[@]}" "root@$fqdn" '
            set -eu
            state=$(timeout 300 systemctl is-system-running --wait || true)
            if [[ $state != running ]]; then
              printf "install: system state=%s\n" "$state" >&2
              systemctl --failed --no-legend >&2
              exit 1
            fi
            nixos-version
            findmnt -no FSTYPE,OPTIONS /run/secrets | grep -qE "^tmpfs .*noswap"
          '
        '';
        meta.description = "Reinstall a deployable NixOS host through nixos-anywhere with pre-realized closures";
      };
    in
    lib.mkIf (deployHosts != { }) {

      # --- [APPS]

      local.apps.install = install;
    };
}
