{ pkgs }:

# --- [PACKAGE] --------------------------------------------------------------------------

pkgs.symlinkJoin {
  pname = "ghidra";
  inherit (pkgs.ghidra) version;
  paths = [ pkgs.ghidra ];
  postBuild = ''
    ln -s "${pkgs.ghidra}/bin/ghidra-analyzeHeadless" "$out/bin/analyzeHeadless"
  '';
  passthru.installDir = "${pkgs.ghidra}/lib/ghidra";
  meta = pkgs.ghidra.meta // {
    hydraPlatforms = [ ];
  };
}
