{
  flake.modules.homeManager.dev =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) host applications;
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      home = config.home.homeDirectory;
      jq = lib.getExe pkgs.jq;

      # --- [EXTENSIONS] -----------------------------------------------------------------
      vscodeExtensions = [ "adobe.extendscript-debug" ];
      vscodeInstallArgs = lib.concatMap (ext: [
        "--install-extension"
        ext
      ]) vscodeExtensions;
      vscodeBin = lib.escapeShellArg "${applications.vscode.path}/Contents/Resources/app/bin/code";
      vscodeExtensionsJson = lib.escapeShellArg "${home}/.vscode/extensions/extensions.json";
    in
    lib.mkIf host.hasGui (
      lib.mkMerge [
        {
          # --- [VSCODE] -----------------------------------------------------------------
          programs.vscode = {
            enable = true;
            package = if isDarwin then null else pkgs.vscode;
            argvSettings = {
              "enable-crash-reporter" = false;
              "remote-debugging-port" = "9223";
            };
          };
        }

        # --- [EXTENSIONS_DARWIN] --------------------------------------------------------
        (lib.mkIf isDarwin {
          home.activation.installVSCodeExtensions = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
            if [[ -x ${vscodeBin} ]]; then
              if [[ -f ${vscodeExtensionsJson} ]]; then
                mapfile -t args < <(${jq} -r --argjson want ${lib.escapeShellArg (builtins.toJSON vscodeExtensions)} '
                  ([ .[].identifier.id? | strings | ascii_downcase ]) as $have
                  | $want[]
                  | select((ascii_downcase | IN($have[])) | not)
                  | "--install-extension", .
                ' ${vscodeExtensionsJson} 2>/dev/null || printf '%s\n' ${lib.escapeShellArgs vscodeInstallArgs})
              else
                args=(${lib.escapeShellArgs vscodeInstallArgs})
              fi
              if (( ''${#args[@]} )); then
                run ${vscodeBin} "''${args[@]}"
              fi
            fi
          '';
        })
      ]
    );
}
