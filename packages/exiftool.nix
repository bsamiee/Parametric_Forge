{
  fetchFromGitHub,
  perlPackages,
  pkgs,
}:
let
  version = "13.65";
in
pkgs.exiftool.override {
  buildPerlPackage =
    args:
    perlPackages.buildPerlPackage (
      args
      // {
        inherit version;
        src = fetchFromGitHub {
          owner = "exiftool";
          repo = "exiftool";
          tag = version;
          hash = "sha256-Cfz39kCk8S7EZ+NWquyPvTbXPUddZWcgndHgrxsmaKI=";
        };
        passthru = removeAttrs (args.passthru or { }) [ "updateScript" ] // {
          nixUpdate = [ ];
        };
      }
    );
}
