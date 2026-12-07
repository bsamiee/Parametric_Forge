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

      # --- [MCP_TOOLS] ------------------------------------------------------------------
      mkDotnetTool =
        package: row:
        let
          command = builtins.head row.commands;
        in
        pkgs.stdenvNoCC.mkDerivation {
          pname = package |> builtins.replaceStrings [ "." ] [ "-" ] |> lib.toLower;
          inherit (row) version;
          src = pkgs.fetchurl { inherit (row.asset) url hash; };
          dontUnpack = true;
          dontConfigure = true;
          dontBuild = true;
          dontStrip = true;
          nativeBuildInputs = [
            pkgs.makeBinaryWrapper
            pkgs.unzip
          ];
          installPhase = ''
            runHook preInstall
            mkdir -p "$out/bin" "$out/libexec"
            unzip -q "$src" "tools/${row.tfm}/any/*" -d "$TMPDIR/unpacked"
            mv "$TMPDIR/unpacked/tools/${row.tfm}/any" "$out/libexec/${command}"
            ${lib.concatMapStringsSep "\n" (cmd: ''
              makeBinaryWrapper ${lib.escapeShellArg "${dotnetRoot}/dotnet"} "$out/bin/${cmd}" \
                --set-default DOTNET_ROOT ${lib.escapeShellArg dotnetRoot} \
                --add-flag exec \
                --add-flag "$out/libexec/${command}/${row.entryPoint}"
            '') row.commands}
            runHook postInstall
          '';
          meta.mainProgram = command;
        };
      dotnetTools = manifest.extensions.dotnet-tools.rows |> lib.mapAttrsToList mkDotnetTool;
    in
    {
      # --- [PACKAGES] -------------------------------------------------------------------
      home.packages = dotnetTools ++ [ dotnetSdk ];
    };
}
