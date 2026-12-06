{
  config,
  lib,
  pkgs,
  ...
}:
let
  opCache = "${config.xdg.stateHome}/op/session.sh";
  opManifest = "${opCache}.manifest";
  nixNetrc = "${config.xdg.stateHome}/op/nix-netrc";
  opServiceAccount = {
    file = "${config.xdg.stateHome}/op/service-account";
    reference = "op://Tokens/OP_SERVICE_ACCOUNT_TOKEN/token";
  };
  op = ''TMPDIR="''${ /usr/bin/getconf DARWIN_USER_TEMP_DIR; }" ${lib.getExe pkgs.local._1password-cli}'';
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
    NIX_CACHE_API_TOKEN = null;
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
  fileRows = lib.mapAttrs' (file: lib.nameValuePair "${config.xdg.configHome}/gam/${file}") {
    "oauth2.txt" = "GOOGLE_WORKSPACE_GAM_OAUTH2";
    "client_secrets.json" = "GOOGLE_WORKSPACE_GAM_CLIENT_SECRETS";
    "oauth2service.json" = "GOOGLE_WORKSPACE_SERVICE_ACCOUNT";
  };
  tokenNames = lib.attrNames tokenRows;
  stampName = "SESSION_CACHE_STAMP";
  namesName = "SESSION_CACHE_NAMES";
  cacheNames = tokenNames ++ [
    stampName
    namesName
  ];
  tokenEnv =
    tokenRows
    |> lib.mapAttrsToList (
      name: ref: "${name}=op://Tokens/${if ref == null then "${name}/token" else ref}"
    )
    |> lib.concatLines
    |> pkgs.writeText "session-tokens.env";
  cacheHeader = pkgs.writeText "session-cache-header.sh" ''
    [ "''${${stampName}:-}" = "@stamp@" ] || eval "unset ''${${namesName}:-} ${toString tokenNames}"
    export ${stampName}="@stamp@"
    export ${namesName}="${toString tokenNames}"
  '';
  cacheRows = pkgs.writeShellScript "session-cache-rows" ''
    for name in ${toString tokenNames}; do
      printf '[ -n "''${%s:-}" ] || export %s=%q\n' "$name" "$name" "''${!name}"
    done
    if [[ -n "''${NETRC_TMP:-}" ]]; then
      printf 'machine nix-cache.parametric-arsenal.cloud\nlogin niks3\npassword %s\n' "$NIX_CACHE_API_TOKEN" >"$NETRC_TMP"
    fi
  '';
  manifestHash = builtins.hashString "sha256" (
    builtins.toJSON {
      inherit tokenRows nixNetrc;
      opReference = opServiceAccount.reference;
    }
  );
  secretsRefresh = pkgs.writeShellApplication {
    name = "secrets-refresh";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      cache_file=${lib.escapeShellArg opCache}
      manifest_file=${lib.escapeShellArg opManifest}
      netrc_file=${lib.escapeShellArg nixNetrc}
      account_file=${lib.escapeShellArg opServiceAccount.file}
      mkdir -p "''${cache_file%/*}"
      tmp_file=''${ mktemp "$cache_file.XXXXXX"; }
      netrc_tmp=''${ mktemp "$netrc_file.XXXXXX"; }
      chmod 600 "$netrc_tmp"
      manifest_tmp=""
      trap 'rm -f "$tmp_file" "$netrc_tmp" "$manifest_tmp"' EXIT

      if { [[ -s $account_file ]] || ${op} read --force --out-file "$account_file" ${lib.escapeShellArg opServiceAccount.reference} >/dev/null; } \
        && body=''${ /usr/bin/env -i HOME="$HOME" NETRC_TMP="$netrc_tmp" OP_SERVICE_ACCOUNT_TOKEN="$(<"$account_file")" ${op} run --no-masking --env-file ${tokenEnv} -- ${cacheRows}; }; then
        raw="$(<${cacheHeader})"$'\n'"$body"$'\n'
        stamp=''${ /usr/bin/shasum -a 256 <<<"$raw"; }
        printf '%s' "''${raw//@stamp@/''${stamp:0:16}}" >"$tmp_file"
        chmod 600 "$tmp_file"
        mv -f "$tmp_file" "$cache_file"
        chmod 600 "$netrc_tmp"
        mv -f "$netrc_tmp" "$netrc_file"
        manifest_tmp=''${ mktemp "$manifest_file.XXXXXX"; }
        printf '%s\n' ${lib.escapeShellArg manifestHash} >"$manifest_tmp"
        chmod 600 "$manifest_tmp"
        mv -f "$manifest_tmp" "$manifest_file"
      else
        echo "WARNING: op run failed; $cache_file keeps its previous tokens. After rotating the service-account token, remove $account_file, then run secrets-refresh again." >&2
        exit 1
      fi

      replay_label=${lib.escapeShellArg config.launchd.agents.gui-env.config.Label}
      if job=''${ /bin/launchctl print "gui/$UID/$replay_label" 2>/dev/null; } && [[ $job =~ $'\n'[[:space:]]*pid\ =\ ([0-9]+) ]]; then
        tail --pid="''${BASH_REMATCH[1]}" -f /dev/null
      fi
      /bin/launchctl kickstart "gui/$UID/$replay_label" || true
    '';
  };
  secretFilesTable =
    fileRows
    |> lib.mapAttrsToList (file: item: "${file}|${item}")
    |> lib.concatLines
    |> pkgs.writeText "op-secret-files.table";
in
{
  config = {
    _module.args = {
      opSessionCache = opCache;
      opCacheNames = cacheNames;
      inherit secretsRefresh;
    };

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
          current_hash=""
          [[ -f $manifest_file ]] && IFS= read -r current_hash <"$manifest_file" || true

          if [[ -s $cache_file && -s $netrc_file && $current_hash == ${lib.escapeShellArg manifestHash} ]]; then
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
          while IFS='|' read -r file item; do
            [[ ! -s $file ]] || continue
            if [[ -v DRY_RUN ]]; then
              echo "op read op://Tokens/$item/token > $file"
            elif mkdir -p "''${file%/*}" \
              && OP_SERVICE_ACCOUNT_TOKEN="$(<"$account_file")" ${op} read --force --out-file "$file" "op://Tokens/$item/token" >/dev/null; then
              verboseEcho "Restored $file"
            else
              echo "WARNING: $file is absent and item $item did not restore it" >&2
            fi
          done <${secretFilesTable}
        '';
      };
    };

    xdg.configFile = {
      # --- [SSH_AGENT_SEAM]
      "1Password/ssh/agent.toml".text = ''
        [[ssh-keys]]
        item = "3mtwmcjq3ywwglpkrdqt25enhe"
        vault = "Personal"
      '';

      # --- [REGISTRY_AUTH]
      "pnpm/auth.ini".text = "//registry.npmjs.org/:_authToken=\${NODE_AUTH_TOKEN}\n";
    };
  };
}
