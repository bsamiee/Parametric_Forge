flakeInputs: final: prev:
let
  inherit (prev) lib;
  inherit (final.stdenv.hostPlatform) isDarwin isLinux system;
  bp = final.buildPackages;
  manifest = import ./_manifest.nix { inherit lib; };

  # --- [RUST_TOOLING] -------------------------------------------------------------------

  rustBin = flakeInputs.rust-overlay.lib.mkRustBin { } bp;
  ideComponents = [
    "rust-analyzer"
    "rust-src"
    "rustfmt"
    "rust-docs"
    "rust-docs-json"
  ];
  parseToolchainSpec =
    spec:
    if builtins.isPath spec then
      let
        content = builtins.readFile spec;
        legacy = builtins.match "([^\r\n]+)\r?\n?" content;
      in
      if legacy != null then { channel = builtins.head legacy; } else (fromTOML content).toolchain
    else
      spec;
  mkBuildToolchain =
    p: spec:
    let
      rb = flakeInputs.rust-overlay.lib.mkRustBin { } p;
      parsed = parseToolchainSpec spec;
      profile = parsed.profile or "default";
      components =
        lib.subtractLists ideComponents (parsed.components or [ ])
        ++ lib.optional (profile == "default" && !lib.elem "clippy" (parsed.components or [ ])) "clippy";
    in
    rb.fromRustupToolchain (
      parsed
      // {
        profile = "minimal";
        inherit components;
      }
    );
  craneBase = (flakeInputs.crane.mkLib final).overrideScope (
    _final: _prev: {
      writeTOML = (bp.formats.toml { }).generate;
    }
  );
  mkCraneLib = toolchainSpec: craneBase.overrideToolchain (p: mkBuildToolchain p toolchainSpec);

  # --- [OVERRIDES] ----------------------------------------------------------------------

  mkPackageOverride =
    base: override:
    base.overrideAttrs (
      finalAttrs: prevAttrs:
      let
        attrs = if builtins.isFunction override then override finalAttrs prevAttrs else override;
        autoTripwire = lib.optionalAttrs (attrs ? version && base ? version) {
          tripwire = {
            stillNeeded = lib.versionOlder base.version finalAttrs.version;
            reason = "nixpkgs ${base.pname or finalAttrs.pname} reached ${base.version} (local pins ${finalAttrs.version})";
          };
        };
      in
      attrs
      // {
        doCheck = attrs.doCheck or false;
        doInstallCheck = attrs.doInstallCheck or false;
        passthru =
          removeAttrs (prevAttrs.passthru or { }) [ "updateScript" ]
          // autoTripwire
          // lib.optionalAttrs (attrs ? src) { nixUpdate = [ ]; }
          // (attrs.passthru or { });
      }
    );

  # --- [DOTNET] -------------------------------------------------------------------------

  dotnetSdk = final.dotnetCorePackages.combinePackages [
    final.dotnetCorePackages.sdk_11_0-bin
    final.dotnetCorePackages.sdk_10_0-bin
  ];
  # Safe because all local consumers set useDotnetFromEnv = false (static flags only in dotnet-hook.sh:262-282)
  mkDotnetModule = final.buildDotnetModule.override {
    makeWrapper = bp.makeBinaryWrapper;
  };
  mkDotnetGlobalTool = final.buildDotnetGlobalTool.override {
    buildDotnetModule = mkDotnetModule;
  };
  mkDotnetTool =
    package: row:
    (mkDotnetGlobalTool {
      pname = builtins.head row.commands;
      inherit (row) version;
      nugetName = package;
      nugetHash = row.hash;
      executables = row.commands;
      dotnet-sdk = dotnetSdk;
      dotnet-runtime = dotnetSdk;
    }).overrideAttrs
      (old: {
        useDotnetFromEnv = false;
        passthru = removeAttrs (old.passthru or { }) [ "updateScript" ];
      });
  dotnetTools = lib.mapAttrs' (
    package: row: lib.nameValuePair (builtins.head row.commands) (mkDotnetTool package row)
  ) manifest.tools.dotnet;

  # Darwin sandbox omits /usr/share/icu; run .NET version checks in invariant mode during check only
  darwinDotnetCheck = lib.optionalAttrs isDarwin {
    versionCheckKeepEnvironment = "HOME DOTNET_SYSTEM_GLOBALIZATION_INVARIANT";
    preInstallCheck = "export DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=1";
  };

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
      canComplete = row ? completion && final.stdenv.buildPlatform.canExecute final.stdenv.hostPlatform;
      dir = if unpacked then ''"$src"'' else ".";
      complete =
        shell:
        ''--${shell} <("$out/bin/${row.mainProgram}" ${
          lib.replaceStrings [ "{shell}" ] [ shell ] row.completion
        })'';
    in
    {
      nativeBuildInputs =
        lib.optional (canComplete || row ? man) bp.installShellFiles
        ++ lib.optional canComplete bp.writableTmpDirAsHomeHook
        ++ lib.optional (!unpacked && lib.hasSuffix ".zip" row.source.asset or "") bp.unzip;
      install = lib.concatStringsSep "\n" (
        lib.mapAttrsToList (
          bin: path: ''install -Dm755 ${if raw then ''"$src"'' else "${dir}/${path}"} "$out/bin/${bin}"''
        ) (binsOf row)
        ++ map (page: "installManPage ${dir}/${page}") row.man or [ ]
        ++ lib.optional canComplete "installShellCompletion --cmd ${row.mainProgram} ${complete "bash"} ${complete "fish"} ${complete "zsh"}"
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
      nativeBuildInputs = [ bp.makeBinaryWrapper ];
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

  # --- [RECIPES] ------------------------------------------------------------------------

  recipes = {
    awscli2 = {
      nativeBuildInputs = [
        bp.xar
        bp.cpio
      ];
      install = ''
        xar -xf "$src"
        mkdir -p "$out/bin" "$out/lib"
        gzip -dc aws-cli.pkg/Payload | cpio -idm --quiet -D "$out/lib"
        ln -s -t "$out/bin" "$out"/lib/aws-cli/{aws,aws_completer}
      '';
    };
    bottom = {
      nativeBuildInputs = [ bp.installShellFiles ];
      dontUnpack = false;
      sourceRoot = ".";
      install = ''
        install -Dm755 -t "$out/bin" btm
        installShellCompletion --cmd btm --bash completion/btm.bash --fish completion/btm.fish --zsh completion/_btm
      '';
    };
    chrome-devtools-mcp = {
      nativeBuildInputs = [ bp.makeBinaryWrapper ];
      install = ''
        mkdir -p "$out/libexec/chrome-devtools-mcp"
        tar -xzf "$src" -C "$out/libexec/chrome-devtools-mcp" --strip-components=1
        for cmd in chrome-devtools chrome-devtools-mcp; do
          makeBinaryWrapper ${lib.getExe final.nodejs_27} "$out/bin/$cmd" \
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
          bp.makeBinaryWrapper
          bp.unzip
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
          ${lib.optionalString isLinux ''find "$out/share/powershell/Modules" -name libmsalruntime.so -delete''}
        '';
      }
      // lib.optionalAttrs isLinux {
        # MSAL's Linux broker links WebKitGTK and a D-Bus desktop session, and MSAL signs in through the browser or device code without it
        autoPatchelfIgnoreMissingDeps = [
          "liblttng-ust.so.0"
          "liblttng-ust.so.1"
        ];
      }
      // darwinDotnetCheck;
    sqlean.install = ''install -Dm644 -t "$out/lib" "$src"/*${final.stdenv.hostPlatform.extensions.sharedLibrary}'';
    utiluti = {
      nativeBuildInputs = [
        bp.xar
        bp.pbzx
        bp.cpio
      ];
      install = ''
        xar -xf "$src"
        pbzx -n utiluti.pkg/Payload | cpio -idm --quiet
        install -Dm755 -t "$out/bin" usr/local/bin/utiluti
        install -Dm644 -t "$out/share/man/man1" usr/local/share/man/man1/utiluti.1
      '';
    };
    verapdf = {
      nativeBuildInputs = [ bp.makeShellWrapper ];
      install = ''
        install -Dm644 "$src" "$out/share/verapdf/verapdf.jar"
        makeShellWrapper ${lib.getExe final.temurin-jre-bin-27} "$out/bin/verapdf" \
          --run 'home=''${XDG_CONFIG_HOME:-$HOME/.config}/verapdf; ${lib.getExe' final.coreutils "mkdir"} -p "$home"' \
          --add-flags '-Dapp.home="$home" -jar '"$out/share/verapdf/verapdf.jar"
      '';
    };
    yak = {
      nativeBuildInputs = [ bp.makeBinaryWrapper ];
      install = ''
        install -Dm755 "$src" "$out/libexec/yak/yak"
        makeBinaryWrapper "$out/libexec/yak/yak" "$out/bin/yak" \
          --set DOTNET_ROOT "${dotnetSdk}/share/dotnet"
      '';
    }
    // darwinDotnetCheck;
    blender-daily-linux = bundle "blender-daily-linux" manifest.packages.blender-daily-linux // {
      passthru.buildHash = lib.last (lib.splitString "." manifest.packages.blender-daily-linux.version);
    };
    codelldb = {
      nativeBuildInputs = [
        bp.unzip
        bp.makeBinaryWrapper
      ];
      install = ''
        mkdir -p "$out/opt/codelldb"
        unzip -q "$src" -d "$out/opt/codelldb"
        makeBinaryWrapper "$out/opt/codelldb/extension/adapter/codelldb" "$out/bin/codelldb"
      '';
    }
    // lib.optionalAttrs isLinux { autoPatchelfIgnoreMissingDeps = [ "*" ]; };
    rhino-sdk-cpp.install = ''cp -a "$src/." "$out"'';
  };

  # --- [RELEASES] -----------------------------------------------------------------------

  mkBinaryRelease =
    name: row:
    let
      native = row ? assets;
      recipe =
        recipes.${name} or (
          if row.jar or false then
            jar name
          else if row ? bundle then
            bundle name row
          else
            cli row
        );
      checkArg = row.versionCheckArg or null;
      multiCheckArg = builtins.isList checkArg;
      enableCheck = (row.versionCheck or true) && row.mainProgram != null;
    in
    final.stdenvNoCC.mkDerivation (
      removeAttrs recipe [
        "install"
        "preInstallCheck"
        "versionCheckKeepEnvironment"
      ]
      // {
        pname = name;
        inherit (row) version;
        src = lib.mapNullable (fetch row) (if native then row.assets.${system} or null else row);
        nativeBuildInputs =
          lib.optional (isLinux && native) bp.autoPatchelfHook ++ recipe.nativeBuildInputs or [ ];
        buildInputs = lib.optional (isLinux && native) final.stdenv.cc.cc.lib ++ recipe.buildInputs or [ ];
        strictDeps = true;
        # make-derivation gates doInstallCheck on canExecuteHostOnBuild; versionCheckHook runs under env --ignore-environment --chdir=/
        doInstallCheck = enableCheck;
        nativeInstallCheckInputs = lib.optionals enableCheck [
          bp.versionCheckHook
          bp.writableTmpDirAsHomeHook
        ];
        versionCheckKeepEnvironment =
          recipe.versionCheckKeepEnvironment or row.versionCheckKeepEnvironment or "HOME";
        dontUnpack = recipe.dontUnpack or true;
        dontConfigure = true;
        dontBuild = true;
        installPhase = ''
          runHook preInstall
          ${recipe.install}
          runHook postInstall
        '';
      }
      // lib.optionalAttrs (enableCheck && recipe ? preInstallCheck) {
        inherit (recipe) preInstallCheck;
      }
      // {
        meta = {
          inherit (row) description homepage;
          license = map (l: lib.licenses.${l}) (lib.toList row.license);
          platforms = if native then lib.attrNames row.assets else lib.platforms.unix;
          sourceProvenance = map (t: lib.sourceTypes.${t}) (
            row.sourceProvenance or (lib.optional native "binaryNativeCode")
          );
        }
        // lib.optionalAttrs (row.mainProgram != null) { inherit (row) mainProgram; };
      }
      // lib.optionalAttrs (enableCheck && checkArg != null) (
        if multiCheckArg then
          {
            versionCheckProgram = bp.writeShellScript "${name}-version-check" ''
              exec "$1" ${lib.escapeShellArgs checkArg}
            '';
            versionCheckProgramArg = "${placeholder "out"}/bin/${row.mainProgram}";
          }
        else
          { versionCheckProgramArg = checkArg; }
      )
    );
in
{

  # --- [LOCAL_PACKAGES] -----------------------------------------------------------------

  local =
    if !(prev ? newScope) then
      { }
    else
      lib.makeScopeWithSplicing'
        {
          inherit (final) splicePackages;
          inherit (prev) newScope;
        }
        {
          otherSplices = final.generateSplicesForMkScope "local";
          f =
            self:
            lib.mapAttrs mkBinaryRelease manifest.packages
            // dotnetTools
            // {
              dotnet-sdk = dotnetSdk;
            }
            // lib.filesystem.packagesFromDirectoryRecursive {
              callPackage = self.newScope {
                craneLib = craneBase;
                inherit
                  mkCraneLib
                  mkDotnetModule
                  mkPackageOverride
                  rustBin
                  ;
                inherit (manifest) pins;
                inherit (flakeInputs)
                  pyproject-nix
                  uv2nix
                  ;
              };
              directory = ../../packages;
            };
        };
}
