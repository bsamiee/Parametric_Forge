{
  aspects,
  lib,
  mkDerived,
  siteOptions,
  ...
}:
let

  # --- [OP_RETRY] -----------------------------------------------------------------------

  mkOpRunRetry =
    {
      delays,
      cmd,
      onSuccess,
      onFail,
      retryMsg ? "",
    }:
    ''
      for delay in ${lib.concatMapStringsSep " " toString delays}; do
        ! ${cmd} || ${onSuccess}
        err=$(<"$err_file")
        [[ -z $err ]] || printf '%s\n' "$err" >&2
        [[ ''${err,,} =~ (401|unauthorized|invalid[[:space:]]+.*token|rate[[:space:]_-]*limit|429|too[[:space:]]+many[[:space:]]+requests) ]] && ${onFail}
        ((delay)) || ${onFail}
        ${retryMsg}
        sleep "$delay"
      done
    '';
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
          isDeploy = config.local.host.deploy or true;
          cfg = config.local.machineSecrets;
          runtimeDir = "/run/secrets";
          envVar = name: "SECRET_" + lib.toUpper (builtins.replaceStrings [ "-" "." ] [ "_" "_" ] name);
          secretPlaceholders = lib.mapAttrs (name: _: "@@SECRET:${envVar name}@@") cfg.secrets;

          # Eval-time split + Bash 5.3 ${| secret_var ...; } prevents double expansion and SC2154
          renderParts =
            content:
            builtins.split "@@SECRET:([A-Z0-9_]+)@@" content
            |> map (
              part:
              if builtins.isList part then
                ''"''${| secret_var ${builtins.head part}; }"''
              else
                lib.escapeShellArg part
            )
            |> lib.concatStringsSep "";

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
          servicesOpt = mkOption {
            type = types.coercedTo (types.listOf types.str) (lib.flip lib.genAttrs (_: { })) (
              types.attrsOf serviceSubmodule
            );
            default = { };
          };
          entryCommon = name: {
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
            services = servicesOpt;
            path = mkDerived types.str "${runtimeDir}/${name}";
          };

          envFile =
            cfg.secrets
            |> lib.mapAttrsToList (name: row: "${envVar name}=${row.ref}")
            |> lib.concatLines
            |> pkgs.writeText "machine-secrets.env";

          entries =
            lib.mapAttrsToList (name: row: {
              inherit (row)
                path
                owner
                group
                mode
                services
                ;
              expr = ''"''${| secret_var ${envVar name}; }"'';
            }) cfg.secrets
            ++ lib.mapAttrsToList (_: row: {
              inherit (row)
                path
                owner
                group
                mode
                services
                ;
              expr = renderParts row.content;
            }) cfg.templates;

          consumerSpecs =
            entries
            |> lib.concatMap (
              e:
              lib.mapAttrsToList (unit: spec: {
                inherit unit;
                inherit (spec) requireToken;
              }) e.services
            )
            |> lib.groupBy (r: r.unit)
            |> lib.mapAttrs (_: rows: { requireToken = lib.any (r: r.requireToken) rows; });

          renderScript = pkgs.writeShellApplication {
            name = "machine-secrets-render";
            runtimeInputs = [
              pkgs.coreutils
              pkgs.diffutils
              pkgs.systemd
            ];
            text = ''
              umask 077
              shopt -s array_expand_once
              enable -f rm rm 2>/dev/null || :
              enable -f mktemp mktemp 2>/dev/null || :
              enable -f chmod chmod 2>/dev/null || :
              reload=0
              [[ ''${1-} != --reload ]] || reload=1
              declare -A changed=() declared=()
              tmp_files=()
              trap 'rm -f -- "''${tmp_files[@]}"' EXIT
              secret_var() {
                local name=$1
                [[ -v $name ]] || { printf 'machine-secrets: missing %s\n' "$name" >&2; exit 1; }
                REPLY=''${!name}
              }
              write_secret() {
                local dst=$1 owner=$2 group=$3 mode=$4 val=$5 tmp unit
                shift 5
                declared[''${dst##*/}]=1
                tmp=''${ mktemp "''${dst}.XXXXXX"; }
                tmp_files+=("$tmp")
                printf '%s' "$val" >"$tmp"
                if [[ -f $dst ]] && cmp -s "$tmp" "$dst"; then
                  chown "$owner:$group" "$dst"
                  chmod -- "$mode" "$dst"
                  rm -f -- "$tmp"
                else
                  chown "$owner:$group" "$tmp"
                  chmod -- "$mode" "$tmp"
                  mv -fT -- "$tmp" "$dst"
                  for unit in "$@"; do changed[$unit]=1; done
                fi
              }
              ${lib.concatMapStringsSep "\n" (e: ''
                write_secret ${
                  lib.escapeShellArgs [
                    e.path
                    e.owner
                    e.group
                    e.mode
                  ]
                } ${e.expr} ${
                  lib.escapeShellArgs (lib.filter (u: e.services.${u}.restart) (lib.attrNames e.services))
                }
              '') entries}
              shopt -s nullglob dotglob
              stale=()
              for existing in ${lib.escapeShellArg runtimeDir}/*; do
                base=''${existing##*/}
                [[ ! -f $existing || -v declared[$base] ]] || stale+=("$existing")
              done
              (( !''${#stale[@]} )) || rm -f -- "''${stale[@]}"
              # Restart dependents solely on ExecReload (never cold-boot ExecStart) to avoid racing concurrently starting units
              (( !(reload && ''${#changed[@]}) )) || systemctl try-restart --no-block "''${!changed[@]}"
            '';
          };

          runScript = pkgs.writeShellApplication {
            name = "machine-secrets-run";
            runtimeInputs = [
              pkgs._1password-cli
              pkgs.coreutils
            ];
            text = ''
              tmp=''${TMPDIR:-/tmp}
              export HOME=$tmp
              OP_SERVICE_ACCOUNT_TOKEN=$(<${lib.escapeShellArg cfg.opServiceAccount})
              export OP_SERVICE_ACCOUNT_TOKEN
              err_file=''${ mktemp "$tmp/op-run.XXXXXX"; }
              trap 'rm -f -- "$err_file"' EXIT
              ${mkOpRunRetry {
                delays = [
                  2
                  4
                  8
                  0
                ];
                cmd = ''op run --no-masking --env-file ${envFile} -- ${lib.getExe renderScript} "$@" 2>"$err_file"'';
                onSuccess = "exit 0";
                onFail = "exit 1";
              }}
            '';
          };
        in
        {
          imports = [ aspects.nixos.systemd-hardening ];

          # --- [OPTIONS]

          options.local.machineSecrets = {
            dir = mkDerived types.str "/var/lib/secrets";
            opServiceAccount = mkDerived types.str "${cfg.dir}/op-service-account";
            tailscaleAuthKey = mkDerived types.str "${cfg.dir}/tailscale-auth-key";
            rootPassword = mkDerived types.str "${cfg.dir}/root-password";
            placeholder = mkDerived (types.attrsOf types.str) secretPlaceholders;
            secrets = mkOption {
              type = types.attrsOf (
                types.submodule (
                  { name, ... }:
                  {
                    options = entryCommon name // {
                      ref = mkOption { type = types.str; };
                    };
                  }
                )
              );
              default = { };
            };
            templates = mkOption {
              type = types.attrsOf (
                types.submodule (
                  { name, ... }:
                  {
                    options = entryCommon name // {
                      content = mkOption { type = types.str; };
                    };
                  }
                )
              );
              default = { };
            };
          };

          # --- [SECRETS_STORAGE]

          config = lib.mkMerge [
            {
              systemd.tmpfiles.settings.secrets.${cfg.dir}.d = {
                mode = if isDeploy then "0700" else "0750";
                user = "root";
                group = if isDeploy then "root" else "wheel";
              };
            }
            (lib.mkIf (cfg.secrets != { }) {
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
                  after = [
                    "network-online.target"
                    "nss-lookup.target"
                  ];
                  wants = [
                    "network-online.target"
                    "nss-lookup.target"
                  ];
                  before = [ "nix-daemon.service" ];
                  # Reload in place so switch-to-configuration never cascades stop/restart to active jobs
                  reloadIfChanged = true;
                  unitConfig = {
                    ConditionPathExists = [ cfg.opServiceAccount ];
                    RequiresMountsFor = [ runtimeDir ];
                  };
                  hardening = {
                    profile = "oneshot";
                    privateUsers = false;
                    capabilities = [
                      "CAP_CHOWN"
                      "CAP_FOWNER"
                      "CAP_DAC_OVERRIDE"
                    ];
                    extraSyscalls = [ "@chown" ];
                    readWritePaths = [ runtimeDir ];
                    maxExposure = 45;
                  };
                  environment.TMPDIR = "/tmp";
                  serviceConfig = {
                    Type = "oneshot";
                    RemainAfterExit = true;
                    UnsetEnvironment = [
                      "OP_CONNECT_HOST"
                      "OP_CONNECT_TOKEN"
                    ];
                    TimeoutStartSec = "45s";
                    Restart = "on-failure";
                    RestartSec = "15s";
                    RestartSteps = 5;
                    RestartMaxDelaySec = "5min";
                    ExecStart = lib.getExe runScript;
                    ExecReload = "${lib.getExe runScript} --reload";
                  };
                };
              }
              // lib.mapAttrs (
                _: spec:
                {
                  after = [ "machine-secrets.service" ];
                }
                // (
                  if spec.requireToken then
                    {
                      requires = [ "machine-secrets.service" ];
                      unitConfig.ConditionPathExists = [ cfg.opServiceAccount ];
                    }
                  else
                    { wants = [ "machine-secrets.service" ]; }
                )
              ) consumerSpecs;
            })
          ];
        };

      # --- [ROLE_SERVER]

      role-server =
        { config, ... }:
        let
          inherit (config.local) user;
          inherit (config.local.site.network.caches) private;
          placeholders = config.local.machineSecrets.placeholder;
        in
        {
          imports = [ siteOptions ];

          local.machineSecrets = {
            secrets = {
              nix-cache-api-token.ref = user.onePassword.ref "NIX_CACHE_API_TOKEN/token";
              github-token.ref = user.onePassword.ref "GITHUB_TOKEN/token";
            };
            templates = {
              nix-netrc = {
                services.nix-daemon = {
                  restart = false;
                  requireToken = false;
                };
                content = ''
                  machine ${private.effectiveHost}
                  login ${private.login}
                  password ${placeholders.nix-cache-api-token}
                '';
              };
              "nix-tokens.conf" = {
                services.nix-daemon = {
                  restart = false;
                  requireToken = false;
                };
                content = ''
                  access-tokens = github.com=${placeholders.github-token}
                '';
              };
            };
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
        inherit (config.local.site.network.caches) private;
        inherit (osConfig.local.nix) enrollmentCache secretFiles;
        privateHost = private.effectiveHost;

        # --- [PATHS]

        opDir = secretFiles.dir;
        opCache = "${opDir}/session.sh";
        opManifest = "${opCache}.manifest";
        rcloneEnv = "${opDir}/rclone.env";
        nixNetrc = secretFiles.netrc;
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
          NIX_CACHE_API_TOKEN = null;
          BACKBLAZE_ACCESS_KEY_ID = null;
          BACKBLAZE_SECRET_ACCESS_KEY = null;
          RUSTFS_ACCESS_KEY = null;
          RUSTFS_SECRET_KEY = null;
        };
        fileRows = lib.mapAttrs (_: item: opRef "${item}/token") {
          "${gamDir}/oauth2.txt" = "GOOGLE_WORKSPACE_GAM_OAUTH2";
          "${gamDir}/client_secrets.json" = "GOOGLE_WORKSPACE_GAM_CLIENT_SECRETS";
          ${gamServiceAccount} = "GOOGLE_WORKSPACE_SERVICE_ACCOUNT";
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
        rcloneEnvMap = {
          RCLONE_CONFIG_R2_ACCESS_KEY_ID = "R2_ACCESS_KEY_ID";
          RCLONE_CONFIG_R2_SECRET_ACCESS_KEY = "R2_SECRET_ACCESS_KEY";
          RCLONE_CONFIG_B2_ACCOUNT = "BACKBLAZE_ACCESS_KEY_ID";
          RCLONE_CONFIG_B2_KEY = "BACKBLAZE_SECRET_ACCESS_KEY";
          RCLONE_CONFIG_STORAGE_ACCESS_KEY_ID = "RUSTFS_ACCESS_KEY";
          RCLONE_CONFIG_STORAGE_SECRET_ACCESS_KEY = "RUSTFS_SECRET_KEY";
        };
        cacheRowsText = ''
          single_line() {
            [[ -n ''${!1:-} && ''${!1} != *[$'\n\r']* ]] || { printf 'session-cache-rows: %s is empty or multi-line\n' "$1" >&2; exit 1; }
          }
          export_line() {
            # shellcheck disable=SC2016
            printf '[ -n "''${%s:-}" ] || export %s=%q\n' "$1" "$1" "$2"
          }
          emit_rclone() {
            single_line "$2"
            export_line "$1" "''${!2}"
          }
          for name in ${lib.escapeShellArgs tokenNames}; do
            export_line "$name" "''${!name}"
          done
          single_line NIX_CACHE_API_TOKEN
          single_line GITHUB_TOKEN
          printf 'machine %s\nlogin %s\npassword %s\n' ${
            lib.escapeShellArgs [
              privateHost
              private.login
            ]
          } "$NIX_CACHE_API_TOKEN" >"$1"
          printf '%s\n' "access-tokens = github.com=$GITHUB_TOKEN" ${
            lib.optionalString (enrollmentCache != null) (
              lib.escapeShellArg "extra-substituters = ${enrollmentCache}"
            )
          } >"$2"
          {
            ${lib.concatMapAttrsStringSep "\n  " (dst: src: "emit_rclone ${dst} ${src}") rcloneEnvMap}
          } >"$3"
        '';
        manifestHash =
          {
            inherit
              tokenRows
              internalRows
              tokenNames
              nixNetrc
              nixTokens
              rcloneEnv
              cacheHeader
              cacheRowsText
              privateHost
              ;
            inherit (private) login;
            reference = serviceAccountRef;
            cacheFormat = 3;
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
            op_sa() {
              # env expands the selected variable before clearing the inherited environment.
              # shellcheck disable=SC2016
              OP_SERVICE_ACCOUNT_TOKEN="$sa_token" env -i -S 'OP_SERVICE_ACCOUNT_TOKEN=''${OP_SERVICE_ACCOUNT_TOKEN}' \
                HOME="$HOME" TMPDIR="$op_tmp" ${opBin} "$@"
            }

            if ((!files_only)); then
              netrc_tmp=''${| mk_tmp ${lib.escapeShellArg nixNetrc}; }
              tokens_tmp=''${| mk_tmp ${lib.escapeShellArg nixTokens}; }
              rclone_tmp=''${| mk_tmp ${lib.escapeShellArg rcloneEnv}; }
              run_op_batch() {
                local delay err err_file
                err_file=''${| mk_tmp "$cache_file.err"; } || return 1
                ${mkOpRunRetry {
                  delays = [
                    3
                    9
                    0
                  ];
                  cmd = ''body=''${ op_sa run --no-masking --env-file ${tokenEnv} -- ${lib.getExe cacheRows} "$netrc_tmp" "$tokens_tmp" "$rclone_tmp" 2>"$err_file"; }'';
                  onSuccess = "return 0";
                  onFail = "return 1";
                  retryMsg = ''printf 'secrets-refresh: op run failed; retrying in %ds\n' "$delay" >&2'';
                }}
              }
              run_op_batch || { printf 'WARNING: op run failed; %s keeps its previous tokens. After rotating the service-account token, run secrets-refresh --reauth.\n' "$cache_file" >&2; exit 1; }

              declare -A seen=(${lib.concatMapStringsSep " " (name: "[${name}]=1") tokenNames})
              if [[ -f $cache_file && -s $cache_file ]]; then
                IFS= read -r first <"$cache_file" || first=""
                read -ra previous <<<"''${first##*|| unset }"
                for name in "''${previous[@]}"; do
                  [[ ! $name =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || seen[$name]=1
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
              rm -f -- ${lib.escapeShellArg opManifest}
              commit_if_changed "$netrc_tmp" ${lib.escapeShellArg nixNetrc}
              commit_if_changed "$tokens_tmp" ${lib.escapeShellArg nixTokens}
              commit_if_changed "$rclone_tmp" ${lib.escapeShellArg rcloneEnv}
              chmod -- 600 ${
                lib.escapeShellArgs [
                  nixNetrc
                  nixTokens
                  rcloneEnv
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
          sessionCache = mkDerived lib.types.str opCache;
          rcloneEnv = mkDerived lib.types.str rcloneEnv;
          gamServiceAccount = mkDerived lib.types.str gamServiceAccount;
          cacheNames = mkDerived (lib.types.listOf lib.types.str) (tokenNames ++ [ stampName ]);
          sshAgentSocket = mkDerived (lib.types.nullOr lib.types.str) (
            if isDarwin then
              "${config.home.homeDirectory}/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"
            else
              null
          );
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
                  nixNetrc
                  nixTokens
                  rcloneEnv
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
              if [[ -n $1 ]]; then
                source ${lib.escapeShellArg opCache}
              elif [[ -n ''${${stampName}-} ]]; then
                unset ${lib.escapeShellArgs config.local.secrets.cacheNames}
              fi
            }
            if [[ -o interactive ]] && zmodload -F zsh/stat b:zstat 2>/dev/null; then
              typeset -g _session_cache_key=unloaded
              _session-cache-refresh() {
                local -A st
                local key=
                if zstat -H st -- ${lib.escapeShellArg opCache} 2>/dev/null; then
                  key="$st[device]:$st[inode]:$st[mtime]"
                fi
                [[ $key != "$_session_cache_key" ]] || return 0
                if (( $+functions[_flakenv_leave] )) && [[ -n ''${_FLAKENV_ACTIVE_DIR-}''${DIRENV_DIFF-} ]]; then
                  _flakenv_leave || return 0
                fi
                _session-cache-load "$key" && _session_cache_key=$key
                return 0
              }
              _session-cache-refresh
            else
              if [[ -r ${lib.escapeShellArg opCache} ]]; then
                _session-cache-load present
              else
                _session-cache-load ""
              fi
              unfunction _session-cache-load
            fi
          '';
          initContent = lib.mkOrder zshOrder.sessionCacheRefresh ''
            (( ! $+functions[_session-cache-refresh] )) || add-zsh-hook precmd _session-cache-refresh
          '';
        };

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
