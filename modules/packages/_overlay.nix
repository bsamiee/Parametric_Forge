flakeInputs@{
  fleetPackages ? (_: _: { }),
  packageManifest ? null,
  ...
}:
final: prev:
let
  inherit (prev) lib;
  inherit (final.stdenv) buildPlatform hostPlatform;
  inherit (hostPlatform) isDarwin isLinux system;
  bp = final.buildPackages;
  manifest = lib.defaultTo (import ./_manifest.nix { inherit lib; }) packageManifest;

  # --- [RUST_TOOLING] -------------------------------------------------------------------

  ideComponents = [
    "rust-analyzer"
    "rust-src"
    "rustfmt"
    "rust-docs"
    "rust-docs-json"
  ];
  mkBuildToolchain =
    p: spec:
    let
      rb = flakeInputs.rust-overlay.lib.mkRustBin { } p;
    in
    rb.fromRustupToolchain (
      spec
      // {
        profile = "minimal";
        components = lib.subtractLists ideComponents (spec.components or [ ]);
      }
    );
  craneBase = (flakeInputs.crane.mkLib final).overrideScope (
    this: _: {
      writeTOML = this.writeTOMLViaRemarshal;
    }
  );
  mkCrate =
    {
      root,
      toolchain ? null,
      cargo ? { },
      deps ? { },
      test ? { },
      package,
    }:
    let
      crate = (lib.importTOML (root + "/Cargo.toml")).package;
      crane = lib.defaultTo craneBase (
        lib.mapNullable (spec: craneBase.overrideToolchain (p: mkBuildToolchain p spec)) toolchain
      );
      tests = lib.fileset.maybeMissing (root + "/tests");
      sourceTree = crane.fileset.commonCargoSources root;
      toSource = fileset: lib.fileset.toSource { inherit root fileset; };
      sources = lib.fileset.difference sourceTree tests;
      src = toSource sources;
      cargoVendorDir = crane.vendorCargoDeps { inherit src; };
      build = cargo // {
        pname = crate.name;
        inherit (crate) version;
        inherit src cargoVendorDir;
        strictDeps = true;
        # Keep dependency fingerprints stable between builds, Clippy and tests.
        CARGO_BUILD_RUSTFLAGS = "--remap-path-prefix=${cargoVendorDir}=/vendor";
      };
      cargoArtifacts = crane.buildDepsOnly (build // deps);
      check = build // {
        inherit cargoArtifacts;
        src = toSource (lib.fileset.union sources tests);
        doInstallCargoArtifacts = false;
      };
    in
    crane.buildPackage (
      build
      // package
      // {
        inherit cargoArtifacts;
        doCheck = false;
        passthru = (package.passthru or { }) // {
          inherit cargoArtifacts;
          tests = (package.passthru.tests or { }) // {
            clippy = crane.cargoClippy (check // { cargoClippyExtraArgs = "--all-targets -- -D warnings"; });
            test = crane.cargoTest (check // test);
          };
        };
        meta = {
          license = lib.getLicenseFromSpdxId crate.license;
        }
        // (package.meta or { });
      }
    );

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

  sdkDir = sdk: "/share/dotnet/sdk/${sdk.version}";
  inherit (final.dotnetCorePackages) sdk_10_0-bin runtime_10_0-bin;
  combinedSdk = final.dotnetCorePackages.combinePackages [
    final.dotnetCorePackages.sdk_11_0-bin
    sdk_10_0-bin
  ];
  # The CLI and MSBuild locate the muxer relative to the real entry assembly.
  dotnetSdk = combinedSdk.override {
    buildEnv =
      args:
      final.buildEnv (
        args
        // {
          pathsToLink = args.pathsToLink ++ map sdkDir args.paths;
          postBuild =
            args.postBuild
            + lib.concatMapStrings (sdk: ''
              cp --remove-destination ${sdk}${sdkDir sdk}/{dotnet,MSBuild}.dll "$out${sdkDir sdk}/"
            '') args.paths;
        }
      );
  };
  # Safe because all local consumers set useDotnetFromEnv = false (static flags only in dotnet-hook.sh:262-282)
  mkDotnetModule = final.buildDotnetModule.override {
    makeWrapper = bp.makeBinaryWrapper;
  };
  mkDotnetGlobalTool = final.buildDotnetGlobalTool.override {
    buildDotnetModule = mkDotnetModule;
  };
  mkDotnetTool =
    pname: row:
    let
      runtimeOnly = row.runtimeOnly or false;
    in
    (mkDotnetGlobalTool {
      inherit pname;
      inherit (row) nugetName version;
      nugetHash = row.hash;
      dotnet-sdk = if runtimeOnly then sdk_10_0-bin else dotnetSdk;
      dotnet-runtime = if runtimeOnly then runtime_10_0-bin else dotnetSdk;
    }).overrideAttrs
      (old: {
        useDotnetFromEnv = false;
        passthru = removeAttrs (old.passthru or { }) [ "updateScript" ];
      });
  dotnetTools = lib.mapAttrs mkDotnetTool manifest.tools.dotnet;

  # Darwin sandbox omits /usr/share/icu; run .NET version checks in invariant mode during check only
  darwinDotnetCheck = lib.optionalAttrs isDarwin {
    versionCheckKeepEnvironment = "HOME DOTNET_SYSTEM_GLOBALIZATION_INVARIANT";
    preInstallCheck = "export DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=1";
  };

  # --- [BUILDERS] -----------------------------------------------------------------------

  binsOf = row: row.bin or { ${row.mainProgram} = row.mainProgram; };

  cli =
    row:
    let
      unpacked = row.source.unpack or false;
      raw = row.raw or false;
      canComplete = row ? completion && buildPlatform.canExecute hostPlatform;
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
        ++ lib.optional canComplete bp.writableTmpDirAsHomeHook;
      install = lib.concatStringsSep "\n" (
        lib.mapAttrsToList (
          bin: path: ''install -Dm755 ${if raw then ''"$src"'' else "${dir}/${path}"} "$out/bin/${bin}"''
        ) (binsOf row)
        ++ map (page: "installManPage ${dir}/${page}") row.man or [ ]
      );
    }
    // lib.optionalAttrs canComplete {
      # Linux release binaries can run only after autoPatchelfHook has fixed their interpreter.
      postPhases = [ "completionPhase" ];
      completionPhase = "installShellCompletion --cmd ${row.mainProgram} ${complete "bash"} ${complete "fish"} ${complete "zsh"}";
    }
    // lib.optionalAttrs (!unpacked && !raw) { sourceRoot = "."; };

  zlibCli = row: cli row // { buildInputs = lib.optional isLinux final.zlib; };

  bundle =
    row:
    let
      root = "$out/opt/${row.pname}";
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

  jar = row: { install = ''install -Dm644 "$src" "$out/share/java/${row.pname}.jar"''; };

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
      sourceRoot = ".";
      install = ''
        install -Dm755 -t "$out/bin" btm
        installShellCompletion --cmd btm --bash completion/btm.bash --fish completion/btm.fish --zsh completion/_btm
      '';
    };
    cargo-dylint = zlibCli;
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
    dncdbg = {
      nativeBuildInputs = [ bp.makeBinaryWrapper ];
      sourceRoot = "dncdbg";
      install = ''
        install -Dm755 -t "$out/libexec" dncdbg
        install -Dm644 -t "$out/libexec" libdbgshim${hostPlatform.extensions.sharedLibrary}
        makeBinaryWrapper "$out/libexec/dncdbg" "$out/bin/dncdbg"
      '';
    };
    fontspector =
      row:
      cli row
      // {
        buildInputs = lib.optionals isLinux [
          final.openssl
          final.zlib
        ];
      };
    pandoc.install = ''
      cp -a "$src/." "$out"
      chmod -R u+w "$out"
    '';
    pkl = zlibCli;
    pnpm_12 =
      row:
      bundle row
      // {
        # fetchPnpmDeps uses npm from this build-side Node to normalize the store.
        passthru.nodejs-slim = bp.nodejs-slim_26;
      };
    powershell =
      row:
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
          ) row.modules}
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
    single-file-cli =
      row:
      cli row
      // {
        # The Deno-compiled executable carries its module data alongside the runtime.
        dontStrip = true;
        dontPatchELF = true;
      };
    sqlean.install = ''install -Dm644 -t "$out/lib" "$src"/*${hostPlatform.extensions.sharedLibrary}'';
    ty =
      row:
      cli row
      // {
        # GNU strip corrupts the upstream Linux release before completion generation.
        dontStrip = isLinux;
      };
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
      sourceRoot = ".";
      # The .NET single-file payload follows the executable.
      dontStrip = true;
      install = ''
        install -Dm755 yak "$out/libexec/yak"
        makeBinaryWrapper "$out/libexec/yak" "$out/bin/yak" \
          --set DOTNET_ROOT "${runtime_10_0-bin}/share/dotnet"
      '';
    }
    // darwinDotnetCheck;
    blender-daily-linux =
      row:
      bundle row
      // {
        buildInputs = with final; [
          zlib
          alsa-lib
          level-zero
          libdrm
          libglvnd
          libice
          libjack2
          libpulseaudio
          libsm
          libuuid
          libx11
          libxcursor
          libxext
          libxfixes
          libxi
          libxkbcommon
          libxrandr
          libxrender
          libxt
          ncurses
          udev
        ];
        # SDL probes PowerVR and Steam. Open Image Denoise loads HIP and CUDA on demand.
        autoPatchelfIgnoreMissingDeps = [
          "libGLES_CM.so.1"
          "libamdhip64.so.7"
          "libcuda.so.1"
          "libsteam_api.so"
        ];
        passthru.buildHash = lib.last (lib.splitString "." row.version);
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
    pname: row:
    let
      native = row ? assets;
      asset = if native then row.assets.${system} or null else row;
      defaultRecipe =
        if row.jar or false then
          jar
        else if row ? bundle then
          bundle
        else
          cli;
      recipe = lib.toFunction (recipes.${pname} or defaultRecipe) (row // { inherit pname; });
      unpack = recipe ? sourceRoot;
      checkArg = row.versionCheckArg or null;
      enableCheck = (row.versionCheck or true) && row.mainProgram != null;
    in
    final.stdenvNoCC.mkDerivation (
      removeAttrs recipe [
        "install"
        "preInstallCheck"
        "versionCheckKeepEnvironment"
      ]
      // {
        inherit pname;
        inherit (row) version;
        src = lib.mapNullable (
          { url, hash, ... }:
          if row.source.unpack or false then
            final.fetchzip (
              {
                inherit url hash;
              }
              // lib.optionalAttrs (row.source ? stripRoot) {
                inherit (row.source) stripRoot;
              }
            )
          else
            final.fetchurl { inherit url hash; }
        ) asset;
        nativeBuildInputs =
          lib.optional (isLinux && native) bp.autoPatchelfHook
          ++ (recipe.nativeBuildInputs or [ ])
          ++ lib.optional (unpack && lib.hasSuffix ".zip" (asset.url or "")) bp.unzip;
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
        dontUnpack = !unpack;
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
        if builtins.isList checkArg then
          {
            versionCheckProgram = bp.writeShellScript "${pname}-version-check" ''
              exec "$1" ${lib.escapeShellArgs checkArg}
            '';
            versionCheckProgramArg = "${placeholder "out"}/bin/${row.mainProgram}";
          }
        else
          { versionCheckProgramArg = checkArg; }
      )
    );
  binaryReleases = lib.mapAttrs mkBinaryRelease manifest.packages;
in
{

  # --- [LOCAL_PACKAGES] -----------------------------------------------------------------

  local =
    if !(prev ? makeScopeWithSplicing') then
      { }
    else
      prev.makeScopeWithSplicing' {
        otherSplices = final.generateSplicesForMkScope "local";
        f =
          self:
          let
            callRecipe = self.newScope {
              # Keep the compiler driver for Cocoa and Virtualization.framework.
              swiftForBuild = bp.swift.override {
                enableRepl = false;
                enableSourceKitLSP = false;
              };
              inherit mkCrate mkDotnetModule mkPackageOverride;
              inherit (manifest) pins;
              inherit (flakeInputs) pyproject-nix uv2nix;
            };
          in
          binaryReleases
          // dotnetTools
          // {
            docker-client = self.docker.override { clientOnly = true; };
            dotnet-sdk = dotnetSdk;
            mpv = final.mpv.override { inherit (self) mpv-unwrapped yt-dlp; };
          }
          // lib.mapAttrsRecursive (_: path: callRecipe path { }) manifest.recipes
          // fleetPackages final prev;
      };
}
