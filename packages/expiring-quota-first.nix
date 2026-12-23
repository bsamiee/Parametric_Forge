{
  buildGoModule,
  fetchFromGitHub,
  lib,
  nix-update-script,
  stdenv,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

buildGoModule (finalAttrs: {
  pname = "expiring-quota-first";
  version = "0.2.1";
  src = fetchFromGitHub {
    owner = "stavarengo";
    repo = "CLIProxyAPI-Expiring-Quota-First";
    tag = "v${finalAttrs.version}";
    hash = "sha256-jt7Pl3U8be/04FGUCsF4LEKeFj4rS5PIEZtgjB5S9sI=";
  };
  vendorHash = "sha256-U5O+xl/4dJZd6zs4d8qRZbZrZRIVn4+d46y/KJ7iwTg=";
  env.CGO_ENABLED = 1;
  doCheck = false;
  buildPhase = ''
    runHook preBuild
    go build -trimpath -buildmode=c-shared -ldflags "-X main.version=${finalAttrs.version}" \
      -o ${finalAttrs.pname}${stdenv.hostPlatform.extensions.sharedLibrary} .
    runHook postBuild
  '';
  installPhase = ''
    runHook preInstall
    install -Dm555 -t "$out/lib" ${finalAttrs.pname}${stdenv.hostPlatform.extensions.sharedLibrary}
    runHook postInstall
  '';
  passthru.updateScript = nix-update-script { };
  meta = {
    description = "CLIProxyAPI scheduler that sends each new session to the account whose weekly quota resets soonest";
    homepage = "https://github.com/stavarengo/CLIProxyAPI-Expiring-Quota-First";
    license = lib.licenses.mit;
  };
})
