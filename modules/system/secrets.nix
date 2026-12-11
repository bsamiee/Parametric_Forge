{ inputs, siteOptions, ... }:
{
  flake.modules = {

    # --- [NIXOS] ------------------------------------------------------------------------

    nixos.secrets =
      { config, lib, ... }:
      let
        inherit (config.local) user;
        inherit (config.local.env) machineSecrets;
        opnix = config.services.onepassword-secrets;

        # --- [CONSUMERS]

        # Units name their secrets by list or by attribute set of restart settings
        consumers = lib.unique (
          lib.concatMap (row: if lib.isList row.services then row.services else lib.attrNames row.services) (
            lib.attrValues opnix.secrets ++ lib.attrValues opnix.templates
          )
        );
      in
      {
        imports = [ inputs.opnix.nixosModules.default ];

        # --- [OPNIX]

        services.onepassword-secrets = {
          enable = opnix.secrets != { };
          tokenFile = machineSecrets.opServiceAccount;
          # opnix regroups the token to onepassword-secrets, which the user's own op reads need
          users = [ user.username ];
          # Its path watcher reruns opnix on each write opnix makes into the watched directory
          systemdIntegration.changeDetection.enable = false;
        };

        # --- [UNITS]

        # A system installed without the token, as the install test is, skips each consumer in place of failing it
        systemd.services = lib.genAttrs consumers (_: {
          unitConfig.ConditionPathExists = [ machineSecrets.opServiceAccount ];
        });
      };

    # --- [HOME_MANAGER] -----------------------------------------------------------------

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
        inherit (config.local) user;
        inherit (config.local.site.network.caches) private;
        inherit (osConfig.local.env) gam;
        inherit (osConfig.local.nix) secretFiles;

        # --- [PATHS]

        opDir = secretFiles.dir;
        opCache = "${opDir}/session.sh";
        opManifest = "${opCache}.manifest";
        nixNetrc = secretFiles.netrc;
        nixTokens = secretFiles.tokens;

        # --- [SECRET_REFERENCES]

        opRef = user.onePassword.ref;
        serviceAccountRef = opRef user.onePassword.serviceAccountItem;
        tokenRows = {
          GEMINI_API_KEY = null;
          GOOGLE_DEVELOPER_KNOWLEDGE_API_KEY = null;
          GOG_KEYRING_PASSWORD = null;
          EXA_API_KEY = null;
          TAVILY_API_KEY = null;
          CONTEXT7_API_KEY = null;
          BLENDERMCP_SKETCHFAB_API_KEY = null;
          BLENDERMCP_POLYPIZZA_API_KEY = null;
          GH_TOKEN = "GH_PROJECTS_TOKEN/token";
          GITHUB_TOKEN = null;
          GH_PROJECTS_TOKEN = null;
          GITHUB_APP_ID = null;
          GITHUB_APP_INSTALLATION_ID = null;
          GITHUB_APP_PRIVATE_KEY = null;
          HOSTINGER_API_TOKEN = null;
          ARENA_TOKEN = null;
          RAINDROP_TOKEN = null;
          OPENALEX_API_KEY = null;
          R2_ACCESS_KEY_ID = null;
          R2_SECRET_ACCESS_KEY = null;
          R2_ENDPOINT = null;
          RCLONE_CONFIG_R2_ACCESS_KEY_ID = "R2_ACCESS_KEY_ID/token";
          RCLONE_CONFIG_R2_SECRET_ACCESS_KEY = "R2_SECRET_ACCESS_KEY/token";
          RCLONE_CONFIG_R2_ENDPOINT = "R2_ENDPOINT/token";
          TSCLI_OAUTH_CLIENT_ID = "TAILSCALE_OAUTH_CLIENT_ID/token";
          TSCLI_OAUTH_CLIENT_SECRET = "TAILSCALE_OAUTH_CLIENT_SECRET/credential";
          RCLONE_CONFIG_B2_ACCOUNT = "BACKBLAZE_ACCESS_KEY_ID/token";
          RCLONE_CONFIG_B2_KEY = "BACKBLAZE_SECRET_ACCESS_KEY/token";
          CLOUDFLARE_API_TOKEN = null;
          CLOUDFLARE_ACCOUNT_ID = null;
          AWS_ACCESS_KEY_ID = "AWS_ACCESS_KEY_ID/credential";
          AWS_SECRET_ACCESS_KEY = "AWS_SECRET_ACCESS_KEY/credential";
          DIGITALOCEAN_ACCESS_TOKEN = "DIGITALOCEAN_TOKEN/credential";
          OPENTOPOGRAPHY_API_KEY = null;
          GODADDY_API_TOKEN = null;
          CODERABBIT_API_KEY = null;
          CLIMICROSOFT365_ENTRAAPPID = null;
          CLIMICROSOFT365_TENANT = null;
          MICROSOFT_AGENT_CERTIFICATE = null;
          NODE_AUTH_TOKEN = null;
          CARGO_REGISTRY_TOKEN = null;
          XCODES_USERNAME = "APPLE_ID/credential";
          XCODES_PASSWORD = "APPLE_ID_PASSWORD/password";
        };
        internalRows = {
          NIX_CACHE_API_TOKEN = null;
        };
        fileRows = lib.mapAttrs (_: item: opRef "${item}/token") {
          "${gam.dir}/oauth2.txt" = "GOOGLE_WORKSPACE_GAM_OAUTH2";
          "${gam.dir}/client_secrets.json" = "GOOGLE_WORKSPACE_GAM_CLIENT_SECRETS";
          ${gam.serviceAccountFile} = "GOOGLE_WORKSPACE_SERVICE_ACCOUNT";
        };
        tokenNames = lib.attrNames tokenRows ++ [ "OP_SERVICE_ACCOUNT_TOKEN" ];
        tokenEnv =
          tokenRows // internalRows
          |> lib.mapAttrsToList (name: ref: "${name}=${opRef (lib.defaultTo "${name}/token" ref)}")
          |> lib.concatLines
          |> pkgs.writeText "session-tokens.env";

        # --- [SESSION_CACHE]

        stampName = "SESSION_CACHE_STAMP";
        cacheHeader = ''
          [ "''${${stampName}:-}" = "@stamp@" ] || unset @unset_names@
          export ${stampName}="@stamp@"
        '';
        cacheRowsText = ''
          single_line() {
            [[ ''${!1:-} && ''${!1} != *[$'\n\r']* ]] || { echo "session-cache-rows: $1 is empty or multi-line" >&2; exit 1; }
          }
          for name in ${lib.escapeShellArgs tokenNames}; do
            # shellcheck disable=SC2016
            printf '[ -n "''${%s:-}" ] || export %s=%q\n' "$name" "$name" "''${!name}"
          done
          single_line NIX_CACHE_API_TOKEN
          single_line GITHUB_TOKEN
          printf 'machine %s\nlogin %s\npassword %s\n' ${
            lib.escapeShellArgs [
              private.host
              private.login
            ]
          } "$NIX_CACHE_API_TOKEN" >"$1"
          printf 'access-tokens = github.com=%s\n' "$GITHUB_TOKEN" >"$2"
        '';
        manifestHash =
          {
            inherit
              tokenRows
              internalRows
              tokenNames
              nixNetrc
              nixTokens
              cacheHeader
              cacheRowsText
              ;
            inherit (private) host login;
            reference = serviceAccountRef;
            cacheFormat = 2;
          }
          |> builtins.toJSON
          |> builtins.hashString "sha256";
        cacheRows = pkgs.writeShellApplication {
          name = "session-cache-rows";
          text = cacheRowsText;
        };

        # --- [SECRETS_REFRESH]

        opBin = lib.getExe pkgs._1password-cli;
        serviceAccountFallback = osConfig.local.env.machineSecrets.opServiceAccount;
        refreshFlags = {
          "--reauth" = "Re-authenticate 1Password service account token";
          "--files-only" = "Restore missing secret files only";
        };
        secretsRefreshWorker = pkgs.writeShellApplication {
          name = "secrets-refresh-worker";
          runtimeInputs = [
            pkgs.coreutils
            pkgs.diffutils
          ];
          text = ''
            umask 077
            usage=${lib.escapeShellArg "usage: secrets-refresh ${lib.concatMapStringsSep " " (flag: "[${flag}]") (lib.attrNames refreshFlags)}"}
            reauth=0 files_only=0
            while (($#)); do
              case $1 in
                --reauth) reauth=1 ;;
                --files-only) files_only=1 ;;
                -h | --help) printf '%s\n' "$usage"; exit 0 ;;
                *) printf '%s\n' "$usage" >&2; exit 2 ;;
              esac
              shift
            done

            cache_file=${lib.escapeShellArg opCache}
            account_file=${lib.escapeShellArg "${opDir}/service-account"}
            token_file=$account_file
            ${
              if isDarwin then
                ''
                  op_tmp=''${ /usr/bin/getconf DARWIN_USER_TEMP_DIR; }
                  reauth_account() {
                    local tmp
                    tmp=''${| mk_tmp "$account_file"; } || return 1
                    env -i HOME="$HOME" XDG_CONFIG_HOME=${lib.escapeShellArg config.xdg.configHome} TMPDIR="$op_tmp" \
                      ${opBin} read --force --out-file "$tmp" ${lib.escapeShellArg serviceAccountRef} >/dev/null \
                      && [[ -s $tmp ]] && mv -fT -- "$tmp" "$account_file"
                  }
                  replay_gui_env() {
                    local label=${lib.escapeShellArg config.launchd.agents.gui-env.config.Label} job
                    if job=''${ /bin/launchctl print "gui/$UID/$label" 2>/dev/null; } && [[ $job =~ $'\n'[[:space:]]*pid\ =\ ([0-9]+) ]]; then
                      /usr/bin/caffeinate -w "''${BASH_REMATCH[1]}"
                    fi
                    /bin/launchctl kickstart "gui/$UID/$label"
                  }
                ''
              else
                ''
                  op_tmp=''${XDG_RUNTIME_DIR:-''${TMPDIR:-/tmp}}
                  if ((!reauth)) && [[ ! -s $token_file && -r ${lib.escapeShellArg serviceAccountFallback} ]]; then
                    token_file=${lib.escapeShellArg serviceAccountFallback}
                  fi
                  reauth_account() {
                    printf 'secrets-refresh: provision %s or %s\n' "$account_file" ${lib.escapeShellArg serviceAccountFallback} >&2
                    return 1
                  }
                ''
            }

            tmp_files=()
            trap 'rm -f -- "''${tmp_files[@]}"' EXIT
            mk_tmp() { REPLY=''${ mktemp "$1.XXXXXX"; } && tmp_files+=("$REPLY"); }
            commit_if_changed() { cmp -s "$1" "$2" || mv -fT -- "$1" "$2"; }

            if ((reauth)); then
              reauth_account || exit 1
            elif [[ ! -s $token_file ]]; then
              printf 'secrets-refresh: service account token is missing at %s\n' "$token_file" >&2
              exit 1
            fi
            sa_token=$(<"$token_file")
            op_sa() { env -i HOME="$HOME" TMPDIR="$op_tmp" OP_SERVICE_ACCOUNT_TOKEN="$sa_token" ${opBin} "$@"; }

            if ((!files_only)); then
              netrc_tmp=''${| mk_tmp ${lib.escapeShellArg nixNetrc}; }
              tokens_tmp=''${| mk_tmp ${lib.escapeShellArg nixTokens}; }
              run_op_batch() {
                local delay err err_file
                err_file=''${| mk_tmp "$cache_file.err"; } || return 1
                for delay in 3 9 0; do
                  body=''${ op_sa run --no-masking --env-file ${tokenEnv} -- ${lib.getExe cacheRows} "$netrc_tmp" "$tokens_tmp" 2>"$err_file"; } && return 0
                  err=$(<"$err_file")
                  [[ -z $err ]] || printf '%s\n' "$err" >&2
                  [[ ''${err,,} =~ (401|unauthorized|invalid[[:space:]]+.*token|rate[[:space:]_-]*limit|429|too[[:space:]]+many[[:space:]]+requests) ]] && return 1
                  ((delay)) || return 1
                  printf 'secrets-refresh: op run failed; retrying in %ds\n' "$delay" >&2
                  sleep "$delay"
                done
              }
              run_op_batch || { echo "WARNING: op run failed; $cache_file keeps its previous tokens. After rotating the service-account token, run secrets-refresh --reauth." >&2; exit 1; }

              declare -A seen=(${lib.concatMapStringsSep " " (name: "[${name}]=1") tokenNames})
              if [[ -f $cache_file && -s $cache_file ]]; then
                mapfile -t -n 1 first <"$cache_file"
                read -ra previous <<<"''${first[0]##*|| unset }"
                for name in "''${previous[@]}"; do
                  [[ $name =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] && seen[$name]=1
                done
              fi
              mapfile -t unset_names < <(printf '%s\n' "''${!seen[@]}" | LC_ALL=C sort)

              # shellcheck disable=SC2016
              header=${lib.escapeShellArg (lib.removeSuffix "\n" cacheHeader)}
              header="''${header//@unset_names@/''${unset_names[*]}}"
              raw="$header"$'\n'"$body"$'\n'
              stamp=''${ sha256sum <<<"$raw"; }
              rendered="''${header//@stamp@/''${stamp:0:16}}"$'\n'"$body"

              cache_tmp=''${| mk_tmp "$cache_file"; }
              printf '%s\n' "$rendered" >"$cache_tmp"
              ${lib.optionalString isDarwin ''
                cache_changed=0
                cmp -s "$cache_tmp" "$cache_file" || cache_changed=1
              ''}
              rm -f -- ${lib.escapeShellArg opManifest}
              commit_if_changed "$netrc_tmp" ${lib.escapeShellArg nixNetrc}
              commit_if_changed "$tokens_tmp" ${lib.escapeShellArg nixTokens}
              chmod 600 ${
                lib.escapeShellArgs [
                  nixNetrc
                  nixTokens
                ]
              }
              commit_if_changed "$cache_tmp" "$cache_file"
              chmod 600 "$cache_file"
              ${lib.optionalString isDarwin ''
                if ((cache_changed)); then replay_gui_env || true; fi
              ''}
            fi

            declare -A secret_files=(${
              lib.concatMapAttrsStringSep " " (
                file: ref: "[${lib.escapeShellArg file}]=${lib.escapeShellArg ref}"
              ) fileRows
            })
            restore_status=0
            for file in "''${!secret_files[@]}"; do
              [[ -f $file && -s $file ]] && continue
              if install -d -m 0700 "''${file%/*}" && tmp=''${| mk_tmp "$file"; } \
                && op_sa read --force --out-file "$tmp" "''${secret_files[$file]}" >/dev/null \
                && [[ -s $tmp ]] && mv -fT -- "$tmp" "$file"; then
                continue
              fi
              printf 'WARNING: %s did not restore\n' "$file" >&2
              restore_status=1
            done
            ((restore_status == 0)) || exit "$restore_status"
            if ((!files_only)); then
              manifest_tmp=''${| mk_tmp ${lib.escapeShellArg opManifest}; }
              printf '%s\n' ${lib.escapeShellArg manifestHash} >"$manifest_tmp"
              mv -fT -- "$manifest_tmp" ${lib.escapeShellArg opManifest}
            fi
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
            for arg; do
              case "$arg" in
                -h | --help) exec ${lib.getExe secretsRefreshWorker} "$@" ;;
              esac
            done
            install -d -m 0700 ${lib.escapeShellArg opDir}
            exec flock --close ${lib.escapeShellArg "${opDir}/refresh.lock"} ${lib.getExe secretsRefreshWorker} "$@"
          '';
        };
      in
      {
        imports = [ siteOptions ];

        # --- [OPTIONS]

        options.local.secrets = {
          sessionCache = lib.mkOption {
            type = lib.types.str;
            readOnly = true;
            default = opCache;
          };
          cacheNames = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            readOnly = true;
            default = tokenNames ++ [ stampName ];
          };
          sshAgentSocket = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            readOnly = true;
            default =
              if isDarwin then
                "${config.home.homeDirectory}/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"
              else
                null;
          };
        };

        # --- [DEFINITIONS]

        config.local.maintenance.tasks.secrets-refresh = ''
          ${lib.getExe secretsRefresh} || status=$?
        '';

        # --- [PACKAGES]

        config.home.packages = [
          pkgs._1password-cli
          secretsRefresh
        ];

        # --- [SSH_AGENT]

        config.xdg.configFile."1Password/ssh/agent.toml" = lib.mkIf isDarwin {
          source = (pkgs.formats.toml { }).generate "1password-ssh-agent.toml" {
            ssh-keys = [
              {
                item = user.onePassword.sshKeyItem;
                inherit (user.onePassword) vault;
              }
            ];
          };
        };

        # --- [ACTIVATION]

        config.home.activation.injectSecretsFromVault =
          lib.hm.dag.entryAfter ([ "linkGeneration" ] ++ lib.optional isDarwin "setupLaunchAgents")
            ''
              if [[ -f ${lib.escapeShellArg opCache} && -s ${lib.escapeShellArg opCache} \
                && -f ${lib.escapeShellArg nixNetrc} && -s ${lib.escapeShellArg nixNetrc} \
                && -f ${lib.escapeShellArg nixTokens} && -s ${lib.escapeShellArg nixTokens} \
                && -f ${lib.escapeShellArg opManifest} && $(<${lib.escapeShellArg opManifest}) == ${lib.escapeShellArg manifestHash} ]]; then
                for _f in ${lib.escapeShellArgs (lib.attrNames fileRows)}; do
                  [[ -f $_f && -s $_f ]] || { verboseEcho "Restoring missing secret files from 1Password vault"; run ${lib.getExe secretsRefresh} --files-only || true; break; }
                done
              else
                verboseEcho "Injecting secrets from 1Password vault"
                run ${lib.getExe secretsRefresh} || true
              fi
            '';

        # --- [ZSH_INIT]

        config.programs.zsh.initContent = lib.mkOrder zshOrder.sessionCacheRefresh ''
          # --- [SESSION_CACHE_REFRESH]
          autoload -Uz add-zsh-hook
          zmodload -F zsh/stat b:zstat
          _session-cache-refresh() {
            local -A st
            zstat -H st -- ${lib.escapeShellArg opCache} 2>/dev/null && [[ $st[mtime]:$st[inode] != $_session_cache_stamp ]] || return 0
            [[ $1 == init ]] || source ${lib.escapeShellArg opCache}
            typeset -g _session_cache_stamp=$st[mtime]:$st[inode]
          }
          _session-cache-refresh init
          add-zsh-hook precmd _session-cache-refresh
        '';

        # --- [COMPLETION]

        config.local.carapace.specs.secrets-refresh = {
          description = "Refresh 1Password session cache, netrc, and secret files";
          flags = refreshFlags // {
            "-h, --help" = "Show usage";
          };
        };
      };
  };
}
