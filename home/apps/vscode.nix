{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (config.local) applications;
  code = lib.escapeShellArg "${applications.vscode.path}/Contents/Resources/app/bin/code";
  extensionsJson = lib.escapeShellArg "${config.home.homeDirectory}/.vscode/extensions/extensions.json";
  argvFile = "${config.home.homeDirectory}/.vscode/argv.json";
  argvKeys = {
    "remote-debugging-port" = "9223";
  };
  extensions = [ "adobe.extendscript-debug" ];
  jq = lib.getExe pkgs.jq;
  argvMergeScript = pkgs.writeText "vscode-argv-merge.py" ''
    import json, os, re, sys

    file_path, desired_json = sys.argv[1], sys.argv[2]
    desired = json.loads(desired_json)
    raw = open(file_path, encoding="utf-8").read() if os.path.exists(file_path) and os.path.getsize(file_path) > 0 else "{}"
    strip_comments = re.compile(r'"(?:\\.|[^"\\])*"|//[^\n]*|/\*[\s\S]*?\*/')
    clean = strip_comments.sub(lambda m: m.group(0) if m.group(0).startswith('"') else "", raw)
    clean = re.sub(r",(\s*[}\]])", r"\1", clean)
    data = json.loads(clean) if clean.strip() else {}
    if not isinstance(data, dict):
        sys.exit(f"{file_path}: expected JSON object")
    if all(data.get(k) == v for k, v in desired.items()):
        sys.exit(0)
    data.update(desired)
    os.makedirs(os.path.dirname(file_path), exist_ok=True)
    tmp = f"{file_path}.tmp.{os.getpid()}"
    with open(tmp, "w", encoding="utf-8") as fh:
        json.dump(data, fh, indent=2)
        fh.write("\n")
    os.replace(tmp, file_path)
  '';
in
{
  home.activation = {
    setVSCodeArgv = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      argv=${lib.escapeShellArg argvFile}
      if [[ ! -s $argv || $(<"$argv") != *'"remote-debugging-port": "9223"'* ]]; then
        run /usr/bin/python3 ${argvMergeScript} "$argv" ${lib.escapeShellArg (builtins.toJSON argvKeys)}
      fi
    '';

    installVSCodeExtensions = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      if [[ -x ${code} ]]; then
        missing=()
        if [[ -f ${extensionsJson} ]]; then
          mapfile -t missing < <(${jq} -r --argjson want ${lib.escapeShellArg (builtins.toJSON extensions)} '
            ([ .[].identifier.id | ascii_downcase ]) as $have
            | $want[]
            | select((ascii_downcase) as $id | ($have | index($id)) == null)
          ' ${extensionsJson} 2>/dev/null || printf '%s\n' ${lib.escapeShellArgs extensions})
        else
          missing=(${lib.escapeShellArgs extensions})
        fi
        if (( ''${#missing[@]} )); then
          args=()
          for extension in "''${missing[@]}"; do
            args+=(--install-extension "$extension")
          done
          run ${code} "''${args[@]}"
        fi
      fi
    '';
  };
}
