{
  applications,
  config,
  lib,
  pkgs,
  ...
}:
let
  code = lib.escapeShellArg "${applications.vscode.path}/Contents/Resources/app/bin/code";
  extensionsJson = lib.escapeShellArg "${config.home.homeDirectory}/.vscode/extensions/extensions.json";
  extensions = [ "adobe.extendscript-debug" ];
  jq = lib.getExe pkgs.jq;
in
{
  home.activation.installVSCodeExtensions = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    if [[ -x ${code} ]]; then
      exts=(${lib.escapeShellArgs extensions})
      missing=()
      for extension in "''${exts[@]}"; do
        if [[ ! -f ${extensionsJson} ]] || ! ${jq} -e --arg id "$extension" 'any(.[]; (.identifier.id | ascii_downcase) == ($id | ascii_downcase))' ${extensionsJson} >/dev/null 2>&1; then
          missing+=(--install-extension "$extension")
        fi
      done
      (( ''${#missing[@]} == 0 )) || run ${code} "''${missing[@]}"
    fi
  '';
}
