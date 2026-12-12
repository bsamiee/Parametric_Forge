{
  lib,
  lima,
  makeBinaryWrapper,
  pkgs,
  stdenvNoCC,
  withKrunkit ? false,
  withQemu ? false,
}:
let
  krunkitOk = lib.meta.availableOn stdenvNoCC.hostPlatform pkgs.krunkit;
  runtimeBins = [
    lima
    pkgs.docker
  ]
  ++ lib.optional (krunkitOk && withKrunkit) pkgs.krunkit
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
  ++ lib.optional (!withQemu) pkgs.qemu
  ++ lib.optional (!withKrunkit && krunkitOk) pkgs.krunkit;
  installPhase = ''
    runHook preInstall
    install -Dm755 "${pkgs.colima}/bin/.colima-wrapped" "$out/bin/.colima-wrapped"
    cp -r "${pkgs.colima}/share" "$out/share"
    makeBinaryWrapper "$out/bin/.colima-wrapped" "$out/bin/colima" \
      --prefix PATH : "${lib.makeBinPath runtimeBins}"
    runHook postInstall
  '';
  meta = {
    inherit (pkgs.colima.meta)
      description
      homepage
      license
      mainProgram
      ;
    inherit (lima.meta) platforms;
    hydraPlatforms = [ ];
  };
}
