{

  # --- [WRAPPERS] -----------------------------------------------------------------------

  local.wrappers.carapace =
    { lib, pkgFor, ... }:
    {
      package = lib.mkDefault (pkgFor "carapace");
      envDefault = {
        CARAPACE_HIDDEN = "1";
        CARAPACE_LENIENT = "1";
        CARAPACE_MATCH = "1";
      };
    };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      zshInit,
      ...
    }:
    let
      inherit (config.local) theme;
      inherit (theme) roles;
      yaml = pkgs.formats.yaml { };

      # --- [ZSH_INIT_SCRIPT] ------------------------------------------------------------

      carapace = lib.getExe config.programs.carapace.finalPackage;
      zshReplacements = {
        "local command=\"$(basename $words[1])\"" = "local command=\"\${words[1]:t}\"";
        "$(print -roC1 -- \${(k)builtins})" = "\${(F)\${(ok)builtins}}";
        "$(print -l \${(ok)functions})" = "\${(F)\${(ok)functions}}";
        "$(print -l \${\${(k)jobtexts}/#/%%%%})" = "\${(F)\${\${(k)jobtexts}/#/%%%%}}";
        "$(print -l \${(ok)parameters})" = "\${(F)\${(ok)parameters}}";
      }
      //
        lib.genAttrs'
          [
            "''"
            "'"
            "\\\""
          ]
          (
            quote:
            let
              input = "\"\${compline}${quote}\"";
            in
            lib.nameValuePair "echo ${input} | xargs carapace " "<<<${input} xargs ${carapace} "
          );
      carapaceInit =
        zshInit "carapace-init"
          {
            CARAPACE_BUILTINS = "zsh";
            CARAPACE_ENV = "0";
            # Zoxide and the Cloudflare CLI ship their own Zsh completers.
            CARAPACE_EXCLUDES = "cd,cf,cloudflare";
            XDG_CONFIG_HOME =
              config.xdg.configFile
              |> lib.filterAttrs (
                name: file: file.enable && builtins.match "carapace/(choices|specs)/.+" name != null
              )
              |> lib.mapAttrs (_: file: file.source)
              |> pkgs.linkFarm "carapace-config";
          }
          ''
            export XDG_CACHE_HOME="$TMPDIR"
            shopt -s nullglob
            specs=("$XDG_CONFIG_HOME"/carapace/specs/*.yaml)
            if (( ''${#specs[@]} )); then
              ${carapace} --schema > "$TMPDIR/carapace-schema.json"
              ${lib.getExe pkgs.buildPackages.check-jsonschema} \
                --schemafile "$TMPDIR/carapace-schema.json" "''${specs[@]}"
            fi
            set -o pipefail
            ${carapace} _carapace zsh | awk '
              /^export PATH=/ { next }
              /^compdef _carapace_completer / {
                found = 1
                printf "_comps+=("
                for (i = 3; i <= NF; i++) printf "%s%s _carapace_completer", (i > 3 ? " " : ""), $i
                printf ")\n"
                next
              }
              { print }
              END { if (!found) exit 1 }
            ' > "$out/init.zsh"
            substituteInPlace "$out/init.zsh" ${
              lib.concatMapAttrsStringSep " " (
                before: after:
                "--replace-fail ${
                  lib.escapeShellArgs [
                    before
                    after
                  ]
                }"
              ) zshReplacements
            }
          '';
    in
    {

      # --- [OPTIONS] --------------------------------------------------------------------

      options.local.carapace.specs = lib.mkOption {
        type = lib.types.attrsOf yaml.type;
        default = { };
      };

      # --- [CARAPACE] -------------------------------------------------------------------

      config.programs.carapace = {
        enable = true;
        package = pkgs.wrapped.carapace;
      };

      # --- [CONFIG_FILES] ---------------------------------------------------------------

      config.xdg.configFile = {
        "carapace/styles.json".source = (pkgs.formats.json { }).generate "carapace-styles.json" {
          carapace =
            theme.hexOf {
              Value = roles.text.primary;
              Description = roles.text.muted;
              Usage = roles.text.subtle;
              FlagArg = roles.accent.primary;
              FlagMultiArg = roles.accent.secondary;
              FlagNoArg = roles.accent.structural;
              FlagOptArg = roles.state.warning;
              KeywordAmbiguous = roles.state.warning;
              KeywordNegative = roles.state.danger;
              KeywordPositive = roles.state.success;
              KeywordUnknown = roles.text.muted;
              LogLevelDebug = roles.text.muted;
              LogLevelError = roles.state.danger;
              LogLevelInfo = roles.state.info;
              LogLevelTrace = roles.text.subtle;
              LogLevelWarning = roles.state.warning;
              Highlight1 = roles.accent.primary;
              Highlight2 = roles.state.warning;
              Highlight3 = roles.accent.secondary;
              Highlight4 = roles.accent.structural;
              Highlight5 = roles.state.success;
            }
            // lib.mapAttrs (_: c: "bold ${c.hex}") {
              Error = roles.state.danger;
              LogLevelCritical = roles.state.danger;
              LogLevelFatal = roles.accent.secondary;
            };
        };
      }
      // (lib.genAttrs' [
        "doppler"
        "hostinger"
        "ipsw"
        "pdfcpu"
        "regctl"
        "tscli"
        "yq"
      ] (name: lib.nameValuePair "carapace/choices/${name}" { text = "${name}/cobra@bridge"; }))
      // lib.mapAttrs' (
        name: spec:
        lib.nameValuePair "carapace/specs/${name}.yaml" {
          source = yaml.generate "carapace-${name}.yaml" (spec // { inherit name; });
        }
      ) config.local.carapace.specs;

      # --- [DEFERRED_INIT] --------------------------------------------------------------

      config.local.zsh.deferred.carapace = lib.hm.dag.entryAfter [ "compinit" ] ''
        source ${carapaceInit}/init.zsh
      '';
    };
}
