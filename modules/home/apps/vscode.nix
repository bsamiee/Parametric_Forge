{
  flake.modules.homeManager.darwin =
    { config, lib, ... }:
    let
      inherit (config.local.applications) vscode;
      code = lib.escapeShellArg "${vscode.path}/Contents/Resources/app/bin/code";
      installed = lib.escapeShellArg "${config.home.homeDirectory}/.vscode/extensions/extensions.json";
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
      # The ExtendScript debugger ships only on the Marketplace, so the app's own CLI installs it.
      home.activation.installVSCodeExtensions = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        if [[ -x ${code} ]]; then
          ${lib.concatMapStrings (id: ''
            jq -e --arg id ${id} 'any(.[].identifier.id; ascii_downcase == $id)' ${installed} &>/dev/null \
              || run ${code} --install-extension ${id}
          '') [ "adobe.extendscript-debug" ]}
        fi
      '';
    };
}
