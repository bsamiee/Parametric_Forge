{
  config,
  inputs,
  lib,
  self,
  withSystem,
  ...
}:
let
  inherit (config.local) hosts;
  deployHosts = lib.filterAttrs (_: host: host.deploy) hosts;

  # --- [DEPLOY_HEALTH] ------------------------------------------------------------------

  deployHealthOf =
    os:
    let
      inherit (os) services;
      pg = services.postgresql;
      secrets = os.local.machineSecrets or { };
      unit = enable: names: lib.optionals enable names;
    in
    {
      units =
        unit services.openssh.enable [
          (if services.openssh.startWhenNeeded then "sshd.socket" else "sshd.service")
        ]
        ++ unit services.tailscale.enable [ "tailscaled.service" ]
        ++ unit (os.systemd.services ? machine-secrets) [ "machine-secrets.service" ]
        ++ unit services.traefik.enable [ "traefik.service" ]
        ++ unit services.atuin.enable [ "atuin.service" ]
        ++ unit (services.niks3.enable or false) [ "niks3.service" ]
        ++ unit services.rustfs.enable [ "rustfs.service" ]
        ++ unit (os.systemd.services ? rustfs-provision) [ "rustfs-provision.service" ]
        ++ unit (os.systemd.services ? nx-cache) [ "nx-cache.service" ]
        ++ unit os.virtualisation.docker.enable [ "docker.service" ]
        ++ unit pg.enable [ "postgresql.service" ]
        ++ lib.mapAttrsToList (name: _: "github-runner-${name}.service") (
          lib.filterAttrs (_: runner: runner.enable) services.github-runners
        );
      serviceAccount = if os.systemd.services ? machine-secrets then secrets.opServiceAccount else null;
      secretFiles = map (spec: spec.path) (
        lib.attrValues ((secrets.secrets or { }) // (secrets.templates or { }))
      );
      postgresql =
        if !pg.enable then
          null
        else
          {
            inherit (pg) superUser;
            unixUser = os.systemd.services.postgresql-setup.serviceConfig.User;
            major = lib.versions.major pg.package.version;
            port = pg.settings.port or 5432;
            socket = lib.defaultTo (throw "Deployment readiness requires a shared PostgreSQL socket") os.local.postgresql.socket;
            io = pg.settings.io_method or "worker";
            dataDirectory = pg.dataDir;
            nocow = os.local.postgresql.nocow or false;
            oom = os.systemd.services.postgresql.serviceConfig.OOMScoreAdjust or null;
          };
    };

  # --- [DEPLOY_NODE] --------------------------------------------------------------------

  sshOptions = [
    "ControlMaster=no"
    "ControlPath=none"
    "CanonicalizeHostname=no"
    "ConnectTimeout=10"
    "ServerAliveInterval=5"
    "ServerAliveCountMax=3"
    "BatchMode=yes"
  ];
  sshArgs =
    flag:
    lib.concatMap (option: [
      flag
      option
    ]);
  deploySshOpts = sshArgs "-o" sshOptions;
  mkDeployNode =
    host: configuration:
    withSystem host.system (
      { pkgs, ... }:
      let
        # Activators read deploy-rs from `final`, reusing this package set and pkgs.local.deploy-rs lazily
        deployLib =
          (inputs.deploy-rs.overlays.default (pkgs // { deploy-rs.deploy-rs = pkgs.local.deploy-rs; }) pkgs)
          .deploy-rs.lib;
        os = configuration.config;
        identity = os.local.host;
        health = deployHealthOf os;
        readiness = ''
          for unit in ${lib.escapeShellArgs health.units}; do
            ${lib.getExe' os.systemd.package "systemctl"} is-active --quiet "$unit" || {
              printf 'Required unit %s is inactive\n' "$unit" >&2
              exit 1
            }
          done
          ${lib.optionalString (health.serviceAccount != null) ''
            test -s ${lib.escapeShellArg health.serviceAccount}
            ${lib.getExe' pkgs.util-linux "findmnt"} -n -M /run/secrets -t tmpfs -O noswap >/dev/null
            for file in ${lib.escapeShellArgs health.secretFiles}; do
              test -f "$file" || {
                printf 'Required secret file %s is missing\n' "$file" >&2
                exit 1
              }
            done
          ''}
          ${lib.optionalString (health.postgresql != null) ''
            ${lib.getExe' os.services.postgresql.package "pg_isready"} -q -t 5 \
              -h ${lib.escapeShellArg health.postgresql.socket} -p ${toString health.postgresql.port}
          ''}
        '';
        activate = deployLib.activate.custom // {
          dryActivate = ''
            TIMEFORMAT='redeploy timing ${identity.name} target_activation %R'
            time "$PROFILE/bin/switch-to-configuration" dry-activate
          '';
          boot = ''
            TIMEFORMAT='redeploy timing ${identity.name} target_activation %R'
            time "$PROFILE/bin/switch-to-configuration" boot
          '';
          test = ''
            TIMEFORMAT='redeploy timing ${identity.name} target_activation %R'
            time "$PROFILE/bin/switch-to-configuration" test
            TIMEFORMAT='redeploy timing ${identity.name} target_readiness %R'
            time {
              ${readiness}
            }
          '';
        };
      in
      {
        # Tailscale SSH sessions live in the tailscaled unit an activation can restart, and OpenSSH sessions survive it
        hostname = lib.defaultTo identity.fqdn identity.address;
        sshUser = "root";
        sshOpts = deploySshOpts;
        confirmTimeout = 60;
        groups = lib.unique (identity.roles ++ identity.modalities ++ identity.aspects);
        profiles.system = {
          user = "root";
          path = activate os.system.build.toplevel ''
            cd /tmp
            TIMEFORMAT='redeploy timing ${identity.name} target_activation %R'
            time "$PROFILE/bin/switch-to-configuration" switch
            ${lib.optionalString os.boot.loader.systemd-boot.enable ''
              ${lib.getExe pkgs.gnused} -i '/^default /d' ${lib.escapeShellArg "${os.boot.loader.efi.efiSysMountPoint}/loader/loader.conf"}
            ''}
            TIMEFORMAT='redeploy timing ${identity.name} target_readiness %R'
            time {
              ${readiness}
            }
          '';
        };
      }
    );
in
{

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  _module.args = {
    inherit deployHealthOf deploySshOpts mkDeployNode;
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
      bootstrapSshOptions = sshOptions ++ [
        "GlobalKnownHostsFile=/dev/null"
        "UserKnownHostsFile=/dev/null"
        "StrictHostKeyChecking=no"
      ];

      # Paths, ids, and items come from each host's own configuration, so an install places files where the system reads them
      installRows = lib.mapAttrs (
        name: _:
        let
          os = self.nixosConfigurations.${name}.config;
          inherit (os.local) host machineSecrets user;
          inherit (user.onePassword) ref serviceAccountItem;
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
          fields = {
            inherit (host) address fqdn;
            locked = lib.boolToString host.lockFromBootstrapping;
            host_key = ref host.secretItems.hostKey;
            expected_public_key = lib.defaultTo "" host.hostKey;
            root_pw = ref host.secretItems.rootPassword;
            sa_ref = ref serviceAccountItem;
            host_key_file = (lib.findFirst (key: key.type == "ed25519") null os.services.openssh.hostKeys).path;
            secrets_dir = machineSecrets.dir;
            secrets_mode = secretsDir.mode;
            secrets_owner = "${toString os.users.users.${secretsDir.user}.uid}:${
              toString os.users.groups.${secretsDir.group}.gid
            }";
            op_sa = machineSecrets.opServiceAccount;
            auth_key_file = os.services.tailscale.authKeyFile;
            root_pw_file = os.users.users.root.hashedPasswordFile;
            user_pubkey = user.sshPublicKey;
          };
          inherit (os.local.tailscale) tags;
          requiredUnits = (deployHealthOf os).units;
          requiredVaults =
            secretRefs |> lib.groupBy vaultOf |> lib.mapAttrs (_: refs: lib.unique (map itemOf refs));
        }
      ) deployHosts;
      renderInstallRow = name: row: ''
        ${lib.escapeShellArg name})
          ${lib.concatMapAttrsStringSep "\n" (
            field: value: "${field}=${lib.escapeShellArg value}"
          ) row.fields}
          required_units=${lib.escapeShellArg (lib.concatStringsSep " " row.requiredUnits)}
          tag_args=(${
            lib.escapeShellArgs (
              lib.concatMap (tag: [
                "--tags"
                tag
              ]) row.tags
            )
          })
          check_required_vaults() {
            ${lib.concatMapAttrsStringSep "\n" (
              vault: items: "verify_vault ${lib.escapeShellArgs ([ vault ] ++ items)}"
            ) row.requiredVaults}
          }
          ;;
      '';

      # --- [INSTALL]

      nixPkg = pkgs.nixVersions.latest;
      nixosAnywherePkg = pkgs.nixos-anywhere.override { nix = nixPkg; };
      stageSecrets = pkgs.writeShellApplication {
        name = "install-stage-secrets";
        runtimeInputs = [ pkgs.mkpasswd ];
        text = ''
          umask 077
          : "''${HOST_KEY:?}"
          printf '%s\n' "''${HOST_KEY%$'\n'}" >"''${HOST_KEY_FILE:?}"
          printf '%s' "''${SA_TOKEN:?}" >"''${SA_FILE:?}"
          mkpasswd --method=yescrypt --stdin <<<"''${ROOT_PW:?}" >"''${PW_FILE:?}"
        '';
      };

      install = pkgs.writeShellApplication {
        name = "install";
        runtimeInputs = [
          pkgs._1password-cli
          pkgs.coreutils
          pkgs.jq
          nixPkg
          nixosAnywherePkg
          pkgs.openssh
          pkgs.local.tscli
        ]
        ++ lib.optional pkgs.stdenv.hostPlatform.isLinux pkgs.util-linux;
        text = ''
          usage=${
            lib.escapeShellArg (
              "usage: install [--force-wipe] [--facter PATH] [--resume-key KEY] "
              + "[--resume-after kexec|disko|install] [--flake-ref REF] "
              + "{${lib.concatStringsSep "|" (lib.attrNames deployHosts)}}"
            )
          }
          bad_usage() { printf '%s\n' "$usage" >&2; exit 2; }
          die() { printf 'install: %s\n' "$*" >&2; exit 1; }
          verify_vault() {
            local vault=$1
            shift
            op item list --vault "$vault" --format json | jq --arg vault "$vault" '
              [$ARGS.positional[]] - [.[] | .id, .title]
              | select(length > 0)
              | error("missing required 1Password items in \($vault): \(join(", "))")
            ' --args "$@"
          }
          declare -A opts=()
          force_wipe=0 host=""
          forwarded=()

          while (($#)); do
            case $1 in
              -h | --help) printf '%s\n' "$usage"; exit 0 ;;
              --force-wipe) force_wipe=1; forwarded+=("$1"); shift ;;
              --facter | --resume-key | --resume-after | --flake-ref)
                [[ $# -ge 2 && -n $2 && $2 != -* ]] || bad_usage
                if [[ $1 == --flake-ref ]]; then
                  [[ $2 != *'#'* && ! -v opts[$1] ]] || bad_usage
                else
                  forwarded+=("$1" "$2")
                fi
                opts[$1]=$2
                shift 2
                ;;
              -*) bad_usage ;;
              *) [[ -z $host ]] || bad_usage; host=$1; forwarded+=("$1"); shift ;;
            esac
          done

          [[ -n $host ]] || bad_usage
          facter_path=''${opts[--facter]-} resume_key=''${opts[--resume-key]-} resume_after=''${opts[--resume-after]-}
          case $resume_after in
            "") [[ -z $resume_key || -n $facter_path ]] || resume_after=kexec ;;
            kexec | disko | install) [[ -n $resume_key && -z $facter_path ]] || bad_usage ;;
            *) bad_usage ;;
          esac
          [[ -z $resume_key || -r $resume_key ]] || die "cannot read resume key $resume_key"
          if [[ -v opts[--flake-ref] ]]; then
            exec nix run --no-update-lock-file "''${opts[--flake-ref]}#install" -- "''${forwarded[@]}"
          fi
          flake_ref=${lib.escapeShellArg "path:${self.outPath}"}
          case $host in
            ${lib.concatMapAttrsStringSep "\n" renderInstallRow installRows}
            *) bad_usage ;;
          esac

          [[ -n $address && -n $fqdn ]] || die "$host needs both a provider address and a tailnet name"
          if [[ -z $facter_path && $locked == true ]] && (( !force_wipe )); then
            die "$host has lockFromBootstrapping=true; pass --force-wipe to authorize installation"
          fi
          state="''${XDG_STATE_HOME:-$HOME/.local/state}/redeploy"
          if [[ ! -v REDEPLOY_INSTALL_LOCKED ]]; then
            install -d -m 0700 "$state"
            exec env REDEPLOY_INSTALL_LOCKED=1 ${
              if pkgs.stdenv.hostPlatform.isDarwin then "/usr/bin/lockf -k" else "flock"
            } \
              "$state/redeploy.lock" "$0" "''${forwarded[@]}"
          fi

          scratch=''${ mktemp -d /tmp/nixos-install.XXXXXXXX; }
          tmp_facter=""
          trap 'rm -rf -- "$scratch"; [[ -z $tmp_facter ]] || rm -f -- "$tmp_facter"' EXIT
          target="root@$address"
          host_attr="$flake_ref#nixosConfigurations.$host"
          build=(${lib.getExe pkgs.rom} --platform nix build -- --no-update-lock-file --option always-allow-substitutes true)
          if [[ -z $facter_path ]]; then
            [[ -n $expected_public_key ]] || die "$host has no configured Ed25519 public key"
            # Keep both closures rooted through the install and check.
            "''${build[@]}" --out-link "$scratch/result" \
              "$host_attr.config.system.build.diskoScript" "$host_attr.config.system.build.toplevel"
            disko_script=''${ readlink "$scratch/result"; }
            toplevel=''${ readlink "$scratch/result-1"; }
          fi

          if [[ -z $facter_path && $resume_after != install ]]; then check_required_vaults; fi

          # Pre-wipe bootstrap connects to live Ubuntu or kexec keys that differ from pinned /etc/ssh/ssh_known_hosts
          ssh_opts=(
            ${lib.escapeShellArgs (sshArgs "-o" bootstrapSshOptions)}
            ''${resume_key:+-i "$resume_key" -o IdentitiesOnly=yes}
          )
          anywhere=(nixos-anywhere ${lib.escapeShellArgs (sshArgs "--ssh-option" bootstrapSshOptions)} --target-host "$target")

          # Probe public SSH; unmask Ubuntu ssh.socket/ssh.service and seed pubkey over tailnet before tscli delete
          ssh "''${ssh_opts[@]}" "$target" true 2>/dev/null || {
            [[ -z $resume_key ]] || die "resume key $resume_key cannot reach root@$address"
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
              || die "cannot reach $host via public IP or tailnet; aborting before wipe"
            ssh "''${ssh_opts[@]}" "$target" true \
              || die "public SSH root@$address still unreachable after unmask; aborting"
          }

          # Optional atomic hardware report capture (live zero-kexec on NixOS, else kexec with persistent resume key)
          if [[ -n $facter_path ]]; then
            [[ $facter_path != */* ]] || mkdir -p -- "''${facter_path%/*}"
            tmp_facter=''${ mktemp "''${facter_path}.XXXXXX"; }
            if ssh "''${ssh_opts[@]}" "$target" 'test -d /nix/store' 2>/dev/null; then
              "''${build[@]}" --out-link "$scratch/facter" "$host_attr.pkgs.nixos-facter"
              facter_bin=''${ readlink "$scratch/facter"; }
              printf -v copy_opts '%q ' "''${ssh_opts[@]}"
              NIX_SSHOPTS="$copy_opts" nix copy --no-check-sigs --to "ssh-ng://$target" "$facter_bin"
              ssh "''${ssh_opts[@]}" "$target" 'IFS= read -r bin && exec "$bin/bin/nixos-facter"' <<<"$facter_bin" >"$tmp_facter"
            else
              key_dir="$state/install-keys"
              install -d -m 0700 "$key_dir"
              key_dir=''${ mktemp -d "$key_dir/$host.XXXXXX"; }
              facter_key="$key_dir/installer"
              ssh-keygen -q -t ed25519 -N "" -C "install-$host" -f "$facter_key"
              printf 'install: resume key %s\n' "$facter_key" >&2
              "''${anywhere[@]}" \
                --flake "$flake_ref#$host" \
                --phases kexec \
                --generate-hardware-config nixos-facter "$scratch/facter.json" \
                -i "$facter_key"
              cp -- "$scratch/facter.json" "$tmp_facter"
              printf 'install: after reviewing and adding the facts, resume with:\n  redeploy install --force-wipe --resume-key %q %q\n' \
                "$facter_key" "$host" >&2
            fi
            jq -e 'type == "object" and length > 0' "$tmp_facter" >/dev/null
            mv -f -- "$tmp_facter" "$facter_path"
            printf 'install: captured %s\n' "$facter_path" >&2
            exit 0
          fi

          case $resume_after in
            "") phases=kexec,disko,install,reboot ;;
            kexec) phases=disko,install,reboot ;;
            disko) phases=install,reboot ;;
            install) phases=reboot ;;
          esac
          if [[ -n $resume_after ]]; then
            ssh "''${ssh_opts[@]}" "$target" '
              . /etc/os-release
              test "$ID:$VARIANT_ID" = nixos:installer
            ' || die "$host is not running the NixOS installer"
          fi
          if [[ $resume_after == disko || $resume_after == install ]]; then
            ssh "''${ssh_opts[@]}" "$target" 'findmnt -n -M /mnt >/dev/null' \
              || die "$host has no target filesystem mounted at /mnt"
          fi
          if [[ $resume_after == install ]]; then
            installed=''${ ssh "''${ssh_opts[@]}" "$target" '
              set -eu
              cd /mnt/nix/var/nix/profiles
              readlink "$(readlink system)"
            '; }
            [[ $installed == "$toplevel" ]] || die "installed closure $installed differs from $toplevel"
          fi
          anywhere_args=(
            --phases "$phases"
            --store-paths "$disko_script" "$toplevel"
            --no-use-machine-substituters
            ''${resume_key:+-i "$resume_key"}
          )
          printf '%s %s\n' "$fqdn" "$expected_public_key" >"$scratch/known-hosts"
          prior_nodes=''${ tscli list devices -o json | jq -ce --arg host "$host" '
            map(select(.hostname == $host) | {nodeId, name})
          '; }
          if [[ $resume_after != install ]]; then
            root="$scratch/root"
            install_env="$scratch/secret-refs"
            key="$root$host_key_file"
            sa_file="$root$op_sa"
            pw_file="$root$root_pw_file"
            ts_file="$root$auth_key_file"

            # Provision /var/lib/ssh separately from /var/lib/secrets and chmod explicit files alone (never globbing)
            install -d -m 0755 "''${key%/*}"
            install -d -m "$secrets_mode" "$root$secrets_dir"

            install -m 0600 /dev/null "$install_env"
            printf 'HOST_KEY=%s\nSA_TOKEN=%s\nROOT_PW=%s\n' "$host_key" "$sa_ref" "$root_pw" >"$install_env"
            HOST_KEY_FILE=$key SA_FILE=$sa_file PW_FILE=$pw_file \
              op run --no-masking --env-file "$install_env" -- ${lib.getExe stageSecrets} >/dev/null
            rm -f -- "$install_env"

            chmod -- 0600 "$key"
            ssh-keygen -y -f "$key" >"$key.pub"
            read -r key_type key_value _ <"$key.pub"
            [[ "$key_type $key_value" == "$expected_public_key" ]] || die "$host installation key differs from its configured identity"
            chmod -- 0644 "$key.pub"
            chmod -- 0400 "$sa_file"
            chmod -- 0600 "$pw_file"

            tscli create key --type authkey --description "install $host" --expiry 1h --preauthorized \
              "''${tag_args[@]}" -o json \
              | jq -jer .key >"$ts_file"
            chmod -- 0600 "$ts_file"

            anywhere_args+=(--extra-files "$root" --chown "$secrets_dir" "$secrets_owner")
          fi
          printf 'install: %s phases=%s expected=%s\n' "$host" "$phases" "$toplevel" >&2
          "''${anywhere[@]}" "''${anywhere_args[@]}"

          poll_opts=(${lib.escapeShellArgs deploySshOpts} -o "HostKeyAlias=$fqdn"
            -o StrictHostKeyChecking=yes -o "UserKnownHostsFile=$scratch/known-hosts")
          deadline=$((SECONDS + 900))
          while :; do
            new_row=''${ tscli list devices -o json | jq -r --arg host "$host" --argjson old "$prior_nodes" '
              [.[] | select(.hostname == $host and (.nodeId | IN($old[].nodeId) | not))] as $new
              | if $new | length > 1 then error("multiple new devices for " + $host)
                else $new[] | [.nodeId, .addresses[0], .name] | @tsv end
            '; }
            if [[ -n $new_row ]]; then
              IFS=$'\t' read -r new_id new_addr new_name <<<"$new_row"
              if [[ -n $new_id && -n $new_addr ]] &&
                running=''${ ssh "''${poll_opts[@]}" "root@$new_addr" 'readlink -f /run/current-system' 2>/dev/null; } &&
                [[ $running == "$toplevel" ]]; then
                break
              fi
            fi
            ((SECONDS < deadline)) || die "$host did not join the tailnet with the expected closure within 15 minutes"
            sleep 10
          done

          ssh "''${poll_opts[@]}" "root@$new_addr" '
            set -eu
            state=''${ timeout 300 systemctl is-system-running --wait || :; }
            if [[ $state != running ]]; then
              printf "install: system state=%s\n" "$state" >&2
              systemctl --failed --no-legend >&2
              exit 1
            fi
            read -r units
            for unit in $units; do
              systemctl is-active --quiet "$unit" || {
                printf "install: required unit %s is inactive\n" "$unit" >&2
                exit 1
              }
            done
            nixos-version
            findmnt -n -M /run/secrets -t tmpfs -O noswap >/dev/null
          ' <<<"$required_units"
          printf 'install: %s is healthy at %s with closure %s\n' "$host" "$new_addr" "$toplevel" >&2
          if [[ ''${new_name%.} != "$fqdn" ]]; then
            previous=''${ jq -r --arg fqdn "$fqdn" '.[] | select((.name | rtrimstr(".")) == $fqdn) | .nodeId' <<<"$prior_nodes"; }
            [[ $previous != *$'\n'* ]] || die "multiple prior devices claim $fqdn"
            [[ -z $previous ]] || tscli delete device --device "$previous"
            tscli set device name --device "$new_id" --name "$host"
          fi
          deadline=$((SECONDS + 180))
          until running=''${ ssh "''${poll_opts[@]}" "root@$fqdn" 'readlink -f /run/current-system' 2>/dev/null; } &&
            [[ $running == "$toplevel" ]]; do
            ((SECONDS < deadline)) || die "new device is healthy at $new_addr; $fqdn did not converge"
            sleep 5
          done
        '';
        meta.description = "Reinstall a deployable NixOS host through nixos-anywhere with pre-realized closures";
      };
    in
    lib.mkIf (deployHosts != { }) {

      # --- [APPS]

      local.apps.install = install;
    };
}
