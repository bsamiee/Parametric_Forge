{
  flake.modules.homeManager.darwin =
    { config, lib, ... }:
    {

      # --- [CATALOG] --------------------------------------------------------------------

      local.applications.vscode = {
        id = "com.microsoft.VSCode";
        path = "/Applications/Visual Studio Code.app";
      };

      # --- [VSCODE] ---------------------------------------------------------------------

      programs.vscode = {
        enable = true;
        package = null;
        argvSettings = {
          "enable-crash-reporter" = false;
          "remote-debugging-port" = "9223";
        };
      };

      # --- [EXTENSIONS] -----------------------------------------------------------------

      # ExtendScript Debugger is published on the Marketplace alone, so VS Code's own CLI installs it
      home.activation.installVSCodeExtensions =
        let
          code = lib.escapeShellArg "${config.local.applications.vscode.path}/Contents/Resources/app/bin/code";
          extendscriptDebug = "adobe.extendscript-debug";
        in
        lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          if [[ -x ${code} ]] && ! jq -e --arg id ${extendscriptDebug} 'any(.[].identifier.id; . == $id)' \
            ${lib.escapeShellArg "${config.home.homeDirectory}/.vscode/extensions/extensions.json"} &>/dev/null; then
            run ${code} --install-extension ${extendscriptDebug}
          fi
        '';
    };
}
