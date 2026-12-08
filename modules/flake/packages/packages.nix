{ lib, ... }:
let

  # --- [PACKAGE_GRAPH] ------------------------------------------------------------------

  localPackageNames = lib.attrNames (
    lib.filesystem.packagesFromDirectoryRecursive {
      callPackage = lib.const;
      directory = ../../../packages;
    }
  );
  localPkgDeps =
    known: name:
    known.${name}.override.__functionArgs or { }
    |> lib.attrNames
    |> lib.filter (arg: arg != name && known ? ${arg});

  # --- [DOTNET_TOOLS] -------------------------------------------------------------------

  # A manifest.tools.dotnet row as a NuGet global tool on one SDK, or as the native executables of its system's runtime package
  mkDotnetTool =
    { pkgs, sdk }:
    package: row:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin isLinux system;
      pname = builtins.head row.commands;
      rid = row.rids.${system} or null;
      runtime = pkgs.dotnetCorePackages.fetchNupkg {
        pname = "${package}.${rid}";
        inherit (row) version;
        inherit (row.assets.${system}) url hash;
        installable = true;
      };
      libraries = map (name: lib.getLib pkgs.${name}) row.libraries or [ ];
      root = "$out/libexec/${pname}";
    in
    if rid != null && rid != "any" then
      pkgs.stdenv.mkDerivation {
        inherit pname;
        inherit (row) version;
        src = "${runtime}/share/nuget/packages/${lib.toLower "${package}.${rid}"}/${lib.toLower row.version}/tools/any/${rid}";
        nativeBuildInputs = [
          pkgs.makeBinaryWrapper
        ]
        ++ lib.optional isLinux pkgs.autoPatchelfHook
        ++ lib.optional isDarwin pkgs.darwin.autoSignDarwinBinariesHook;
        buildInputs = libraries ++ lib.optional isLinux pkgs.stdenv.cc.cc.lib;
        dontConfigure = true;
        dontBuild = true;
        # macOS builds link Homebrew's copy of each library, rewritten here to the nixpkgs one
        installPhase = ''
          runHook preInstall
          mkdir -p "$out/libexec"
          cp -r . "${root}"
          chmod -R u+w "${root}"
          ${lib.optionalString isDarwin ''
            for file in "${root}"/*.dylib ${
              lib.concatMapStringsSep " " (command: ''"${root}/${command}"'') row.commands
            }; do
              for dep in $(otool -L "$file" | awk 'NR > 1 { print $1 }'); do
                for library in ${toString libraries}; do
                  case $dep in
                    /opt/homebrew/opt/*/lib/*) [ ! -e "$library/lib/''${dep##*/}" ] || install_name_tool -change "$dep" "$library/lib/''${dep##*/}" "$file" ;;
                  esac
                done
              done
            done
          ''}
          ${lib.concatMapStrings (command: ''
            makeBinaryWrapper "${root}/${command}" "$out/bin/${command}"
          '') row.commands}
          runHook postInstall
        '';
        meta.mainProgram = pname;
      }
    else
      (pkgs.buildDotnetGlobalTool {
        inherit pname;
        inherit (row) version;
        nugetName = package;
        nugetHash = row.hash;
        nugetDeps = lib.optional (rid != null) runtime;
        executables = row.commands;
        makeWrapperArgs = lib.optionals (row.rollForward or false) [
          "--set"
          "DOTNET_ROLL_FORWARD"
          "Major"
        ];
        dotnet-sdk = sdk;
        dotnet-runtime = sdk;
      }).overrideAttrs
        {
          useDotnetFromEnv = false;
        };
in
{

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  _module.args = {
    inherit localPackageNames localPkgDeps mkDotnetTool;
  };

  # --- [LOCAL_PACKAGES] -----------------------------------------------------------------

  perSystem =
    { pkgs, ... }:
    let
      isAvailable = lib.meta.availableOn pkgs.stdenv.hostPlatform;
      localPackages = lib.getAttrs localPackageNames pkgs.local |> lib.filterAttrs (_: isAvailable);
    in
    {

      # --- [MODULE_ARGUMENTS]

      _module.args = {
        inherit localPackages;
        localDrvs = lib.filterAttrs (_: p: lib.isDerivation p && isAvailable p) pkgs.local;
        mkApp = drv: {
          program = drv;
          meta = { inherit (drv.meta) description; };
        };
      };

      # --- [OUTPUTS]

      packages =
        localPackages
        // lib.getAttrs (lib.concatMap (localPkgDeps pkgs.local) (lib.attrNames localPackages)) pkgs.local;
    };
}
