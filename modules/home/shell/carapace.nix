{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      zshInit,
      zshOrder,
      ...
    }:
    let
      inherit (config.local.theme) roles;

      # --- [ZSH_INIT_SCRIPT] ------------------------------------------------------------
      carapaceInit =
        zshInit "carapace-init"
          {
            CARAPACE_ENV = "0";
            XDG_CONFIG_HOME =
              config.xdg.configFile
              |> lib.filterAttrs (
                name: file: file.enable && builtins.match "carapace/(choices|specs)/.+" name != null
              )
              |> lib.mapAttrs (_: file: file.source)
              |> pkgs.linkFarm "carapace-config";
          }
          ''
            ${lib.getExe config.programs.carapace.finalPackage} _carapace zsh | awk '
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
            ' > $out/init.zsh
            substituteInPlace $out/init.zsh --replace-fail \
              'local command="$(basename $words[1])"' \
              'local command="''${words[1]:t}"'
          '';
    in
    {
      home.sessionVariables = {
        CARAPACE_MATCH = "1";
        CARAPACE_LENIENT = "1";
      };

      # --- [CONFIG_FILES] ---------------------------------------------------------------
      xdg.configFile = {
        "carapace/styles.json".source = (pkgs.formats.json { }).generate "carapace-styles.json" {
          carapace =
            lib.mapAttrs (_: c: c.hex) {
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
      // (
        lib.genAttrs [
          "doppler"
          "hostinger"
          "ipsw"
          "pdfcpu"
          "regctl"
          "tscli"
          "yq"
        ] (_: "cobra")
        // {
          cf = "yargs";
        }
        |> lib.mapAttrs' (
          name: variant: lib.nameValuePair "carapace/choices/${name}" { text = "${name}/${variant}@bridge"; }
        )
      )
      // (
        map (p: p.carapaceSpec) (lib.filter (p: p ? carapaceSpec) config.home.packages)
        ++ [
          {
            name = "workstation-maintenance";
            description = "Run daily and weekly workstation cache and session hygiene";
            flags."--weekly" = "Force weekly maintenance sweeps";
          }
        ]
        |> map (
          spec:
          lib.nameValuePair "carapace/specs/${spec.name}.yaml" {
            source = (pkgs.formats.yaml { }).generate "carapace-${spec.name}.yaml" spec;
          }
        )
        |> lib.listToAttrs
      );

      programs = {
        carapace.enable = true;

        # --- [ZSH_INIT] -----------------------------------------------------------------
        zsh.initContent = lib.mkOrder zshOrder.carapace ''
          source ${carapaceInit}/init.zsh
        '';
      };
    };
}
