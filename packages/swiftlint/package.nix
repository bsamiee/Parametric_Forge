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
  # Checkouts of the release's Package.resolved, laid out where SwiftPM reads them
  generated = swiftpm2nix.helpers ./nix;
in
# Release archives ship a prebuilt binary, so the patched compiler-log parser and unused declaration rule build from the tagged source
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
      ./unused-declaration-implicit-reads.patch
      ./unused-import-uses.patch
    ];
    # Plugin targets download the release's artifact bundle, which the executable product never reads
    postPatch = ''
      substituteInPlace Package.swift --replace-fail '#if !os(Windows) && (compiler(>=6) || compiler(<5.10) || !os(Linux))' '#if false'
    '';
    nativeBuildInputs = old.nativeBuildInputs ++ [
      swift
      swiftpm
    ];
    configurePhase = generated.configure;
    # The compiler's host folder holds its own resilient SwiftSyntax modules, which shadow the swift-syntax checkout built here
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
