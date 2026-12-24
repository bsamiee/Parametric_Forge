{

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      zshCompCommands,
      zshInit,
      ...
    }:
    let
      inherit (config.local) theme;
      inherit (theme) roles;
      carapaceBin = lib.getExe config.programs.carapace.finalPackage;

      # --- [ZSH_INIT_SCRIPT]

      carapaceSubs =
        let
          oldExec = lib.concatStringsSep "\n" [
            "  lines=\"\$(echo \"\${compline}''\" | xargs carapace \"\${command}\" zsh 2>/dev/null)\""
            "  if [ \$? -eq 1 ]; then"
            "    lines=\"\$(echo \"\${compline}'\" | xargs carapace \"\${command}\" zsh 2>/dev/null)\""
            "    if [ \$? -eq 1 ]; then"
            "      lines=\"\$(echo \"\${compline}\\\"\" | xargs carapace \"\${command}\" zsh 2>/dev/null)\""
            "    fi"
            "  fi"
          ];
          newExec = "  local -a _cw=(\"\${(@Q)words[1,CURRENT]}\"); local _q _u; [[ \$_cw[-1] == \$words[CURRENT] && \$_cw[-1] == *[\\'\\\"]* ]] && for _q in \\' \\\"; do _u=\${(Q)\${:-\$_cw[-1]\$_q}}; [[ \$_u != \$_cw[-1]\$_q ]] && { _cw[-1]=\$_u; break }; done; lines=\"\$(${lib.escapeShellArg carapaceBin} \"\${command}\" zsh \"\${(@)_cw}\" 2>/dev/null)\"";
        in
        [
          [
            ''"$(basename $words[1])"''
            ''"''${words[1]:t}"''
          ]
          [
            ''declare -x CARAPACE_ZSH_HASH_DIRS="$(hash -d)"''
            ''local -a _hd=(); local _k; for _k in ''${(k)nameddirs}; do _hd+=("$_k=$nameddirs[$_k]"); done; declare -x CARAPACE_ZSH_HASH_DIRS="''${(F)_hd}"''
          ]
          [
            oldExec
            newExec
          ]
        ];
      carapaceInit =
        zshInit "carapace-init"
          {
            CARAPACE_ENV = "0";
            XDG_CONFIG_HOME =
              config.xdg.configFile
              |> lib.filterAttrs (name: file: file.enable && lib.hasPrefix "carapace/" name)
              |> lib.mapAttrs (_: file: file.source)
              |> pkgs.linkFarm "carapace-config";
          }
          ''
            export XDG_CACHE_HOME=$TMPDIR
            CARAPACE_EXCLUDES=$(<${zshCompCommands}) PATH="$XDG_CONFIG_HOME/carapace/bin:$PATH" \
              ${carapaceBin} _carapace zsh > $out/init.zsh
            substituteInPlace $out/init.zsh \
              ${lib.concatMapStringsSep " \\\n              " (
                pair: "--replace-fail ${lib.escapeShellArg (lib.head pair)} ${lib.escapeShellArg (lib.last pair)}"
              ) carapaceSubs}
          '';
    in
    {

      # --- [CARAPACE]

      config.programs.carapace = {
        enable = true;
        environment = {
          CARAPACE_HIDDEN = true;
          CARAPACE_LENIENT = true;
          CARAPACE_MATCH = true;
        };
      };

      # --- [CONFIG_FILES]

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
        "regctl"
        "tscli"
        "yq"
      ] (name: lib.nameValuePair "carapace/choices/${name}" { text = "${name}/cobra@bridge"; }));

      # --- [DEFERRED_INIT]

      config.local.zsh.deferred.carapace = lib.hm.dag.entryAfter [ "compinit" ] ''
        source ${carapaceInit}/init.zsh
      '';
    };
}
