_final: prev:
let
  inherit (prev) lib;
  inherit (prev.stdenv.hostPlatform) isLinux system;
  manifest = import ./_manifest.nix { inherit lib; };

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
    if row.source.unpack or false then
      prev.fetchzip (
        { inherit (asset) url hash; } // lib.optionalAttrs (row ? stripRoot) { inherit (row) stripRoot; }
      )
    else
      prev.fetchurl { inherit (asset) url hash; };

  binsOf = row: row.bin or { ${row.mainProgram} = row.mainProgram; };

  cli =
    row:
    let
      unpacked = row.source.unpack or false;
      raw = row.raw or false;
      dir = if unpacked then ''"$src"'' else ".";
    in
    {
      nativeBuildInputs =
        lib.optional (row ? completion || row ? man) prev.installShellFiles
        ++ lib.optional (row ? completion) prev.writableTmpDirAsHomeHook
        ++ lib.optional (!unpacked && lib.hasSuffix ".zip" row.source.asset or "") prev.unzip;
      install =
        lib.concatMapAttrsStringSep "\n" (
          bin: path: ''install -Dm755 ${if raw then ''"$src"'' else "${dir}/${path}"} "$out/bin/${bin}"''
        ) (binsOf row)
        + lib.concatMapStrings (page: "\ninstallManPage ${dir}/${page}") row.man or [ ];
    }
    // lib.optionalAttrs (!unpacked && !raw) {
      dontUnpack = false;
      sourceRoot = ".";
    }
    // lib.optionalAttrs (row ? completion) {
      postFixup =
        let
          generate =
            shell:
            ''<("$out/bin/${row.mainProgram}" ${lib.replaceStrings [ "{shell}" ] [ shell ] row.completion})'';
        in
        ''
          installShellCompletion --cmd ${row.mainProgram} \
            --bash ${generate "bash"} --fish ${generate "fish"} --zsh ${generate "zsh"}
        '';
    };

  bundle =
    name: row:
    let
      root = "$out/opt/${name}";
      env = row.bundle.env or [ ];
    in
    {
      nativeBuildInputs = [ prev.makeBinaryWrapper ];
      buildInputs = lib.optional isLinux prev.zlib;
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
      passthru.runtimeEnvAt = profile: lib.genAttrs env (_: "${profile}/opt/${name}");
    }
    // lib.optionalAttrs isLinux { autoPatchelfIgnoreMissingDeps = [ "*" ]; };

  # --- [RECIPES] ------------------------------------------------------------------------
  recipes = {
    awscli2 = {
      nativeBuildInputs = [
        prev.xar
        prev.cpio
      ];
      install = ''
        xar -xf "$src"
        mkdir -p "$out/bin" "$out/lib"
        gzip -dc aws-cli.pkg/Payload | cpio -idm --quiet -D "$out/lib"
        ln -s -t "$out/bin" "$out"/lib/aws-cli/{aws,aws_completer}
      '';
    };
    bottom = {
      nativeBuildInputs = [ prev.installShellFiles ];
      dontUnpack = false;
      sourceRoot = ".";
      install = ''
        install -Dm755 -t "$out/bin" btm
        installShellCompletion --cmd btm --bash completion/btm.bash --fish completion/btm.fish --zsh completion/_btm
      '';
    };
    chrome-devtools-mcp = {
      nativeBuildInputs = [ prev.makeBinaryWrapper ];
      install = ''
        mkdir -p "$out/libexec/chrome-devtools-mcp"
        tar -xzf "$src" -C "$out/libexec/chrome-devtools-mcp" --strip-components=1
        for cmd in chrome-devtools chrome-devtools-mcp; do
          makeBinaryWrapper ${lib.getExe prev.nodejs_latest} "$out/bin/$cmd" \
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
          prev.stdenv.cc.cc.lib
          prev.icu
          prev.openssl
          prev.zlib
          prev.curl
          prev.libuuid
          prev.libunwind
          prev.pam
        ];
      in
      {
        nativeBuildInputs = [
          prev.makeBinaryWrapper
          prev.unzip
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
                prev.fetchurl { inherit (module) url hash; }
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
      };
    sqlean.install = ''install -Dm644 -t "$out/lib" "$src"/*${prev.stdenv.hostPlatform.extensions.sharedLibrary}'';
    utiluti = {
      nativeBuildInputs = [
        prev.xar
        prev.pbzx
        prev.cpio
      ];
      install = ''
        xar -xf "$src"
        pbzx -n utiluti.pkg/Payload | cpio -idm --quiet
        install -Dm755 -t "$out/bin" usr/local/bin/utiluti
        install -Dm644 -t "$out/share/man/man1" usr/local/share/man/man1/utiluti.1
      '';
    };
    verapdf = {
      nativeBuildInputs = [ prev.makeShellWrapper ];
      install = ''
        install -Dm644 "$src" "$out/share/verapdf/verapdf.jar"
        makeShellWrapper ${lib.getExe prev.temurin-jre-bin-27} "$out/bin/verapdf" \
          --run 'home=''${XDG_CONFIG_HOME:-$HOME/.config}/verapdf; mkdir -p "$home"' \
          --add-flags '-Dapp.home="$home" -jar '"$out/share/verapdf/verapdf.jar"
      '';
    };
  };

  # --- [RELEASES] -----------------------------------------------------------------------
  mkBinaryRelease =
    name: row:
    let
      native = row ? assets;
      recipe = recipes.${name} or (if row ? bundle then bundle name row else cli row);
    in
    prev.stdenvNoCC.mkDerivation (
      {
        pname = name;
        inherit (row) version;
        src = lib.mapNullable (fetch row) (if native then row.assets.${system} or null else row);
        dontUnpack = true;
        dontConfigure = true;
        dontBuild = true;
        strictDeps = true;
        meta = {
          inherit (row) description homepage;
          license = lib.licenses.${row.license};
          platforms = if native then lib.attrNames row.assets else lib.platforms.unix;
          sourceProvenance = map (type: lib.sourceTypes.${type}) (
            row.sourceProvenance or (lib.optional native "binaryNativeCode")
          );
        }
        // lib.optionalAttrs (row.mainProgram != null) { inherit (row) mainProgram; };
      }
      // removeAttrs recipe [ "install" ]
      // {
        nativeBuildInputs =
          lib.optional (isLinux && native) prev.autoPatchelfHook ++ recipe.nativeBuildInputs or [ ];
        buildInputs = lib.optional (isLinux && native) prev.stdenv.cc.cc.lib ++ recipe.buildInputs or [ ];
        installPhase = ''
          runHook preInstall
          ${recipe.install}
          runHook postInstall
        '';
      }
    );
in
{
  local = lib.makeScope prev.newScope (
    self:
    lib.mapAttrs mkBinaryRelease manifest.packages
    // lib.filesystem.packagesFromDirectoryRecursive {
      callPackage = self.newScope { inherit mkPackageOverride; };
      directory = ../../packages;
    }
  );
}
