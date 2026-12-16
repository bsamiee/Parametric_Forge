{
  aspects,
  config,
  inputs,
  lib,
  mkDerived,
  siteOptions,
  ...
}:
let
  inherit (lib) mkOption types;
  inherit (config.local.secrets) refs vault;

  # --- [NIX_CREDENTIALS] ----------------------------------------------------------------

  # Daemon cache and GitHub credentials render through opnix on servers and secrets-refresh on workstations
  nixCredentials = value: {
    aws = ''
      [default]
      aws_access_key_id = ${value "NIX_CACHE_R2_ACCESS_KEY"}
      aws_secret_access_key = ${value "NIX_CACHE_R2_SECRET_KEY"}
    '';
    tokens = ''
      access-tokens = github.com=${value "GITHUB_TOKEN"}
    '';
  };
  # ASCII form feed between the values of one op inject bundle, since op strips other control characters
  separator = builtins.fromJSON ''"\u000c"'';

  # --- [GOOGLE] -------------------------------------------------------------------------

  googleFiles = {
    GOOGLE_ADC = cfg: "${cfg.xdg.configHome}/gcloud/application_default_credentials.json";
    RCLONE_CONF = cfg: "${cfg.xdg.configHome}/rclone/rclone.conf";
    # The sign-in of the Mac's default Antigravity profile, whichever account holds it
    ANTIGRAVITY_OAUTH =
      cfg: "${cfg.home.homeDirectory}/.gemini/antigravity-cli/antigravity-oauth-token";
  }
  // (
    config.local.google.slots
    |> lib.filterAttrs (_: slot: slot.colab)
    |> lib.mapAttrs' (
      name: _:
      lib.nameValuePair "GOOGLE_COLAB_ADC_${lib.toUpper name}" (
        cfg: "${cfg.xdg.stateHome}/colab/${name}/adc.json"
      )
    )
  );
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.secrets = {
    vault = mkOption { type = types.str; };
    # Item references by environment name; owner files add their rows and every op caller reads them
    refs = mkOption {
      type = types.attrsOf (
        types.submodule (
          { name, config, ... }:
          {
            options = {
              item = mkOption {
                type = types.str;
                default = name;
              };
              field = mkOption {
                type = types.str;
                default = "token";
              };
              # Workstation session exports the row under its name
              session = mkOption {
                type = types.bool;
                default = false;
              };
              ref = mkDerived types.str "op://${vault}/${config.item}/${config.field}";
            };
          }
        )
      );
      default = { };
    };
  };

  # --- [DEFINITIONS] --------------------------------------------------------------------

  config.local.secrets = {
    vault = "Tokens";
    refs =
      lib.mapAttrs (_: row: row // { session = true; }) (
        lib.genAttrs [
          "GOOGLE_DEVELOPER_KNOWLEDGE_API_KEY"
          "GOG_KEYRING_PASSWORD"
          "EXA_API_KEY"
          "TAVILY_API_KEY"
          "CONTEXT7_API_KEY"
          "BLENDERMCP_SKETCHFAB_API_KEY"
          "BLENDERMCP_POLYPIZZA_API_KEY"
          "GITHUB_TOKEN"
          "GH_PROJECTS_TOKEN"
          "GITHUB_APP_ID"
          "GITHUB_APP_INSTALLATION_ID"
          "GITHUB_APP_PRIVATE_KEY"
          "HOSTINGER_API_TOKEN"
          "ARENA_TOKEN"
          "RAINDROP_TOKEN"
          "OPENALEX_API_KEY"
          "R2_ACCESS_KEY_ID"
          "R2_SECRET_ACCESS_KEY"
          "BACKBLAZE_ACCESS_KEY_ID"
          "BACKBLAZE_SECRET_ACCESS_KEY"
          "CLOUDFLARE_API_TOKEN"
          "OPENTOPOGRAPHY_API_KEY"
          "GODADDY_API_TOKEN"
          "CODERABBIT_API_KEY"
          "CLIMICROSOFT365_ENTRAAPPID"
          "CLIMICROSOFT365_TENANT"
          "MICROSOFT_AGENT_CERTIFICATE"
          "NODE_AUTH_TOKEN"
          "CARGO_REGISTRY_TOKEN"
        ] (_: { })
        // {
          GH_TOKEN.item = "GH_PROJECTS_TOKEN";
          TSCLI_OAUTH_CLIENT_ID.item = "TAILSCALE_OAUTH_CLIENT_ID";
          TSCLI_OAUTH_CLIENT_SECRET = {
            item = "TAILSCALE_OAUTH_CLIENT_SECRET";
            field = "credential";
          };
          AWS_ACCESS_KEY_ID.field = "credential";
          AWS_SECRET_ACCESS_KEY.field = "credential";
          DIGITALOCEAN_ACCESS_TOKEN = {
            item = "DIGITALOCEAN_TOKEN";
            field = "credential";
          };
          XCODES_USERNAME = {
            item = "APPLE_ID";
            field = "credential";
          };
          XCODES_PASSWORD = {
            item = "APPLE_ID_PASSWORD";
            field = "password";
          };
        }
      )
      // lib.mapAttrs (_: _: { field = "notesPlain"; }) googleFiles
      // {
        NIX_CACHE_R2_ACCESS_KEY = {
          item = "NIX_CACHE_R2";
          field = "username";
        };
        NIX_CACHE_R2_SECRET_KEY = {
          item = "NIX_CACHE_R2";
          field = "password";
        };
        NIX_CACHE_SIGNING_KEY = { };
        OP_SERVICE_ACCOUNT_TOKEN = { };
        # Tailnet webhook signing secret the infrastructure stack copies from Tailscale
        TAILSCALE_WEBHOOK_SECRET.field = "password";
        GOOGLE_WORKSPACE_GAM_OAUTH2 = { };
        GOOGLE_WORKSPACE_GAM_CLIENT_SECRETS = { };
        GOOGLE_WORKSPACE_SERVICE_ACCOUNT = { };
      };
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config.flake.modules = {

    # --- [NIXOS]

    nixos = {

      base = {
        imports = [ aspects.nixos.secrets ];
      };

      secrets =
        { config, lib, ... }:
        let
          cfg = config.local.machineSecrets;
          opnix = config.services.onepassword-secrets;
          inherit (config.local) host user;
          # The installer writes the token for opnix's group, and other hosts share the directory with wheel
          secretDirGroup =
            {
              true = "onepassword-secrets";
              false = "wheel";
            }
            .${lib.boolToString host.deploy};
        in
        {
          imports = [ inputs.opnix.nixosModules.default ];

          options.local.machineSecrets = {
            dir = mkDerived types.str "/var/lib/secrets";
            opServiceAccount = mkDerived types.str "${cfg.dir}/op-service-account";
            tailscaleAuthKey = mkDerived types.str "${cfg.dir}/tailscale-auth-key";
            rootPassword = mkDerived types.str "${cfg.dir}/root-password";
          };

          config = lib.mkMerge [
            {
              systemd.tmpfiles.settings = {
                secrets.${cfg.dir}.d = {
                  mode = "0750";
                  user = "root";
                  group = secretDirGroup;
                };
                ssh.${dirOf host.keys.identityFile}.d = {
                  user = user.username;
                  group = "users";
                  mode = "0700";
                };
              };
              # One ResolveAll per run, hashes on tmpfs so a boot restarts nothing twice, and a poll picks up rotations
              services.onepassword-secrets = {
                enable = opnix.secrets != { };
                # Home Manager's session cache resolves through the same token
                users = lib.mkIf host.homeManager [ user.username ];
                # OpenSSH reads a private key only with its closing newline, which 1Password drops
                secrets.userSshKey.reference = refs.${host.keys.items.user}.ref;
                templates.userSshKey = {
                  path = host.keys.identityFile;
                  content = "${opnix.placeholder.userSshKey}\n";
                  owner = user.username;
                  group = "users";
                  mode = "0600";
                };
                tokenFile = cfg.opServiceAccount;
                outputDir = "/run/secrets";
                systemdIntegration = {
                  changeDetection.hashFile = "/run/opnix/secret-hashes.json";
                  polling.enable = true;
                };
              };
            }
            (lib.mkIf opnix.enable {
              # Watcher reruns the whole resolution after every write it makes
              systemd.paths.opnix-secrets-watcher.enable = false;
              # Upstream unit scripts leave command substitutions unquoted, which strict checks refuse
              systemd.services.opnix-secrets.enableStrictShellChecks = false;
              systemd.services.opnix-secrets-poll.enableStrictShellChecks = false;
            })
          ];
        };

      role-server =
        { config, lib, ... }:
        let
          inherit (config.local.nix) secretFiles;
          credentials = nixCredentials (
            name: config.services.onepassword-secrets.placeholder.${lib.toCamelCase name}
          );
        in
        {
          services.onepassword-secrets = lib.mkMerge [
            # Every daemon fetches flake inputs from GitHub, and an anonymous one shares a rate limit with its address
            {
              secrets.githubToken.reference = refs.GITHUB_TOKEN.ref;
              templates.nixTokens = {
                path = secretFiles.tokens;
                content = credentials.tokens;
                # nix-daemon loads !include nix-tokens.conf once at startup, so restart it whenever its hash changes
                services = [ "nix-daemon" ];
              };
            }
            (lib.mkIf config.local.nix.publish {
              secrets =
                lib.genAttrs' [ "NIX_CACHE_R2_ACCESS_KEY" "NIX_CACHE_R2_SECRET_KEY" ] (
                  name: lib.nameValuePair (lib.toCamelCase name) { reference = refs.${name}.ref; }
                )
                // {
                  nixCacheSigningKey = {
                    reference = refs.NIX_CACHE_SIGNING_KEY.ref;
                    path = secretFiles.signingKey;
                  };
                };
              templates.nixAwsCredentials = {
                path = secretFiles.awsCredentials;
                content = credentials.aws;
              };
              # Publisher rereads AWS credentials per drain run, so a change only orders it
              systemdIntegration.services = [ "nix-publish" ];
            })
          ];
        };
    };

    # --- [HOME_MANAGER]

    homeManager.base =
      {
        config,
        lib,
        osConfig,
        pkgs,
        zshOrder,
        ...
      }:
      let
        inherit (pkgs.stdenv.hostPlatform) isDarwin;
        inherit (config.local) host;
        inherit (osConfig.local.nix) enrollmentCache secretFiles;
        writesNixFiles = !host.deploy;

        # --- [PATHS]

        secretDir = "${config.xdg.stateHome}/op";
        opCache = "${secretDir}/session.sh";
        opManifest = "${opCache}.manifest";
        gamDir = "${config.xdg.configHome}/gam";
        gamServiceAccount = "${gamDir}/oauth2service.json";

        # --- [SECRET_BUNDLE]

        # Seed missing files once so each client keeps its refreshed credentials.
        fileRows = {
          "${gamDir}/oauth2.txt" = "GOOGLE_WORKSPACE_GAM_OAUTH2";
          "${gamDir}/client_secrets.json" = "GOOGLE_WORKSPACE_GAM_CLIENT_SECRETS";
          ${gamServiceAccount} = "GOOGLE_WORKSPACE_SERVICE_ACCOUNT";
        }
        // lib.mapAttrs' (name: path: lib.nameValuePair (path config) name) googleFiles;
        sessionNames = lib.attrNames (lib.filterAttrs (_: row: row.session) refs);
        tokenNames = sessionNames ++ [ "OP_SERVICE_ACCOUNT_TOKEN" ];
        inject = name: "{{ ${refs.${name}.ref} }}";
        credentials = nixCredentials inject;
        # opnix writes the daemon's credentials on a deployed host
        nixFiles = lib.optionals writesNixFiles [
          {
            path = secretFiles.awsCredentials;
            text = credentials.aws;
          }
          {
            path = secretFiles.tokens;
            text =
              credentials.tokens
              + lib.optionalString (enrollmentCache != null) "extra-substituters = ${enrollmentCache}\n";
          }
        ];
        # A missing application sign-in must never block the SSH key or the session cache.
        keys =
          lib.optionalAttrs isDarwin { ${host.keys.identityFile} = "${inject host.keys.items.user}\n"; }
          // lib.optionalAttrs writesNixFiles { ${secretFiles.signingKey} = inject "NIX_CACHE_SIGNING_KEY"; };
        bundleText = lib.concatMapStrings (part: part + separator) (
          map inject sessionNames ++ lib.catAttrs "text" nixFiles ++ lib.attrValues keys
        );
        nixIndex = lib.length sessionNames;
        keyIndex = nixIndex + lib.length nixFiles;

        # --- [SESSION_CACHE]

        stampName = "SESSION_CACHE_STAMP";
        # A current stamp with every token present leaves nothing for the export lines to do
        cacheHeader = ''
          [ "''${${stampName}:-}" = "@stamp@" ] || unset @unset_names@
          export ${stampName}="@stamp@"
          [ -z "${lib.foldr (name: held: "\${${name}:+${held}}") "1" tokenNames}" ] || return 0
        '';
        manifestHash =
          {
            inherit
              bundleText
              keys
              tokenNames
              cacheHeader
              ;
            seeds = lib.mapAttrs (_: inject) fileRows;
            account = refs.OP_SERVICE_ACCOUNT_TOKEN.ref;
            cacheFormat = 6;
          }
          |> builtins.toJSON
          |> builtins.hashString "sha256";

        # --- [SECRETS_REFRESH]

        opBin = lib.getExe pkgs._1password-cli;
        serviceAccountFallback = osConfig.local.machineSecrets.opServiceAccount;
        refreshFlags = {
          "--reauth" = "Re-authenticate 1Password service account token";
          "--publish" = "Store this host's sign-in files in the vault, where every other host seeds them";
        };
        secretsRefreshWorker = pkgs.writeShellApplication {
          name = "secrets-refresh-worker";
          runtimeInputs = [
            pkgs.coreutils
            pkgs.diffutils
            pkgs.gnugrep
            pkgs.jq
          ];
          text = ''
            set -Eeuo pipefail
            umask 077
            shopt -s array_expand_once extglob inherit_errexit lastpipe nullglob varredir_close
            trap 'exit $((128 + BASH_TRAPSIG))' HUP INT TERM
            usage='usage: secrets-refresh [--reauth | --publish]'
            reauth=0 publish=0
            case ''${1-} in
              --reauth) reauth=1 ;;
              --publish) publish=1 ;;
              -h | --help) printf '%s\n' "$usage"; exit 0 ;;
              "") ;;
              *) printf '%s\n' "$usage" >&2; exit 2 ;;
            esac

            cache_file=${lib.escapeShellArg opCache}
            account_file=${lib.escapeShellArg "${secretDir}/service-account"}
            token_file=$account_file
            ${
              {
                true = ''
                  op_tmp=''${ /usr/bin/getconf DARWIN_USER_TEMP_DIR; }
                  reauth_account() {
                    local tmp
                    tmp=''${| mk_tmp "$account_file"; } || return 1
                    env -i HOME="$HOME" XDG_CONFIG_HOME=${lib.escapeShellArg config.xdg.configHome} TMPDIR="$op_tmp" \
                      ${opBin} read --force --out-file "$tmp" ${lib.escapeShellArg refs.OP_SERVICE_ACCOUNT_TOKEN.ref} >/dev/null \
                      && [[ -s $tmp ]] && mv -fT -- "$tmp" "$account_file"
                  }
                '';
                false = ''
                  op_tmp=''${XDG_RUNTIME_DIR:-''${TMPDIR:-/tmp}}
                  ((reauth)) || [[ -s $token_file || ! -r ${lib.escapeShellArg serviceAccountFallback} ]] ||
                    token_file=${lib.escapeShellArg serviceAccountFallback}
                  reauth_account() {
                    printf 'secrets-refresh: provision %s or %s\n' "$account_file" ${lib.escapeShellArg serviceAccountFallback} >&2
                    return 1
                  }
                '';
              }
              .${lib.boolToString isDarwin}
            }

            tmp_files=()
            trap 'rm -f -- "''${tmp_files[@]}"' EXIT
            mk_tmp() { REPLY=''${ mktemp "$1.XXXXXX"; } && tmp_files+=("$REPLY"); }
            commit() {
              local tmp
              tmp=''${| mk_tmp "$2"; }
              printf '%s' "$1" >"$tmp"
              cmp -s "$tmp" "$2" && { chmod -- 600 "$2"; REPLY=0; return 0; }
              mv -fT -- "$tmp" "$2"
              chmod -- 600 "$2"
              REPLY=1
            }

            ((!reauth)) || reauth_account || exit 1
            [[ -s $token_file ]] || {
              printf 'secrets-refresh: service account token is missing at %s\n' "$token_file" >&2
              exit 1
            }
            sa_token=$(<"$token_file")
            # env expands the selected variable before clearing the inherited environment, keeping the token out of argv
            op() {
              # shellcheck disable=SC2016
              OP_SERVICE_ACCOUNT_TOKEN="$sa_token" env -i -S 'OP_SERVICE_ACCOUNT_TOKEN=''${OP_SERVICE_ACCOUNT_TOKEN}' \
                HOME="$HOME" TMPDIR="$op_tmp" ${opBin} "$@"
            }

            # The owner signs in on one host. That host stores the files, and each other host seeds the ones it lacks.
            ((!publish)) || {
              titles=''${ op item list --vault ${lib.escapeShellArg vault} --format json | jq -r '.[].title'; }
              store() {
                local template
                local -a verb=(create)
                template=''${| mk_tmp "$2"; }
                # A template file keeps the sign-in out of argv
                jq -n --arg title "$1" --rawfile value "$2" \
                  '{title: $title, category: "SECURE_NOTE", fields: [{id: "notesPlain", type: "STRING", purpose: "NOTES", value: $value}]}' >"$template"
                ! grep -Fxq -- "$1" <<<"$titles" || verb=(edit "$1")
                op item "''${verb[@]}" --vault ${lib.escapeShellArg vault} --template "$template" >/dev/null
              }
              ${lib.concatMapAttrsStringSep "\n" (name: path: ''
                [[ ! -s ${lib.escapeShellArg (path config)} ]] || store ${name} ${lib.escapeShellArg (path config)}
              '') googleFiles}
              exit 0
            }

            mapfile -d $'\f' -t parts < <(op inject <${pkgs.writeText "session-secrets.tpl" bundleText})
            wait "$!" || {
              printf 'WARNING: op inject failed; %s keeps its previous tokens. After rotating the service-account token, %s.\n' "$cache_file" ${
                lib.escapeShellArg (
                  if isDarwin then
                    "run secrets-refresh --reauth"
                  else
                    "write the new one to ${serviceAccountFallback}"
                )
              } >&2
              exit 1
            }

            # One export line per token keeps a value the shell already holds
            # shellcheck disable=SC2016
            printf -v body ${
              lib.escapeShellArg (
                lib.concatMapStrings (name: "[ -n \"\${${name}:-}\" ] || export ${name}=%q\\n") tokenNames
              )
            } "''${parts[@]:0:${toString (lib.length sessionNames)}}" "$sa_token"
            # Names the previous cache exported leave shells along with the current ones on the next stamp change; its export
            # lines name them, as its unset line would carry every name any earlier cache held, wrapper defaults included
            mapfile -t unset_names < <({
              printf '%s\n' ${lib.escapeShellArgs tokenNames}
              [[ ! -s $cache_file ]] || sed -nE 's/^.*\|\| export ([A-Za-z_][A-Za-z0-9_]*)=.*$/\1/p' "$cache_file"
            } | LC_ALL=C sort -u)
            wait "$!"
            # shellcheck disable=SC2016
            header=${lib.escapeShellArg (lib.removeSuffix "\n" cacheHeader)}
            header="''${header//@unset_names@/''${unset_names[*]}}"
            stamp=''${ sha256sum <<<"$header"$'\n'"$body"; }

            rm -f -- ${lib.escapeShellArg opManifest}
            credentialsChanged=0
            ${lib.concatImapStringsSep "\n" (index: file: ''
              commit "''${parts[${toString (nixIndex + index - 1)}]}" ${lib.escapeShellArg file.path}
              (( credentialsChanged |= REPLY )) || :
            '') nixFiles}
            (( ! credentialsChanged )) || ${
              {
                true = "sudo -n /bin/launchctl kickstart -k system/org.nixos.nix-daemon";
                false = "sudo -n systemctl try-restart nix-daemon.service";
              }
              .${lib.boolToString isDarwin}
            } || printf 'secrets-refresh: WARNING: unable to restart nix-daemon; reload manually for updated nix-tokens.conf\n' >&2
            commit "''${header//@stamp@/''${stamp:0:16}}"$'\n'"$body" "$cache_file"
            ${lib.concatImapStringsSep "\n" (index: path: ''
              [[ -s ${lib.escapeShellArg path} ]] ||
                commit "''${parts[${toString (keyIndex + index - 1)}]}" ${lib.escapeShellArg path}
            '') (lib.attrNames keys)}

            # Empty fields preserve the position of files the client has already refreshed.
            seeds=''${
              ${lib.concatMapAttrsStringSep "\n" (path: name: ''
                [[ -s ${lib.escapeShellArg path} ]] || printf %s ${lib.escapeShellArg (inject name)}
                printf '\f'
              '') fileRows}
            }
            [[ -z ''${seeds//$'\f'/} ]] || {
              mapfile -d $'\f' -t files < <(printf %s "$seeds" | op inject)
              wait "$!"
              ${lib.concatImapStringsSep "\n" (index: path: ''
                [[ -s ${lib.escapeShellArg path} || -z ''${files[${toString (index - 1)}]} ]] || {
                  install -d -m 0700 ${lib.escapeShellArg (dirOf path)}
                  commit "''${files[${toString (index - 1)}]}" ${lib.escapeShellArg path}
                }
              '') (lib.attrNames fileRows)}
            }
            commit ${lib.escapeShellArg "${manifestHash}\n"} ${lib.escapeShellArg opManifest}
          '';
        };
        secretsRefresh = pkgs.writeShellApplication {
          name = "secrets-refresh";
          runtimeInputs = [
            pkgs.coreutils
            pkgs.flock
          ];
          text = ''
            umask 077
            case ''${1-} in
              -h | --help) exec ${lib.getExe secretsRefreshWorker} "$@" ;;
            esac
            install -d -m 0700 ${lib.escapeShellArg secretDir}
            exec flock --close ${lib.escapeShellArg "${secretDir}/refresh.lock"} ${lib.getExe secretsRefreshWorker} "$@"
          '';
        };
      in
      {
        imports = [ siteOptions ];

        # --- [OPTIONS]

        options.local.secrets = {
          sessionCache = mkDerived lib.types.str opCache;
          gamServiceAccount = mkDerived lib.types.str gamServiceAccount;
          cacheNames = mkDerived (lib.types.listOf lib.types.str) (tokenNames ++ [ stampName ]);
        };

        # --- [PACKAGES]

        config.home.packages = [
          pkgs._1password-cli
          secretsRefresh
        ];

        # --- [GAM]

        config.home.sessionVariables.GAMCFGDIR = gamDir;

        # --- [ACTIVATION]

        config.home.activation.injectSecretsFromVault =
          lib.hm.dag.entryAfter ([ "linkGeneration" ] ++ lib.optional isDarwin "setupLaunchAgents")
            ''
              [[ ${
                lib.concatMapStringsSep " && " (path: "-s ${lib.escapeShellArg path}") (
                  [
                    opCache
                    opManifest
                  ]
                  ++ lib.catAttrs "path" nixFiles
                  ++ lib.attrNames keys
                  ++ lib.attrNames fileRows
                )
              } && $(<${lib.escapeShellArg opManifest}) == ${lib.escapeShellArg manifestHash} ]] || {
                verboseEcho "Injecting secrets from 1Password vault"
                run ${lib.getExe secretsRefresh} || :
              }
            '';

        # --- [ZSH_INIT]

        config.programs.zsh = {
          envExtra = lib.mkOrder zshOrder.env.sessionCache ''
            _session-cache-load() {
              [[ -n $1 ]] && source ${lib.escapeShellArg opCache} ||
                [[ -z ''${${stampName}-} ]] || unset ${lib.escapeShellArgs config.local.secrets.cacheNames}
            }
            if [[ -o interactive ]] && zmodload -F zsh/stat b:zstat 2>/dev/null; then
              typeset -g _session_cache_key=unloaded
              _session-cache-refresh() {
                local -A st
                local key=
                ! zstat -H st -- ${lib.escapeShellArg opCache} 2>/dev/null || key="$st[device]:$st[inode]:$st[mtime]"
                [[ $key != "$_session_cache_key" ]] || return 0
                _session-cache-load "$key" && _session_cache_key=$key
                return 0
              }
              _session-cache-refresh
            else
              [[ -r ${lib.escapeShellArg opCache} ]] && _session-cache-load present || _session-cache-load ""
              unfunction _session-cache-load
            fi
          '';
          initContent = lib.mkOrder zshOrder.sessionCacheRefresh ''
            (( ! $+functions[_session-cache-refresh] )) || add-zsh-hook precmd _session-cache-refresh
          '';
        };

        # --- [COMPLETION]

        # JSON is YAML 1.2, which Carapace reads
        config.xdg.configFile."carapace/specs/secrets-refresh.yaml".text = builtins.toJSON {
          name = "secrets-refresh";
          description = "Refresh the 1Password session cache, Nix credentials, and secret files";
          flags = refreshFlags // {
            "-h, --help" = "Show usage";
          };
        };
      };
  };
}
