{
  buildGo126Module,
  fetchFromGitHub,
  lib,
  nix-update-script,
  stdenv,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

buildGo126Module (finalAttrs: {
  pname = "claude-seat-pacer";
  version = "0.10.1";
  src = fetchFromGitHub {
    owner = "yuya-iwabuchi";
    repo = "cpa-plugin-claude-seat-pacer";
    tag = "v${finalAttrs.version}";
    hash = "sha256-pGSsWw9WutiV/NxUnz6tLiTc4/wmfjKl21Xg6cRzzFY=";
  };
  vendorHash = "sha256-g+yaVIx4jxpAQ/+WrGKxhVeliYx7nLQe/zsGpxV4Fn4=";
  patches = [ ./seat-until-refused.patch ];
  buildPhase = ''
    runHook preBuild
    go build -trimpath -buildmode=c-shared -o claude-seat-pacer${stdenv.hostPlatform.extensions.sharedLibrary} .
    runHook postBuild
  '';
  doCheck = false;
  installPhase = ''
    runHook preInstall
    install -Dm644 -t "$out/lib" claude-seat-pacer${stdenv.hostPlatform.extensions.sharedLibrary}
    runHook postInstall
  '';
  passthru.updateScript = nix-update-script { };
  meta = {
    description = "Claude quota and session scheduler for CLIProxyAPI";
    homepage = "https://github.com/yuya-iwabuchi/cpa-plugin-claude-seat-pacer";
    changelog = "https://github.com/yuya-iwabuchi/cpa-plugin-claude-seat-pacer/releases/tag/${finalAttrs.src.tag}";
    license = lib.licenses.mit;
  };
})
