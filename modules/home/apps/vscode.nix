{
  flake.modules.homeManager.darwin =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let

      # --- [PATHS] ----------------------------------------------------------------------

      code = "${config.local.applications.vscode.path}/Contents/Resources/app/bin/code";

      # --- [CODE_WAIT] ------------------------------------------------------------------

      codeWait = pkgs.writeShellScriptBin "code-wait" ''exec ${lib.escapeShellArg code} --wait "$@"'';
    in
    {

      # --- [CATALOG] --------------------------------------------------------------------

      local.applications.vscode = {
        id = "com.microsoft.VSCode";
        path = "/Applications/Visual Studio Code.app";
      };

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [ codeWait ];

      # --- [VSCODE] ---------------------------------------------------------------------

      programs.vscode = {
        enable = true;
        package = null;
        argvSettings = {
          "enable-crash-reporter" = false;
          "remote-debugging-port" = "9223";
        };
      };
      home.sessionVariables = {
        EDITOR = lib.getExe codeWait;
        VISUAL = lib.getExe codeWait;
      };

      # --- [EXTENSIONS] -----------------------------------------------------------------

      # ExtendScript Debugger is published on the Marketplace alone, so VS Code's own CLI installs it
      home.activation.installVSCodeExtensions =
        let
          extendscriptDebug = "adobe.extendscript-debug";
        in
        lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          if [[ -x ${lib.escapeShellArg code} ]] && ! jq -e --arg id ${extendscriptDebug} 'any(.[].identifier.id; . == $id)' \
            ${lib.escapeShellArg "${config.home.homeDirectory}/.vscode/extensions/extensions.json"} &>/dev/null; then
            run ${lib.escapeShellArg code} --install-extension ${extendscriptDebug}
          fi
        '';
    };
}
