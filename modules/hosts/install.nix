{
  deployHosts,
  inputs,
  lib,
  self,
  withSystem,
  ...
}:
let
  # --- [DEPLOY_HEALTH] ------------------------------------------------------------------

  deployHealthOf =
    os:
    let
      inherit (os) services;
      pg = services.postgresql;
      secrets = os.local.machineSecrets or { };
      units = os.systemd.services;
    in
    {
      units =
        lib.optional services.openssh.enable (
          if services.openssh.startWhenNeeded then "sshd.socket" else "sshd.service"
        )
        ++ lib.optional services.tailscale.enable "tailscaled.service"
        ++ lib.optional (units ? machine-secrets) "machine-secrets.service"
        ++ lib.optional services.traefik.enable "traefik.service"
        ++ lib.optional services.atuin.enable "atuin.service"
        ++ lib.optional (services.niks3.enable or false) "niks3.service"
        ++ lib.optional services.rustfs.enable "rustfs.service"
        ++ lib.optional (units ? rustfs-provision) "rustfs-provision.service"
        ++ lib.optional (units ? nx-cache) "nx-cache.service"
        ++ lib.optional os.virtualisation.docker.enable "docker.service"
        ++ lib.optional pg.enable "postgresql.service"
        ++ lib.mapAttrsToList (name: _: "github-runner-${name}.service") (
          lib.filterAttrs (_: runner: runner.enable) services.github-runners
        );
      serviceAccount = if units ? machine-secrets then secrets.opServiceAccount else null;
      secretFiles = map (spec: spec.path) (
        lib.attrValues ((secrets.secrets or { }) // (secrets.templates or { }))
      );
      postgresql =
        if !pg.enable then
          null
        else
          {
            inherit (pg) superUser;
            unixUser = units.postgresql-setup.serviceConfig.User;
            major = lib.versions.major pg.package.version;
            inherit (pg.settings) port;
            socket = lib.defaultTo (throw "Deployment readiness requires a shared PostgreSQL socket") os.local.postgresql.socket;
            io = pg.settings.io_method or "worker";
            dataDirectory = pg.dataDir;
            nocow = os.local.postgresql.nocow or false;
            oom = units.postgresql.serviceConfig.OOMScoreAdjust or null;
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
  checkUnits = systemctl: health: ''
    for unit in ${lib.escapeShellArgs health.units}; do
      ${systemctl} is-active --quiet -- "$unit" || {
        printf 'Required unit %s is inactive\n' "$unit" >&2
        exit 1
      }
    done
  '';
  secretsMount = findmnt: "${findmnt} -n -M /run/secrets -t tmpfs -O noswap >/dev/null";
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
        timed = phase: command: ''
          TIMEFORMAT='redeploy timing ${identity.name} ${phase} %R'
          time {
            ${command}
          }
        '';
        activation = mode: timed "target_activation" ''"$PROFILE/bin/switch-to-configuration" ${mode}'';
        readiness = ''
          ${checkUnits (lib.getExe' os.systemd.package "systemctl") health}
          ${lib.optionalString (health.serviceAccount != null) ''
            test -s ${lib.escapeShellArg health.serviceAccount}
            ${secretsMount (lib.getExe' pkgs.util-linux "findmnt")}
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
        checkReadiness = timed "target_readiness" readiness;
        activate = deployLib.activate.custom // {
          dryActivate = activation "dry-activate";
          boot = activation "boot";
          test = activation "test" + checkReadiness;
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
            ${activation "switch"}
            ${lib.optionalString os.boot.loader.systemd-boot.enable ''
              ${lib.getExe pkgs.gnused} -i '/^default /d' ${lib.escapeShellArg "${os.boot.loader.efi.efiSysMountPoint}/loader/loader.conf"}
            ''}
            ${checkReadiness}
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
          secretRefs = [
            (ref host.secretItems.hostKey)
            (ref host.secretItems.rootPassword)
            (ref serviceAccountItem)
          ]
          ++ lib.catAttrs "ref" (lib.attrValues machineSecrets.secrets);
          health = deployHealthOf os;
        in
        {
          fields = {
            inherit (host) address fqdn;
            toplevel = builtins.unsafeDiscardStringContext os.system.build.toplevel.outPath;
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
            mount_check = lib.concatMapAttrsStringSep " && " (
              name: fs:
              let
                mountpoint = lib.escapeShellArg "/mnt${lib.removeSuffix "/" name}";
                subvolOption = lib.findFirst (lib.hasPrefix "subvol=") null fs.options;
                subvol = lib.removePrefix "/" (lib.removePrefix "subvol=" subvolOption);
              in
              "findmnt -n -M ${mountpoint} -S ${lib.escapeShellArg fs.device} -t ${lib.escapeShellArg fs.fsType}"
              + lib.optionalString (subvolOption != null) " -O ${lib.escapeShellArg "subvol=/${subvol}"}"
              + " >/dev/null"
            ) (lib.filterAttrs (_: fs: fs.device != null && lib.hasPrefix "/dev/" fs.device) os.fileSystems);
            boot_health = pkgs.writeText "boot-health-${name}" ''
              set -eu
              state=''${ timeout 300 systemctl is-system-running --wait || :; }
              if [[ $state != running ]]; then
                printf "install: system state=%s\n" "$state" >&2
                systemctl --failed --no-legend >&2
                exit 1
              fi
              ${checkUnits "systemctl" health}
              nixos-version
              ${lib.optionalString (health.serviceAccount != null) (secretsMount "findmnt")}
            '';
          };
          inherit (os.local.tailscale) tags;
          requiredVaults =
            map (ref: lib.splitString "/" (lib.removePrefix "op://" ref)) secretRefs
            |> lib.groupBy lib.head
            |> lib.mapAttrs (_: refs: lib.uniqueStrings (map (parts: builtins.elemAt parts 1) refs));
        }
      ) deployHosts;
      renderInstallRow = name: row: ''
        ${lib.escapeShellArg name})
          ${lib.concatMapAttrsStringSep "\n" (
            field: value: "${field}=${lib.escapeShellArg value}"
          ) row.fields}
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
          host_key=''${HOST_KEY:?}
          printf '%s\n' "''${host_key%$'\n'}" >"''${HOST_KEY_FILE:?}"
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
          booted_node() {
            "''${installed_ssh[@]}" "root@$1" "$exact_boot && timeout 10 tailscale status --json --peers=false" |
              jq -er 'select(.BackendState == "Running") | [.Self.ID, .TailscaleIPs[0], .Self.DNSName]
                | select(all(.[]; type == "string" and length > 0)) | @tsv'
          }
          finish_install() {
            local row new_id new_addr new_name previous deadline=$((SECONDS + 900))
            until row=''${ booted_node "$address" 2>/dev/null; }; do
              ((SECONDS < deadline)) || die "$host did not boot the expected closure and join the tailnet within 15 minutes"
              sleep 10
            done
            IFS=$'\t' read -r new_id new_addr new_name <<<"$row"
            new_name=''${new_name%.}
            [[ $new_name == *."''${fqdn#*.}" ]] || die "$host joined an unexpected tailnet: $new_name"
            "''${installed_ssh[@]}" "root@$new_addr" "$exact_boot || exit; bash -se" < "$boot_health"
            if [[ $new_name != "$fqdn" ]]; then
              previous=''${ tscli list devices -o json | jq -r --arg new "$new_id" --arg fqdn "$fqdn" --arg host "$host" '
                (select(any(.[]; .nodeId == $new)) // error("booted device is missing from this tailnet"))
                | [.[] | select(.nodeId != $new and (.name | rtrimstr(".")) == $fqdn)]
                | (select(length > 1 or any(.[]; .hostname != $host or (.nodeId | type != "string" or length == 0)))
                   | error("unexpected devices claim " + $fqdn)),
                  .[].nodeId
              '; }
              [[ -z $previous ]] || tscli delete device --device "$previous"
              tscli set device name --device "$new_id" --name "$host"
            fi
            deadline=$((SECONDS + 180))
            until row=''${ booted_node "$fqdn" 2>/dev/null; } && [[ ''${row%%$'\t'*} == "$new_id" ]]; do
              ((SECONDS < deadline)) || die "new device is healthy at $new_addr; $fqdn did not converge"
              sleep 5
            done
            printf 'install: %s is healthy at %s with closure %s\n' "$host" "$new_addr" "$toplevel" >&2
          }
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
          [[ -n $facter_path ]] || resume_after=''${resume_after:-''${resume_key:+kexec}}
          phases=kexec,disko,install,reboot
          case $resume_after in
            kexec | disko | install)
              [[ -n $resume_key && -z $facter_path ]] || bad_usage
              phases=''${phases#*"$resume_after",}
              ;;
            "") ;;
            *) bad_usage ;;
          esac
          if [[ -v opts[--flake-ref] ]]; then
            exec nix run --no-update-lock-file "''${opts[--flake-ref]}#install" -- "''${forwarded[@]}"
          fi
          flake_ref=${lib.escapeShellArg "path:${self.outPath}"}
          case $host in
            ${lib.concatMapAttrsStringSep "\n" renderInstallRow installRows}
            *) bad_usage ;;
          esac

          [[ -n $address && $fqdn == *.* ]] || die "$host needs both a provider address and a tailnet name"
          state="''${XDG_STATE_HOME:-$HOME/.local/state}/redeploy"
          if [[ ''${REDEPLOY_LOCK_PARENT:-} != "$PPID" ]]; then
            install -d -m 0700 "$state"
            exec env REDEPLOY_LOCK_PARENT="$$" ${
              if pkgs.stdenv.hostPlatform.isDarwin then "/usr/bin/lockf -k" else "flock --close"
            } \
              "$state/redeploy.lock" "$0" "''${forwarded[@]}"
          fi
          unset REDEPLOY_LOCK_PARENT

          umask 077
          scratch=''${ mktemp -d /tmp/nixos-install.XXXXXXXX; }
          tmp_facter=""
          trap 'rm -rf -- "$scratch"; [[ -z $tmp_facter ]] || rm -f -- "$tmp_facter"' EXIT
          target="root@$address"
          store_authority=$target
          anywhere_host_opts=()
          if [[ $address == *:* ]]; then
            # nixos-anywhere reuses this authority in a Nix store URI and passes it verbatim to OpenSSH.
            store_authority="root@[$address]"
            anywhere_host_opts=(--ssh-option "HostName=$address")
          fi
          host_attr="$flake_ref#nixosConfigurations.$host"
          build=(${lib.getExe pkgs.rom} --platform nix build -- --no-update-lock-file --option always-allow-substitutes true)
          if [[ -z $facter_path ]]; then
            [[ -n $expected_public_key ]] || die "$host has no configured Ed25519 public key"
            printf '%s %s\n' "$fqdn" "$expected_public_key" >"$scratch/known-hosts"
            installed_ssh=(ssh ${lib.escapeShellArgs deploySshOpts} -o "HostKeyAlias=$fqdn"
              -o StrictHostKeyChecking=yes -o VerifyHostKeyDNS=no -o KnownHostsCommand=none
              -o GlobalKnownHostsFile=/dev/null -o "UserKnownHostsFile=$scratch/known-hosts")
            printf -v exact_boot 'test /run/booted-system -ef %q && test /run/current-system -ef %q' "$toplevel" "$toplevel"
            if "''${installed_ssh[@]}" "$target" "$exact_boot" 2>/dev/null; then
              finish_install
              exit 0
            fi
            [[ $locked != true || $force_wipe == 1 ]] \
              || die "$host has lockFromBootstrapping=true; pass --force-wipe to authorize installation"
          fi
          [[ -z $resume_key || -r $resume_key ]] || die "cannot read resume key $resume_key"

          # Pre-wipe bootstrap connects to live Ubuntu or kexec keys that differ from pinned /etc/ssh/ssh_known_hosts
          ssh_opts=(
            ${lib.escapeShellArgs (sshArgs "-o" bootstrapSshOptions)}
            ''${resume_key:+-i "$resume_key" -o IdentitiesOnly=yes}
          )
          # Keep candidate reuse and recovery on the selected flake without copying machine substituter settings.
          anywhere=(nixos-anywhere ${lib.escapeShellArgs (sshArgs "--ssh-option" bootstrapSshOptions)}
            "''${anywhere_host_opts[@]}" --target-host "$store_authority" --build-on local --no-use-machine-substituters)

          # Ubuntu bootstrap may need its public listener enabled via the existing tailnet identity.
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
            if ssh "''${ssh_opts[@]}" "$target" 'command -v nix-store >/dev/null && test -d /nix/store' 2>/dev/null; then
              "''${build[@]}" --out-link "$scratch/facter" "$host_attr.pkgs.nixos-facter"
              facter_bin=''${ readlink "$scratch/facter"; }
              printf -v copy_opts '%q ' "''${ssh_opts[@]}"
              NIX_SSHOPTS="$copy_opts" nix copy --no-check-sigs --to "ssh-ng://$store_authority" "$facter_bin"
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
            jq -es 'length == 1 and (.[0] | type == "object" and length > 0)' "$tmp_facter" >/dev/null
            mv -f -- "$tmp_facter" "$facter_path"
            printf 'install: captured %s\n' "$facter_path" >&2
            exit 0
          fi

          # SSH may have returned while preparing the bootstrap connection.
          if "''${installed_ssh[@]}" "$target" "$exact_boot" 2>/dev/null; then
            finish_install
            exit 0
          fi
          printf 'install: %s phases=%s expected=%s\n' "$host" "$phases" "$toplevel" >&2
          if [[ -n $resume_after ]]; then
            ssh "''${ssh_opts[@]}" "$target" '. /etc/os-release; test "$ID:$VARIANT_ID" = nixos:installer' \
              || die "$host is not running the NixOS installer"
          fi
          if [[ $resume_after == disko || $resume_after == install ]]; then
            if ! ssh "''${ssh_opts[@]}" "$target" 'findmnt -n -M /mnt >/dev/null'; then
              "''${anywhere[@]}" --phases disko --disko-mode mount --flake "$flake_ref#$host" \
                --option always-allow-substitutes true -i "$resume_key"
            fi
            ssh "''${ssh_opts[@]}" "$target" bash -se <<<"$mount_check" || die "$host does not have the candidate's filesystems mounted at /mnt"
          fi
          if [[ $resume_after == install ]]; then
            printf -v key_check 'ssh-keygen -y -f %q' "/mnt$host_key_file"
            installed_key=''${ ssh "''${ssh_opts[@]}" "$target" bash -se <<<"
              cd /mnt/nix/var/nix/profiles
              test \"\$(readlink \"\$(readlink system)\")\" = \"$toplevel\"
              test -d \"/mnt$toplevel\"
              $key_check
            "; } || die "$host has no complete installation of $toplevel at /mnt"
            read -r key_type key_value _ <<<"$installed_key"
            [[ "$key_type $key_value" == "$expected_public_key" ]] || die "$host installation key differs from its configured identity"
            "''${anywhere[@]}" --phases reboot --flake "$flake_ref#$host" -i "$resume_key"
          else
            check_required_vaults
            # Build results may be linked in either order.
            "''${build[@]}" --out-link "$scratch/result" \
              "$host_attr.config.system.build.diskoScript" "$host_attr.config.system.build.toplevel"
            results=("$scratch/result" "$scratch/result-1")
            system_idx=0
            [[ ! -f ''${results[0]} ]] || system_idx=1
            disko_script=''${ readlink "''${results[1 - system_idx]}"; }
            [[ ''${results[system_idx]} -ef $toplevel && -f $disko_script && -x $disko_script ]] \
              || die "could not identify the built NixOS system and Disko script"

            root="$scratch/root"
            install_env="$scratch/secret-refs"
            key="$root$host_key_file"
            sa_file="$root$op_sa"
            pw_file="$root$root_pw_file"
            ts_file="$root$auth_key_file"

            install -d -m 0755 "''${key%/*}"
            install -d -m "$secrets_mode" "$root$secrets_dir"
            printf 'HOST_KEY=%s\nSA_TOKEN=%s\nROOT_PW=%s\n' "$host_key" "$sa_ref" "$root_pw" >"$install_env"
            HOST_KEY_FILE=$key SA_FILE=$sa_file PW_FILE=$pw_file \
              op run --no-masking --env-file "$install_env" -- ${lib.getExe stageSecrets} >/dev/null
            rm -f -- "$install_env"

            ssh-keygen -y -f "$key" >"$key.pub"
            read -r key_type key_value _ <"$key.pub"
            [[ "$key_type $key_value" == "$expected_public_key" ]] || die "$host installation key differs from its configured identity"
            chmod -- 0644 "$key.pub"
            chmod -- 0400 "$sa_file"
            tscli create key --type authkey --description "install $host" --expiry 1h --preauthorized \
              "''${tag_args[@]}" -o json \
              | jq -jer .key >"$ts_file"
            "''${anywhere[@]}" --phases "$phases" --store-paths "$disko_script" "$toplevel" \
              ''${resume_key:+-i "$resume_key"} --extra-files "$root" --chown "$secrets_dir" "$secrets_owner"
          fi
          finish_install
        '';
        meta.description = "Install or resume a deployable NixOS host using the selected flake";
      };
    in
    lib.mkIf (deployHosts != { }) {

      # --- [APPS]

      local.apps.install = install;
    };
}
