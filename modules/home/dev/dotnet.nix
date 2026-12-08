{ config, ... }:
let
  inherit (config.local) manifest;
in
{
  flake.modules.homeManager.dev =
    {
      lib,
      osConfig,
      pkgs,
      ...
    }:
    let
      inherit (osConfig.local.env) dotnetRoot dotnetSdk;

      # --- [DOTNET_TOOLS] ---------------------------------------------------------------

      mkDotnetTool =
        package: row:
        let
          command = builtins.head row.commands;
          libexec = "$out/libexec/${command}";
          nupkg = pkgs.fetchurl { inherit (row) url hash; };
        in
        pkgs.runCommandLocal
          "${package |> builtins.replaceStrings [ "." ] [ "-" ] |> lib.toLower}-${row.version}"
          {
            nativeBuildInputs = [
              pkgs.makeBinaryWrapper
              pkgs.unzip
            ];
          }
          ''
            mkdir -p "$out/bin" "$out/libexec"
            unzip -q ${nupkg} "tools/${row.tfm}/any/*" -d "$TMPDIR/unpacked"
            mv "$TMPDIR/unpacked/tools/${row.tfm}/any" "${libexec}"
            ${lib.concatMapStrings (cmd: ''
              makeBinaryWrapper ${lib.escapeShellArg "${dotnetRoot}/dotnet"} "$out/bin/${cmd}" \
                --set-default DOTNET_ROOT ${lib.escapeShellArg dotnetRoot} \
                --add-flag exec \
                --add-flag "${libexec}/${row.entryPoint}"
            '') row.commands}
          '';
    in
    {

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local.maintenance.tasks.nuget = {
        weekly = true;
        text = ''
          ${lib.escapeShellArg "${dotnetRoot}/dotnet"} nuget locals http-cache --clear >/dev/null || status=$?
        '';
      };

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = lib.mapAttrsToList mkDotnetTool manifest.tools.dotnet ++ [
        dotnetSdk
      ];
    };
}
