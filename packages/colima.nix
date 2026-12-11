{
  lib,
  lima,
  makeBinaryWrapper,
  pkgs,
  stdenvNoCC,
  withQemu ? false,
}:
let
  runtimeBins = [
    lima
    pkgs.docker
  ]
  ++ lib.optional (lib.meta.availableOn stdenvNoCC.hostPlatform pkgs.krunkit) pkgs.krunkit
  ++ lib.optional withQemu pkgs.qemu;
in

# --- [PACKAGE] --------------------------------------------------------------------------

stdenvNoCC.mkDerivation {
  pname = "colima";
  inherit (pkgs.colima) version;
  nativeBuildInputs = [ makeBinaryWrapper ];
  strictDeps = true;
  preferLocalBuild = true;
  dontUnpack = true;
  disallowedReferences = [
    pkgs.colima
    pkgs.lima-full
  ]
  ++ lib.optional (!withQemu) pkgs.qemu;
  installPhase = ''
    runHook preInstall
    install -Dm755 "${pkgs.colima}/bin/.colima-wrapped" "$out/bin/.colima-wrapped"
    cp -r "${pkgs.colima}/share" "$out/share"
    makeBinaryWrapper "$out/bin/.colima-wrapped" "$out/bin/colima" \
      --prefix PATH : "${lib.makeBinPath runtimeBins}"
    runHook postInstall
  '';
  meta = pkgs.colima.meta // {
    inherit (lima.meta) platforms;
    mainProgram = "colima";
    hydraPlatforms = [ ];
  };
}
