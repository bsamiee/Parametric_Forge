{
  fetchurl,
  pkgs,
}:
pkgs.wireshark-cli.overrideAttrs (
  finalAttrs: old: {
    version = "5.0.0";
    src = fetchurl {
      url = "https://www.wireshark.org/download/src/all-versions/wireshark-${finalAttrs.version}.tar.xz";
      hash = "sha256-WdiWvkBtdfHS5D1GH5gE/8umIYJCqKH9S7LP2j8eK4o=";
    };
    doCheck = false;
    doInstallCheck = false;
    passthru = removeAttrs (old.passthru or { }) [ "updateScript" ] // {
      nixUpdate = [ "--url=https://gitlab.com/wireshark/wireshark" ];
    };
  }
)
