{
  lib,
  pkgs,
  ...
}:
let
  models = lib.mapAttrs (
    name: row:
    row
    // {
      file = pkgs.fetchurl {
        url = "${row.base}/${name}";
        inherit (row) hash;
      };
    }
  ) (import ../../overlays/manifest.nix).extensions.models.rows;
  whisperCpp = pkgs.symlinkJoin {
    inherit (pkgs.local.whisper-cpp) pname version meta;
    paths = [ pkgs.local.whisper-cpp ];
    nativeBuildInputs = [ pkgs.makeWrapper ];
    postBuild = ''
      wrapProgram "$out/bin/whisper-cli" --add-flags ${
        lib.escapeShellArg (
          lib.escapeShellArgs (
            lib.concatMap (row: [
              row.flag
              row.file
            ]) (lib.filter (row: row ? flag) (lib.attrValues models))
          )
        )
      }
    '';
  };
in
{
  home.packages = [
    whisperCpp
  ];

  xdg.dataFile = lib.mapAttrs' (
    name: row: lib.nameValuePair "models/${name}" { source = row.file; }
  ) models;
}
