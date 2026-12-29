{
  lib,
  mkPackageOverride,
  pkgs,
  swift,
  swiftpm,
  swiftpm2nix,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

let
  generated = swiftpm2nix.helpers ./nix;
in
mkPackageOverride (pkgs.swiftlint.override { stdenvNoCC = pkgs.stdenv; }) (
  finalAttrs: old: {
    version = "0.65.1";
    src = pkgs.fetchFromGitHub {
      owner = "realm";
      repo = "SwiftLint";
      tag = finalAttrs.version;
      hash = "sha256-PDZPDxhtfrWJzcymO5GPUAFjjtTgpb5k2maIQWe9Y9Q=";
    };
    sourceRoot = finalAttrs.src.name;
    dontPatch = false;
    dontConfigure = false;
    dontBuild = false;
    patches = [
      ./compiler-log-unescape.patch
      ./analyzer-cache.patch
      ./unused-declaration-implicit-reads.patch
      ./unused-import-uses.patch
    ];
    postPatch = ''
      substituteInPlace Package.swift --replace-fail '#if !os(Windows) && (compiler(>=6) || compiler(<5.10) || !os(Linux))' '#if false'
    '';
    nativeBuildInputs = old.nativeBuildInputs ++ [
      swift
      swiftpm
    ];
    configurePhase = generated.configure;
    preBuild = ''
      swiftpmFlags=$(sed -E 's#-Xswiftc -I -Xswiftc [^ ]+/lib/swift/host( |$)##g' <<<"$swiftpmFlags")
    '';
    swiftpmFlags = [
      "--product"
      "swiftlint"
    ];
    installPhase = ''
      runHook preInstall
      install -Dm755 "$(swiftpmBinPath)/swiftlint" "$out/bin/swiftlint"
      runHook postInstall
    '';
    meta = old.meta // {
      platforms = lib.platforms.darwin;
      sourceProvenance = [ lib.sourceTypes.fromSource ];
    };
  }
)
