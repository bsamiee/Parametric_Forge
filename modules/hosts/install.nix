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
  # ASCII form feed between the values of one op inject bundle, since op strips other control characters
  separator = builtins.fromJSON ''"\u000c"'';

  # --- [SSH] ----------------------------------------------------------------------------

  sshOptions = [
    "ControlPath=none"
    "ServerAliveInterval=5"
    "BatchMode=yes"
  ];
  deploySshOpts = lib.cli.toCommandLineGNU { } { o = sshOptions; };
  # Oneshot units start without a timeout, so the boot wait carries its own bound
  deployBootTimeout = 300;
  deploySettle = "{ timeout ${toString deployBootTimeout} systemctl is-system-running --wait >/dev/null || { systemctl --failed --no-legend >&2; false; }; }";
in
{

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  _module.args = { inherit deployBootTimeout deploySettle; };

  # --- [DEFINITIONS] --------------------------------------------------------------------

  local.secrets.refs =
    lib.concatMapAttrs (
      _: host: lib.genAttrs (lib.attrValues host.keys.items) (_: { })
    ) config.local.hosts
    // lib.concatMapAttrs (name: _: { ${item name "ROOT_PASSWORD"}.field = "password"; }) deployHosts;

  # --- [OUTPUTS] ------------------------------------------------------------------------

  perSystem =
    { pkgs, ... }:
    let

      # --- [IDENTITY]

      # Collect each host's public keys before updating its row. A failed read leaves the registry intact.
      identityOf =
        name: host:
        let
          items = lib.attrsToList host.keys.items;
          template = pkgs.writeText "${name}-ssh.tpl" (
            lib.concatMapStrings (entry: "{{ ${refs.${entry.value}.ref} }}${separator}") items
          );
          record =
            kind: source:
            ''
              key=''${ ${source} | cut -d' ' -f1-2; }
              [[ $key == ssh-ed25519\ * ]] || die ${lib.escapeShellArg "${name} answered no Ed25519 ${kind} key"}
              fields+=(--arg ${kind} "$key")
            ''
            + lib.optionalString (kind == "user") (
              lib.concatMapStrings
                (endpoint: ''
                  registered=''${ gh api --paginate user/${endpoint} --jq '.[].key' | cut -d' ' -f1-2; }
                  grep -Fxq -- "$key" <<<"$registered" ||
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
            local keys key registered titles staged=""
            keys=''${ mktemp -d; }
            trap 'exit $((128 + BASH_TRAPSIG))' HUP INT TERM
            trap 'rm -rf -- "$keys"; [[ -z $staged ]] || rm -f -- "$staged"' EXIT
            titles=''${ op item list --vault ${vault} --format json | jq -r '.[].title'; }
            ${lib.concatMapAttrsStringSep "\n" (kind: title: ''
              grep -Fxq -- ${lib.escapeShellArg title} <<<"$titles" || {
                ssh-keygen -q -t ed25519 -N "" -C ${lib.escapeShellArg title} -f "$keys/${kind}"
                op item create --vault ${vault} --category "API Credential" --title ${lib.escapeShellArg title} "token[concealed]=$(<"$keys/${kind}")" >/dev/null
              }
            '') host.keys.items}
            mapfile -d $'\f' -t private < <(op inject --no-warning --in-file ${template})
            wait "$!"
            ${lib.concatImapStringsSep "\n" (index: entry: ''
              printf '%s\n' "''${private[${toString (index - 1)}]}" >"$keys/${entry.name}"
              ${record entry.name "ssh-keygen -y -f \"$keys/${entry.name}\""}
            '') items}
            ${lib.optionalString (!host.keys.items ? host) (
              record "host" (
                lib.removeSuffix "\n" ''
                  case ''${HOSTNAME%%.*} in
                    ${lib.escapeShellArg name}) cat /etc/ssh/ssh_host_ed25519_key.pub ;;
                    *) ssh-keyscan -q -t ed25519 ${lib.escapeShellArg host.fqdn} | cut -d' ' -f2- ;;
                  esac
                ''
              )
            )}
            ${lib.optionalString host.deploy ''
              grep -Fxq -- ${item name "ROOT_PASSWORD"} <<<"$titles" ||
                op item create --vault ${vault} --category password --title ${item name "ROOT_PASSWORD"} --generate-password=32,letters,digits >/dev/null
            ''}
            # Lock the directory across rename so simultaneous hosts merge into the latest registry.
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
      # identities.json sits in the checkout the command runs from, and its hash at start tells whether a run recorded keys
      identityPreamble = name: ''
        set -Eeuo pipefail
        shopt -s array_expand_once extglob inherit_errexit lastpipe nullglob varredir_close
        enable mkdir mktemp rm
        trap 'exit $((128 + BASH_TRAPSIG))' HUP INT TERM
        die() { printf '${name}: %s\n' "$*" >&2; exit 1; }
        root=''${ git rev-parse --show-toplevel; }
        identities=$root/modules/hosts/identities.json
        before=''${ sha256sum -- "$identities"; }
        ${lib.concatMapAttrsStringSep "\n" identityOf config.local.hosts}
      '';
      identityInputs = [
        pkgs._1password-cli
        pkgs.coreutils
        pkgs.flock
        pkgs.gh
        pkgs.git
        pkgs.gnugrep
        pkgs.jq
        pkgs.openssh
      ];

      # --- [INSTALLERS]

      # Each host's install is straight-line shell over the paths, refs, and tags its configuration states
      installer =
        name: host:
        let
          os = self.nixosConfigurations.${name}.config;
          inherit (os.local) disk machineSecrets;
          systemBuild = { inherit (os.system.build) diskoScript toplevel; };
          out = lib.mapAttrs (_: drv: builtins.unsafeDiscardStringContext drv.outPath) systemBuild;
          # Flake references keep the hosts' derivations out of the installer, as their closure exceeds a Darwin sandbox profile
          installables = lib.concatMapStringsSep " " (
            output: ''"$root#nixosConfigurations.${name}.config.system.build.${output}"''
          ) (lib.attrNames systemBuild);
          knownHosts = pkgs.writeText "${name}-known-hosts" "${host.address} ${host.keys.host}\n";
          ssh = "ssh ${lib.escapeShellArgs deploySshOpts} -oStrictHostKeyChecking=yes -oUserKnownHostsFile=${knownHosts}";
          booted = "test /run/booted-system -ef ${out.toplevel} -a /run/current-system -ef ${out.toplevel}";
          ready = "${booted} && ${deploySettle} && tailscale wait --timeout=${toString deployBootTimeout}s && tailscale status --json --peers=false";
          # Connection attempts span the reboot, and tailscale wait holds until the config-file auth key logs the node in
          joined = "id=$(${ssh} -oConnectionAttempts=90 root@${host.address} ${lib.escapeShellArg ready} | jq -er .Self.ID)";
          hostKeyFile =
            (lib.findFirst (
              key: key.type == "ed25519"
            ) (throw "${name} has no Ed25519 host key") os.services.openssh.hostKeys).path;
          authKeyFile = "files${machineSecrets.tailscaleAuthKey}";
          tags = lib.optionals (lib.elem "server" host.roles) os.local.site.network.tailnet.serverTags;
          # Extra files land under files/ at the path the installed system reads, installer keys under keys/ at the path disko reads
          raw = value: "printf %s ${value}";
          line = value: "printf '%s\\n' ${value}";
          secrets = lib.attrsToList (
            {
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
            }
            // lib.optionalAttrs host.encrypted {
              ${item name "DISK_KEY"} = {
                path = "keys${disk.keyFile}";
                render = raw;
              };
              ${item name "INITRD_SSH_HOST_KEY"} = {
                path = "files${disk.initrdHostKey}";
                render = line;
              };
            }
          );
          # Every row resolves in one op inject over a template of refs alone
          template = pkgs.writeText "${name}-secrets" (
            lib.concatMapStrings (secret: "{{ ${refs.${secret.name}.ref} }}${separator}") secrets
          );
          # Advertisements come over each server's verified SSH, so the binding trusts no first answer from plain HTTP
          advertisements = lib.optionalAttrs host.encrypted (
            lib.mapAttrs' (peer: lib.nameValuePair config.local.hosts.${peer}.fqdn) disk.advertisements
          );
          dirs = lib.escapeShellArgs (
            lib.unique (
              map dirOf (
                [ authKeyFile ]
                ++ map (secret: secret.value.path) secrets
                ++ lib.mapAttrsToList (_: path: "keys${path}") advertisements
              )
            )
          );
          sshOptionArgs = lib.concatMapStringsSep " " (
            option: "--ssh-option ${lib.escapeShellArg option}"
          ) sshOptions;
          encryptionArgs = lib.concatMapStringsSep " " (
            target: "--disk-encryption-keys ${target} keys${target}"
          ) (lib.optionals host.encrypted ([ disk.keyFile ] ++ lib.attrValues advertisements));
          diskKey = refs.${item name "DISK_KEY"}.item;
          initrdKey = refs.${item name "INITRD_SSH_HOST_KEY"}.item;
        in
        ''
          Host.${name}() {
            Identity.${name}
            # Keys recorded now reach the configuration only through a fresh evaluation
            [[ ''${ sha256sum -- "$identities"; } == "$before" ]] || exec nix run "$root#install" -- "''${argv[@]}"
        ''
        + lib.optionalString (host.keys.host != null) ''
          # Exit 255 means no session under the configured host key, as on a provider image or installer
          ${ssh} root@${host.address} ${lib.escapeShellArg booted} 2>/dev/null || {
            case $?:$force_wipe in
              255:* | *:1) ;;
              *) die "${name} runs another system; pass --force-wipe to reinstall it" ;;
            esac
            (
              umask 077
              scratch=''${ mktemp -d; }
              trap 'exit $((128 + BASH_TRAPSIG))' HUP INT TERM
              trap 'rm -rf -- "$scratch"' EXIT
              cd "$scratch" || exit
              ${lib.optionalString host.encrypted ''
                op item get ${diskKey} --vault ${vault} >/dev/null 2>&1 ||
                  op item create --vault ${vault} --category password --title ${diskKey} --generate-password=64,letters,digits >/dev/null
                op item get ${initrdKey} --vault ${vault} >/dev/null 2>&1 || {
                  ssh-keygen -q -t ed25519 -N "" -C ${initrdKey} -f initrd-key
                  op item create --vault ${vault} --category "API Credential" --title ${initrdKey} "token[concealed]=$(<initrd-key)" >/dev/null
                }
              ''}
              mapfile -d $'\f' -t value < <(op inject --no-warning --in-file ${template})
              wait "$!"
              mkdir -p -- ${dirs}
              ${lib.concatImapStringsSep "\n" (
                index: secret:
                "${secret.value.render "\"\${value[${toString (index - 1)}]}\""} >${lib.escapeShellArg secret.value.path}"
              ) secrets}
              [[ ''${ ssh-keygen -y -f files${hostKeyFile} | tee files${hostKeyFile}.pub; } == ${lib.escapeShellArg host.keys.host}* ]] ||
                die "${name} key in 1Password differs from its configured identity"
              ${lib.concatMapAttrsStringSep "\n" (fqdn: path: ''
                ssh root@${fqdn} curl -sf http://127.0.0.1:${self.lib.infrastructure.tangPort}/adv >keys${path} ||
                  die "${fqdn} serves no Tang advertisement; add ${name} to the hosts and deploy it first"
              '') advertisements}
              rom --platform nix build -- --out-link result ${installables}
              # Auth key expires an hour after minting, so minting follows the build
              tscli create key --expiry 1h --preauthorized ${
                lib.escapeShellArgs ([ "--description=install ${name}" ] ++ map (tag: "--tags=${tag}") tags)
              } -o json | jq -jer .key >${authKeyFile}
              nixos-anywhere ${sshOptionArgs} --target-host root@${host.address} --build-on local \
                --store-paths ${out.diskoScript} ${out.toplevel} --extra-files files ${encryptionArgs} "$@"
            )
          }
          # Encrypted host whose Tang and TPM pins stay silent takes its disk key through the initrd sshd
          ${joined} || ${lib.optionalString host.encrypted "{ ${diskUnlock name host} && ${joined}; } ||"} die "${name} did not boot ${out.toplevel}, settle, and join the tailnet"
          # Reinstall joins as a new device, which takes the host's tailnet name from the old one
          tscli list devices -o json |
            jq -r --arg id "$id" --arg fqdn ${lib.escapeShellArg host.fqdn} '.[] | select(.nodeId != $id and .name == $fqdn).nodeId' |
            xargs -r -I{} tscli delete device --device {}
          tscli set device name --device "$id" --name ${name}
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
          [[ ''${1-} != --force-wipe ]] || { force_wipe=1; shift; }
          ${lib.concatMapAttrsStringSep "\n" installer deployHosts}
          target=''${1-}
          declare -F "Host.$target" >/dev/null || {
            printf '%s\n' ${lib.escapeShellArg "usage: install [--force-wipe] {${lib.concatStringsSep "|" (lib.attrNames deployHosts)}} [nixos-anywhere options]"} >&2
            exit 2
          }
          shift
          "Host.$target" "$@"
        '';
        meta.description = "Install a deployable NixOS host from this flake";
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
              printf '%s\n' ${lib.escapeShellArg "usage: identity {${lib.concatStringsSep "|" (lib.attrNames config.local.hosts)}}"} >&2
              exit 2
            }
            "Identity.$target"
            [[ ''${ sha256sum -- "$identities"; } == "$before" ]] ||
              printf 'identity: recorded new keys for %s in %s\n' "$target" "$identities" >&2
          '';
          meta.description = "Provision SSH keys in 1Password and register the host's login and signing key on GitHub";
        };
      }
      // lib.optionalAttrs (deployHosts != { }) { inherit install; };
    };
}
