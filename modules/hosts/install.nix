{
  config,
  deployUser,
  injectBundle,
  lib,
  nixFor,
  self,
  ...
}:
let
  inherit (config.local.secrets) vault;
  installHosts = lib.filterAttrs (_: host: host.install != null) config.local.hosts;
  item = name: suffix: "${lib.toUpper name}_${suffix}";

  # --- [IDENTITIES] ---------------------------------------------------------------------

  clients =
    config.local.users
    |> lib.attrValues
    |> lib.concatMap (user: user.sshClients)
    |> lib.unique;
  identityRows =
    lib.mapAttrs (name: host: {
      inherit (host.keys) items;
      install = host.install != null;
      ref = { };
      create = kind: title: ''
        ssh-keygen -q -t ed25519 -N "" -C ${title} -f "$keys/${kind}"
        op item create --vault ${vault} --category "API Credential" --title ${title} "token[concealed]=$(<"$keys/${kind}")" >/dev/null
      '';
      publicKey = kind: ''ssh-keygen -y -f "$keys/${kind}"'';
      register = true;
      scan = lib.optionalString (!host.keys.items ? host) (
        lib.removeSuffix "\n" ''
          case ''${HOSTNAME%%.*} in
            ${lib.escapeShellArg name}) cat /etc/ssh/ssh_host_ed25519_key.pub ;;
            *) ssh-keyscan -q -t ed25519 ${lib.escapeShellArg host.fqdn} | cut -d' ' -f2- ;;
          esac
        ''
      );
    }) config.local.hosts
    // lib.genAttrs clients (name: {
      items.user = item name "SSH_USER_KEY";
      install = false;
      ref.field = "public_key";
      create = _: title: ''
        op item create --vault ${vault} --category "SSH Key" --title ${title} --ssh-generate-key Ed25519 >/dev/null
      '';
      publicKey = kind: ''cat -- "$keys/${kind}"'';
      register = false;
      scan = "";
    });

  # --- [SSH] ----------------------------------------------------------------------------

  sshOptions = [
    "ControlPath=none"
    "ServerAliveInterval=5"
  ];
  deploySshOpts = lib.cli.toCommandLineGNU { } { o = sshOptions; };
  deployBootTimeout = 300;
  deploySettle = "{ timeout ${toString deployBootTimeout} systemctl is-system-running --wait >/dev/null || { systemctl --failed --no-legend >&2; false; }; }";
