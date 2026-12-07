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
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      inherit (config.local.theme) roles;
      yaml = pkgs.formats.yaml { };
      json = pkgs.formats.json { };

      # --- [SPECS] ----------------------------------------------------------------------
      bridgeSpecs =
        (lib.genAttrs [
          "tscli"
          "hostinger"
          "yq"
          "doppler"
          "regctl"
          "pdfcpu"
          "ipsw"
        ] (_: "Cobra"))
        // {
          cf = "Yargs";
        }
        |> lib.mapAttrs (
          name: bridge:
          yaml.generate "carapace-${name}.yaml" {
            inherit name;
            parsing = "disabled";
            completion.positionalany = [ "$carapace.bridge.${bridge}([${name}])" ];
          }
        );
      customSpecs = lib.mapAttrs (name: spec: yaml.generate "carapace-${name}.yaml" spec) {
        redeploy = {
          name = "redeploy";
          description = "Build, activate, clean, and inspect host configuration";
          flags = {
            "-h, --help" = "Show usage";
          };
          commands = [
            {
              name = "build";
              description = "Build host configuration";
            }
            {
              name = "switch";
              description = "Build and activate host configuration";
              flags = {
                "--upgrade" = "Also upgrade Homebrew apps";
                "-n, --dry" = "Dry run";
              };
            }
            {
              name = "repl";
              description = "Inspect configuration in nix repl";
            }
            {
              name = "clean";
              description = "Run nix-maintenance, workstation-maintenance, and cache cleanup";
              flags."-n, --dry" = "Preview cleanup without deleting";
            }
            {
              name = "rollback";
              description = "Roll back to previous or specified generation";
            }
            {
              name = "generations";
              description = "List system generations";
            }
            {
              name = "diff";
              description = "Inspect closure diff via dix";
              commands = [
                {
                  name = "last";
                  description = "Diff latest generations";
                }
                {
                  name = "diff";
                  description = "Diff two store paths";
                }
              ];
            }
            {
              name = "stats";
              description = "Show Nix store and rom build statistics";
            }
          ]
          ++ lib.optionals isDarwin [
            {
              name = "upgrade";
              description = "Upgrade Homebrew packages and relaunch updated apps";
            }
          ]
          ++ lib.optionals (!isDarwin) [
            {
              name = "boot";
              description = "Build and register next boot configuration";
            }
            {
              name = "test";
              description = "Build and activate configuration without boot entry";
            }
            {
              name = "dry-activate";
              description = "Dry-run configuration activation";
            }
          ];
        };
        secrets-refresh = {
          name = "secrets-refresh";
          description = "Refresh 1Password session cache, netrc, and secret files";
          flags = {
            "--reauth" = "Re-authenticate 1Password service account token";
            "-h, --help" = "Show usage";
          };
        };
        workstation-maintenance = {
          name = "workstation-maintenance";
          description = "Run daily and weekly workstation cache and session hygiene";
          flags = {
            "--weekly" = "Force weekly maintenance sweeps";
            "--all" = "Run daily and weekly maintenance sweeps";
          };
        };
      };
      allSpecs = bridgeSpecs // customSpecs;
      specsDir = pkgs.linkFarm "carapace-specs" (
        lib.mapAttrs' (name: path: lib.nameValuePair "carapace/specs/${name}.yaml" path) allSpecs
      );

      # --- [ZSH_INIT_SCRIPT] ------------------------------------------------------------
      carapace = lib.getExe config.programs.carapace.finalPackage;
      carapaceInit =
        zshInit "carapace-init"
          {
            CARAPACE_ENV = "0";
            XDG_CONFIG_HOME = "${specsDir}";
          }
          ''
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
            ' > $out/init.zsh
            substituteInPlace $out/init.zsh --replace-fail \
              'local command="$(basename $words[1])"' \
              'local command="''${words[1]:t}"'
          '';

      # --- [STYLES] ---------------------------------------------------------------------
      carapaceStyles = {
        carapace = {
          Value = roles.text.primary.hex;
          Description = roles.text.muted.hex;
          Error = "bold ${roles.state.danger.hex}";
          Usage = roles.text.subtle.hex;
          FlagArg = roles.accent.primary.hex;
          FlagMultiArg = roles.accent.secondary.hex;
          FlagNoArg = roles.accent.structural.hex;
          FlagOptArg = roles.state.warning.hex;
          KeywordAmbiguous = roles.state.warning.hex;
          KeywordNegative = roles.state.danger.hex;
          KeywordPositive = roles.state.success.hex;
          KeywordUnknown = roles.text.muted.hex;
          LogLevelCritical = "bold ${roles.state.danger.hex}";
          LogLevelDebug = roles.text.muted.hex;
          LogLevelError = roles.state.danger.hex;
          LogLevelFatal = "bold ${roles.accent.secondary.hex}";
          LogLevelInfo = roles.state.info.hex;
          LogLevelTrace = roles.text.subtle.hex;
          LogLevelWarning = roles.state.warning.hex;
          Highlight1 = roles.accent.primary.hex;
          Highlight2 = roles.state.warning.hex;
          Highlight3 = roles.accent.secondary.hex;
          Highlight4 = roles.accent.structural.hex;
          Highlight5 = roles.state.success.hex;
        };
      };
    in
    {
      home.sessionVariables = {
        CARAPACE_MATCH = "1";
        CARAPACE_ENV = "0";
        CARAPACE_LENIENT = "1";
      };

      # --- [CONFIG_FILES] ---------------------------------------------------------------
      xdg.configFile = {
        "carapace/styles.json".source = json.generate "carapace-styles.json" carapaceStyles;
      }
      // lib.mapAttrs' (
        name: source: lib.nameValuePair "carapace/specs/${name}.yaml" { inherit source; }
      ) allSpecs;

      programs = {
        carapace.enable = true;

        # --- [ZSH_INIT] -----------------------------------------------------------------
        zsh.initContent = lib.mkOrder zshOrder.carapace ''
          source ${carapaceInit}/init.zsh
        '';
      };
    };
}
