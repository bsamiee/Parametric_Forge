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
  inherit (config.local.secrets) refs signIns vault;
  sessionNames = refs |> lib.filterAttrs (_: row: row.session) |> lib.attrNames;
  tokenNames = sessionNames ++ [ "OP_SERVICE_ACCOUNT_TOKEN" ];

  # --- [NIX_CREDENTIALS] ----------------------------------------------------------------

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
  bundle = lib.concatMapStrings (part: part + builtins.fromJSON ''"\u000c"'');
  inject = name: "{{ ${refs.${name}.ref} }}";
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.secrets = {
    vault = mkOption { type = types.str; };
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
    signIns = mkOption {
      type = types.attrsOf (types.functionTo types.str);
      default = { };
    };
    tokenNames = mkDerived (types.listOf types.str) tokenNames;
  };

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  config._module.args.injectBundle = names: bundle (map inject names);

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
      // lib.mapAttrs (_: _: { field = "notesPlain"; }) signIns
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
          inherit (config.users.users.${user.username}) group;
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
                  inherit group;
                  user = user.username;
                  mode = "0700";
                };
              };
              services.onepassword-secrets = {
                enable = opnix.secrets != { };
                users = lib.mkIf host.homeManager [ user.username ];
                secrets.userSshKey.reference = refs.${host.keys.items.user}.ref;
                templates.userSshKey = {
                  path = host.keys.identityFile;
                  inherit group;
                  content = "${opnix.placeholder.userSshKey}\n";
                  owner = user.username;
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
              systemd.paths.opnix-secrets-watcher.enable = false;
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
            {
              secrets.githubToken.reference = refs.GITHUB_TOKEN.ref;
              templates.nixTokens = {
                path = secretFiles.tokens;
                content = credentials.tokens;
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
        inherit (osConfig.local.nix) secretFiles;
        writesNixFiles = !host.deploy;

        # --- [PATHS]

        secretDir = "${config.xdg.stateHome}/op";
        opCache = "${secretDir}/session.sh";
        opManifest = "${opCache}.manifest";
        opNames = "${opCache}.names";
        sessionEnv = "${secretDir}/session.env";
        gamDir = "${config.xdg.configHome}/gam";
        gamServiceAccount = "${gamDir}/oauth2service.json";
        serviceAccount = "${secretDir}/service-account";
        inherit (config.local.secrets) onSessionChange;

        # --- [SECRET_BUNDLE]

        fileRows = {
          "${gamDir}/oauth2.txt" = "GOOGLE_WORKSPACE_GAM_OAUTH2";
          "${gamDir}/client_secrets.json" = "GOOGLE_WORKSPACE_GAM_CLIENT_SECRETS";
          ${gamServiceAccount} = "GOOGLE_WORKSPACE_SERVICE_ACCOUNT";
        }
        // lib.mapAttrs' (name: path: lib.nameValuePair (path config) name) signIns;
        credentials = nixCredentials inject;
        nixFiles = lib.optionals writesNixFiles [
          {
            path = secretFiles.awsCredentials;
            text = credentials.aws;
          }
          {
            path = secretFiles.tokens;
            text = credentials.tokens;
          }
        ];
        keys =
          lib.optionalAttrs isDarwin { ${host.keys.identityFile} = "${inject host.keys.items.user}\n"; }
          // lib.optionalAttrs writesNixFiles { ${secretFiles.signingKey} = inject "NIX_CACHE_SIGNING_KEY"; };
        bundleText = bundle (
          map inject sessionNames ++ lib.catAttrs "text" nixFiles ++ lib.attrValues keys
        );
        nixIndex = lib.length sessionNames;
        keyIndex = nixIndex + lib.length nixFiles;

        # --- [SESSION_CACHE]

        stampName = "SESSION_CACHE_STAMP";
        cacheHeader = ''
          [ "''${${stampName}:-}" = "@stamp@" ] || unset @unset_names@
          export ${stampName}="@stamp@"
          [ -z "${lib.foldr (name: held: "\${${name}:+${held}}") "1" tokenNames}" ] || return 0
        '';
        envFormat = lib.concatMapStrings (name: "${name}=\"%s\"\\n") tokenNames;
        manifestHash =
          {
            inherit
              bundleText
              keys
              tokenNames
              cacheHeader
              envFormat
              ;
            seeds = lib.mapAttrs (_: inject) fileRows;
            account = refs.OP_SERVICE_ACCOUNT_TOKEN.ref;
            cacheFormat = 7;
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
        restartDaemon =
          {
            true = "sudo -n /bin/launchctl kickstart -k system/${osConfig.launchd.daemons.nix-daemon.serviceConfig.Label}";
            false = "sudo -n systemctl try-restart ${osConfig.systemd.services.nix-daemon.name}";
          }
          .${lib.boolToString isDarwin};
        secretsRefreshWorker = pkgs.writeShellApplication {
          name = "secrets-refresh-worker";
          runtimeInputs = [
            pkgs.coreutils
            pkgs.diffutils
            pkgs.jq
          ];
          text = ''
            set -Eeuo pipefail
            umask 077
            shopt -s array_expand_once extglob inherit_errexit lastpipe nullglob varredir_close
            trap 'exit $((128 + BASH_TRAPSIG))' HUP INT TERM
            usage=${lib.escapeShellArg "usage: secrets-refresh [${lib.concatStringsSep " | " (lib.attrNames refreshFlags)}]"}
            case ''${1-} in
              ${lib.concatStringsSep " | " (lib.attrNames refreshFlags)} | "") mode=''${1-} ;;
              -h | --help) printf '%s\n' "$usage"; exit 0 ;;
              *) printf '%s\n' "$usage" >&2; exit 2 ;;
            esac

            cache_file=${lib.escapeShellArg opCache}
            account_file=${lib.escapeShellArg serviceAccount}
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
                  [[ $mode == --reauth || -s $token_file || ! -r ${lib.escapeShellArg serviceAccountFallback} ]] ||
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
              cmp -s -- "$tmp" "$2" && { chmod -- 600 "$2"; REPLY=; return 0; }
              mv -fT -- "$tmp" "$2"
              chmod -- 600 "$2"
              REPLY=$2
            }

            [[ $mode != --reauth ]] || reauth_account || exit 1
            [[ -s $token_file ]] || {
              printf 'secrets-refresh: service account token is missing at %s\n' "$token_file" >&2
              exit 1
            }
            sa_token=$(<"$token_file")
            op() {
              # shellcheck disable=SC2016
              OP_SERVICE_ACCOUNT_TOKEN="$sa_token" env -i -S 'OP_SERVICE_ACCOUNT_TOKEN=''${OP_SERVICE_ACCOUNT_TOKEN}' \
                HOME="$HOME" TMPDIR="$op_tmp" ${opBin} "$@"
            }

            [[ $mode != --publish ]] || {
              vault_titles=''${ op item list --vault ${lib.escapeShellArg vault} --format json | jq -r 'map(.title, 1) | @sh'; }
              declare -A titles="($vault_titles)"
              store() {
                local template
                local -a verb=(create)
                template=''${| mk_tmp "$2"; }
                jq -n --arg title "$1" --rawfile value "$2" \
                  '{title: $title, category: "SECURE_NOTE", fields: [{id: "notesPlain", type: "STRING", purpose: "NOTES", value: $value}]}' >"$template"
                [[ ! -v titles[$1] ]] || verb=(edit "$1")
                op item "''${verb[@]}" --vault ${lib.escapeShellArg vault} --template "$template" >/dev/null
              }
              ${lib.concatMapAttrsStringSep "\n" (name: path: ''
                [[ ! -s ${lib.escapeShellArg (path config)} ]] || store ${name} ${lib.escapeShellArg (path config)}
              '') signIns}
              exit 0
            }

            mapfile -d $'\f' -t parts < <(op inject --no-warning --in-file ${pkgs.writeText "session-secrets.tpl" bundleText})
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

            values=("''${parts[@]:0:${toString nixIndex}}" "$sa_token")
            # shellcheck disable=SC2016
            printf -v body ${
              lib.escapeShellArg (
                lib.concatMapStrings (name: "[ -n \"\${${name}:-}\" ] || export ${name}=%q\\n") tokenNames
              )
            } "''${values[@]}"
            mapfile -t unset_names < <({
              printf '%s\n' ${lib.escapeShellArgs tokenNames}
              [[ ! -s ${lib.escapeShellArg opNames} ]] || cat -- ${lib.escapeShellArg opNames}
            } | LC_ALL=C sort -u)
            wait "$!"
            # shellcheck disable=SC2016
            header=${lib.escapeShellArg (lib.removeSuffix "\n" cacheHeader)}
            header="''${header//@unset_names@/''${unset_names[*]}}"
            stamp=''${ sha256sum <<<"$header"$'\n'"$body"; }

            rm -f -- ${lib.escapeShellArg opManifest}
            ${lib.optionalString (nixFiles != [ ]) ''
              [[ -z ${
                lib.concatImapStrings (
                  index: file:
                  "\${|commit \"\${parts[${toString (nixIndex + index - 1)}]}\" ${lib.escapeShellArg file.path};}"
                ) nixFiles
              } ]] || ${restartDaemon} ||
                printf 'secrets-refresh: WARNING: unable to restart nix-daemon; reload manually for updated nix-tokens.conf\n' >&2
            ''}
            commit "''${header//@stamp@/''${stamp:0:16}}"$'\n'"$body" "$cache_file"
            commit ${lib.escapeShellArg (lib.concatLines tokenNames)} ${lib.escapeShellArg opNames}
            ${lib.concatImapStringsSep "\n" (
              index: path: ''commit "''${parts[${toString (keyIndex + index - 1)}]}" ${lib.escapeShellArg path}''
            ) (lib.attrNames keys)}
            printf -v session_env ${lib.escapeShellArg envFormat} "''${values[@]//$'\n'/\\n}"
            ${
              if onSessionChange == [ ] then
                ''commit "$session_env" ${lib.escapeShellArg sessionEnv}''
              else
                ''
                  [[ -z ''${|commit "$session_env" ${lib.escapeShellArg sessionEnv};} ]] || {
                    ${lib.concatMapStrings (consumer: ''
                      ${lib.escapeShellArg consumer} ||
                        printf 'secrets-refresh: WARNING: %s failed after the session environment changed\n' ${lib.escapeShellArg consumer} >&2
                    '') onSessionChange}
                  }
                ''
            }

            seeds=''${
              ${lib.concatMapAttrsStringSep "\n" (path: name: ''
                [[ -s ${lib.escapeShellArg path} ]] || printf %s ${lib.escapeShellArg (inject name)}
                printf '\f'
              '') fileRows}
            }
            [[ -z ''${seeds//$'\f'/} ]] || {
              mapfile -d $'\f' -t files < <(printf %s "$seeds" | op inject --no-warning)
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
          sessionEnv = mkDerived lib.types.str sessionEnv;
          onSessionChange = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ ];
            description = "Programs secrets-refresh runs after it rewrites the session environment file.";
          };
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
                    sessionEnv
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
