{
  fetchurl,
  mkPackageOverride,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride pkgs.wireshark-cli (
  finalAttrs: _old: {
    version = "5.0.0";
    src = fetchurl {
      url = "https://www.wireshark.org/download/src/all-versions/wireshark-${finalAttrs.version}.tar.xz";
      hash = "sha256-WdiWvkBtdfHS5D1GH5gE/8umIYJCqKH9S7LP2j8eK4o=";
    };
    passthru = {
      nixUpdate = [
        "--url=https://gitlab.com/wireshark/wireshark"
        "--version-regex=^v([0-9]+\\.[0-9]+\\.[0-9]+)$"
      ];
      ciWeight = 13;
    };
  }
)
