{
  flake.modules.homeManager.darwin =
    { config, lib, ... }:
    let
      code = lib.escapeShellArg "${config.local.applications.vscode.path}/Contents/Resources/app/bin/code";
      extendscriptDebug = "adobe.extendscript-debug";
    in
    {

      # --- [CATALOG] --------------------------------------------------------------------

      local.applications.vscode = {
        id = "com.microsoft.VSCode";
        path = "/Applications/Visual Studio Code.app";
        extensions = [
          "txt"
          "md"
          "mdx"
          "yaml"
          "yml"
          "nix"
          "lua"
          "py"
          "js"
          "jsx"
          "idjs"
          "psjs"
          "typ"
          "rs"
          "sh"
          "zsh"
          "bash"
          "rb"
          "php"
          "pl"
          "c"
          "h"
          "cpp"
          "hpp"
          "kt"
          "css"
          "jsonc"
          "json5"
          "conf"
          "bib"
          "env"
          "sql"
          "csv"
          "tsv"
          "log"
          "sln"
          "slnx"
          "props"
          "targets"
          "resolved"
        ];
      };

      # --- [ARGV] -----------------------------------------------------------------------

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
      home.activation.installVSCodeExtensions = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        if [[ -x ${code} ]] && ! jq -e --arg id ${extendscriptDebug} 'any(.[].identifier.id; . == $id)' \
          ${lib.escapeShellArg "${config.home.homeDirectory}/.vscode/extensions/extensions.json"} &>/dev/null; then
          run ${code} --install-extension ${extendscriptDebug}
        fi
      '';
    };
}
