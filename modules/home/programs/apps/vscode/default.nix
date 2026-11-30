{
  applications,
  lib,
  ...
}: let
  code = lib.escapeShellArg "${applications.vscode.path}/Contents/Resources/app/bin/code";
in {
  home.activation.installVSCodeExtensions = lib.hm.dag.entryAfter ["writeBoundary"] ''
    if [[ -x ${code} ]]; then
      installed="$(${code} --list-extensions)"
      missing=()
      for extension in adobe.extendscript-debug jaroslavbereza.uxpdebugger; do
        /usr/bin/grep -qixF "$extension" <<<"$installed" || missing+=(--install-extension "$extension")
      done
      ((''${#missing[@]} == 0)) || run ${code} "''${missing[@]}"
    fi
  '';
}
