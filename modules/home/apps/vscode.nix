{ inputs, ... }:
{
  flake.modules.homeManager.darwin =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local.applications.vscode.bins) code-insiders;

      # --- [CODE_WAIT] ------------------------------------------------------------------

      codeWait = pkgs.writeShellScriptBin "code-wait" ''exec ${lib.escapeShellArg code-insiders} --wait "$@"'';
    in
    {
      imports = [
        (import "${inputs.home-manager}/modules/programs/vscode/mkVscodeModule.nix" {
          modulePath = [
            "programs"
            "vscode-insiders"
          ];
          name = "Visual Studio Code - Insiders";
          packageName = "vscode";
          nameShort = "Code - Insiders";
          dataFolderName = ".vscode-insiders";
        })
      ];

      # --- [CATALOG] --------------------------------------------------------------------

      local.applications.vscode = {
        id = "com.microsoft.VSCodeInsiders";
        path = "/Applications/Visual Studio Code - Insiders.app";
        bins.code-insiders = "${config.local.applications.vscode.path}/Contents/Resources/app/bin/code";
      };

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [ codeWait ];

      # --- [VSCODE] ---------------------------------------------------------------------

      programs.vscode-insiders = {
        enable = true;
        package = null;
        argvSettings = {
          "enable-crash-reporter" = false;
          "remote-debugging-port" = "9223";
        };
        profiles.default = {
          mutableUserSettings = true;
          userSettings = {
            "telemetry.telemetryLevel" = "off";
            "redhat.telemetry.enabled" = false;
            "editor.textMateWebAssembly" = true;
            "editor.experimentalGpuAcceleration" = "on";
            "js/ts.experimental.useTsgo" = true;
            "security.workspace.trust.enabled" = false;
          };
        };
      };
      home.sessionVariables = {
        EDITOR = lib.getExe codeWait;
        VISUAL = lib.getExe codeWait;
      };

      # --- [EXTENSIONS] -----------------------------------------------------------------

      # These Marketplace extensions must be available in the mutable Insiders extensions directory
      home.activation.installVSCodeExtensions =
        let
          extensions = [
            "adobe.extendscript-debug"
            "typescriptteam.native-preview"
          ];
        in
        lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          if [[ -x ${lib.escapeShellArg code-insiders} ]]; then
            installed=''${ ${lib.escapeShellArg code-insiders} --list-extensions; }
            for extension in ${lib.escapeShellArgs extensions}; do
              if ! grep -Fxiq -- "$extension" <<<"$installed"; then
                run ${lib.escapeShellArg code-insiders} --install-extension "$extension"
              fi
            done
          fi
        '';
    };
}