in
{

  # --- [DEFINITIONS] --------------------------------------------------------------------

  local.secrets.refs =
    lib.concatMapAttrs (_: row: lib.genAttrs (lib.attrValues row.items) (_: row.ref)) identityRows
    // lib.concatMapAttrs (name: _: { ${item name "ROOT_PASSWORD"}.field = "password"; }) installHosts;

  # --- [OUTPUTS] ------------------------------------------------------------------------

  perSystem =
    { pkgs, ... }:
    let

      # --- [IDENTITY]

      identityOf =
        name: row:
        let
          items = lib.attrsToList row.items;
          template = pkgs.writeText "${name}-ssh.tpl" (injectBundle (lib.catAttrs "value" items));
          record =
            kind: source:
            ''
              key=''${ ${source} | cut -d' ' -f1-2; }
              [[ $key == ssh-ed25519\ * ]] || die ${lib.escapeShellArg "${name} answered no Ed25519 ${kind} key"}
              fields+=(--arg ${kind} "$key")
            ''
            + lib.optionalString (row.register && kind == "user") (
              lib.concatMapStrings
                (endpoint: ''
                  listing=''${ gh api --paginate user/${endpoint} --jq '.[] | .key | split(" ")[:2] | join(" ") | "[\(@sh)]=1"'; }
                  local -A registered="($listing)"
                  [[ -v registered[$key] ]] ||
                    gh api --silent user/${endpoint} -f title=${lib.escapeShellArg name} -f key="$key"
                '')
                [
                  "keys"
                  "ssh_signing_keys"
                ]
            );
        in
        ''
          Identity.${name}() (
            umask 077
            local -a fields=()
            local keys key listing staged=""
            keys=''${ mktemp -d; }
            trap 'exit $((128 + BASH_TRAPSIG))' HUP INT TERM
            trap 'rm -rf -- "$keys"; [[ -z $staged ]] || rm -f -- "$staged"' EXIT
            listing=''${ op item list --vault ${vault} --format json | jq -r '.[] | "[\(.title | @sh)]=1"'; }
            local -A titles="($listing)"
            ${lib.concatMapAttrsStringSep "\n" (kind: title: ''
              [[ -v titles[${lib.escapeShellArg title}] ]] || {
                ${row.create kind (lib.escapeShellArg title)}
              }
            '') row.items}
            mapfile -d $'\f' -t private < <(op inject --no-warning --in-file ${template})
            wait "$!"
            ${lib.concatImapStringsSep "\n" (index: entry: ''
              printf '%s\n' "''${private[${toString (index - 1)}]}" >"$keys/${entry.name}"
              ${record entry.name (row.publicKey entry.name)}
            '') items}
            ${lib.optionalString (row.scan != "") (record "host" row.scan)}
            ${lib.optionalString row.install ''
              [[ -v titles[${item name "ROOT_PASSWORD"}] ]] ||
                op item create --vault ${vault} --category password --title ${item name "ROOT_PASSWORD"} --generate-password=32,letters,digits >/dev/null
            ''}
            exec 9<"''${identities%/*}"
            flock 9
            staged=''${ mktemp "$identities.XXXXXXXX"; }
            jq --indent 4 "''${fields[@]}" '. as $old | .[${builtins.toJSON name}] += $ARGS.named | select(. != $old)' \
              -- "$identities" >"$staged"
            [[ ! -s $staged ]] || {
              chmod --reference="$identities" "$staged"
              mv -f -- "$staged" "$identities"
            }
          )
        '';
      identityPreamble = name: ''
        set -Eeuo pipefail
        shopt -s array_expand_once extglob inherit_errexit lastpipe nullglob varredir_close
        enable mkdir mktemp rm
        trap 'exit $((128 + BASH_TRAPSIG))' HUP INT TERM
        die() { printf '${name}: %s\n' "$*" >&2; exit 1; }
        root=''${ git rev-parse --show-toplevel; }
        identities=$root/modules/hosts/identities.json
        before=''${ sha256sum -- "$identities"; }
        ${lib.concatMapAttrsStringSep "\n" identityOf identityRows}
      '';
      identityInputs = [
        pkgs._1password-cli
        pkgs.coreutils
        pkgs.flock
        pkgs.gh
        pkgs.git
        pkgs.jq
        pkgs.openssh
      ];

      # --- [INSTALLERS]

      installer =
        name: host:
        let
          os = self.nixosConfigurations.${name}.config;
          inherit (os.local) machineSecrets;
          systemBuild = { inherit (os.system.build) diskoScript toplevel; };
          out = lib.mapAttrs (_: drv: builtins.unsafeDiscardStringContext drv.outPath) systemBuild;
          installables = lib.concatMapStringsSep " " (
            output: ''"$root#nixosConfigurations.${name}.config.system.build.${output}"''
          ) (lib.attrNames systemBuild);
          address = lib.head host.addresses;
          knownHosts = pkgs.writeText "${name}-known-hosts" "${address} ${host.keys.host}\n";
          ssh = "ssh ${lib.escapeShellArgs deploySshOpts} -oStrictHostKeyChecking=yes -oUserKnownHostsFile=${knownHosts}";
          booted = "test /run/booted-system -ef ${out.toplevel} -a /run/current-system -ef ${out.toplevel}";
          ready = "${booted} && ${deploySettle} && tailscale wait --timeout=${toString deployBootTimeout}s && truncate -s 0 ${lib.escapeShellArg machineSecrets.tailscaleAuthKey} && tailscale status --json --peers=false";
          login = "${deployUser host}@${address}";
          joined = "${ssh} -oConnectionAttempts=90 ${login} ${lib.escapeShellArg ready} | jq -er .Self.ID";
          hostKeyFile =
            (lib.findFirst (
              key: key.type == "ed25519"
            ) (throw "${name} has no Ed25519 host key") os.services.openssh.hostKeys).path;
          authKeyFile = "files${machineSecrets.tailscaleAuthKey}";
          inherit (host) tags;
          raw = value: "printf %s ${value}";
          line = value: "printf '%s\\n' ${value}";
          secrets = lib.attrsToList {
            ${host.keys.items.host} = {
              path = "files${hostKeyFile}";
              render = line;
            };
            OP_SERVICE_ACCOUNT_TOKEN = {
              path = "files${machineSecrets.opServiceAccount}";
              render = raw;
            };
            ${item name "ROOT_PASSWORD"} = {
              path = "files${os.users.users.root.hashedPasswordFile}";
              render = value: "${line value} | mkpasswd --method=yescrypt --stdin";
            };
          };
          template = pkgs.writeText "${name}-secrets" (injectBundle (lib.catAttrs "name" secrets));
          dirs = lib.escapeShellArgs (
            lib.unique (map dirOf ([ authKeyFile ] ++ map (secret: secret.value.path) secrets))
          );
          sshOptionArgs = lib.concatMapStringsSep " " (
            option: "--ssh-option ${lib.escapeShellArg option}"
          ) sshOptions;
        in
        ''
          Host.${name}() {
            Identity.${name}
            [[ ''${ sha256sum -- "$identities"; } == "$before" ]] || exec nix run "$root#install" -- ${
              lib.optionalString (host.keys.host == null) "--force-wipe"
            } "''${argv[@]}"
        ''
        + lib.optionalString (host.keys.host != null) ''
          case $force_wipe in
            0)
              ${ssh} ${login} ${lib.escapeShellArg booted} || {
                status=$?
                (( status != 1 )) || die "${name} runs another system; pass --force-wipe to reinstall it"
                return "$status"
              }
              ;;
            1)
            (
              umask 077
              scratch=''${ mktemp -d; }
              trap 'exit $((128 + BASH_TRAPSIG))' HUP INT TERM
              trap 'rm -rf -- "$scratch"' EXIT
              cd "$scratch" || exit
              mapfile -d $'\f' -t value < <(op inject --no-warning --in-file ${template})
              wait "$!"
              mkdir -p -- ${dirs}
              ${lib.concatImapStringsSep "\n" (
                index: secret:
                "${secret.value.render "\"\${value[${toString (index - 1)}]}\""} >${lib.escapeShellArg secret.value.path}"
              ) secrets}
              [[ ''${ ssh-keygen -y -f files${hostKeyFile} | tee files${hostKeyFile}.pub; } == ${lib.escapeShellArg host.keys.host}* ]] ||
                die "${name} key in 1Password differs from its configured identity"
              case $source_store in
                "") rom --platform nix build -- --out-link result ${installables} ;;
                *) nix copy --no-check-sigs --from "$source_store" ${out.diskoScript} ${out.toplevel} ;;
              esac
              previous=$(tscli list devices -o json | jq -r --arg host ${lib.escapeShellArg name} --arg domain ${lib.escapeShellArg os.local.site.network.tailnet.magicDnsSuffix} '
                .[] | select(.name == ($host + "." + $domain)) | .nodeId')
              tscli create key --expiry 1h --preauthorized ${
                lib.escapeShellArgs ([ "--description=install ${name}" ] ++ map (tag: "--tags=${tag}") tags)
              } -o json | jq -jer .key >${authKeyFile}
              ssh-keygen -q -t ed25519 -N "" -f "$scratch/transport"
              provision=(nixos-anywhere -i "$scratch/transport" ${sshOptionArgs} --target-host ${login} --build-on local --flake "$root#${name}" "$@")
              "''${provision[@]}" --extra-files files --phases kexec,disko,install
              [[ -z $previous ]] || xargs -r -I{} tscli delete device --device {} <<<"$previous"
              "''${provision[@]}" --phases reboot
            )
            ;;
          esac
          ${joined}
          printf '%s\n' ${lib.escapeShellArg "install: ${name} runs ${out.toplevel}"} >&2
        ''
        + "}\n";

      # --- [INSTALL]

      nix = nixFor pkgs;
      install = pkgs.writeShellApplication {
        name = "install";
        runtimeInputs = identityInputs ++ [
          pkgs.findutils
          pkgs.mkpasswd
          nix
          (pkgs.nixos-anywhere.override { inherit nix; })
          pkgs.local.tscli
          pkgs.rom
        ];
        text = identityPreamble "install" + ''
          argv=("$@")
          force_wipe=0
          source_store=""
          while (( $# )); do
            case $1 in
              --force-wipe) force_wipe=1; shift ;;
              --from) source_store=$2; shift 2 ;;
              *) break ;;
            esac
          done
          ${lib.concatMapAttrsStringSep "\n" installer installHosts}
          target=''${1-}
          declare -F "Host.$target" >/dev/null || {
            printf '%s\n' ${lib.escapeShellArg "usage: install [--force-wipe] [--from STORE] {${lib.concatStringsSep "|" (lib.attrNames installHosts)}} [nixos-anywhere options]"} >&2
            exit 2
          }
          shift
          "Host.$target" "$@"
        '';
        meta = {
          description = "Install a deployable NixOS host from this flake";
          hydraPlatforms = [ ];
        };
      };
    in
    {

      # --- [APPS]

      local.apps = {
        identity = pkgs.writeShellApplication {
          name = "identity";
          runtimeInputs = identityInputs;
          text = identityPreamble "identity" + ''
            target=''${1-}
            declare -F "Identity.$target" >/dev/null || {
              printf '%s\n' ${lib.escapeShellArg "usage: identity {${lib.concatStringsSep "|" (lib.attrNames identityRows)}}"} >&2
              exit 2
            }
            "Identity.$target"
            [[ ''${ sha256sum -- "$identities"; } == "$before" ]] ||
              printf 'identity: recorded new keys for %s in %s\n' "$target" "$identities" >&2
          '';
          meta.description = "Provision SSH keys in 1Password and register the host's login and signing key on GitHub";
        };
      }
      // lib.optionalAttrs (installHosts != { }) { inherit install; };
    };
}
