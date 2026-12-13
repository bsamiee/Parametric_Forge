{
  aspects,
  mkDerived,
  siteOptions,
  ...
}:
let

  # --- [NIX_CREDENTIALS] ----------------------------------------------------------------

  # Daemon cache and GitHub credentials render from 1Password on servers and through secrets-refresh on workstations
  nixCredentialItems = {
    awsAccess = "NIX_CACHE_R2/username";
    awsSecret = "NIX_CACHE_R2/password";
    github = "GITHUB_TOKEN/token";
    signing = "NIX_CACHE_SIGNING_KEY/token";
  };
  nixCredentials = values: {
    aws = ''
      [default]
      aws_access_key_id = ${values.awsAccess}
      aws_secret_access_key = ${values.awsSecret}
    '';
    tokens = ''
      access-tokens = github.com=${values.github}
    '';
    inherit (values) signing;
  };
in
{
  flake.modules = {

    # --- [NIXOS] ------------------------------------------------------------------------

    nixos = {

      # --- [BASE]

      base = {
        imports = [ aspects.nixos.secrets ];
      };

      # --- [SECRETS]

      secrets =
        {
          config,
          lib,
          pkgs,
          ...
        }:
        let
          inherit (lib) mkOption types;
          # Deployed hosts keep the secret directory root-only, and others share it with wheel
          secretDirAccess =
            {
              true = {
                mode = "0700";
                group = "root";
              };
              false = {
                mode = "0750";
                group = "wheel";
              };
            }
            .${lib.boolToString (config.local.host.deploy or true)};
          cfg = config.local.machineSecrets;
          runtimeDir = "/run/secrets";
          # ASCII record separator between files of the one rendered bundle
          separator = builtins.fromJSON ''"\u001e"'';

          serviceSubmodule = types.submodule {
            options = {
              restart = mkOption {
                type = types.bool;
                default = true;
              };
              requireToken = mkOption {
                type = types.bool;
                default = true;
              };
            };
          };
          entryType =
            extra:
            types.attrsOf (
              types.submodule (
                { name, ... }:
                {
                  options = extra // {
                    owner = mkOption {
                      type = types.str;
                      default = "root";
                    };
                    group = mkOption {
                      type = types.str;
                      default = "root";
                    };
                    mode = mkOption {
                      type = types.str;
                      default = "0400";
                    };
                    services = mkOption {
                      type = types.coercedTo (types.listOf types.str) (lib.flip lib.genAttrs (_: { })) (
                        types.attrsOf serviceSubmodule
                      );
                      default = { };
                    };
                    path = mkDerived types.str "${runtimeDir}/${name}";
                  };
                }
              )
            );

          # Secrets are templates holding one reference, and op inject resolves every file in one call
          entries =
            lib.attrValues (lib.mapAttrs (name: row: row // { content = cfg.placeholder.${name}; }) cfg.secrets)
            ++ lib.attrValues cfg.templates;
          bundle = pkgs.writeText "machine-secrets.tpl" (
            lib.concatMapStrings (entry: entry.content + separator) entries
          );

          renderScript = pkgs.writeShellApplication {
            name = "machine-secrets-render";
            runtimeInputs = [
              pkgs._1password-cli
              pkgs.coreutils
              pkgs.diffutils
              pkgs.systemd
            ];
            text = ''
              umask 077
              shopt -s array_expand_once nullglob dotglob
              OP_SERVICE_ACCOUNT_TOKEN=$(<"$CREDENTIALS_DIRECTORY/op")
              export OP_SERVICE_ACCOUNT_TOKEN
              mapfile -d $'\x1e' -t parts < <(op inject --in-file ${bundle})
              wait "$!"
              declare -A changed=() declared=()
              write() {
                local tmp
                declared[$2]=1
                tmp=''${ mktemp "$2.XXXXXX"; }
                printf '%s' "''${parts[$1]}" >"$tmp"
                chown "$3:$4" "$tmp"
                chmod -- "$5" "$tmp"
                if cmp -s "$tmp" "$2"; then
                  rm -f -- "$tmp"
                else
                  mv -fT -- "$tmp" "$2"
                  for unit in "''${@:6}"; do changed[$unit]=1; done
                fi
              }
              ${lib.concatImapStringsSep "\n" (
                index: entry:
                "write ${toString (index - 1)} ${
                  lib.escapeShellArgs (
                    [
                      entry.path
                      entry.owner
                      entry.group
                      entry.mode
                    ]
                    ++ lib.attrNames (lib.filterAttrs (_: spec: spec.restart) entry.services)
                  )
                }"
              ) entries}
              for file in ${lib.escapeShellArg runtimeDir}/*; do
                [[ -v declared[$file] ]] || rm -f -- "$file"
              done
              # Reload restarts dependents, and a cold start never races units starting beside it
              [[ ''${1-} != --reload ]] || (( ''${#changed[@]} == 0 )) || systemctl try-restart --no-block "''${!changed[@]}"
            '';
          };

          consumerSpecs =
            entries
            |> lib.concatMap (entry: lib.mapAttrsToList (unit: spec: { inherit unit spec; }) entry.services)
            |> lib.groupBy (row: row.unit)
            |> lib.mapAttrs (_: rows: lib.any (row: row.spec.requireToken) rows);
        in
        {

          # --- [OPTIONS]

          options.local.machineSecrets = {
            dir = mkDerived types.str "/var/lib/secrets";
            opServiceAccount = mkDerived types.str "${cfg.dir}/op-service-account";
            tailscaleAuthKey = mkDerived types.str "${cfg.dir}/tailscale-auth-key";
            rootPassword = mkDerived types.str "${cfg.dir}/root-password";
            placeholder = mkDerived (types.attrsOf types.str) (
              lib.mapAttrs (_: row: "{{ ${row.ref} }}") cfg.secrets
            );
            secrets = mkOption {
              type = entryType { ref = mkOption { type = types.str; }; };
              default = { };
            };
            # Contents in op inject syntax: {{ op://vault/item/field }}
            templates = mkOption {
              type = entryType { content = mkOption { type = types.str; }; };
              default = { };
            };
          };

          # --- [SECRETS_STORAGE]

          config = lib.mkMerge [
            {
              systemd.tmpfiles.settings.secrets.${cfg.dir}.d = secretDirAccess // {
                user = "root";
              };
            }
            (lib.mkIf (entries != [ ]) {
              systemd.mounts = [
                {
                  description = "Non-swappable tmpfs for 1Password machine secrets";
                  what = "tmpfs";
                  where = runtimeDir;
                  type = "tmpfs";
                  options = lib.concatStringsSep "," (
                    [
                      "nodev"
                      "nosuid"
                      "noexec"
                      "mode=0751"
                      "size=16m"
                    ]
                    ++ lib.optional (!config.boot.isContainer) "noswap"
                  );
                  mountConfig.DirectoryMode = "0751";
                  wantedBy = [ "local-fs.target" ];
                }
              ];

              systemd.services = {
                machine-secrets = {
                  description = "Write 1Password machine secrets into ${runtimeDir}";
                  wantedBy = [ "multi-user.target" ];
                  after = [ "network-online.target" ];
                  wants = [ "network-online.target" ];
                  before = [ "nix-daemon.service" ];
                  # Reload in place so switch-to-configuration never cascades stop/restart to active jobs
                  reloadIfChanged = true;
                  unitConfig = {
                    ConditionPathExists = [ cfg.opServiceAccount ];
                    RequiresMountsFor = [ runtimeDir ];
                  };
                  environment.HOME = "/tmp";
                  serviceConfig = {
                    Type = "oneshot";
                    RemainAfterExit = true;
                    LoadCredential = [ "op:${cfg.opServiceAccount}" ];
                    TimeoutStartSec = "45s";
                    # Restarts with growing delays ride out 1Password rate limits
                    Restart = "on-failure";
                    RestartSec = "15s";
                    RestartSteps = 5;
                    RestartMaxDelaySec = "5min";
                    ExecStart = lib.getExe renderScript;
                    ExecReload = "${lib.getExe renderScript} --reload";
                  };
                };
              }
              // lib.mapAttrs (
                _: requireToken:
                {
                  after = [ "machine-secrets.service" ];
                }
                // {
                  true = {
                    requires = [ "machine-secrets.service" ];
                    unitConfig.ConditionPathExists = [ cfg.opServiceAccount ];
                  };
                  false.wants = [ "machine-secrets.service" ];
                }
                .${lib.boolToString requireToken}
              ) consumerSpecs;
            })
          ];
        };

      # --- [ROLE_SERVER]

      role-server =
        { config, lib, ... }:
        let
          inherit (config.local.user.onePassword) ref;
          inherit (config.local.nix) secretFiles;
          credentials = nixCredentials (lib.mapAttrs (_: item: "{{ ${ref item} }}") nixCredentialItems);
          # Nix services reread these files per job, so a change restarts nothing
          template = service: content: {
            inherit content;
            services.${service} = {
              restart = false;
              requireToken = false;
            };
          };
        in
        {
          local.machineSecrets.templates = {
            ${baseNameOf secretFiles.awsCredentials} = template "nix-daemon" credentials.aws;
            ${baseNameOf secretFiles.tokens} = template "nix-daemon" credentials.tokens;
            ${baseNameOf secretFiles.signingKey} = template "nix-publish" credentials.signing;
          };
        };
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
        inherit (osConfig.local.nix) enrollmentCache secretFiles;

        # --- [PATHS]

        opDir = secretFiles.dir;
        opCache = "${opDir}/session.sh";
        opManifest = "${opCache}.manifest";
        nixAws = secretFiles.awsCredentials;
        nixTokens = secretFiles.tokens;
        gamDir = "${config.xdg.configHome}/gam";
        gamServiceAccount = "${gamDir}/oauth2service.json";
        agentConfig = "${config.home.homeDirectory}/.config/1Password/ssh/agent.toml";
        agentDefaults = (pkgs.formats.toml { }).generate "1password-ssh-agent.toml" {
          ssh-keys = [
            {
              item = user.onePassword.sshKeyItem;
              inherit (user.onePassword) vault;
            }
          ];
        };

        # --- [SECRET_REFERENCES]

        opRef = user.onePassword.ref;
        credentials = nixCredentials {
          awsAccess = "$NIX_CACHE_R2_ACCESS_KEY";
          awsSecret = "$NIX_CACHE_R2_SECRET_KEY";
          github = "$GITHUB_TOKEN";
        };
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
          BACKBLAZE_ACCESS_KEY_ID = null;
          BACKBLAZE_SECRET_ACCESS_KEY = null;
          TSCLI_OAUTH_CLIENT_ID = "TAILSCALE_OAUTH_CLIENT_ID/token";
          TSCLI_OAUTH_CLIENT_SECRET = "TAILSCALE_OAUTH_CLIENT_SECRET/credential";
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
          NX_SELF_HOSTED_REMOTE_CACHE_ACCESS_TOKEN = null;
          CARGO_REGISTRY_TOKEN = null;
          XCODES_USERNAME = "APPLE_ID/credential";
          XCODES_PASSWORD = "APPLE_ID_PASSWORD/password";
        };
        internalRows = {
          NIX_CACHE_R2_ACCESS_KEY = nixCredentialItems.awsAccess;
          NIX_CACHE_R2_SECRET_KEY = nixCredentialItems.awsSecret;
        };
        fileRows = lib.mapAttrs (_: item: opRef "${item}/token") {
          "${gamDir}/oauth2.txt" = "GOOGLE_WORKSPACE_GAM_OAUTH2";
          "${gamDir}/client_secrets.json" = "GOOGLE_WORKSPACE_GAM_CLIENT_SECRETS";
          ${gamServiceAccount} = "GOOGLE_WORKSPACE_SERVICE_ACCOUNT";
          ${secretFiles.signingKey} = "NIX_CACHE_SIGNING_KEY";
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
            [[ -n ''${!1:-} && ''${!1} != *[$'\n\r']* ]] || { printf 'session-cache-rows: %s is empty or multi-line\n' "$1" >&2; exit 1; }
          }
          export_line() {
            # shellcheck disable=SC2016
            printf '[ -n "''${%s:-}" ] || export %s=%q\n' "$1" "$1" "$2"
          }
          for name in ${lib.escapeShellArgs tokenNames}; do
            export_line "$name" "''${!name}"
          done
          single_line NIX_CACHE_R2_ACCESS_KEY
          single_line NIX_CACHE_R2_SECRET_KEY
          single_line GITHUB_TOKEN
          cat >"$1" <<EOF
          ${credentials.aws}EOF
          cat >"$2" <<EOF
          ${credentials.tokens}${
            lib.optionalString (enrollmentCache != null) "extra-substituters = ${enrollmentCache}\n"
          }EOF
        '';
        manifestHash =
          {
            inherit
              tokenRows
              internalRows
              tokenNames
              nixAws
              nixTokens
              cacheHeader
              cacheRowsText
              ;
            reference = serviceAccountRef;
            cacheFormat = 4;
          }
          |> builtins.toJSON
          |> builtins.hashString "sha256";
        cacheRows = pkgs.writeShellApplication {
          name = "session-cache-rows";
          text = cacheRowsText;
        };

        # --- [SECRETS_REFRESH]

        opBin = lib.getExe pkgs._1password-cli;
        serviceAccountFallback = osConfig.local.machineSecrets.opServiceAccount;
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
            shopt -s array_expand_once
            enable -f rm rm 2>/dev/null || :
            enable -f mktemp mktemp 2>/dev/null || :
            enable -f chmod chmod 2>/dev/null || :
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
              {
                true = ''
                  op_tmp=''${ /usr/bin/getconf DARWIN_USER_TEMP_DIR; }
                  reauth_account() {
                    local tmp
                    tmp=''${| mk_tmp "$account_file"; } || return 1
                    env -i HOME="$HOME" XDG_CONFIG_HOME=${lib.escapeShellArg config.xdg.configHome} TMPDIR="$op_tmp" \
                      ${opBin} read --force --out-file "$tmp" ${lib.escapeShellArg serviceAccountRef} >/dev/null \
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
            commit_if_changed() { cmp -s "$1" "$2" || mv -fT -- "$1" "$2"; }

            ((!reauth)) || reauth_account || exit 1
            ((reauth)) || [[ -s $token_file ]] || {
              printf 'secrets-refresh: service account token is missing at %s\n' "$token_file" >&2
              exit 1
            }
            sa_token=$(<"$token_file")
            op_sa() {
              # env expands the selected variable before clearing the inherited environment
              # shellcheck disable=SC2016
              OP_SERVICE_ACCOUNT_TOKEN="$sa_token" env -i -S 'OP_SERVICE_ACCOUNT_TOKEN=''${OP_SERVICE_ACCOUNT_TOKEN}' \
                HOME="$HOME" TMPDIR="$op_tmp" ${opBin} "$@"
            }

            if ((!files_only)); then
              aws_tmp=''${| mk_tmp ${lib.escapeShellArg nixAws}; }
              tokens_tmp=''${| mk_tmp ${lib.escapeShellArg nixTokens}; }
              # Failed run keeps every previous file, and the next activation retries
              body=''${ op_sa run --no-masking --env-file ${tokenEnv} -- ${lib.getExe cacheRows} "$aws_tmp" "$tokens_tmp"; } || {
                printf 'WARNING: op run failed; %s keeps its previous tokens. After rotating the service-account token, run secrets-refresh --reauth.\n' "$cache_file" >&2
                exit 1
              }

              declare -A seen=(${lib.concatMapStringsSep " " (name: "[${name}]=1") tokenNames})
              [[ ! -s $cache_file ]] || {
                IFS= read -r first <"$cache_file" || first=""
                read -ra previous <<<"''${first##*|| unset }"
                for name in "''${previous[@]}"; do
                  [[ ! $name =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || seen[$name]=1
                done
              }
              mapfile -t unset_names < <(printf '%s\n' "''${!seen[@]}" | LC_ALL=C sort)

              # shellcheck disable=SC2016
              header=${lib.escapeShellArg (lib.removeSuffix "\n" cacheHeader)}
              header="''${header//@unset_names@/''${unset_names[*]}}"
              raw="$header"$'\n'"$body"$'\n'
              stamp=''${ sha256sum <<<"$raw"; }
              rendered="''${header//@stamp@/''${stamp:0:16}}"$'\n'"$body"

              cache_tmp=''${| mk_tmp "$cache_file"; }
              printf '%s\n' "$rendered" >"$cache_tmp"
              rm -f -- ${lib.escapeShellArg opManifest}
              commit_if_changed "$aws_tmp" ${lib.escapeShellArg nixAws}
              commit_if_changed "$tokens_tmp" ${lib.escapeShellArg nixTokens}
              chmod -- 600 ${
                lib.escapeShellArgs [
                  nixAws
                  nixTokens
                ]
              }
              commit_if_changed "$cache_tmp" "$cache_file"
              chmod -- 600 "$cache_file"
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
            ((files_only)) || {
              manifest_tmp=''${| mk_tmp ${lib.escapeShellArg opManifest}; }
              printf '%s\n' ${lib.escapeShellArg manifestHash} >"$manifest_tmp"
              mv -fT -- "$manifest_tmp" ${lib.escapeShellArg opManifest}
            }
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
          sessionCache = mkDerived lib.types.str opCache;
          gamServiceAccount = mkDerived lib.types.str gamServiceAccount;
          cacheNames = mkDerived (lib.types.listOf lib.types.str) (tokenNames ++ [ stampName ]);
          sshAgentSocket =
            mkDerived (lib.types.nullOr lib.types.str)
              {
                true = "${config.home.homeDirectory}/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock";
                false = null;
              }
              .${lib.boolToString isDarwin};
        };

        # --- [PACKAGES]

        config.home.packages = [
          pkgs._1password-cli
          secretsRefresh
        ];

        # --- [GAM]

        config.home.sessionVariables.GAMCFGDIR = gamDir;

        # --- [SSH_AGENT]

        config.local.initialFiles.onePasswordAgent = lib.mkIf isDarwin {
          target = agentConfig;
          source = agentDefaults;
        };

        # --- [ACTIVATION]

        config.home.activation.injectSecretsFromVault =
          lib.hm.dag.entryAfter ([ "linkGeneration" ] ++ lib.optional isDarwin "setupLaunchAgents")
            ''
              _ready=1
              for _p in ${
                lib.escapeShellArgs [
                  opCache
                  nixAws
                  nixTokens
                ]
              }; do
                [[ -f $_p && -s $_p ]] || { _ready=0; break; }
              done
              if (( _ready )) && [[ -f ${lib.escapeShellArg opManifest} && $(<${lib.escapeShellArg opManifest}) == ${lib.escapeShellArg manifestHash} ]]; then
                for _f in ${lib.escapeShellArgs (lib.attrNames fileRows)}; do
                  [[ -f $_f && -s $_f ]] || { verboseEcho "Restoring missing secret files from 1Password vault"; run ${lib.getExe secretsRefresh} --files-only || :; break; }
                done
              else
                verboseEcho "Injecting secrets from 1Password vault"
                run ${lib.getExe secretsRefresh} || :
              fi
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
                (( ! $+functions[_flakenv_leave] )) || [[ -z ''${_FLAKENV_ACTIVE_DIR-} ]] || _flakenv_leave || return 0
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

        config.local.carapace.specs.secrets-refresh = {
          description = "Refresh the 1Password session cache, Nix credentials, and secret files";
          flags = refreshFlags // {
            "-h, --help" = "Show usage";
          };
        };
      };
  };
}
