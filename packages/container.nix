{
  lib,
  pkgs,
  stdenvNoCC,
  symlinkJoin,
  fetchurl,
  xar,
  libarchive,
  installShellFiles,
  makeBinaryWrapper,
  versionCheckHook,
  settings ? { },
}:

let

  # --- [PAYLOAD] ------------------------------------------------------------------------

  payload = stdenvNoCC.mkDerivation (finalAttrs: {
    pname = "container";
    version = "1.7.1";

    src = fetchurl {
      url = "https://github.com/apple/container/releases/download/${finalAttrs.version}/container-${finalAttrs.version}-installer-signed.pkg";
      hash = "sha256-tnOcrz1HylOnjxp+3zJSFCCnXHlBg4w876dfMLgPWpc=";
    };

    nativeBuildInputs = [
      xar
      libarchive
      installShellFiles
    ];

    dontConfigure = true;
    dontBuild = true;
    # Preserve Apple's signatures and the Linux resources shipped with the plugins.
    dontFixup = true;

    unpackPhase = ''
      runHook preUnpack
      xar -xf "$src" Payload
      runHook postUnpack
    '';

    installPhase = ''
      runHook preInstall
      mkdir -p "$out"
      bsdtar -xf Payload -C "$out" ./bin/container ./bin/container-apiserver ./libexec/container
      for shell in bash fish zsh; do
        "$out/bin/container" --generate-completion-script "$shell" > "container.$shell"
      done
      installShellCompletion --bash container.bash --fish container.fish --zsh container.zsh
      runHook postInstall
    '';

    nativeInstallCheckInputs = [ versionCheckHook ];
    doInstallCheck = true;

    meta = pkgs.container.meta // {
      changelog = "https://github.com/apple/container/releases/tag/${finalAttrs.version}";
      sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    };
  });
in

# --- [PACKAGE] --------------------------------------------------------------------------

symlinkJoin {
  inherit (payload)
    name
    pname
    version
    src
    meta
    ;
  paths = [ payload ];
  nativeBuildInputs = [ makeBinaryWrapper ];
  passthru = {
    nixUpdate = [ "--use-github-releases" ];
    tripwire = {
      stillNeeded = lib.versionOlder pkgs.container.version payload.version;
      reason = "nixpkgs container reached ${pkgs.container.version} (local pins ${payload.version})";
    };
  };
  postBuild = ''
    # Keep the invoked binary adjacent to the Nix installation root for launchd.
    wrapProgram "$out/bin/container" --set-default CONTAINER_INSTALL_ROOT "$out"
    ${lib.optionalString (settings != { }) ''
      install -Dm444 ${
        (pkgs.formats.toml { }).generate "container-config.toml" settings
      } "$out/etc/container/config.toml"
    ''}
  '';
}
