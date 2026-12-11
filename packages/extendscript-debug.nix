{
  fetchurl,
  lib,
  pins,
  stdenvNoCC,
  unzip,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

stdenvNoCC.mkDerivation {
  pname = "extendscript-debug";
  inherit (pins.extendscript-debug) version;
  src = fetchurl { inherit (pins.extendscript-debug) url hash; };
  nativeBuildInputs = [ unzip ];
  dontUnpack = true;
  dontConfigure = true;
  dontBuild = true;
  installPhase = ''
    runHook preInstall
    mkdir -p "$out/share/extendscript-debug"
    unzip -q "$src" -d "$out/share/extendscript-debug"
    runHook postInstall
  '';
  meta = {
    description = "Adobe ExtendScript Debugger VS Code extension bundle";
    homepage = "https://marketplace.visualstudio.com/items?itemName=adobe.extendscript-debug";
    license = lib.licenses.unfree;
    platforms = lib.platforms.unix;
    sourceProvenance = [ lib.sourceTypes.binaryBytecode ];
  };
}
