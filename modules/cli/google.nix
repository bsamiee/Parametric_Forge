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
  notebookSlots = lib.filter (name: slots.${name}.notebooklmProfile != null) orderedSlots;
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
  };

  # --- [DEFINITIONS] --------------------------------------------------------------------

  # Symbolic slot names only; local gcloud, gog, 1Password session cache, and Colab ADC files hold emails, projects, and keys
  config.local.google = {
    slots = {
      personal = {
        priority = 1;
        geminiKeyEnv = "GEMINI_API_KEY";
        colab = true;
        notebooklmProfile = "default";
      };
      secondary = {
        priority = 2;
        geminiKeyEnv = "GEMINI_API_KEY_SECONDARY";
        gcloudConfig = "ultra-secondary";
        colab = true;
        notebooklmProfile = "secondary";
      };
      tertiary = {
        priority = 3;
        geminiKeyEnv = "GEMINI_API_KEY_TERTIARY";
        gcloudConfig = "ultra-tertiary";
        colab = true;
        notebooklmProfile = "tertiary";
      };
      work = { };
    };
  };

  config.local.secrets.refs =
    slots
    |> lib.attrValues
    |> lib.filter (slot: slot.geminiKeyEnv != null)
    |> map (slot: lib.nameValuePair slot.geminiKeyEnv { session = true; })
    |> lib.listToAttrs;

  # --- [HOMEBREW] -----------------------------------------------------------------------

  config.flake.modules.darwin.base.homebrew.casks = [ "gwscli" ];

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
      notebook = lib.importJSON ./Colab_Private_LLM.ipynb;
      chat = {
        id = "qwen4-35b-a3b";
        contextWindow = 32768;
        port = 9931;
        gpu = notebook.metadata.colab.gpuType;
        identity = sshPubKey;
        program = pkgs.writeText "colab.py" (
          notebook.cells
          |> lib.filter (cell: cell.cell_type == "code")
          |> lib.concatMapStringsSep "\n" (cell: lib.concatStrings cell.source)
        );
      };

      # --- [DASHBOARD]

      googleUiConfig = pkgs.writeText "google-ui.json" (
        builtins.toJSON {
          slots = map (name: {
            inherit name;
            inherit (slots.${name})
              priority
              geminiKeyEnv
              gcloudConfig
              notebooklmProfile
              colab
              ;
          }) orderedSlots;
          inherit
            chat
            defaultApiSlot
            defaultColabSlot
            activeApiFile
            sessionCache
            ;
          colabStateDir = colabState;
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
        text = ''
          exec ${lib.getExe gslot} api "$@"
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
        ]
        ++ lib.optional isDarwin colabWrapped;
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
              '  gslot notebook [--json] | <slot> [open [id] | list | api <method> | login | <notebooklm command>]' \
              '  gslot api [gemini-api arguments]' \
              '  gslot open [service [slot]]' \
              '  gslot chat [--report] [--port 8787] [--no-open]' \
              '  gslot colab [${lib.concatStringsSep "|" colabSlots}] [--pi]' \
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

          read_gcloud_props() {
            local cfg_file="''${CLOUDSDK_CONFIG:-$HOME/.config/gcloud}/configurations/config_$1" section="" line key val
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
            case $1 in
              notebooklm) shift; Cmd.notebook "$slot" cli "$@" ;;
              gemini-api) shift; set -- ${lib.escapeShellArg geminiApiBin} "$@" ;;
            esac
            local kv=''${gemini_env[$slot]}
            case ''${1##*/} in
              gcloud | bq | gog | colab) kv="" ;;
              gwscli) printf '%s\n' 'Run gwscli directly. It uses its own Workspace identity.' >&2; exit 2 ;;
            esac

            unset GOOGLE_API_KEY GEMINI_ACCESS_TOKEN GOOGLE_GENAI_USE_VERTEXAI \
              CLOUDSDK_CORE_PROJECT CLOUDSDK_CORE_ACCOUNT CLOUDSDK_BILLING_QUOTA_PROJECT \
              CLOUDSDK_AUTH_ACCESS_TOKEN CLOUDSDK_AUTH_CREDENTIAL_FILE_OVERRIDE GOOGLE_CLOUD_QUOTA_PROJECT \
              GOOGLE_APPLICATION_CREDENTIALS NOTEBOOKLM_PROFILE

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

          Cmd.api() {
            local slot arg
            for arg; do
              case $arg in
                --api-key | --api-key=*) exec ${lib.escapeShellArg geminiApiBin} "$@" ;;
              esac
            done
            slot=''${GOOGLE_SLOT:-''${|read_active_api_slot;}}
            Cmd.exec "$slot" -- ${lib.escapeShellArg geminiApiBin} "$@"
          }

          Cmd.notebook() {
            exec ${lib.getExe googleUi} --notebook "$@"
          }

          Cmd.open() {
            exec ${lib.getExe googleUi} --open "$@"
          }

          Cmd.colab() {
            exec ${lib.getExe googleUi} --colab "$@"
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
              printf 'Active slot: %s | Selected Gemini API slot: %s\n' "$active_slot" "$active_api"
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
            printf 'Reset Gemini API slot to %s\n' "$default_api_slot"
          }

          ${lib.optionalString isDarwin ''
            Cmd.colab-init() {
              (( $# == 1 )) || { usage >&2; exit 2; }
              local slot=$1 gc_account gc_project
              require_slot "$slot"
              (( colab_ok[$slot] )) || { printf 'gslot: slot %s is not enabled for Colab\n' "$slot" >&2; exit 2; }
              read_gcloud_props "''${gcloud_cfg[$slot]}"
              [[ -n $gc_account && -n $gc_project ]] || {
                printf 'gslot: could not read account and project from gcloud config %s\n' "''${gcloud_cfg[$slot]}" >&2
                exit 1
              }
              (
                tmp=$(mktemp -d)
                trap 'rm -rf -- "$tmp"' EXIT
                CLOUDSDK_CONFIG="$tmp" gcloud auth application-default login "$gc_account" \
                  --scopes=${lib.escapeShellArg colabScopes}
                identity=$(GOOGLE_APPLICATION_CREDENTIALS="$tmp/application_default_credentials.json" \
                  ${lib.escapeShellArg colabBin} --auth=adc --config "$tmp/sessions.json" whoami)
                [[ $identity =~ (^|[[:space:]])Email:[[:space:]]+([^[:space:]]+) && ''${BASH_REMATCH[2],,} == "''${gc_account,,}" ]] || {
                  printf 'gslot: Colab did not confirm %s. Kept the existing ADC for %s.\n' "$gc_account" "$slot" >&2
                  exit 1
                }
                CLOUDSDK_CONFIG="$tmp" gcloud auth application-default set-quota-project "$gc_project"
                install -d -m 700 ${lib.escapeShellArg colabState}/"$slot"
                install -m 600 "$tmp/application_default_credentials.json" ${lib.escapeShellArg colabState}/"$slot/adc.json"
              )
              printf 'Saved isolated Colab ADC for %s (quota_project=%s)\n' "$slot" "$gc_project"
            }
          ''}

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

      # Pi and T3 can select the same model even before the private tunnel opens.
      home.file.".pi/agent/models.json" = lib.mkIf isDarwin {
        text = builtins.toJSON {
          providers.colab = {
            baseUrl = "http://127.0.0.1:${toString chat.port}/v1";
            api = "openai-completions";
            apiKey = "local"; # Pi's placeholder for a keyless loopback endpoint
            models = [
              {
                inherit (chat) id contextWindow;
                name = "Qwen4 35B A3B · Colab";
                input = [
                  "text"
                  "image"
                ];
                reasoning = true;
                thinkingLevelMap = {
                  minimal = null;
                  medium = null;
                  xhigh = "xhigh";
                };
                compat = {
                  supportsReasoningEffort = false;
                  thinkingFormat = "chat-template";
                  chatTemplateKwargs = {
                    enable_thinking."$var" = "thinking.enabled";
                    reasoning_effort."$var" = "thinking.effort";
                  };
                };
                samplingParamsByThinkingLevel.off = {
                  temperature = 0.7;
                  top_p = 0.8;
                  presence_penalty = 1.5;
                };
              }
            ];
          };
        };
      };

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
                name = "api";
                description = "Run gemini-api once on the selected slot";
              }
              {
                name = "notebook";
                description = "Show per-account NotebookLM usage, open a library or run a profile-scoped command";
                completion.positional = [ notebookSlots ];
                flags."--json" = "Report NotebookLM account and usage windows";
              }
              {
                name = "open";
                description = "List web services or open a service with its supported account selection";
              }
              {
                name = "colab";
                description = "Open the shared Colab notebook in the selected account";
                flags."--pi" = "Start one Colab GPU runtime for this Pi session on the Mac";
                completion.positional = [ colabSlots ];
              }
              {
                name = "chat";
                description = "Open Gemini API chat, Cloud budgets and native notebook links";
                flags = {
                  "--report" = "Print current slot telemetry as JSON and exit";
                  "--port=" = "Local loopback port (default: 8787)";
                  "--no-open" = "Print URL without launching browser";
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
                description = "Reset the active Gemini API slot to the default";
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
