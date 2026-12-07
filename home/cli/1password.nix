{
  config,
  lib,
  osConfig,
  pkgs,
  ...
}:
let
  opCache = "${config.xdg.stateHome}/op/session.sh";
  opManifest = "${opCache}.manifest";
  seenNamesFile = "${config.xdg.stateHome}/op/seen-names";
  nixNetrc = osConfig.nix.settings.netrc-file;
  nixNetrcHost = "nix-cache.parametric-arsenal.cloud";
  nixNetrcLogin = "niks3";
  nixTokensConf = "${config.xdg.stateHome}/op/nix-tokens.conf";
  opServiceAccount = {
    file = "${config.xdg.stateHome}/op/service-account";
    reference = "op://Tokens/OP_SERVICE_ACCOUNT_TOKEN/token";
  };
  opBin = lib.getExe pkgs.local._1password-cli;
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
  tokenNames = lib.attrNames tokenRows;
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
      for name in ${lib.escapeShellArgs tokenNames}; do
        # shellcheck disable=SC2016
        printf '[ -n "''${%s:-}" ] || export %s=%q\n' "$name" "$name" "''${!name}"
      done
      if [[ -n ''${NETRC_TMP:-} ]]; then
        if [[ -z ''${NIX_CACHE_API_TOKEN:-} || $NIX_CACHE_API_TOKEN == *$'\n'* || $NIX_CACHE_API_TOKEN == *$'\r'* ]]; then
          echo "session-cache-rows: NIX_CACHE_API_TOKEN is empty or multi-line" >&2
          exit 1
        fi
        printf 'machine %s\nlogin %s\npassword %s\n' \
          ${lib.escapeShellArg nixNetrcHost} \
          ${lib.escapeShellArg nixNetrcLogin} \
          "$NIX_CACHE_API_TOKEN" >"$NETRC_TMP"
      fi
      if [[ -n ''${TOKENS_TMP:-} ]]; then
        if [[ -z ''${GITHUB_TOKEN:-} || $GITHUB_TOKEN == *$'\n'* || $GITHUB_TOKEN == *$'\r'* ]]; then
          echo "session-cache-rows: GITHUB_TOKEN is empty or multi-line" >&2
          exit 1
        fi
        printf 'access-tokens = github.com=%s\n' "$GITHUB_TOKEN" >"$TOKENS_TMP"
      fi
    '';
  };
  manifestHash =
    {
      inherit
        tokenRows
        internalRows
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
  secretsRefresh = pkgs.writeShellApplication {
    name = "secrets-refresh";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      umask 077
      reauth=0
      while (($#)); do
        case "$1" in
          --reauth) reauth=1 ;;
          -h | --help) printf 'usage: secrets-refresh [--reauth]\n'; exit 0 ;;
          *) printf 'usage: secrets-refresh [--reauth]\n' >&2; exit 2 ;;
        esac
        shift
      done

      cache_file=${lib.escapeShellArg opCache}
      manifest_file=${lib.escapeShellArg opManifest}
      seen_file=${lib.escapeShellArg seenNamesFile}
      netrc_file=${lib.escapeShellArg nixNetrc}
      tokens_file=${lib.escapeShellArg nixTokensConf}
      account_file=${lib.escapeShellArg opServiceAccount.file}
      darwin_tmp=''${ /usr/bin/getconf DARWIN_USER_TEMP_DIR; }
      install -d -m 0700 "''${cache_file%/*}" "''${netrc_file%/*}" "''${tokens_file%/*}" "''${account_file%/*}"

      tmp_files=()
      trap 'rm -f -- "''${tmp_files[@]}"' EXIT
      mk_tmp() {
        REPLY=''${ mktemp "$1.XXXXXX"; } || return 1
        tmp_files+=("$REPLY")
      }
      commit_if_changed() {
        ! /usr/bin/cmp -s "$1" "$2" 2>/dev/null || return 1
        chmod 600 "$1" && mv -f "$1" "$2"
      }
      write_if_changed() {
        [[ -f $1 && $(<"$1") == "$2" ]] && return 1
        mk_tmp "$1" && printf '%s\n' "$2" >"$REPLY" && chmod 600 "$REPLY" && mv -f "$REPLY" "$1"
      }

      mk_tmp "$netrc_file"; netrc_tmp=$REPLY
      mk_tmp "$tokens_file"; tokens_tmp=$REPLY

      bootstrap_account() {
        local account_tmp
        mk_tmp "$account_file" || return 1
        account_tmp=$REPLY
        /usr/bin/env -i HOME="$HOME" XDG_CONFIG_HOME=${lib.escapeShellArg config.xdg.configHome} TMPDIR="$darwin_tmp" \
          ${opBin} read --force --out-file "$account_tmp" ${lib.escapeShellArg opServiceAccount.reference} >/dev/null \
          && [[ -s $account_tmp ]] && chmod 600 "$account_tmp" && mv -f "$account_tmp" "$account_file"
      }

      body=""
      run_op_batch() {
        local attempt=1 delay rc err err_file
        mk_tmp "$cache_file.err" || return 1
        err_file=$REPLY
        for delay in 0 3 9; do
          ((delay == 0)) || sleep "$delay"
          : >"$netrc_tmp"
          : >"$tokens_tmp"
          rc=0
          body=''${ /usr/bin/env -i HOME="$HOME" TMPDIR="$darwin_tmp" NETRC_TMP="$netrc_tmp" TOKENS_TMP="$tokens_tmp" \
            OP_SERVICE_ACCOUNT_TOKEN="$(<"$account_file")" \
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

      if ((reauth)) || [[ ! -s $account_file ]]; then
        bootstrap_account || { echo "WARNING: interactive op read failed; $cache_file keeps its previous tokens." >&2; exit 1; }
      fi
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

      if ((cache_changed)); then
        replay_label=${lib.escapeShellArg config.launchd.agents.gui-env.config.Label}
        if job=''${ /bin/launchctl print "gui/$UID/$replay_label" 2>/dev/null; } && [[ $job =~ $'\n'[[:space:]]*pid\ =\ ([0-9]+) ]]; then
          /usr/bin/caffeinate -w "''${BASH_REMATCH[1]}"
        fi
        /bin/launchctl kickstart "gui/$UID/$replay_label" || true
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
        pkgs.local._1password-cli
        pkgs.doppler
        secretsRefresh
      ];
      file.".doppler".source = config.lib.file.mkOutOfStoreSymlink "${config.xdg.configHome}/doppler";

      activation = {
        # --- [TOKEN_CACHE]
        injectSecretsFromVault = lib.hm.dag.entryAfter [ "linkGeneration" "setupLaunchAgents" ] ''
          cache_file=${lib.escapeShellArg opCache}
          manifest_file=${lib.escapeShellArg opManifest}
          netrc_file=${lib.escapeShellArg nixNetrc}
          tokens_file=${lib.escapeShellArg nixTokensConf}

          if [[ -s $cache_file && -s $netrc_file && -s $tokens_file && -f $manifest_file && $(<"$manifest_file") == ${lib.escapeShellArg manifestHash} ]]; then
            verboseEcho "1Password token cache matches manifest; skipping op run"
          elif [[ -v DRY_RUN ]]; then
            echo "secrets-refresh > $cache_file"
          else
            verboseEcho "Injecting secrets from 1Password vault"
            ${lib.getExe secretsRefresh} || true
          fi
        '';

        # --- [SECRET_FILES]
        restoreSecretFiles = lib.hm.dag.entryAfter [ "injectSecretsFromVault" ] ''
          declare -A _secret_files=(${
            fileRows
            |> lib.mapAttrsToList (file: item: "[${lib.escapeShellArg file}]=${lib.escapeShellArg item}")
            |> lib.concatStringsSep " "
          })
          _missing=()
          for _f in "''${!_secret_files[@]}"; do
            [[ -s $_f ]] || _missing+=("$_f")
          done
          if (( ''${#_missing[@]} )); then
            account_file=${lib.escapeShellArg opServiceAccount.file}
            if [[ -v DRY_RUN ]]; then
              for _f in "''${_missing[@]}"; do
                echo "op read op://Tokens/''${_secret_files[$_f]}/token > $_f"
              done
            elif [[ -s $account_file ]]; then
              (
                umask 077
                darwin_tmp=''${ /usr/bin/getconf DARWIN_USER_TEMP_DIR; }
                sa_token=$(<"$account_file")
                _tmps=()
                trap 'rm -f -- "''${_tmps[@]}"' EXIT
                for _f in "''${_missing[@]}"; do
                  _item=''${_secret_files[$_f]}
                  /usr/bin/install -d -m 0700 "''${_f%/*}"
                  _tmp=''${ mktemp "$_f.XXXXXX"; }
                  _tmps+=("$_tmp")
                  if /usr/bin/env -i HOME="$HOME" TMPDIR="$darwin_tmp" OP_SERVICE_ACCOUNT_TOKEN="$sa_token" \
                    ${opBin} read --force --out-file "$_tmp" "op://Tokens/$_item/token" >/dev/null \
                    && [[ -s $_tmp ]]; then
                    chmod 600 "$_tmp" && mv -f "$_tmp" "$_f"
                    verboseEcho "Restored $_f"
                  else
                    echo "WARNING: $_f is absent and item $_item did not restore it" >&2
                  fi
                done
              )
            else
              echo "WARNING: ''${#_missing[@]} secret file(s) absent and $account_file is missing; run secrets-refresh first" >&2
            fi
          fi
        '';
      };
    };

    xdg.configFile = {
      # --- [SSH_AGENT_SEAM]
      "1Password/ssh/agent.toml".source = (pkgs.formats.toml { }).generate "1password-ssh-agent.toml" {
        ssh-keys = [
          {
            item = "3mtwmcjq3ywwglpkrdqt25enhe";
            vault = "Personal";
          }
        ];
      };

      # --- [REGISTRY_AUTH]
      "pnpm/auth.ini".text = "//registry.npmjs.org/:_authToken=\${NODE_AUTH_TOKEN}\n";
    };
  };
}
