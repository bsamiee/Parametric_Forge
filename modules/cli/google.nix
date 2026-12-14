{
  config,
  lib,
  pythonFor,
  ...
}:
let
  inherit (lib) mkOption types;
  inherit (config.local.google) slots colabPresets;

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
  defaultSlot = lib.head orderedSlots;
  defaultApiSlot = lib.head apiSlots;
  defaultColabSlot = lib.head colabSlots;
  colabScopes = lib.concatStringsSep "," [
    "openid"
    "https://www.googleapis.com/auth/cloud-platform"
    "https://www.googleapis.com/auth/userinfo.email"
    "https://www.googleapis.com/auth/colaboratory"
  ];
  assocTable =
    entries:
    lib.concatMapAttrsStringSep " " (k: v: "[${lib.escapeShellArg k}]=${lib.escapeShellArg v}") entries;
  nextApiMap =
    lib.zipListsWith lib.nameValuePair (lib.init apiSlots) (lib.tail apiSlots) |> lib.listToAttrs;
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.google = {
    slots = mkOption {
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
    colabPresets = mkOption {
      type = types.listOf (
        types.submodule {
          options = {
            id = mkOption { type = types.str; };
            label = mkOption { type = types.str; };
            repo = mkOption { type = types.str; };
            engine = mkOption {
              type = types.enum [
                "llama"
                "vllm"
              ];
            };
            gpu = mkOption { type = types.str; };
            vram_gib = mkOption { type = types.number; };
            context_len = mkOption { type = types.ints.positive; };
            vision = mkOption { type = types.bool; };
            note = mkOption { type = types.str; };
          };
        }
      );
      default = [ ];
    };
  };

  # --- [DEFINITIONS] --------------------------------------------------------------------

  # Symbolic slot names only; local gcloud, gog, 1Password session cache, and Colab ADC files hold emails, projects, and keys
  config.local.google = {
    slots = {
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
    colabPresets = [
      {
        id = "qwen4-heretic-q8";
        label = "Qwen4 35B-A3B Heretic v3 · UD-Q8_K_XL";
        repo = "OS-Software/Qwen4-35B-A3B-Uncensored-Heretic-v3-GGUF:UD-Q8_K_XL";
        engine = "llama";
        gpu = "G4";
        vram_gib = 58.9;
        context_len = 131072;
        vision = true;
        note = "Flagship · 8-bit + BF16 Vision · ~150+ tok/s · ~36 GiB KV headroom";
      }
      {
        id = "qwen4-sc117-q8";
        label = "Qwen4 35B-A3B Abliterated · UD-Q8_K_XL";
        repo = "SC117/Qwen4-35B-A3B-abliterated-UD-GGUF:UD-Q8_K_XL";
        engine = "llama";
        gpu = "G4";
        vram_gib = 58.9;
        context_len = 131072;
        vision = true;
        note = "8-bit + BF16 Vision · standard abliteration";
      }
      {
        id = "qwen38-flash-next-iq3";
        label = "Qwen3.8-Flash-Next Abliterated · IQ3_S";
        repo = "SC117/Qwen3.8-Flash-Next-GSQ-RCO-abliterated-GGUF:IQ3_S";
        engine = "llama";
        gpu = "G4";
        vram_gib = 79.0;
        context_len = 65536;
        vision = true;
        note = "Largest GGUF MoE on 96 GB G4 · +Vision · ~16 GiB KV headroom";
      }
      {
        id = "nemotron-120b-nvfp4";
        label = "Nemotron 3.5 Super VL 120B-A12B · NVFP4";
        repo = "armin1/Nemotron-3.5-Super-VL-120B-A12B-NVFP4-abliterated";
        engine = "vllm";
        gpu = "G4";
        vram_gib = 69.8;
        context_len = 65536;
        vision = true;
        note = "120B / 12B active · Native Blackwell NVFP4 + Vision via vLLM";
      }
    ];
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
      inherit (config.local) theme;
      inherit (theme) roles;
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
          inherit
            defaultApiSlot
            defaultColabSlot
            activeApiFile
            sessionCache
            colabPresets
            ;
          colabStateDir = colabState;
          serveScript = "${./colab-serve.py}";
          uiHtml = "${./google-ui.html}";
          theme = {
            inherit (theme) polarity;
            colors = theme.hexOf {
              bg = roles.surface.base;
              surface = roles.surface.raised;
              surface2 = roles.surface.overlay;
              border = roles.surface.selected;
              borderStrong = roles.focus.inactive;
              text = roles.text.primary;
              muted = roles.text.muted;
              accent = roles.accent.primary;
              accentFg = roles.text.inverse;
              green = roles.state.success;
              amber = roles.state.warning;
              red = roles.state.danger;
              blue = roles.state.info;
            };
            monoFont = lib.concatStringsSep ", " (
              map (family: ''"${family}"'') theme.fonts.chains.mono ++ [ "monospace" ]
            );
          };
        }
      );

      googleUi =
        pkgs.runCommandLocal "gslot-ui"
          {
            nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
            meta.mainProgram = "gslot-ui";
          }
          ''
            makeBinaryWrapper ${
              lib.getExe ((pythonFor pkgs).withPackages (p: [ p.msgspec ]))
            } "$out/bin/gslot-ui" \
              --add-flag ${./google-ui.py} \
              --add-flag --config --add-flag ${googleUiConfig}
          '';

      # --- [TABLES]

      apiKeyTable = assocTable (lib.genAttrs apiSlots (name: slots.${name}.geminiKeyEnv));
      nextSlotTable = assocTable nextApiMap;
      gcloudCfgTable = assocTable (lib.genAttrs orderedSlots (name: slots.${name}.gcloudConfig));
      gogAcctTable = assocTable (lib.genAttrs orderedSlots (name: slots.${name}.gogAccount));
      colabOkTable = assocTable (
        lib.genAttrs orderedSlots (name: if slots.${name}.colab then "1" else "0")
      );
      geminiEnvTable = assocTable (
        lib.genAttrs orderedSlots (name: lib.defaultTo "" slots.${name}.geminiKeyEnv)
      );
      nlmProfileTable = assocTable (
        lib.genAttrs orderedSlots (name: lib.defaultTo "" slots.${name}.notebooklmProfile)
      );
      colabAllowedTable = assocTable (lib.genAttrs colabSlots (_: "1"));

      strictHeader = ''
        set -Eeuo pipefail
        shopt -s array_expand_once extglob inherit_errexit lastpipe nullglob varredir_close
        trap 'exit $((128 + BASH_TRAPSIG))' HUP INT TERM
      '';

      # --- [GEMINI_API_WRAPPER]

      geminiApiBin = lib.getExe pkgs.local.gemini-api;
      geminiApiWrapped = pkgs.writeShellApplication {
        name = "gemini-api";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.gnugrep
        ];
        text = ''
          ${strictHeader}
          declare -Ar key_var=(${apiKeyTable}) next_slot=(${nextSlotTable})
          state_file=${lib.escapeShellArg activeApiFile}
          default_slot=${lib.escapeShellArg defaultApiSlot}

          load_session_cache() {
            # shellcheck source=/dev/null
            [[ ! -r ${lib.escapeShellArg sessionCache} ]] || . ${lib.escapeShellArg sessionCache}
          }

          current_api_slot() {
            local month saved_month="" saved_slot=""
            printf -v month '%(%Y-%m)T' -1
            if [[ -r $state_file ]]; then
              read -r saved_month saved_slot <"$state_file" || :
              if [[ $saved_month == "$month" && -v key_var[$saved_slot] ]]; then
                REPLY=$saved_slot
                return 0
              fi
            fi
            REPLY=$default_slot
          }

          save_api_slot() {
            local month
            printf -v month '%(%Y-%m)T' -1
            install -d -m 700 ${lib.escapeShellArg googleState}
            printf '%s %s\n' "$month" "$1" >"$state_file"
            chmod 600 "$state_file"
          }

          # Explicit slot (`gslot exec`) or explicit --api-key passes straight through without rotation
          explicit=0
          [[ -z ''${GOOGLE_SLOT-} ]] || explicit=1
          stateful=0
          for arg; do
            case $arg in
              --api-key | --api-key=*) explicit=1 ;;
              --previous-interaction-id | --previous-interaction-id=* | files/* | batches/* | cachedContents/* | files | batch | batches | interactions)
                stateful=1
                ;;
            esac
          done

          (( ! explicit )) || exec ${lib.escapeShellArg geminiApiBin} "$@"

          load_session_cache
          unset GOOGLE_API_KEY GEMINI_ACCESS_TOKEN GOOGLE_GENAI_USE_VERTEXAI

          slot=''${|current_api_slot;}
          if (( stateful )); then
            kv=''${key_var[$slot]}
            [[ -z ''${!kv-} ]] || export GEMINI_API_KEY="''${!kv}"
            exec ${lib.escapeShellArg geminiApiBin} "$@"
          fi

          err_file=$(mktemp)
          trap 'rm -f -- "$err_file"' EXIT

          while :; do
            kv=''${key_var[$slot]}
            if [[ -z ''${!kv-} ]]; then
              printf 'gemini-api: %s is unset for slot %s; run secrets-refresh\n' "$kv" "$slot" >&2
              exit 1
            fi
            rc=0
            GEMINI_API_KEY="''${!kv}" ${lib.escapeShellArg geminiApiBin} "$@" 2>"$err_file" || rc=$?
            [[ ! -s $err_file ]] || cat -- "$err_file" >&2
            (( rc != 0 )) || exit 0
            if grep -qiE 'HTTP[[:space:]]+(402|429)|"code":[[:space:]]*(402|429)|RESOURCE_EXHAUSTED|spend cap|quota exceeded|payment required' "$err_file" \
              && [[ -v next_slot[$slot] ]]; then
              next=''${next_slot[$slot]}
              save_api_slot "$next"
              printf '[gslot] %s hit billing/quota cap; switched active API slot -> %s\n' "$slot" "$next" >&2
              slot=$next
              continue
            fi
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
          ${strictHeader}
          declare -Ar allowed_colab=(${colabAllowedTable})
          slot=''${GOOGLE_SLOT:-${lib.escapeShellArg defaultColabSlot}}
          [[ -v allowed_colab[$slot] ]] || {
            printf 'colab: slot %s is not enabled for Colab (allowed: %s)\n' \
              "$slot" ${lib.escapeShellArg (lib.concatStringsSep ", " colabSlots)} >&2
            exit 2
          }

          slot_dir=${lib.escapeShellArg colabState}/"$slot"
          adc_file="$slot_dir/adc.json"
          sessions_file="$slot_dir/sessions.json"

          has_auth=0 has_config=0 has_identity=0 ssh_idx=-1 i=0
          args=("$@")
          for arg in "''${args[@]}"; do
            case $arg in
              --auth | --auth=*) has_auth=1 ;;
              --config | --config=*) has_config=1 ;;
              -i | --identity | --identity=*) has_identity=1 ;;
              ssh) (( ssh_idx >= 0 )) || ssh_idx=$i ;;
            esac
            i=$((i + 1))
          done

          if (( ! has_auth )); then
            [[ -r $adc_file ]] || {
              printf 'colab: missing isolated ADC for slot %s at %s; run: gslot colab-init %s\n' \
                "$slot" "$adc_file" "$slot" >&2
              exit 1
            }
            export GOOGLE_APPLICATION_CREDENTIALS="$adc_file"
          fi

          export COLAB_CLI_ASSIGN_RETRIES=''${COLAB_CLI_ASSIGN_RETRIES:-0}
          export COLAB_CLI_REQUEST_TIMEOUT=''${COLAB_CLI_REQUEST_TIMEOUT:-90}

          prefix=()
          (( has_auth )) || prefix+=(--auth=adc)
          (( has_config )) || prefix+=(--config "$sessions_file")

          if (( ssh_idx >= 0 && ! has_identity )) && [[ -r ${lib.escapeShellArg sshPubKey} ]]; then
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
          pkgs.jq
        ];
        text = ''
          ${strictHeader}
          declare -Ar gemini_env=(${geminiEnvTable}) gcloud_cfg=(${gcloudCfgTable}) \
            gog_acct=(${gogAcctTable}) colab_ok=(${colabOkTable}) nlm_profile=(${nlmProfileTable})
          default_slot=${lib.escapeShellArg defaultSlot}
          default_api_slot=${lib.escapeShellArg defaultApiSlot}

          usage() {
            printf '%s\n' \
              'usage:' \
              '  gslot exec [--adc] <slot> [--] <command> [args...]' \
              '  gslot chat [--port 8787] [--no-open] [--launch] [--slot auto|${lib.concatStringsSep "|" colabSlots}] [--gpu G4] [--model <hf-spec>] [--engine llama|vllm] [--ctx 131072]' \
              '  gslot use <slot>' \
              '  gslot status [--json] [--live]' \
              '  gslot reset' \
              '  gslot colab-init <slot>' \
              "" \
              'slots: ${lib.concatStringsSep ", " orderedSlots}'
          }

          require_slot() {
            [[ -v gcloud_cfg[$1] ]] || {
              printf 'gslot: unknown slot %s (expected: %s)\n' \
                "$1" ${lib.escapeShellArg (lib.concatStringsSep ", " orderedSlots)} >&2
              exit 2
            }
          }

          load_session_cache() {
            # shellcheck source=/dev/null
            [[ ! -r ${lib.escapeShellArg sessionCache} ]] || . ${lib.escapeShellArg sessionCache}
          }

          # Pure-Bash [core] INI reader (0 forks per slot)
          read_gcloud_props() {
            local cfg_file="$HOME/.config/gcloud/configurations/config_$1" section="" line key val
            gc_account="" gc_project=""
            [[ -r $cfg_file ]] || return 0
            while IFS= read -r line || [[ -n $line ]]; do
              line=''${line%%#*}
              line=''${line#"''${line%%[![:space:]]*}"}
              line=''${line%"''${line##*[![:space:]]}"}
              [[ -n $line ]] || continue
              if [[ $line == \[?*\] ]]; then
                section=''${line:1:-1}
              elif [[ $section == core && $line == *=* ]]; then
                key=''${line%%=*}
                key=''${key%"''${key##*[![:space:]]}"}
                val=''${line#*=}
                val=''${val#"''${val%%[![:space:]]*}"}
                case $key in
                  account) gc_account=$val ;;
                  project) gc_project=$val ;;
                esac
              fi
            done <"$cfg_file"
          }

          read_active_api_slot() {
            local month saved_month="" saved_slot=""
            printf -v month '%(%Y-%m)T' -1
            if [[ -r ${lib.escapeShellArg activeApiFile} ]]; then
              read -r saved_month saved_slot <${lib.escapeShellArg activeApiFile} || :
              if [[ $saved_month == "$month" && -n $saved_slot && -n ''${gemini_env[$saved_slot]-} ]]; then
                REPLY=$saved_slot
                return 0
              fi
            fi
            REPLY=$default_api_slot
          }

          Cmd.exec() {
            local with_adc=0
            while (($#)); do
              case $1 in
                --adc) with_adc=1; shift ;;
                -h | --help) usage; exit 0 ;;
                *) break ;;
              esac
            done
            (( $# >= 2 )) || { usage >&2; exit 2; }
            local slot=$1
            shift
            [[ ''${1-} != -- ]] || shift
            (( $# >= 1 )) || { usage >&2; exit 2; }

            require_slot "$slot"
            local kv=''${gemini_env[$slot]}

            unset GOOGLE_API_KEY GEMINI_ACCESS_TOKEN GOOGLE_GENAI_USE_VERTEXAI \
              CLOUDSDK_CORE_PROJECT CLOUDSDK_CORE_ACCOUNT CLOUDSDK_BILLING_QUOTA_PROJECT \
              CLOUDSDK_AUTH_ACCESS_TOKEN CLOUDSDK_AUTH_CREDENTIAL_FILE_OVERRIDE GOOGLE_CLOUD_QUOTA_PROJECT \
              GOOGLE_APPLICATION_CREDENTIALS

            if [[ -n $kv ]]; then
              [[ -n ''${!kv-} ]] || load_session_cache
              [[ -n ''${!kv-} ]] || {
                printf 'gslot: %s is unset for slot %s; run secrets-refresh\n' "$kv" "$slot" >&2
                exit 1
              }
              export GEMINI_API_KEY="''${!kv}"
            else
              unset GEMINI_API_KEY
              export GEMINI_NO_KEYRING=1
            fi

            export CLOUDSDK_ACTIVE_CONFIG_NAME="''${gcloud_cfg[$slot]}"
            export GOG_ACCOUNT="''${gog_acct[$slot]}"
            export GOOGLE_SLOT="$slot"
            [[ -z ''${nlm_profile[$slot]} ]] || export NOTEBOOKLM_PROFILE="''${nlm_profile[$slot]}"

            if (( with_adc )); then
              (( colab_ok[$slot] )) || { printf 'gslot: --adc is not enabled for slot %s\n' "$slot" >&2; exit 2; }
              local adc_file=${lib.escapeShellArg colabState}/"$slot/adc.json"
              [[ -r $adc_file ]] || {
                printf 'gslot: missing ADC at %s; run: gslot colab-init %s\n' "$adc_file" "$slot" >&2
                exit 1
              }
              export GOOGLE_APPLICATION_CREDENTIALS="$adc_file"
            fi

            exec "$@"
          }

          Cmd.chat() {
            exec ${lib.getExe googleUi} "$@"
          }

          Cmd.use() {
            (( $# == 1 )) || { usage >&2; exit 2; }
            local slot=$1 month
            require_slot "$slot"
            [[ -n ''${gemini_env[$slot]} ]] || {
              printf 'gslot use: slot %s has no Gemini API key configured\n' "$slot" >&2
              exit 2
            }
            printf -v month '%(%Y-%m)T' -1
            install -d -m 700 ${lib.escapeShellArg googleState}
            printf '%s %s\n' "$month" "$slot" >${lib.escapeShellArg activeApiFile}
            chmod 600 ${lib.escapeShellArg activeApiFile}
            printf 'Active Gemini API slot -> %s\n' "$slot"
          }

          Cmd.status() {
            local as_json=0 live=0
            while (($#)); do
              case $1 in
                --json) as_json=1; shift ;;
                --live) live=1; shift ;;
                -h | --help) usage; exit 0 ;;
                *) usage >&2; exit 2 ;;
              esac
            done

            load_session_cache
            read_active_api_slot
            local active_api=$REPLY
            local active_slot=''${GOOGLE_SLOT:-$default_slot}
            local -a flat_rows=()
            local slot kv key_state adc_file adc_ready quota_project colab_usage gc_account gc_project
            for slot in ${lib.escapeShellArgs orderedSlots}; do
              read_gcloud_props "''${gcloud_cfg[$slot]}"
              kv=''${gemini_env[$slot]}
              if [[ -z $kv ]]; then
                key_state="none"
              elif [[ -n ''${!kv-} ]]; then
                key_state="set"
              else
                key_state="unset"
              fi
              adc_file=${lib.escapeShellArg colabState}/"$slot/adc.json"
              adc_ready=false
              quota_project=""
              if (( colab_ok[$slot] )) && [[ -r $adc_file ]]; then
                adc_ready=true
                quota_project=''${ jq -r '.quota_project_id // ""' "$adc_file" 2>/dev/null || :; }
              fi
              colab_usage=""
              if (( live && colab_ok[$slot] )) && [[ $adc_ready == true ]] && command -v colab >/dev/null 2>&1; then
                colab_usage=''${ GOOGLE_SLOT="$slot" colab usage 2>&1 || :; }
                colab_usage=''${colab_usage//$'\n'/; }
                colab_usage=''${colab_usage%; }
              fi
              flat_rows+=(
                "$slot" "$gc_account" "''${gcloud_cfg[$slot]}" "$gc_project" "''${gog_acct[$slot]}"
                "$kv" "$key_state" "''${colab_ok[$slot]}" "$adc_ready" "$quota_project" "$colab_usage"
              )
            done

            # Single jq pass over all collected slot rows
            if (( as_json )); then
              jq -n \
                --arg activeSlot "$active_slot" \
                --arg activeApiSlot "$active_api" \
                --arg activeGcloud "''${CLOUDSDK_ACTIVE_CONFIG_NAME-}" \
                --arg activeGog "''${GOG_ACCOUNT-}" \
                '
                def opt: select(. != "") // null;
                {
                  activeSlot: $activeSlot,
                  activeApiSlot: $activeApiSlot,
                  activeGcloud: ($activeGcloud | opt),
                  activeGog: ($activeGog | opt),
                  slots: [
                    range(0; $ARGS.positional | length; 11) as $i | $ARGS.positional[$i:$i + 11] | {
                      slot: .[0],
                      account: (.[1] | opt),
                      gcloudConfig: .[2],
                      project: (.[3] | opt),
                      gogAccount: .[4],
                      geminiKeyEnv: (.[5] | opt),
                      geminiKeyState: .[6],
                      colab: (.[7] == "1"),
                      colabAdcReady: (.[8] == "true"),
                      colabQuotaProject: (.[9] | opt),
                      colabUsage: (.[10] | opt)
                    }
                  ]
                }
                ' --args "''${flat_rows[@]}"
            else
              printf 'Active slot: %s | Auto Gemini API slot: %s\n' "$active_slot" "$active_api"
              jq -nr '
                range(0; $ARGS.positional | length; 11) as $i | $ARGS.positional[$i:$i + 11] | [
                  .[0],
                  (select(.[1] != "") | .[1]) // "-",
                  .[2],
                  (select(.[3] != "") | .[3]) // "-",
                  ("key:" + .[6]),
                  (if .[7] == "1" then (if .[8] == "true" then "colab:ready" else "colab:missing" end) else "colab:off" end),
                  .[10]
                ] | @tsv
              ' --args "''${flat_rows[@]}"
            fi
          }

          Cmd.reset() {
            rm -f -- ${lib.escapeShellArg activeApiFile}
            printf 'Reset auto Gemini API slot to %s\n' "$default_api_slot"
          }

          Cmd.colab-init() {
            (( $# == 1 )) || { usage >&2; exit 2; }
            local slot=$1 gc_account gc_project
            require_slot "$slot"
            (( colab_ok[$slot] )) || { printf 'gslot: slot %s is not enabled for Colab\n' "$slot" >&2; exit 2; }
            read_gcloud_props "''${gcloud_cfg[$slot]}"
            [[ -n $gc_project ]] || {
              printf 'gslot: could not read project from gcloud config %s\n' "''${gcloud_cfg[$slot]}" >&2
              exit 1
            }
            (
              tmp=$(mktemp -d)
              trap 'rm -rf -- "$tmp"' EXIT
              CLOUDSDK_CONFIG="$tmp" gcloud auth application-default login \
                --scopes=${lib.escapeShellArg colabScopes}
              CLOUDSDK_CONFIG="$tmp" gcloud auth application-default set-quota-project "$gc_project"
              install -d -m 700 ${lib.escapeShellArg colabState}/"$slot"
              install -m 600 "$tmp/application_default_credentials.json" ${lib.escapeShellArg colabState}/"$slot/adc.json"
            )
            printf 'Saved isolated Colab ADC for %s (quota_project=%s)\n' "$slot" "$gc_project"
          }

          case ''${1-} in
            -h | --help | "") usage; exit 0 ;;
            *)
              declare -F "Cmd.$1" >/dev/null || { usage >&2; exit 2; }
              "Cmd.$1" "''${@:2}"
              ;;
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
                description = "Open the local authenticated Google API & Colab GPU Web UI dashboard";
                flags = {
                  "--port=" = "Local loopback port (default: 8787)";
                  "--no-open" = "Print URL without launching browser";
                  "--launch" = "Immediately launch a Colab GPU on startup";
                  "--slot=" = "Colab account slot when --launch is set (default: auto)";
                  "--gpu=" = "Colab GPU type when --launch is set";
                  "--model=" = "Hugging Face model spec when --launch is set";
                  "--engine=" = "Inference engine when --launch is set (llama or vllm)";
                  "--ctx=" = "Context length when --launch is set";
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
