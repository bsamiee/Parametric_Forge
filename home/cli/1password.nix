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
  cacheHeader = pkgs.writeText "session-cache-header.sh" cacheHeaderText;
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
  manifestHash = builtins.hashString "sha256" (
    builtins.toJSON {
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
  );
  secretsRefresh = pkgs.writeShellApplication {
    name = "secrets-refresh";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      umask 077
      reauth=0
      while (($#)); do
        case "$1" in
          --reauth) reauth=1 ;;
          -h | --help)
            printf 'usage: secrets-refresh [--reauth]\n'
            exit 0
            ;;
          *)
            printf 'usage: secrets-refresh [--reauth]\n' >&2
            exit 2
            ;;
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

      install -d -m 0700 \
        "''${cache_file%/*}" \
        "''${netrc_file%/*}" \
        "''${tokens_file%/*}" \
        "''${account_file%/*}"

      tmp_file=''${ mktemp "$cache_file.XXXXXX"; }
      netrc_tmp=''${ mktemp "$netrc_file.XXXXXX"; }
      tokens_tmp=''${ mktemp "$tokens_file.XXXXXX"; }
      seen_tmp=""
      manifest_tmp=""
      account_tmp=""
      err_file=""
      trap 'rm -f "$tmp_file" "$netrc_tmp" "$tokens_tmp" "$seen_tmp" "$manifest_tmp" "$account_tmp" "$err_file"' EXIT

      bootstrap_account() {
        account_tmp=''${ mktemp "$account_file.XXXXXX"; }
        /usr/bin/env -i \
          HOME="$HOME" \
          XDG_CONFIG_HOME=${lib.escapeShellArg config.xdg.configHome} \
          TMPDIR="$darwin_tmp" \
          ${opBin} read --force --out-file "$account_tmp" ${lib.escapeShellArg opServiceAccount.reference} >/dev/null
        [[ -s $account_tmp ]] || return 1
        chmod 600 "$account_tmp"
        mv -f "$account_tmp" "$account_file"
        account_tmp=""
      }

      body=""
      run_op_batch() {
        local attempt=1 delay rc err
        err_file=''${ mktemp "$cache_file.err.XXXXXX"; }
        for delay in 0 3 9; do
          ((delay == 0)) || sleep "$delay"
          : >"$netrc_tmp"
          : >"$tokens_tmp"
          rc=0
          body=''${ /usr/bin/env -i \
            HOME="$HOME" \
            TMPDIR="$darwin_tmp" \
            NETRC_TMP="$netrc_tmp" \
            TOKENS_TMP="$tokens_tmp" \
            OP_SERVICE_ACCOUNT_TOKEN="$(<"$account_file")" \
            ${opBin} run --no-masking --env-file ${tokenEnv} -- ${lib.getExe cacheRows} 2>"$err_file"; } || rc=$?
          if ((rc == 0)) && [[ -n $body && -s $netrc_tmp && -s $tokens_tmp ]]; then
            rm -f "$err_file"
            err_file=""
            return 0
          fi
          err=$(<"$err_file")
          [[ -z $err ]] || printf '%s\n' "$err" >&2
          shopt -s nocasematch
          if [[ $err =~ (401|unauthorized|invalid[[:space:]]+.*token|rate[[:space:]_-]*limit|429|too[[:space:]]+many[[:space:]]+requests) ]]; then
            shopt -u nocasematch
            return 1
          fi
          shopt -u nocasematch
          if ((attempt < 3)); then
            printf 'secrets-refresh: op run attempt %d/3 failed; retrying...\n' "$attempt" >&2
          fi
          ((attempt += 1))
        done
        return 1
      }

      if ((reauth)) || [[ ! -s $account_file ]]; then
        if ! bootstrap_account; then
          echo "WARNING: interactive op read failed; $cache_file keeps its previous tokens." >&2
          exit 1
        fi
      fi

      if run_op_batch; then
        declare -A seen_map=()
        for name in ${lib.escapeShellArgs tokenNames}; do
          seen_map["$name"]=1
        done
        if [[ -f $seen_file ]]; then
          while IFS= read -r name; do
            if [[ $name =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
              seen_map["$name"]=1
            fi
          done <"$seen_file"
        fi
        if [[ -f $cache_file ]]; then
          while IFS= read -r line; do
            if [[ $line =~ (^|[[:space:]])export[[:space:]]+([A-Za-z_][A-Za-z0-9_]*)= ]]; then
              name="''${BASH_REMATCH[2]}"
              [[ $name == ${lib.escapeShellArg stampName} ]] || seen_map["$name"]=1
            fi
          done <"$cache_file"
        fi
        mapfile -t unset_list < <(printf '%s\n' "''${!seen_map[@]}" | LC_ALL=C sort)
        unset_line="''${unset_list[*]}"

        seen_tmp=''${ mktemp "$seen_file.XXXXXX"; }
        printf '%s\n' "''${unset_list[@]}" >"$seen_tmp"
        chmod 600 "$seen_tmp"

        header=$(<${cacheHeader})
        header="''${header//@unset_names@/$unset_line}"
        raw="$header"$'\n'"$body"$'\n'
        stamp=''${ sha256sum <<<"$raw"; }
        printf '%s' "''${raw//@stamp@/''${stamp:0:16}}" >"$tmp_file"
        chmod 600 "$tmp_file"
        chmod 600 "$netrc_tmp" "$tokens_tmp"

        cache_changed=0
        if ! /usr/bin/cmp -s "$tmp_file" "$cache_file" 2>/dev/null; then
          mv -f "$tmp_file" "$cache_file"
          tmp_file=""
          cache_changed=1
        fi
        if ! /usr/bin/cmp -s "$netrc_tmp" "$netrc_file" 2>/dev/null; then
          mv -f "$netrc_tmp" "$netrc_file"
          netrc_tmp=""
        fi
        if ! /usr/bin/cmp -s "$tokens_tmp" "$tokens_file" 2>/dev/null; then
          mv -f "$tokens_tmp" "$tokens_file"
          tokens_tmp=""
        fi
        if ! /usr/bin/cmp -s "$seen_tmp" "$seen_file" 2>/dev/null; then
          mv -f "$seen_tmp" "$seen_file"
          seen_tmp=""
        fi
        manifest_tmp=''${ mktemp "$manifest_file.XXXXXX"; }
        printf '%s\n' ${lib.escapeShellArg manifestHash} >"$manifest_tmp"
        chmod 600 "$manifest_tmp"
        if ! /usr/bin/cmp -s "$manifest_tmp" "$manifest_file" 2>/dev/null; then
          mv -f "$manifest_tmp" "$manifest_file"
          manifest_tmp=""
        fi
      else
        echo "WARNING: op run failed; $cache_file keeps its previous tokens. After rotating the service-account token, run secrets-refresh --reauth." >&2
        exit 1
      fi

      if ((cache_changed)); then
        replay_label=${lib.escapeShellArg config.launchd.agents.gui-env.config.Label}
        if job=''${ /bin/launchctl print "gui/$UID/$replay_label" 2>/dev/null; } && [[ $job =~ $'\n'[[:space:]]*pid\ =\ ([0-9]+) ]]; then
          /usr/bin/caffeinate -w "''${BASH_REMATCH[1]}"
        fi
        /bin/launchctl kickstart "gui/$UID/$replay_label" || true
      fi
    '';
  };
  secretFilesTable =
    fileRows
    |> lib.mapAttrsToList (file: item: "${file}|${item}")
    |> lib.concatLines
    |> pkgs.writeText "op-secret-files.table";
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
          current_hash=""
          [[ -f $manifest_file ]] && IFS= read -r current_hash <"$manifest_file" || true

          if [[ -s $cache_file && -s $netrc_file && -s $tokens_file && $current_hash == ${lib.escapeShellArg manifestHash} ]]; then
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
          account_file=${lib.escapeShellArg opServiceAccount.file}
          darwin_tmp=''${ /usr/bin/getconf DARWIN_USER_TEMP_DIR; }
          while IFS='|' read -r file item; do
            [[ ! -s $file ]] || continue
            if [[ -v DRY_RUN ]]; then
              echo "op read op://Tokens/$item/token > $file"
            elif [[ ! -s $account_file ]]; then
              echo "WARNING: $file is absent and $account_file is missing; run secrets-refresh first" >&2
            else
              (
                umask 077
                /usr/bin/install -d -m 0700 "''${file%/*}"
                tmp=''${ mktemp "$file.XXXXXX"; }
                trap 'rm -f "$tmp"' EXIT
                if /usr/bin/env -i \
                  HOME="$HOME" \
                  TMPDIR="$darwin_tmp" \
                  OP_SERVICE_ACCOUNT_TOKEN="$(<"$account_file")" \
                  ${opBin} read --force --out-file "$tmp" "op://Tokens/$item/token" >/dev/null \
                  && [[ -s $tmp ]]; then
                  chmod 600 "$tmp"
                  mv -f "$tmp" "$file"
                  verboseEcho "Restored $file"
                else
                  echo "WARNING: $file is absent and item $item did not restore it" >&2
                fi
              )
            fi
          done <${secretFilesTable}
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
