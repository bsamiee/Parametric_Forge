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
  argvChecks =
    argvKeys
    |> lib.mapAttrsToList (
      k: v:
      let
        re = "[[:blank:]]*${lib.escapeRegex (builtins.toJSON k)}:[[:blank:]]*${lib.escapeRegex (builtins.toJSON v)},?[[:blank:]]*";
      in
      "_argv_re=$'\\n'${lib.escapeShellArg re}$'\\r?\\n'; [[ $_argv_buf =~ $_argv_re ]] || _argv_need=1"
    )
    |> lib.concatStringsSep "\n        ";
  extensions = [ "adobe.extendscript-debug" ];
  installArgs = lib.concatMap (ext: [
    "--install-extension"
    ext
  ]) extensions;
  jq = lib.getExe pkgs.jq;
  argvMergeScript = pkgs.writeText "vscode-argv-merge.py" ''
    import json, os, pathlib, re, sys

    file_path, desired_json = sys.argv[1], sys.argv[2]
    desired = json.loads(desired_json)
    path = pathlib.Path(file_path)
    raw = path.read_text(encoding="utf-8") if path.is_file() and path.stat().st_size > 0 else "{}"
    strip_comments = re.compile(r'"(?:\\.|[^"\\])*"|//[^\n]*|/\*[\s\S]*?\*/')
    clean = strip_comments.sub(lambda m: m.group(0) if m.group(0).startswith('"') else "", raw)
    clean = re.sub(r",(\s*[}\]])", r"\1", clean)
    data = json.loads(clean) if clean.strip() else {}
    if not isinstance(data, dict):
        sys.exit(f"{file_path}: expected JSON object")
    if all(data.get(k) == v for k, v in desired.items()):
        sys.exit(0)
    data.update(desired)
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = f"{file_path}.tmp.{os.getpid()}"
    try:
        with open(tmp, "w", encoding="utf-8") as fh:
            json.dump(data, fh, indent=2)
            fh.write("\n")
        os.replace(tmp, file_path)
    except BaseException:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise
  '';
in
{
  home.activation = {
    setVSCodeArgv = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      argv=${lib.escapeShellArg argvFile}
      _argv_need=1
      if [[ -s $argv ]]; then
        _argv_buf=$'\n'"$(<"$argv")"$'\n'
        _argv_need=0
        ${argvChecks}
      fi
      if (( _argv_need )); then
        run /usr/bin/python3 ${argvMergeScript} "$argv" ${lib.escapeShellArg (builtins.toJSON argvKeys)}
      fi
    '';

    installVSCodeExtensions = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      if [[ -x ${code} ]]; then
        if [[ -f ${extensionsJson} ]]; then
          mapfile -t args < <(${jq} -r --argjson want ${lib.escapeShellArg (builtins.toJSON extensions)} '
            ([ .[].identifier.id? | strings | ascii_downcase ]) as $have
            | $want[]
            | select((ascii_downcase | IN($have[])) | not)
            | "--install-extension", .
          ' ${extensionsJson} 2>/dev/null || printf '%s\n' ${lib.escapeShellArgs installArgs})
        else
          args=(${lib.escapeShellArgs installArgs})
        fi
        if (( ''${#args[@]} )); then
          run ${code} "''${args[@]}"
        fi
      fi
    '';
  };
}
