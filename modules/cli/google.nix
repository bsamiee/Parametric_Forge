{
  config,
  lib,
  pythonFor,
  ...
}:
let
  inherit (lib) mkOption types;
  inherit (config.local.google) slots;

  # --- [ORDER] --------------------------------------------------------------------------

  slotNames = lib.attrNames slots;
  rankedSlots =
    slotNames
    |> lib.filter (name: slots.${name}.priority != null)
    |> lib.sort (a: b: slots.${a}.priority < slots.${b}.priority);
  unrankedSlots = lib.filter (name: slots.${name}.priority == null) slotNames;
  orderedSlots = rankedSlots ++ unrankedSlots;
  apiSlots = lib.filter (name: slots.${name}.geminiKeyEnv != null) rankedSlots;
  colabSlots = lib.filter (name: slots.${name}.colab) orderedSlots;
  colabScopes = lib.concatStringsSep "," [
    "openid"
    "https://www.googleapis.com/auth/cloud-platform"
    "https://www.googleapis.com/auth/userinfo.email"
    "https://www.googleapis.com/auth/colaboratory"
  ];
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.google.slots = mkOption {
    type = types.attrsOf (
      types.submodule (
        { name, ... }:
        {
          options = {
            priority = mkOption {
              type = types.nullOr types.ints.positive;
              default = null;
            };
            geminiKeyEnv = mkOption {
              type = types.nullOr types.str;
              default = null;
            };
            gcloudConfig = mkOption {
              type = types.str;
              default = name;
            };
            gogAccount = mkOption {
              type = types.str;
              default = name;
            };
            colab = mkOption {
              type = types.bool;
              default = false;
            };
            notebooklmProfile = mkOption {
              type = types.nullOr types.str;
              default = null;
            };
          };
        }
      )
    );
    default = { };
  };

  # --- [DEFINITIONS] --------------------------------------------------------------------

  # Symbolic slot names only; local gcloud, gog, 1Password session cache, and Colab ADC files hold emails, projects, and keys
  config.local.google.slots = {
    personal = {
      priority = 1;
      geminiKeyEnv = "GEMINI_API_KEY";
      gcloudConfig = "personal";
      gogAccount = "personal";
      colab = true;
    };
    secondary = {
      priority = 2;
      geminiKeyEnv = "GEMINI_API_KEY_SECONDARY";
      gcloudConfig = "ultra-secondary";
      gogAccount = "secondary";
      colab = true;
    };
    tertiary = {
      priority = 3;
      geminiKeyEnv = "GEMINI_API_KEY_TERTIARY";
      gcloudConfig = "ultra-tertiary";
      gogAccount = "tertiary";
      colab = true;
    };
    work = {
      priority = null;
      geminiKeyEnv = null;
      gcloudConfig = "work";
      gogAccount = "work";
      colab = false;
    };
  };

  config.local.secrets.refs =
    slots
    |> lib.attrValues
    |> lib.filter (slot: slot.geminiKeyEnv != null)
    |> map (slot: lib.nameValuePair slot.geminiKeyEnv { session = true; })
    |> lib.listToAttrs;

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  config.flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      inherit (config.local.secrets) sessionCache;

      # --- [PATHS]

      colabState = "${config.xdg.stateHome}/colab";
      googleState = "${config.xdg.stateHome}/google";
      activeApiFile = "${googleState}/active-api-slot";
      sshPubKey = "${config.xdg.configHome}/ssh/id_ed25519.pub";

      # --- [DASHBOARD]

      googleUiConfig = pkgs.writeText "google-ui.json" (
        builtins.toJSON {
          slots = map (name: {
            inherit name;
            inherit (slots.${name})
              priority
              geminiKeyEnv
              gcloudConfig
              colab
              ;
          }) orderedSlots;
          inherit activeApiFile sessionCache;
          colabStateDir = colabState;
          serveScript = "${./colab-serve.py}";
        }
      );

      googleUi =
        pkgs.runCommandLocal "gslot-ui"
          {
            nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
            meta.mainProgram = "gslot-ui";
          }
          ''
            makeBinaryWrapper ${lib.getExe (pythonFor pkgs)} "$out/bin/gslot-ui" \
              --add-flag ${./google-ui.py} \
              --add-flag --config --add-flag ${googleUiConfig}
          '';

      # --- [SLOT_TABLE]

      slotCase = lib.concatMapStringsSep "\n" (
        name:
        let
          slot = slots.${name};
        in
        ''
          ${lib.escapeShellArg name})
            gemini_key_env=${lib.escapeShellArg (lib.defaultTo "" slot.geminiKeyEnv)}
            gcloud_config=${lib.escapeShellArg slot.gcloudConfig}
            gog_account=${lib.escapeShellArg slot.gogAccount}
            colab_enabled=${if slot.colab then "1" else "0"}
            notebooklm_profile=${lib.escapeShellArg (lib.defaultTo "" slot.notebooklmProfile)}
            ;;
        ''
      ) orderedSlots;

      apiKeyCase = lib.concatMapStringsSep "\n" (name: ''
        ${lib.escapeShellArg name}) printf '%s\n' ${lib.escapeShellArg slots.${name}.geminiKeyEnv} ;;
      '') apiSlots;

      # --- [GEMINI_API_WRAPPER]

      geminiApiBin = lib.getExe pkgs.local.gemini-api;
      geminiApiWrapped = pkgs.writeShellApplication {
        name = "gemini-api";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.gnugrep
        ];
        text = ''
          api_slots=(${lib.escapeShellArgs apiSlots})
          state_file=${lib.escapeShellArg activeApiFile}

          slot_key_var() {
            case "$1" in
          ${apiKeyCase}
              *) return 1 ;;
            esac
          }

          load_session_cache() {
            if [[ -r ${lib.escapeShellArg sessionCache} ]]; then
              # shellcheck disable=SC1090,SC1091
              . ${lib.escapeShellArg sessionCache}
            fi
          }

          current_api_slot() {
            local month saved_month saved_slot
            month=$(date +%Y-%m)
            if [[ -r $state_file ]]; then
              read -r saved_month saved_slot <"$state_file" || :
              if [[ $saved_month == "$month" ]] && slot_key_var "$saved_slot" >/dev/null 2>&1; then
                printf '%s\n' "$saved_slot"
                return 0
              fi
            fi
            printf '%s\n' "''${api_slots[0]}"
          }

          next_api_slot() {
            local cur="$1" i
            for ((i = 0; i < ''${#api_slots[@]}; i++)); do
              if [[ ''${api_slots[i]} == "$cur" ]] && ((i + 1 < ''${#api_slots[@]})); then
                printf '%s\n' "''${api_slots[i + 1]}"
                return 0
              fi
            done
            return 1
          }

          save_api_slot() {
            install -d -m 700 ${lib.escapeShellArg googleState}
            printf '%s %s\n' "$(date +%Y-%m)" "$1" >"$state_file"
            chmod 600 "$state_file"
          }

          # Explicit slot (`gslot exec`) or explicit --api-key passes straight through without rotation
          explicit=0
          if [[ -n ''${GOOGLE_SLOT:-} ]]; then
            explicit=1
          fi
          stateful=0
          for arg in "$@"; do
            case "$arg" in
              --api-key | --api-key=*) explicit=1 ;;
              --previous-interaction-id | --previous-interaction-id=* | files/* | batches/* | cachedContents/* | files | batch | batches | interactions)
                stateful=1
                ;;
            esac
          done

          if ((explicit)); then
            exec ${lib.escapeShellArg geminiApiBin} "$@"
          fi

          load_session_cache
          unset GOOGLE_API_KEY GEMINI_ACCESS_TOKEN GOOGLE_GENAI_USE_VERTEXAI

          slot=$(current_api_slot)
          if ((stateful)); then
            key_var=$(slot_key_var "$slot")
            if [[ -n ''${!key_var:-} ]]; then
              export GEMINI_API_KEY="''${!key_var}"
            fi
            exec ${lib.escapeShellArg geminiApiBin} "$@"
          fi

          while true; do
            key_var=$(slot_key_var "$slot")
            if [[ -z ''${!key_var:-} ]]; then
              printf 'gemini-api: %s is unset for slot %s; run secrets-refresh\n' "$key_var" "$slot" >&2
              exit 1
            fi
            err_file=$(mktemp)
            set +e
            GEMINI_API_KEY="''${!key_var}" ${lib.escapeShellArg geminiApiBin} "$@" 2> >(tee "$err_file" >&2)
            rc=$?
            set -e
            if ((rc == 0)); then
              rm -f "$err_file"
              exit 0
            fi
            if grep -qiE '402|429|RESOURCE_EXHAUSTED|spend cap|quota exceeded|billing|payment required' "$err_file"; then
              rm -f "$err_file"
              if next=$(next_api_slot "$slot"); then
                save_api_slot "$next"
                printf '[gslot] %s hit billing/quota cap; switched active API slot -> %s\n' "$slot" "$next" >&2
                slot="$next"
                continue
              fi
              exit "$rc"
            fi
            rm -f "$err_file"
            exit "$rc"
          done
        '';
      };

      # --- [COLAB_WRAPPER]

      colabBin = "${pkgs.local.uv-tools.workstationEnv}/bin/colab";
      colabWrapped = pkgs.writeShellApplication {
        name = "colab";
        runtimeInputs = [ pkgs.coreutils ];
        text = ''
          slot=''${GOOGLE_SLOT:-personal}
          case "$slot" in
            ${lib.concatStringsSep " | " (map lib.escapeShellArg colabSlots)}) ;;
            *)
              printf 'colab: slot %s is not enabled for Colab (allowed: %s)\n' \
                "$slot" ${lib.escapeShellArg (lib.concatStringsSep ", " colabSlots)} >&2
              exit 2
              ;;
          esac

          slot_dir=${lib.escapeShellArg colabState}/"$slot"
          adc_file="$slot_dir/adc.json"
          sessions_file="$slot_dir/sessions.json"

          has_auth=0
          has_config=0
          has_identity=0
          is_ssh=0
          ssh_idx=-1
          args=("$@")
          for ((i = 0; i < ''${#args[@]}; i++)); do
            case "''${args[i]}" in
              --auth | --auth=*) has_auth=1 ;;
              --config | --config=*) has_config=1 ;;
              -i | --identity | --identity=*) has_identity=1 ;;
              ssh)
                if ((ssh_idx < 0)); then
                  is_ssh=1
                  ssh_idx=$i
                fi
                ;;
            esac
          done

          if ((!has_auth)); then
            if [[ ! -r $adc_file ]]; then
              printf 'colab: missing isolated ADC for slot %s at %s; run: gslot colab-init %s\n' \
                "$slot" "$adc_file" "$slot" >&2
              exit 1
            fi
            export GOOGLE_APPLICATION_CREDENTIALS="$adc_file"
          fi

          export COLAB_CLI_ASSIGN_RETRIES=''${COLAB_CLI_ASSIGN_RETRIES:-0}
          export COLAB_CLI_REQUEST_TIMEOUT=''${COLAB_CLI_REQUEST_TIMEOUT:-90}

          prefix=()
          ((has_auth)) || prefix+=(--auth=adc)
          ((has_config)) || prefix+=(--config "$sessions_file")

          if ((is_ssh && !has_identity)) && [[ -r ${lib.escapeShellArg sshPubKey} ]]; then
            final_args=(
              "''${args[@]:0:$((ssh_idx + 1))}"
              -i ${lib.escapeShellArg sshPubKey}
              "''${args[@]:$((ssh_idx + 1))}"
            )
          else
            final_args=("''${args[@]}")
          fi

          exec ${lib.escapeShellArg colabBin} "''${prefix[@]}" "''${final_args[@]}"
        '';
      };

      # --- [GSLOT]

      gslot = pkgs.writeShellApplication {
        name = "gslot";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.gnugrep
          pkgs.gnused
          pkgs.jq
        ];
        text = ''
          usage() {
            cat <<'EOF'
          usage:
            gslot exec [--adc] <slot> [--] <command> [args...]
            gslot chat [--port 8787] [--no-open] [--launch] [--slot auto|personal|secondary|tertiary] [--gpu G4] [--model <hf-spec>] [--engine llama|vllm] [--ctx 131072]
            gslot use <slot>
            gslot status [--json] [--live]
            gslot reset
            gslot colab-init <slot>

          slots: ${lib.concatStringsSep ", " orderedSlots}
          EOF
          }

          resolve_slot() {
            case "$1" in
          ${slotCase}
              *)
                printf 'gslot: unknown slot %s (expected: %s)\n' \
                  "$1" ${lib.escapeShellArg (lib.concatStringsSep ", " orderedSlots)} >&2
                exit 2
                ;;
            esac
          }

          load_session_cache() {
            if [[ -r ${lib.escapeShellArg sessionCache} ]]; then
              # shellcheck disable=SC1090,SC1091
              . ${lib.escapeShellArg sessionCache}
            fi
          }

          read_gcloud_prop() {
            local cfg_file="$HOME/.config/gcloud/configurations/config_$1"
            local key="$2"
            [[ -r $cfg_file ]] || return 0
            grep -E "^''${key}[[:space:]]*=" "$cfg_file" | head -n 1 | cut -d= -f2- | tr -d '[:space:]' || :
          }

          read_active_api_slot() {
            local month saved_month saved_slot
            month=$(date +%Y-%m)
            if [[ -r ${lib.escapeShellArg activeApiFile} ]]; then
              read -r saved_month saved_slot <${lib.escapeShellArg activeApiFile} || :
              if [[ $saved_month == "$month" && -n $saved_slot ]]; then
                printf '%s\n' "$saved_slot"
                return 0
              fi
            fi
            printf '%s\n' ${lib.escapeShellArg (lib.head apiSlots)}
          }

          cmd_exec() {
            local with_adc=0
            while (($#)); do
              case "$1" in
                --adc) with_adc=1; shift ;;
                -h | --help) usage; exit 0 ;;
                *) break ;;
              esac
            done
            (($# >= 2)) || { usage >&2; exit 2; }
            local slot="$1"
            shift
            [[ ''${1-} != "--" ]] || shift
            (($# >= 1)) || { usage >&2; exit 2; }

            local gemini_key_env gcloud_config gog_account colab_enabled notebooklm_profile
            resolve_slot "$slot"

            unset GOOGLE_API_KEY GEMINI_ACCESS_TOKEN GOOGLE_GENAI_USE_VERTEXAI
            unset CLOUDSDK_CORE_PROJECT CLOUDSDK_CORE_ACCOUNT CLOUDSDK_BILLING_QUOTA_PROJECT
            unset CLOUDSDK_AUTH_ACCESS_TOKEN CLOUDSDK_AUTH_CREDENTIAL_FILE_OVERRIDE GOOGLE_CLOUD_QUOTA_PROJECT
            unset GOOGLE_APPLICATION_CREDENTIALS

            if [[ -n $gemini_key_env ]]; then
              if [[ -z ''${!gemini_key_env:-} ]]; then
                load_session_cache
              fi
              if [[ -z ''${!gemini_key_env:-} ]]; then
                printf 'gslot: %s is unset for slot %s; run secrets-refresh\n' "$gemini_key_env" "$slot" >&2
                exit 1
              fi
              export GEMINI_API_KEY="''${!gemini_key_env}"
            else
              unset GEMINI_API_KEY
              export GEMINI_NO_KEYRING=1
            fi

            export CLOUDSDK_ACTIVE_CONFIG_NAME="$gcloud_config"
            export GOG_ACCOUNT="$gog_account"
            export GOOGLE_SLOT="$slot"
            if [[ -n $notebooklm_profile ]]; then
              export NOTEBOOKLM_PROFILE="$notebooklm_profile"
            fi

            if ((with_adc)); then
              if ((!colab_enabled)); then
                printf 'gslot: --adc is not enabled for slot %s\n' "$slot" >&2
                exit 2
              fi
              local adc_file=${lib.escapeShellArg colabState}/"$slot/adc.json"
              if [[ ! -r $adc_file ]]; then
                printf 'gslot: missing ADC at %s; run: gslot colab-init %s\n' "$adc_file" "$slot" >&2
                exit 1
              fi
              export GOOGLE_APPLICATION_CREDENTIALS="$adc_file"
            fi

            exec "$@"
          }

          cmd_chat() {
            exec ${lib.getExe googleUi} "$@"
          }

          cmd_use() {
            (($# == 1)) || { usage >&2; exit 2; }
            local slot="$1"
            local gemini_key_env gcloud_config gog_account colab_enabled notebooklm_profile
            resolve_slot "$slot"
            if [[ -z $gemini_key_env ]]; then
              printf 'gslot use: slot %s has no Gemini API key configured\n' "$slot" >&2
              exit 2
            fi
            install -d -m 700 ${lib.escapeShellArg googleState}
            printf '%s %s\n' "$(date +%Y-%m)" "$slot" >${lib.escapeShellArg activeApiFile}
            chmod 600 ${lib.escapeShellArg activeApiFile}
            printf 'Active Gemini API slot -> %s\n' "$slot"
          }

          cmd_status() {
            local as_json=0 live=0
            while (($#)); do
              case "$1" in
                --json) as_json=1; shift ;;
                --live) live=1; shift ;;
                -h | --help) usage; exit 0 ;;
                *) usage >&2; exit 2 ;;
              esac
            done

            load_session_cache
            local active_api
            active_api=$(read_active_api_slot)
            local rows="[]"
            local slot gemini_key_env gcloud_config gog_account colab_enabled notebooklm_profile
            for slot in ${lib.escapeShellArgs orderedSlots}; do
              resolve_slot "$slot"
              local account project key_state adc_file adc_ready quota_project colab_usage
              account=$(read_gcloud_prop "$gcloud_config" account)
              project=$(read_gcloud_prop "$gcloud_config" project)
              if [[ -z $gemini_key_env ]]; then
                key_state="none"
              elif [[ -n ''${!gemini_key_env:-} ]]; then
                key_state="set"
              else
                key_state="unset"
              fi
              adc_file=${lib.escapeShellArg colabState}/"$slot/adc.json"
              adc_ready=false
              quota_project=""
              if ((colab_enabled)) && [[ -r $adc_file ]]; then
                adc_ready=true
                quota_project=$(jq -r '.quota_project_id // ""' "$adc_file" 2>/dev/null || :)
              fi
              colab_usage=""
              if ((live && colab_enabled)) && [[ $adc_ready == "true" ]] && command -v colab >/dev/null 2>&1; then
                colab_usage=$(GOOGLE_SLOT="$slot" colab usage 2>&1 | tr '\n' '; ' | sed 's/; $//' || :)
              fi
              rows=$(jq -n \
                --argjson rows "$rows" \
                --arg slot "$slot" \
                --arg account "$account" \
                --arg gcloudConfig "$gcloud_config" \
                --arg project "$project" \
                --arg gogAccount "$gog_account" \
                --arg geminiKeyEnv "$gemini_key_env" \
                --arg keyState "$key_state" \
                --argjson colab "$( ((colab_enabled)) && echo true || echo false )" \
                --argjson adcReady "$adc_ready" \
                --arg quotaProject "$quota_project" \
                --arg colabUsage "$colab_usage" \
                '$rows + [{
                  slot: $slot,
                  account: (if $account == "" then null else $account end),
                  gcloudConfig: $gcloudConfig,
                  project: (if $project == "" then null else $project end),
                  gogAccount: $gogAccount,
                  geminiKeyEnv: (if $geminiKeyEnv == "" then null else $geminiKeyEnv end),
                  geminiKeyState: $keyState,
                  colab: $colab,
                  colabAdcReady: $adcReady,
                  colabQuotaProject: (if $quotaProject == "" then null else $quotaProject end),
                  colabUsage: (if $colabUsage == "" then null else $colabUsage end)
                }]')
            done

            if ((as_json)); then
              jq -n \
                --arg activeSlot "''${GOOGLE_SLOT:-personal}" \
                --arg activeApiSlot "$active_api" \
                --arg activeGcloud "''${CLOUDSDK_ACTIVE_CONFIG_NAME:-}" \
                --arg activeGog "''${GOG_ACCOUNT:-}" \
                --argjson slots "$rows" \
                '{activeSlot: $activeSlot, activeApiSlot: $activeApiSlot, activeGcloud: (if $activeGcloud == "" then null else $activeGcloud end), activeGog: (if $activeGog == "" then null else $activeGog end), slots: $slots}'
            else
              printf 'Active slot: %s | Auto Gemini API slot: %s\n' "''${GOOGLE_SLOT:-personal}" "$active_api"
              jq -r '.[] | [
                .slot,
                (.account // "-"),
                .gcloudConfig,
                (.project // "-"),
                ("key:" + .geminiKeyState),
                (if .colab then (if .colabAdcReady then "colab:ready" else "colab:missing" end) else "colab:off" end),
                (.colabUsage // "")
              ] | @tsv' <<<"$rows"
            fi
          }

          cmd_reset() {
            rm -f -- ${lib.escapeShellArg activeApiFile}
            printf 'Reset auto Gemini API slot to %s\n' ${lib.escapeShellArg (lib.head apiSlots)}
          }

          cmd_colab_init() {
            (($# == 1)) || { usage >&2; exit 2; }
            local slot="$1"
            local gemini_key_env gcloud_config gog_account colab_enabled notebooklm_profile
            resolve_slot "$slot"
            if ((!colab_enabled)); then
              printf 'gslot: slot %s is not enabled for Colab\n' "$slot" >&2
              exit 2
            fi
            local quota_project
            quota_project=$(read_gcloud_prop "$gcloud_config" project)
            if [[ -z $quota_project ]]; then
              printf 'gslot: could not read project from gcloud config %s\n' "$gcloud_config" >&2
              exit 1
            fi
            local tmp
            tmp=$(mktemp -d)
            trap 'rm -rf -- "$tmp"' EXIT
            CLOUDSDK_CONFIG="$tmp" gcloud auth application-default login \
              --scopes=${lib.escapeShellArg colabScopes}
            CLOUDSDK_CONFIG="$tmp" gcloud auth application-default set-quota-project "$quota_project"
            install -d -m 700 ${lib.escapeShellArg colabState}/"$slot"
            install -m 600 "$tmp/application_default_credentials.json" ${lib.escapeShellArg colabState}/"$slot/adc.json"
            printf 'Saved isolated Colab ADC for %s (quota_project=%s)\n' "$slot" "$quota_project"
          }

          case "''${1-}" in
            exec) shift; cmd_exec "$@" ;;
            chat) shift; cmd_chat "$@" ;;
            use) shift; cmd_use "$@" ;;
            status) shift; cmd_status "$@" ;;
            reset) shift; cmd_reset "$@" ;;
            colab-init) shift; cmd_colab_init "$@" ;;
            -h | --help | "") usage; exit 0 ;;
            *) usage >&2; exit 2 ;;
          esac
        '';
      };
    in
    {

      # --- [DEFINITIONS]

      local.directories."700" = [
        colabState
        googleState
      ];

      # --- [PACKAGES]

      home.packages = [
        geminiApiWrapped
        gslot
      ]
      ++ lib.optional isDarwin colabWrapped;

      # --- [COMPLETION]

      xdg.configFile."carapace/specs/gslot.yaml".source =
        (pkgs.formats.yaml { }).generate "carapace-gslot.yaml"
          {
            name = "gslot";
            description = "Run Google CLIs and cloud chat under unified account slots";
            commands = [
              {
                name = "exec";
                description = "Execute a command with slot-scoped Google environment variables";
                flags."--adc" = "Export the slot's isolated ADC as GOOGLE_APPLICATION_CREDENTIALS";
                completion.positional = [ orderedSlots ];
              }
              {
                name = "chat";
                description = "Open the local authenticated Google API & Colab G4 Web UI dashboard";
                flags = {
                  "--port=" = "Local loopback port (default: 8787)";
                  "--no-open" = "Print URL without launching browser";
                  "--launch" = "Immediately launch a Colab G4 GPU on startup";
                  "--slot=" = "Colab account slot when --launch is set (default: auto)";
                  "--gpu=" = "Colab GPU type when --launch is set (default: G4)";
                  "--model=" = "Hugging Face model spec when --launch is set";
                  "--engine=" = "Inference engine when --launch is set (llama or vllm)";
                  "--ctx=" = "Context length when --launch is set (default: 131072)";
                };
              }
              {
                name = "use";
                description = "Set the active Gemini API slot for CLI and dashboard calls";
                completion.positional = [ apiSlots ];
              }
              {
                name = "status";
                description = "Show Google account slots, active API slot, and optional live Colab usage";
                flags = {
                  "--json" = "Output JSON";
                  "--live" = "Query live Colab compute-unit balances per slot";
                };
              }
              {
                name = "reset";
                description = "Reset the auto-rolling Gemini API slot back to primary";
              }
              {
                name = "colab-init";
                description = "Mint an isolated Colab ADC for a slot without touching default gcloud ADC";
                completion.positional = [ colabSlots ];
              }
            ];
          };
    };
}
