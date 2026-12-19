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
  deployHosts = lib.filterAttrs (_: host: host.deploy) config.local.hosts;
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
      inherit (host) deploy;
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
      deploy = false;
      ref.field = "public_key";
      create = _: title: ''
        op item create --vault ${vault} --category "SSH Key" --title ${title} --ssh-generate-key Ed25519 >/dev/null
      '';
      publicKey = kind: ''cat -- "$keys/${kind}"'';
      register = false;
      scan = "";
    });

  # --- [SSH] ----------------------------------------------------------------------------

  sshOptions = [ "ServerAliveInterval=5" ];
  deploySshOpts = lib.cli.toCommandLineGNU { } { o = sshOptions; };
  deployBootTimeout = 300;
  deploySettle = "{ timeout ${toString deployBootTimeout} systemctl is-system-running --wait >/dev/null || { systemctl --failed --no-legend >&2; false; }; }";
in
{

  # --- [DEFINITIONS] --------------------------------------------------------------------

  local.secrets.refs =
    lib.concatMapAttrs (_: row: lib.genAttrs (lib.attrValues row.items) (_: row.ref)) identityRows
    // lib.concatMapAttrs (name: _: { ${item name "ROOT_PASSWORD"}.field = "password"; }) deployHosts;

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
            ${lib.optionalString row.deploy ''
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
          knownHosts = pkgs.writeText "${name}-known-hosts" "${host.address} ${host.keys.host}\n";
          ssh = "ssh ${lib.escapeShellArgs deploySshOpts} -oStrictHostKeyChecking=yes -oUserKnownHostsFile=${knownHosts}";
          booted = "test /run/booted-system -ef ${out.toplevel} -a /run/current-system -ef ${out.toplevel}";
          ready = "${booted} && ${deploySettle} && tailscale wait --timeout=${toString deployBootTimeout}s && tailscale status --json --peers=false";
          login = "${deployUser host}@${host.address}";
          joined = "id=$(${ssh} -oConnectionAttempts=90 ${login} ${lib.escapeShellArg ready} | jq -er .Self.ID)";
          hostKeyFile =
            (lib.findFirst (
              key: key.type == "ed25519"
            ) (throw "${name} has no Ed25519 host key") os.services.openssh.hostKeys).path;
          authKeyFile = "files${machineSecrets.tailscaleAuthKey}";
          tags = lib.optionals (lib.elem "server" host.roles) os.local.site.network.tailnet.serverTags;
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
            [[ ''${ sha256sum -- "$identities"; } == "$before" ]] || exec nix run "$root#install" -- "''${argv[@]}"
        ''
        + lib.optionalString (host.keys.host != null) ''
          ${ssh} ${login} ${lib.escapeShellArg booted} 2>/dev/null || {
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
              mapfile -d $'\f' -t value < <(op inject --no-warning --in-file ${template})
              wait "$!"
              mkdir -p -- ${dirs}
              ${lib.concatImapStringsSep "\n" (
                index: secret:
                "${secret.value.render "\"\${value[${toString (index - 1)}]}\""} >${lib.escapeShellArg secret.value.path}"
              ) secrets}
              [[ ''${ ssh-keygen -y -f files${hostKeyFile} | tee files${hostKeyFile}.pub; } == ${lib.escapeShellArg host.keys.host}* ]] ||
                die "${name} key in 1Password differs from its configured identity"
              rom --platform nix build -- --out-link result ${installables}
              tscli create key --expiry 1h --preauthorized ${
                lib.escapeShellArgs ([ "--description=install ${name}" ] ++ map (tag: "--tags=${tag}") tags)
              } -o json | jq -jer .key >${authKeyFile}
              nixos-anywhere ${sshOptionArgs} --target-host ${login} --build-on local \
                --store-paths ${out.diskoScript} ${out.toplevel} --extra-files files "$@"
            )
          }
          ${joined} || die "${name} did not boot ${out.toplevel}, settle, and join the tailnet"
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
      // lib.optionalAttrs (deployHosts != { }) { inherit install; };
    };
}
