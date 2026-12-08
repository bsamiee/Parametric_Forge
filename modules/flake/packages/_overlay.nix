final: prev:
let
  inherit (prev) lib;
  inherit (final.stdenv.hostPlatform) isLinux system;
  manifest = import ./_manifest.nix { inherit lib; };

  # --- [RECIPES] ------------------------------------------------------------------------

  recipes = {
    awscli2 = {
      nativeBuildInputs = [
        final.xar
        final.cpio
      ];
      install = ''
        xar -xf "$src"
        mkdir -p "$out/bin" "$out/lib"
        gzip -dc aws-cli.pkg/Payload | cpio -idm --quiet -D "$out/lib"
        ln -s -t "$out/bin" "$out"/lib/aws-cli/{aws,aws_completer}
      '';
    };
    bottom = {
      nativeBuildInputs = [ final.installShellFiles ];
      dontUnpack = false;
      sourceRoot = ".";
      install = ''
        install -Dm755 -t "$out/bin" btm
        installShellCompletion --cmd btm --bash completion/btm.bash --fish completion/btm.fish --zsh completion/_btm
      '';
    };
    chrome-devtools-mcp = {
      nativeBuildInputs = [ final.makeBinaryWrapper ];
      install = ''
        mkdir -p "$out/libexec/chrome-devtools-mcp"
        tar -xzf "$src" -C "$out/libexec/chrome-devtools-mcp" --strip-components=1
        for cmd in chrome-devtools chrome-devtools-mcp; do
          makeBinaryWrapper ${lib.getExe final.nodejs_latest} "$out/bin/$cmd" \
            --set-default CHROME_DEVTOOLS_MCP_NO_UPDATE_CHECKS 1 \
            --add-flag "$out/libexec/chrome-devtools-mcp/out/Default/gen/src/bin/$cmd.js"
        done
      '';
    };
    curl-impersonate.install = ''install -Dm755 -t "$out/bin" "$src"/curl*'';
    pandoc.install = ''
      cp -a "$src/." "$out"
      chmod -R u+w "$out"
    '';
    powershell =
      let
        libs = [
          final.stdenv.cc.cc.lib
          final.icu
          final.openssl
          final.zlib
          final.curl
          final.libuuid
          final.libunwind
          final.pam
        ];
      in
      {
        nativeBuildInputs = [
          final.makeBinaryWrapper
          final.unzip
        ];
        buildInputs = lib.optionals isLinux libs;
        dontStrip = true;
        install = ''
          mkdir -p "$out/share/powershell"
          tar -xzf "$src" -C "$out/share/powershell"
          makeBinaryWrapper "$out/share/powershell/pwsh" "$out/bin/pwsh" \
            --set POWERSHELL_TELEMETRY_OPTOUT 1 \
            --set DOTNET_CLI_TELEMETRY_OPTOUT 1 ${lib.optionalString isLinux "--prefix LD_LIBRARY_PATH : ${lib.makeLibraryPath libs}"}
          ${lib.concatMapAttrsStringSep "\n" (
            name: module:
            let
              dir = "$out/share/powershell/Modules/${name}/${lib.head (lib.splitString "-" module.version)}";
            in
            ''
              mkdir -p "${dir}"
              unzip -q ${
                final.fetchurl { inherit (module) url hash; }
              } -d "${dir}" -x "_rels/*" "package/*" "[[]Content_Types].xml" "*.nuspec"
            ''
          ) manifest.packages.powershell.modules}
        '';
      }
      // lib.optionalAttrs isLinux {
        autoPatchelfIgnoreMissingDeps = [
          "liblttng-ust.so.0"
          "liblttng-ust.so.1"
        ];
        # MSAL's Linux broker links WebKitGTK and a D-Bus desktop session, and MSAL signs in through the browser or device code without it
        preFixup = ''find "$out/share/powershell/Modules" -name libmsalruntime.so -delete'';
      };
    rhino-sdk-cpp.install = ''cp -a "$src/." "$out"'';
    sqlean.install = ''install -Dm644 -t "$out/lib" "$src"/*${final.stdenv.hostPlatform.extensions.sharedLibrary}'';
    utiluti = {
      nativeBuildInputs = [
        final.xar
        final.pbzx
        final.cpio
      ];
      install = ''
        xar -xf "$src"
        pbzx -n utiluti.pkg/Payload | cpio -idm --quiet
        install -Dm755 -t "$out/bin" usr/local/bin/utiluti
        install -Dm644 -t "$out/share/man/man1" usr/local/share/man/man1/utiluti.1
      '';
    };
    verapdf = {
      nativeBuildInputs = [ final.makeShellWrapper ];
      install = ''
        install -Dm644 "$src" "$out/share/verapdf/verapdf.jar"
        makeShellWrapper ${lib.getExe final.temurin-jre-bin-27} "$out/bin/verapdf" \
          --run 'home=''${XDG_CONFIG_HOME:-$HOME/.config}/verapdf; ${lib.getExe' final.coreutils "mkdir"} -p "$home"' \
          --add-flags '-Dapp.home="$home" -jar '"$out/share/verapdf/verapdf.jar"
      '';
    };
  };

  # --- [OVERRIDES] ----------------------------------------------------------------------

  mkPackageOverride =
    pkg: fn:
    pkg.overrideAttrs (
      finalAttrs: old:
      let
        attrs = fn finalAttrs old;
      in
      {
        doCheck = false;
        doInstallCheck = false;
      }
      // attrs
      // {
        passthru =
          removeAttrs (old.passthru or { }) [ "updateScript" ]
          // lib.optionalAttrs (attrs ? src) { nixUpdate = [ ]; }
          // attrs.passthru or { };
      }
    );

  # --- [BUILDERS] -----------------------------------------------------------------------

  fetch =
    row: asset:
    (if row.source.unpack or false then final.fetchzip else final.fetchurl) (
      { inherit (asset) url hash; } // lib.optionalAttrs (row ? stripRoot) { inherit (row) stripRoot; }
    );

  binsOf = row: row.bin or { ${row.mainProgram} = row.mainProgram; };

  cli =
    row:
    let
      unpacked = row.source.unpack or false;
      raw = row.raw or false;
      dir = if unpacked then ''"$src"'' else ".";
      complete =
        shell:
        ''--${shell} <("$out/bin/${row.mainProgram}" ${
          lib.replaceStrings [ "{shell}" ] [ shell ] row.completion
        })'';
    in
    {
      nativeBuildInputs =
        lib.optional (row ? completion || row ? man) final.installShellFiles
        ++ lib.optional (row ? completion) final.writableTmpDirAsHomeHook
        ++ lib.optional (!unpacked && lib.hasSuffix ".zip" row.source.asset or "") final.unzip;
      install = lib.concatStringsSep "\n" (
        lib.mapAttrsToList (
          bin: path: ''install -Dm755 ${if raw then ''"$src"'' else "${dir}/${path}"} "$out/bin/${bin}"''
        ) (binsOf row)
        ++ map (page: "installManPage ${dir}/${page}") row.man or [ ]
        ++
          lib.optional (row ? completion)
            "installShellCompletion --cmd ${row.mainProgram} ${complete "bash"} ${complete "fish"} ${complete "zsh"}"
      );
    }
    // lib.optionalAttrs (!unpacked && !raw) {
      dontUnpack = false;
      sourceRoot = ".";
    };

  bundle =
    name: row:
    let
      root = "$out/opt/${name}";
      env = row.bundle.env or [ ];
    in
    {
      nativeBuildInputs = [ final.makeBinaryWrapper ];
      buildInputs = lib.optional isLinux final.zlib;
      install = ''
        shopt -s extglob
        mkdir -p "${root}"
        cp -a -t "${root}" "$src"/!(${lib.concatStringsSep "|" row.bundle.exclude or [ ]})
        chmod -R u+w "${root}"
        ${lib.concatMapAttrsStringSep "\n" (
          bin: target:
          ''makeBinaryWrapper "${root}/${target}" "$out/bin/${bin}" ${
            lib.concatMapStringsSep " " (var: ''--set ${var} "${root}"'') env
          }''
        ) (binsOf row)}
      '';
    }
    // lib.optionalAttrs isLinux { autoPatchelfIgnoreMissingDeps = [ "*" ]; };

  jar = name: { install = ''install -Dm644 "$src" "$out/share/java/${name}.jar"''; };

  # --- [RELEASES] -----------------------------------------------------------------------

  mkBinaryRelease =
    name: row:
    let
      native = row ? assets;
      recipe =
        recipes.${name} or (
          if row ? bundle then
            bundle name row
          else if row.jar or false then
            jar name
          else
            cli row
        );
    in
    final.stdenvNoCC.mkDerivation (
      removeAttrs recipe [ "install" ]
      // {
        pname = name;
        inherit (row) version;
        src = lib.mapNullable (fetch row) (if native then row.assets.${system} or null else row);
        nativeBuildInputs =
          lib.optional (isLinux && native) final.autoPatchelfHook ++ recipe.nativeBuildInputs or [ ];
        buildInputs = lib.optional (isLinux && native) final.stdenv.cc.cc.lib ++ recipe.buildInputs or [ ];
        dontUnpack = recipe.dontUnpack or true;
        dontConfigure = true;
        dontBuild = true;
        strictDeps = true;
        installPhase = ''
          runHook preInstall
          ${recipe.install}
          runHook postInstall
        '';
        meta = {
          inherit (row) description homepage;
          license = map (name: lib.licenses.${name}) (lib.toList row.license);
          platforms = if native then lib.attrNames row.assets else lib.platforms.unix;
          sourceProvenance = map (type: lib.sourceTypes.${type}) (
            row.sourceProvenance or (lib.optional native "binaryNativeCode")
          );
        }
        // lib.optionalAttrs (row.mainProgram != null) { inherit (row) mainProgram; };
      }
    );
in
{

  # --- [LOCAL_PACKAGES] -----------------------------------------------------------------

  local = lib.makeScope prev.newScope (
    self:
    lib.mapAttrs mkBinaryRelease manifest.packages
    // lib.filesystem.packagesFromDirectoryRecursive {
      callPackage = self.newScope {
        inherit mkPackageOverride;
        inherit (manifest) pins;
      };
      directory = ../../../packages;
    }
  );
}
