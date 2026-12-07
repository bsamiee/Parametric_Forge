{ config, ... }:
let
  inherit (config.local) org services;
in
{
  flake.modules.homeManager.base =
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
      inherit (config.local) host user;
      opCache = "${config.xdg.stateHome}/op/session.sh";
      opManifest = "${opCache}.manifest";
      seenNamesFile = "${config.xdg.stateHome}/op/seen-names";
      nixNetrc = osConfig.nix.settings.netrc-file or "${config.xdg.stateHome}/op/nix-netrc";
      nixNetrcHost = services.nixCache.host;
      nixNetrcLogin = services.nixCache.login;
      nixTokensConf = "${config.xdg.stateHome}/op/nix-tokens.conf";
      opServiceAccount = {
        file = "${config.xdg.stateHome}/op/service-account";
        reference = user.onePassword.serviceAccountRef;
      };
      dopplerDir = "${config.xdg.configHome}/doppler";
      dopplerConfig = "${dopplerDir}/.doppler.yaml";
      dopplerScopeStamp = "${config.xdg.stateHome}/doppler/scopes.stamp";
      dopplerScopes = {
        ${host.flakeRoot} = {
          project = org.slug;
          config = "dev_machine";
        };
        "${host.devRoot}/Rasm" = {
          project = "rasm";
          config = "dev";
        };
      };
      dopplerScopeHash = dopplerScopes |> builtins.toJSON |> builtins.hashString "sha256";
      opBin = lib.getExe pkgs._1password-cli;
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
      };
      internalRows = {
        NIX_CACHE_API_TOKEN = null;
      };
      allRows = tokenRows // internalRows;
      fileRows = lib.mapAttrs' (file: lib.nameValuePair "${config.xdg.configHome}/gam/${file}") {
        "oauth2.txt" = "GOOGLE_WORKSPACE_GAM_OAUTH2";
        "client_secrets.json" = "GOOGLE_WORKSPACE_GAM_CLIENT_SECRETS";
        "oauth2service.json" = "GOOGLE_WORKSPACE_SERVICE_ACCOUNT";
      };
      fileRowEntries =
        fileRows
        |> lib.mapAttrsToList (file: item: "[${lib.escapeShellArg file}]=${lib.escapeShellArg item}")
        |> lib.concatStringsSep " ";
      tokenNames = lib.attrNames tokenRows ++ [ "OP_SERVICE_ACCOUNT_TOKEN" ];
      stampName = "SESSION_CACHE_STAMP";
      cacheNames = tokenNames ++ [ stampName ];
      tokenEnv =
        allRows
        |> lib.mapAttrsToList (
          name: ref: "${name}=op://Tokens/${if ref == null then "${name}/token" else ref}"
        )
        |> lib.concatLines
        |> pkgs.writeText "session-tokens.env";
      cacheHeaderText = ''
        [ "''${${stampName}:-}" = "@stamp@" ] || unset @unset_names@
        export ${stampName}="@stamp@"
      '';
      cacheRows = pkgs.writeShellApplication {
        name = "session-cache-rows";
        text = ''
          umask 077
          require_single_line() {
            [[ -n ''${!1:-} && ''${!1} != *$'\n'* && ''${!1} != *$'\r'* ]] && return 0
            echo "session-cache-rows: $1 is empty or multi-line" >&2
            exit 1
          }
          for name in ${lib.escapeShellArgs tokenNames}; do
            # shellcheck disable=SC2016
            printf '[ -n "''${%s:-}" ] || export %s=%q\n' "$name" "$name" "''${!name}"
          done
          if [[ -n ''${NETRC_TMP:-} ]]; then
            require_single_line NIX_CACHE_API_TOKEN
            printf 'machine %s\nlogin %s\npassword %s\n' \
              ${lib.escapeShellArg nixNetrcHost} \
              ${lib.escapeShellArg nixNetrcLogin} \
              "$NIX_CACHE_API_TOKEN" >"$NETRC_TMP"
          fi
          if [[ -n ''${TOKENS_TMP:-} ]]; then
            require_single_line GITHUB_TOKEN
            printf 'access-tokens = github.com=%s\n' "$GITHUB_TOKEN" >"$TOKENS_TMP"
          fi
        '';
      };
      manifestHash =
        {
          inherit
            tokenRows
            internalRows
            tokenNames
            nixNetrc
            nixNetrcHost
            nixNetrcLogin
            nixTokensConf
            cacheHeaderText
            ;
          opReference = opServiceAccount.reference;
        }
        |> builtins.toJSON
        |> builtins.hashString "sha256";
      replayBlock =
        if isDarwin then
          ''
            replay_label=${lib.escapeShellArg config.launchd.agents.gui-env.config.Label}
            if job=''${ /bin/launchctl print "gui/$UID/$replay_label" 2>/dev/null; } && [[ $job =~ $'\n'[[:space:]]*pid\ =\ ([0-9]+) ]]; then
              /usr/bin/caffeinate -w "''${BASH_REMATCH[1]}"
            fi
            /bin/launchctl kickstart "gui/$UID/$replay_label" || true
          ''
        else if host.hasGui then
          ''
            if [[ -n ''${DBUS_SESSION_BUS_ADDRESS:-} || -S "''${XDG_RUNTIME_DIR:-/run/user/$UID}/bus" ]]; then
              (
                # shellcheck disable=SC1090
                . "$cache_file"
                ${lib.getExe' pkgs.systemd "systemctl"} --user import-environment ${lib.escapeShellArgs cacheNames} 2>/dev/null || true
              )
            fi
          ''
        else
          ":";
      secretsRefresh = pkgs.writeShellApplication {
        name = "secrets-refresh";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.diffutils
        ];
        text = ''
          umask 077
          reauth=0
          files_only=0
          while (($#)); do
            case "$1" in
              --reauth) reauth=1 ;;
              --files-only) files_only=1 ;;
              -h | --help) printf 'usage: secrets-refresh [--reauth] [--files-only]\n'; exit 0 ;;
              *) printf 'usage: secrets-refresh [--reauth] [--files-only]\n' >&2; exit 2 ;;
            esac
            shift
          done

          cache_file=${lib.escapeShellArg opCache}
          manifest_file=${lib.escapeShellArg opManifest}
          seen_file=${lib.escapeShellArg seenNamesFile}
          netrc_file=${lib.escapeShellArg nixNetrc}
          tokens_file=${lib.escapeShellArg nixTokensConf}
          account_file=${lib.escapeShellArg opServiceAccount.file}
          install -d -m 0700 "''${cache_file%/*}" "''${netrc_file%/*}" "''${tokens_file%/*}" "''${account_file%/*}"
          token_file=$account_file
          ${
            if isDarwin then
              "op_tmp=\${ /usr/bin/getconf DARWIN_USER_TEMP_DIR; }"
            else
              ''
                op_tmp="''${XDG_RUNTIME_DIR:-''${TMPDIR:-/tmp}}"
                if ((!reauth)) && [[ ! -s $token_file && -r /run/secrets/op-service-account ]]; then
                  token_file=/run/secrets/op-service-account
                fi
              ''
          }

          tmp_files=()
          trap 'rm -f -- "''${tmp_files[@]}"' EXIT
          mk_tmp() {
            REPLY=''${ mktemp "$1.XXXXXX"; } || return 1
            tmp_files+=("$REPLY")
          }
          commit_if_changed() {
            ! cmp -s "$1" "$2" 2>/dev/null || return 1
            chmod 600 "$1" && mv -f "$1" "$2"
          }
          write_if_changed() {
            [[ -f $1 && $(<"$1") == "$2" ]] && return 1
            local tmp
            tmp=''${| mk_tmp "$1"; } || return 1
            printf '%s\n' "$2" >"$tmp" && chmod 600 "$tmp" && mv -f "$tmp" "$1"
          }

          restore_secret_files() {
            declare -A secret_files=(${fileRowEntries})
            local sa_token f item f_tmp
            sa_token=$(<"$token_file")
            for f in "''${!secret_files[@]}"; do
              [[ -s $f ]] && continue
              item=''${secret_files[$f]}
              install -d -m 0700 "''${f%/*}"
              f_tmp=''${| mk_tmp "$f"; } || return 1
              if env -i HOME="$HOME" TMPDIR="$op_tmp" OP_SERVICE_ACCOUNT_TOKEN="$sa_token" \
                ${opBin} read --force --out-file "$f_tmp" "op://Tokens/$item/token" >/dev/null \
                && [[ -s $f_tmp ]]; then
                chmod 600 "$f_tmp" && mv -f "$f_tmp" "$f"
              else
                echo "WARNING: $f is absent and item $item did not restore it" >&2
              fi
            done
          }

          if ((reauth)); then
            ${
              if host.has1PasswordApp then
                ''
                  account_tmp=''${| mk_tmp "$account_file"; }
                  env -i HOME="$HOME" XDG_CONFIG_HOME=${lib.escapeShellArg config.xdg.configHome} TMPDIR="$op_tmp" \
                    ${opBin} read --force --out-file "$account_tmp" ${lib.escapeShellArg opServiceAccount.reference} >/dev/null
                  [[ -s $account_tmp ]]
                  chmod 600 "$account_tmp"
                  mv -f "$account_tmp" "$account_file"
                ''
              else
                ''
                  printf 'secrets-refresh: provision %s or /run/secrets/op-service-account\n' "$account_file" >&2
                  exit 1
                ''
            }
          elif [[ ! -s $token_file ]]; then
            printf 'secrets-refresh: service account token is missing at %s\n' "$token_file" >&2
            exit 1
          fi

          if ((files_only)); then
            restore_secret_files
            exit 0
          fi

          netrc_tmp=''${| mk_tmp "$netrc_file"; }
          tokens_tmp=''${| mk_tmp "$tokens_file"; }

          body=""
          run_op_batch() {
            local attempt=1 delay rc err err_file
            err_file=''${| mk_tmp "$cache_file.err"; } || return 1
            for delay in 0 3 9; do
              ((delay == 0)) || sleep "$delay"
              : >"$netrc_tmp"
              : >"$tokens_tmp"
              rc=0
              body=''${ env -i HOME="$HOME" TMPDIR="$op_tmp" NETRC_TMP="$netrc_tmp" TOKENS_TMP="$tokens_tmp" \
                OP_SERVICE_ACCOUNT_TOKEN="$(<"$token_file")" \
                ${opBin} run --no-masking --env-file ${tokenEnv} -- ${lib.getExe cacheRows} 2>"$err_file"; } || rc=$?
              if ((rc == 0)) && [[ -n $body && -s $netrc_tmp && -s $tokens_tmp ]]; then
                rm -f -- "$err_file"
                return 0
              fi
              err=$(<"$err_file")
              [[ -z $err ]] || printf '%s\n' "$err" >&2
              [[ ''${err,,} =~ (401|unauthorized|invalid[[:space:]]+.*token|rate[[:space:]_-]*limit|429|too[[:space:]]+many[[:space:]]+requests) ]] && return 1
              ((attempt == 3)) || printf 'secrets-refresh: op run attempt %d/3 failed; retrying...\n' "$attempt" >&2
              ((attempt += 1))
            done
            return 1
          }

          run_op_batch || { echo "WARNING: op run failed; $cache_file keeps its previous tokens. After rotating the service-account token, run secrets-refresh --reauth." >&2; exit 1; }

          declare -A seen_map=(${lib.concatMapStringsSep " " (n: "[${lib.escapeShellArg n}]=1") tokenNames})
          if [[ -f $seen_file ]]; then
            while IFS= read -r name; do
              if [[ $name =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then seen_map["$name"]=1; fi
            done <"$seen_file"
          fi
          if [[ -f $cache_file ]]; then
            while IFS= read -r line; do
              if [[ $line =~ (^|[[:space:]])export[[:space:]]+([A-Za-z_][A-Za-z0-9_]*)= ]]; then
                [[ ''${BASH_REMATCH[2]} == ${lib.escapeShellArg stampName} ]] || seen_map["''${BASH_REMATCH[2]}"]=1
              fi
            done <"$cache_file"
          fi
          sorted=''${ printf '%s\n' "''${!seen_map[@]}" | LC_ALL=C sort; }
          mapfile -t unset_list <<<"$sorted"
          printf -v seen_body '%s\n' "''${unset_list[@]}"

          # shellcheck disable=SC2016
          header=${lib.escapeShellArg (lib.removeSuffix "\n" cacheHeaderText)}
          raw="''${header//@unset_names@/''${unset_list[*]}}"$'\n'"$body"$'\n'
          stamp=''${ sha256sum <<<"$raw"; }
          rendered="''${raw//@stamp@/''${stamp:0:16}}"

          cache_changed=0
          if write_if_changed "$cache_file" "''${rendered%$'\n'}"; then cache_changed=1; fi
          commit_if_changed "$netrc_tmp" "$netrc_file" || true
          commit_if_changed "$tokens_tmp" "$tokens_file" || true
          write_if_changed "$seen_file" "''${seen_body%$'\n'}" || true
          write_if_changed "$manifest_file" ${lib.escapeShellArg manifestHash} || true

          restore_secret_files

          if ((cache_changed)); then
            ${replayBlock}
          fi
        '';
      };
    in
    {
      options.local.secrets = lib.mkOption {
        readOnly = true;
        type = lib.types.submodule {
          options = {
            sessionCache = lib.mkOption { type = lib.types.str; };
            cacheNames = lib.mkOption { type = lib.types.listOf lib.types.str; };
            refreshPackage = lib.mkOption { type = lib.types.package; };
          };
        };
        default = {
          sessionCache = opCache;
          inherit cacheNames;
          refreshPackage = secretsRefresh;
        };
      };

      config = {
        home = {
          packages = [
            pkgs._1password-cli
            pkgs.doppler
            secretsRefresh
          ];

          # DOPPLER_CONFIG_DIR prints a stderr banner on every call; symlink keeps XDG quiet.
          file.".doppler".source = config.lib.file.mkOutOfStoreSymlink "${config.xdg.configHome}/doppler";

          activation = {
            injectSecretsFromVault =
              lib.hm.dag.entryAfter ([ "linkGeneration" ] ++ lib.optional isDarwin "setupLaunchAgents")
                ''
                  cache_file=${lib.escapeShellArg opCache}
                  manifest_file=${lib.escapeShellArg opManifest}
                  netrc_file=${lib.escapeShellArg nixNetrc}
                  tokens_file=${lib.escapeShellArg nixTokensConf}
                  missing_files=0
                  for _f in ${lib.escapeShellArgs (lib.attrNames fileRows)}; do
                    [[ -s $_f ]] || missing_files=1
                  done

                  if [[ -s $cache_file && -s $netrc_file && -s $tokens_file && -f $manifest_file && $(<"$manifest_file") == ${lib.escapeShellArg manifestHash} ]]; then
                    if ((missing_files)); then
                      if [[ -v DRY_RUN ]]; then
                        echo "secrets-refresh --files-only"
                      else
                        verboseEcho "Restoring missing secret files from 1Password vault"
                        ${lib.getExe secretsRefresh} --files-only || true
                      fi
                    else
                      verboseEcho "1Password token cache and secret files match manifest; skipping op run"
                    fi
                  elif [[ -v DRY_RUN ]]; then
                    echo "secrets-refresh > $cache_file"
                  else
                    verboseEcho "Injecting secrets from 1Password vault"
                    ${lib.getExe secretsRefresh} || true
                  fi
                '';

            # Native Doppler directory scoping replaces .envrc / .config/mise.toml across Zsh, Bash, and agents.
            configureDopplerScopes = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
              doppler_config=${lib.escapeShellArg dopplerConfig}
              stamp_file=${lib.escapeShellArg dopplerScopeStamp}
              if [[ -s $doppler_config ]]; then
                doppler_body=$(<"$doppler_config")
                scopes_present=1
                _scopes=(${lib.escapeShellArgs (lib.attrNames dopplerScopes)})
                for _scope in "''${_scopes[@]}"; do
                  [[ $doppler_body == *"$_scope"* ]] || scopes_present=0
                done
                if ((scopes_present)) && [[ -f $stamp_file && $(<"$stamp_file") == ${lib.escapeShellArg dopplerScopeHash} ]]; then
                  verboseEcho "Doppler directory scopes match manifest; skipping doppler configure"
                else
                  ${lib.concatMapAttrsStringSep "\n" (scope: row: ''
                    run ${lib.getExe pkgs.doppler} configure set \
                      ${lib.escapeShellArg "project=${row.project}"} \
                      ${lib.escapeShellArg "config=${row.config}"} \
                      --scope ${lib.escapeShellArg scope} \
                      --config-dir ${lib.escapeShellArg dopplerDir} \
                      --no-read-env --silent
                  '') dopplerScopes}
                  if [[ ! -v DRY_RUN ]]; then
                    ${pkgs.coreutils}/bin/install -d -m 0700 "''${stamp_file%/*}"
                    printf '%s\n' ${lib.escapeShellArg dopplerScopeHash} >"$stamp_file"
                  fi
                fi
              fi
            '';
          };
        };

        programs.zsh.initContent = lib.mkOrder zshOrder.sessionCacheRefresh ''
          # --- [SESSION_CACHE_REFRESH]
          zmodload -F zsh/stat b:zstat
          typeset -g _session_cache_stamp=
          () {
            local -a st
            if zstat -A st -- ${lib.escapeShellArg opCache} 2>/dev/null; then
              _session_cache_stamp="''${st[10]}:''${st[2]}"
            fi
          }
          _session-cache-refresh() {
            local -a st
            if zstat -A st -- ${lib.escapeShellArg opCache} 2>/dev/null && [[ "''${st[10]}:''${st[2]}" != $_session_cache_stamp ]]; then
              _session_cache_stamp="''${st[10]}:''${st[2]}"
              source ${lib.escapeShellArg opCache}
            fi
          }
          add-zsh-hook precmd _session-cache-refresh
        '';

        xdg.configFile."1Password/ssh/agent.toml" =
          lib.mkIf (host.has1PasswordApp && user.onePassword.sshKeyItem != null)
            {
              source = (pkgs.formats.toml { }).generate "1password-ssh-agent.toml" {
                ssh-keys = [
                  {
                    item = user.onePassword.sshKeyItem;
                    vault = user.onePassword.vault;
                  }
                ];
              };
            };
      };
    };
}
