flakeInputs@{ packageManifest, ... }:
final: prev:
let
  inherit (prev) lib;
  inherit (final.stdenv) buildPlatform hostPlatform;
  inherit (hostPlatform) isDarwin isLinux system;
  bp = final.buildPackages;
  manifest = packageManifest;
  # Release series with the highest nixpkgs number, prereleases included, so a new major arrives with the flake update
  newest =
    set: pattern:
    lib.attrNames set
    |> lib.concatMap (name: lib.defaultTo [ ] (builtins.match pattern name))
    |> map lib.toInt
    |> lib.foldl' lib.max 0
    |> toString;
  node = lib.genAttrs [ "nodejs" "nodejs-slim" ] (
    name: lib.addMetaAttrs { hydraPlatforms = [ ]; } final."${name}_${newest prev "nodejs_([0-9]+)"}"
  );
  # Newest CPython release in nixpkgs, so a new minor arrives with the flake update
  python =
    lib.filterAttrs (
      name: interpreter:
      builtins.match "python3[0-9]+" name != null && interpreter.sourceVersion.suffix == ""
    ) final.pythonInterpreters
    |> lib.attrValues
    |> lib.sort (a: b: lib.versionOlder a.version b.version)
    |> lib.last;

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
  # crane-utils compiles from source for each toolchain, while remarshal substitutes from the binary cache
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
      package,
    }:
    let
      crate = (lib.importTOML (root + "/Cargo.toml")).package;
      crane = lib.defaultTo craneBase (
        lib.mapNullable (spec: craneBase.overrideToolchain (p: mkBuildToolchain p spec)) toolchain
      );
      src = lib.fileset.toSource {
        inherit root;
        fileset = crane.fileset.commonCargoSources root;
      };
      cargoVendorDir = crane.vendorCargoDeps { inherit src; };
      build = cargo // {
        pname = crate.name;
        inherit (crate) version;
        inherit src cargoVendorDir;
        strictDeps = true;
        # Vendored source paths stay out of the binary and its runtime closure
        CARGO_BUILD_RUSTFLAGS = "--remap-path-prefix=${cargoVendorDir}=/vendor";
      };
    in
    crane.buildPackage (
      build
      // package
      // {
        cargoArtifacts = crane.buildDepsOnly (build // { doCheck = false; } // deps);
        doCheck = false;
      }
    );

  # --- [OVERRIDES] ----------------------------------------------------------------------

  mkPackageOverride =
    base: override:
    base.overrideAttrs (
      finalAttrs: prevAttrs:
      let
        attrs = lib.toExtension override finalAttrs prevAttrs;
      in
      attrs
      // {
        doCheck = attrs.doCheck or false;
        doInstallCheck = attrs.doInstallCheck or false;
        # Upstream update scripts target nixpkgs files, so a local source updates through nix-update
        passthru =
          removeAttrs (prevAttrs.passthru or { }) [ "updateScript" ]
          // lib.optionalAttrs (attrs ? src) { updateScript = final.nix-update-script { }; }
          // attrs.passthru or { };
      }
    );

  # --- [DOTNET] -------------------------------------------------------------------------

  sdkDir = sdk: "/share/dotnet/sdk/${sdk.version}";
  # WorkloadFileBasedInstall looks up userlocal by numeric feature band even for prerelease SDKs
  featureBand =
    { version, ... }:
    "${lib.versions.majorMinor version}.${
      toString (builtins.div (lib.toInt (lib.versions.patch version)) 100 * 100)
    }";
  inherit (final.dotnetCorePackages) sdk_10_0-bin runtime_10_0-bin;
  dailyPin = manifest.pins.dotnet-sdk;
  dailyMajor = lib.toInt (lib.versions.major dailyPin.version);
  # Pinned daily SDK in place of the nixpkgs release of its major, or of the newest release before nixpkgs carries that major, keeping its fixups and wrapper
  dailySdk =
    let
      release =
        final.dotnetCorePackages."sdk_${toString dailyMajor}_0-bin"
          or final.dotnetCorePackages."sdk_${newest prev.dotnetCorePackages "sdk_([0-9]+)_0-bin"}_0-bin";
      unwrapped = release.unwrapped.overrideAttrs {
        inherit (dailyPin) version;
        src = final.fetchurl dailyPin.assets.${system};
      };
    in
    release.overrideAttrs (prevAttrs: {
      inherit (dailyPin) version;
      src = unwrapped;
      passthru = prevAttrs.passthru // {
        inherit unwrapped;
      };
    });
  # Prior major's release serves global.json pins of that major and tools whose newest payload targets it without roll-forward
  combinedSdk = final.dotnetCorePackages.combinePackages (
    [ dailySdk ]
    ++ lib.unique [
      final.dotnetCorePackages."sdk_${toString (dailyMajor - 1)}_0-bin"
      sdk_10_0-bin
    ]
  );
  # The CLI, MSBuild and its native task host must resolve the same SDK root.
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
              cp --remove-destination ${sdk}${sdkDir sdk}/{dotnet.dll,MSBuild.dll,MSBuild} "$out${sdkDir sdk}/"
              install -D -m 444 /dev/null "$out/share/dotnet/metadata/workloads/${featureBand sdk}/userlocal"
            '') args.paths;
        }
      );
  };
  # Binary wrappers suffice because every local consumer sets useDotnetFromEnv = false
  dotnetModule = final.buildDotnetModule.override { makeWrapper = bp.makeBinaryWrapper; };
  # Sandbox builds keep MSBuild nodes, build servers and diagnostic sockets inside the launching process
  mkDotnetModule =
    args:
    (dotnetModule args).overrideAttrs (old: {
      dotnetFlags = [ "--disable-build-servers" ] ++ old.dotnetFlags;
      env = old.env or { } // {
        DOTNET_EnableDiagnostics = "0";
        MSBUILDUSESERVER = "0";
      };
    });
  mkDotnetGlobalTool = final.buildDotnetGlobalTool.override { buildDotnetModule = dotnetModule; };
  mkDotnetTool =
    pname: row:
    let
      runtimeOnly = row.runtimeOnly or false;
    in
    (mkDotnetGlobalTool {
      inherit pname;
      inherit (row) nugetName version;
      nugetHash = row.hash;
      dotnet-sdk =
        {
          true = sdk_10_0-bin;
          false = dotnetSdk;
        }
        .${lib.boolToString runtimeOnly};
      dotnet-runtime =
        {
          true = runtime_10_0-bin;
          false = dotnetSdk;
        }
        .${lib.boolToString runtimeOnly};
    }).overrideAttrs
      (old: {
        useDotnetFromEnv = false;
        passthru = removeAttrs (old.passthru or { }) [ "updateScript" ];
      });
  dotnetTools = lib.mapAttrs mkDotnetTool manifest.tools.dotnet;

  # Darwin sandbox omits /usr/share/icu, so .NET version checks run in invariant mode
  darwinDotnetCheck = lib.optionalAttrs isDarwin {
    DOTNET_SYSTEM_GLOBALIZATION_INVARIANT = 1;
    versionCheckKeepEnvironment = "HOME DOTNET_SYSTEM_GLOBALIZATION_INVARIANT";
  };

  # --- [BUILDERS] -----------------------------------------------------------------------

  binsOf = row: row.bin or { ${row.mainProgram} = row.mainProgram; };

  cli =
    row:
    let
      canComplete = row ? completion && buildPlatform.canExecute hostPlatform;
      dir =
        {
          archive = ".";
          unpack = ''"$src"'';
        }
        .${row.layout} or null;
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
      install = lib.concatLines (
        lib.mapAttrsToList (
          bin: path:
          ''install -Dm755 ${
            lib.defaultTo ''"$src"'' (lib.mapNullable (root: "${root}/${path}") dir)
          } "$out/bin/${bin}"''
        ) (binsOf row)
        ++ map (page: "installManPage ${dir}/${page}") row.man or [ ]
      );
    }
    // lib.optionalAttrs canComplete {
      # Linux release binaries run only after autoPatchelfHook fixes their interpreter
      postPhases = [ "completionPhase" ];
      completionPhase = "installShellCompletion --cmd ${row.mainProgram} ${complete "bash"} ${complete "fish"} ${complete "zsh"}";
    }
    // lib.optionalAttrs (row.layout == "archive") { sourceRoot = "."; };

  zlibCli = row: cli row // { buildInputs = lib.optional isLinux final.zlib; };

  bundle =
    row:
    let
      root = "$out/opt/${row.pname}";
      env = row.bundle.env or [ ];
      wrap = row.bundle.wrap or [ ];
    in
    {
      nativeBuildInputs = [ bp.makeBinaryWrapper ];
      # Linux libraries the bundle's executables and loadable modules link
      buildInputs = lib.optionals isLinux ([ final.zlib ] ++ row.bundle.libs or [ ]);
      install = ''
        shopt -s extglob
        mkdir -p "${root}"
        cp -a -t "${root}" "$src"/!(${lib.concatStringsSep "|" row.bundle.exclude or [ ]})
        chmod -R u+w "${root}"
        ${lib.concatMapAttrsStringSep "\n" (
          bin: target:
          ''makeBinaryWrapper "${root}/${target}" "$out/bin/${bin}" ${
            lib.concatMapStringsSep " " (var: ''--set ${var} "${root}"'') env
          } ${lib.escapeShellArgs wrap}''
        ) (binsOf row)}
      '';
    };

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
          makeBinaryWrapper ${lib.getExe node.nodejs-slim} "$out/bin/$cmd" \
            --set-default CHROME_DEVTOOLS_MCP_NO_UPDATE_CHECKS 1 \
            --add-flag "$out/libexec/chrome-devtools-mcp/out/Default/gen/src/bin/$cmd.js"
        done
      '';
    };
    curl-impersonate.install = ''install -Dm755 -t "$out/bin" "$src"/curl*'';
    extendscript-debug = {
      nativeBuildInputs = [ bp.unzip ];
      install = ''mkdir -p "$out/share" && unzip -q "$src" -d "$out/share/extendscript-debug"'';
    };
    dncdbg = {
      nativeBuildInputs = [ bp.makeBinaryWrapper ];
      sourceRoot = "dncdbg";
      install = ''
        install -Dm755 -t "$out/libexec" dncdbg
        install -Dm644 -t "$out/libexec" libdbgshim${hostPlatform.extensions.sharedLibrary}
        makeBinaryWrapper "$out/libexec/dncdbg" "$out/bin/dncdbg"
      '';
    };
    docker-buildx.install = ''
      install -Dm755 "$src" "$out/libexec/docker/cli-plugins/docker-buildx"
      mkdir -p "$out/bin"
      ln -s ../libexec/docker/cli-plugins/docker-buildx "$out/bin/docker-buildx"
    '';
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
    # Scene capture renders through EGL and GLES on an X11 or Wayland surface
    rive-cli =
      row:
      cli row
      // {
        buildInputs = lib.optionals isLinux [
          final.libglvnd
          final.libx11
          final.libxkbcommon
          final.wayland
          final.zlib
        ];
      };
    vl-convert = zlibCli;
    pnpm_12 =
      row:
      bundle row
      // {
        # fetchPnpmDeps builds its store normalizer with this Node, and the nixpkgs default substitutes that build from the binary cache
        passthru.nodejs-slim = bp.nodejs-slim;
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
        # Each gallery module unpacks to <Name>/<version>, the layout $PSHOME/Modules expects
        modules = lib.mapAttrs (
          name: module:
          let
            dir = "$out/${name}/${lib.head (lib.splitString "-" module.version)}";
          in
          bp.runCommandLocal "pwsh-${name}-${module.version}" { nativeBuildInputs = [ bp.unzip ]; } ''
            mkdir -p "${dir}"
            unzip -q ${
              final.fetchurl { inherit (module) url hash; }
            } -d "${dir}" -x "_rels/*" "package/*" "[[]Content_Types].xml" "*.nuspec"
          ''
        ) row.modules;
      in
      {
        nativeBuildInputs = [ bp.makeBinaryWrapper ];
        buildInputs = lib.optionals isLinux libs;
        dontStrip = true;
        psModules = lib.attrValues modules;
        # Consumers select modules, so lint and formatting carry PSScriptAnalyzer without the Microsoft 365 set
        passthru.withModules = select: final.local.powershell.overrideAttrs { psModules = select modules; };
        install = ''
          mkdir -p "$out/share/powershell"
          tar -xzf "$src" -C "$out/share/powershell"
          makeBinaryWrapper "$out/share/powershell/pwsh" "$out/bin/pwsh" \
            --set POWERSHELL_TELEMETRY_OPTOUT 1 \
            --set POWERSHELL_UPDATECHECK Off \
            --set DOTNET_CLI_TELEMETRY_OPTOUT 1 ${lib.optionalString isLinux "--prefix LD_LIBRARY_PATH : ${lib.makeLibraryPath libs}"}
          for module in $psModules; do cp -r --no-preserve=mode "$module/." "$out/share/powershell/Modules"; done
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
        # Deno-compiled executable carries its module data alongside the runtime
        dontStrip = true;
        dontPatchELF = true;
      };
    sqlean.install = ''install -Dm644 -t "$out/lib" "$src"/*${hostPlatform.extensions.sharedLibrary}'';
    # Toolchains folder holding the installer's bundle, the layout EXTERNAL_TOOLCHAINS_DIR names
    swift-toolchain =
      row:
      let
        sources = manifest.pins.swift-host-sources;
        # Host libraries rebuilt from the snapshot's patched sources, each with its folder under usr/lib/swift/host and its links
        rebuilt = {
          # Observation's generated withMutation rethrows an untyped closure, which UntypedThrows refuses in every @Observable class
          ObservationMacros = {
            folder = "plugins";
            links = [
              "SwiftSyntaxMacros"
              "SwiftSyntaxBuilder"
              "SwiftSyntax"
              "SwiftDiagnostics"
            ];
            rpaths = [ ];
          };
          # SourceKit expands macros from concurrent requests through one shared handler whose caches serve one message at a time
          SwiftInProcPluginServer = {
            folder = ".";
            links = [
              "SwiftCompilerPluginMessageHandling"
              "SwiftLibraryPluginProvider"
            ];
            rpaths = [ "@loader_path" ];
          };
        };
      in
      assert lib.assertMsg (
        sources.version == row.version
      ) "swift-host-sources pins ${sources.version}, swift-toolchain ${row.version}";
      {
        nativeBuildInputs = [
          bp.xar
          bp.cpio
          bp.xcbuild
          bp.jq
        ];
        # Fixup would rewrite the signed Mach-O files and scripts of the bundle
        dontFixup = true;
        install = ''
          bundle="$out/swift-${row.version}.xctoolchain"
          xar -xf "$src"
          mkdir -p "$bundle"
          gzip -dc ./*.pkg/Payload | cpio -idm --quiet -D "$bundle"
          # Xcode links package manifests in an empty environment, where the bundle's clang finds ld only beside itself
          printf '%s\n' '#!/bin/sh' 'exec "$(/usr/bin/xcrun --toolchain com.apple.dt.toolchain.XcodeDefault --find ld)" "$@"' > "$bundle/usr/bin/ld"
          chmod 555 "$bundle/usr/bin/ld"
          # Assertion builds of dsymutil verify each input's DWARF unasked and warn on base types its name index leaves out
          mv "$bundle/usr/bin/dsymutil" "$bundle/usr/bin/llvm-dsymutil"
          printf '%s\n' '#!/bin/sh' 'exec "''${0%/*}/llvm-dsymutil" --verify-dwarf=none "$@"' > "$bundle/usr/bin/dsymutil"
          chmod 555 "$bundle/usr/bin/dsymutil"
          host="$bundle/usr/lib/swift/host"
          ${lib.concatMapAttrsStringSep "\n" (
            file: asset: ''install -D -m 644 ${final.fetchurl asset} "$TMPDIR/host-sources/${file}"''
          ) sources.assets}
          patch -d "$TMPDIR/host-sources" -p1 -i ${./patches/swift-toolchain-host.patch}
          # Synchronization's Mutex sets the deployment floor
          ${lib.concatMapAttrsStringSep "\n" (module: library: ''
            "$bundle/usr/bin/swiftc" -sdk ${bp.apple-sdk_27.sdkroot} -target arm64-apple-macos15.0 -swift-version 5 -O \
              -module-cache-path "$TMPDIR/module-cache" -ld-path=${bp.ld64}/bin/ld \
              -parse-as-library -emit-library -module-name ${module} -I "$host" -L "$host" \
              ${lib.concatMapStringsSep " " (link: "-l${link}") library.links} \
              ${lib.concatMapStringsSep " " (rpath: "-Xlinker -rpath -Xlinker ${rpath}") library.rpaths} \
              -Xlinker -install_name -Xlinker @rpath/lib${module}.dylib \
              "$TMPDIR/host-sources/${module}"/*.swift -o "$host/${library.folder}/lib${module}.dylib"
          '') rebuilt}
          # Bundle identifier TOOLCHAINS names, read from the bundle once
          plutil -extract CFBundleIdentifier json -o - "$bundle/Info.plist" | jq -jr . > "$out/bundle-id"
        '';
      };
    ty =
      row:
      cli row
      // {
        # GNU strip corrupts the upstream Linux release before completion generation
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
        makeShellWrapper ${lib.getExe final.local.jre} "$out/bin/verapdf" \
          --run 'home=''${XDG_CONFIG_HOME:-$HOME/.config}/verapdf; ${lib.getExe' final.coreutils "mkdir"} -p "$home"' \
          --add-flags '-Dapp.home="$home" -jar '"$out/share/verapdf/verapdf.jar"
      '';
    };
    yak = {
      nativeBuildInputs = [ bp.makeBinaryWrapper ];
      sourceRoot = ".";
      # .NET single-file payload follows the executable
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
      bundle (
        lib.recursiveUpdate row {
          # Mesa's CPU drivers follow any hardware driver, so Blender opens a GPU context on a machine without a GPU
          bundle.wrap = [
            "--suffix"
            "VK_ADD_DRIVER_FILES"
            ":"
            "${final.mesa}/share/vulkan/icd.d/lvp_icd.${hostPlatform.uname.processor}.json"
            "--set-default"
            "__EGL_VENDOR_LIBRARY_DIRS"
            "${final.libglvnd.driverLink}/share/glvnd/egl_vendor.d:${final.mesa}/share/glvnd/egl_vendor.d"
          ];
          bundle.libs = with final; [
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
        }
      )
      // {
        # The OpenGL backend opens libEGL.so.1 by name, which no linked library names as a dependency
        runtimeDependencies = [ final.libglvnd ];
        # SDL probes PowerVR and Steam, and Open Image Denoise loads HIP and CUDA on demand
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
      # Bundled LLDB links zlib on Linux
      buildInputs = lib.optional isLinux final.zlib;
    };
    # EnergyPlus API links X11, and the bundled Python standard library modules link their system libraries
    energyplus =
      row:
      bundle (
        lib.recursiveUpdate row {
          bundle.libs = with final; [
            bzip2
            fontconfig
            gdbm
            libffi
            libuuid
            libx11
            libxcrypt-legacy
            libxft
            libxscrnsaver
            ncurses
            openssl
            readline
            sqlite
            tcl
            xz
          ];
        }
      );
    # OCCT exchange and visualization libraries link libglvnd, and geometry serializers link SQLite
    ifcconvert =
      row:
      bundle (
        lib.recursiveUpdate row {
          bundle.libs = [
            final.libglvnd
            final.sqlite
          ];
        }
      );
    rhino-sdk-cpp =
      let
        inherit (manifest.pins) rhino-mac rhino-xcode;
        dmg = bp.fetchurl { inherit (rhino-mac) url hash; };
        project = bp.fetchzip { inherit (rhino-xcode) url hash; };
        major = lib.versions.major rhino-mac.version;
        # McNeel's three SDK frameworks plus the RhCommon bridge used by native drawing.
        stub = name: ''
          tapi stubify "Rhino ${major}.app/Contents/Frameworks/${name}.framework/Versions/A/${name}" -o "$out/lib/${name}.tbd"
        '';
      in
      {
        nativeBuildInputs = [
          bp.libtapi
          bp.msitools
          bp.undmg
        ];
        install = ''
          msiextract "$src" > /dev/null
          sdk="PFiles64/Rhino ${major} SDK"
          mkdir -p "$out/lib"
          cp -R "$sdk"/{inc,openNURBS,Version.h,rhino_wip.h,LICENSE.txt} ${project}/XCConfig "$out/"
          undmg ${dmg}
          ${lib.concatMapStrings stub [
            "RhCore"
            "OpenNURBS"
            "RhMaterialEditor"
            "RhCommon"
          ]}
        '';
      };
    # nuget.org carries McNeel's release candidates alone, so each package it publishes takes the assemblies the daily installs
    rhino-sdk-dotnet =
      { version, ... }:
      let
        package =
          id:
          let
            published = manifest.pins.${id};
          in
          ''
            unzip -q ${bp.fetchurl { inherit (published) url hash; }} -d ${id} -x .signature.p7s
            substituteInPlace ${id}/*.nuspec --replace-fail "${published.version}" "${version}-daily"
            for file in ${id}/{lib,ref}/*/*.{dll,xml}; do
              framework="$(basename "$(dirname "$file")")"
              runtime="''${runtimes[$framework]?no Rhino runtime folder holds this framework}"
              cp "$(find "$app"/Plug-ins/Grasshopper{,2/"$framework"} "$app/System/$runtime" "$app/System" \
                -maxdepth 1 -iname "$(basename "$file")" -print -quit)" "$file"
            done
            find ${id} -type f -exec chmod 644 {} + -exec touch -d "@$SOURCE_DATE_EPOCH" {} +
            (cd ${id} && find . -type f | sort | TZ=UTC zip -q -X -nw -@ "$out/${id}.${version}-daily.nupkg")
          '';
      in
      {
        nativeBuildInputs = [
          bp.cabextract
          bp.msitools
          bp.unzip
          bp.zip
        ];
        install = ''
          shopt -s nullglob
          cabextract -q -F a0 "$src"
          msiextract a0 > /dev/null
          app="PFiles64/Rhino ${lib.versions.major version}"
          declare -A runtimes=([net48]="" [net8.0]=netcore)
          mkdir "$out"
          ${lib.concatMapStrings package [
            "grasshopper"
            "grasshopper2"
            "rhinocommon"
          ]}
        '';
      };
  };

  # --- [RELEASES] -----------------------------------------------------------------------

  mkBinaryRelease =
    pname: row:
    let
      native = row ? assets;
      asset = (row.assets or { ${system} = row; }).${system} or null;
      layout = lib.findFirst (key: row.${key} or row.source.${key} or false) "archive" [
        "raw"
        "unpack"
      ];
      builders = { inherit bundle cli jar; };
      recipe = lib.toFunction (recipes.${pname} or builders.${
        lib.findFirst (key: row ? ${key}) "cli" [
          "jar"
          "bundle"
        ]
      }
      ) (row // { inherit layout pname; });
      unpack = recipe ? sourceRoot;
      fetch =
        {
          unpack = args: final.fetchzip (args // { stripRoot = row.source.stripRoot or true; });
        }
        .${layout} or final.fetchurl;
      enableCheck = (row.versionCheck or true) && row.mainProgram != null;
    in
    final.stdenvNoCC.mkDerivation (
      {
        versionCheckKeepEnvironment = "HOME";
      }
      // removeAttrs recipe [ "install" ]
      // {
        inherit pname;
        inherit (row) version;
        src = lib.mapNullable (
          { url, hash, ... }:
          fetch {
            inherit hash;
            urls = (row.mirrors or lib.singleton) url;
          }
        ) asset;
        nativeBuildInputs =
          lib.optional (isLinux && native) bp.autoPatchelfHook
          ++ recipe.nativeBuildInputs or [ ]
          ++ lib.optional (unpack && lib.hasSuffix ".zip" (asset.url or "")) bp.unzip;
        buildInputs = lib.optional (isLinux && native) final.stdenv.cc.cc.lib ++ recipe.buildInputs or [ ];
        strictDeps = true;
        # make-derivation gates doInstallCheck on canExecuteHostOnBuild; versionCheckHook runs under env --ignore-environment --chdir=/
        doInstallCheck = enableCheck;
        nativeInstallCheckInputs = lib.optionals enableCheck [
          bp.versionCheckHook
          bp.writableTmpDirAsHomeHook
        ];
        dontUnpack = !unpack;
        dontConfigure = true;
        dontBuild = true;
        installPhase = ''
          runHook preInstall
          ${recipe.install}
          runHook postInstall
        '';
        meta = {
          inherit (row) description homepage;
          platforms = lib.defaultTo lib.platforms.unix (lib.mapNullable lib.attrNames (row.assets or null));
          sourceProvenance = map (t: lib.sourceTypes.${t}) (
            row.sourceProvenance or (lib.optional native "binaryNativeCode")
          );
        }
        // lib.optionalAttrs (row.mainProgram != null) { inherit (row) mainProgram; }
        // lib.optionalAttrs (row ? hydraPlatforms) { inherit (row) hydraPlatforms; };
      }
      # versionCheckHook passes one argument, so an argument vector runs through a build-side script
      // lib.optionalAttrs (enableCheck && row ? versionCheckArg) {
        versionCheckProgram = bp.writeShellScript "${pname}-version-check" ''
          exec "$1" ${lib.escapeShellArgs (lib.toList row.versionCheckArg)}
        '';
        versionCheckProgramArg = "${placeholder "out"}/bin/${row.mainProgram}";
      }
    );
  binaryReleases = lib.mapAttrs mkBinaryRelease manifest.packages;
in
{

  # --- [LOCAL_PACKAGES] -----------------------------------------------------------------

  local = prev.makeScopeWithSplicing' {
    otherSplices = final.generateSplicesForMkScope "local";
    f =
      self:
      let
        mkPnpmTools =
          {
            root,
            hash,
            tools,
            meta,
            env ? { },
          }:
          let
            package = lib.importJSON (root + "/package.json");
            nodeExe = lib.getExe self.nodejs-slim;
            installFlags = [
              "--prod"
              "--offline"
              "--ignore-scripts"
              "--frozen-lockfile"
              "--config.prefer-symlinked-executables=true"
              "--os=${hostPlatform.node.platform}"
              "--cpu=${hostPlatform.node.arch}"
            ];
            rpath = lib.makeLibraryPath [ final.stdenv.cc.cc.lib ];
            rootDir = "$out/lib/${package.name}";
          in
          final.stdenvNoCC.mkDerivation (finalAttrs: {
            pname = package.name;
            inherit (package) version;
            __structuredAttrs = true;
            src = lib.fileset.toSource {
              inherit root;
              fileset = lib.fileset.unions [
                (root + "/package.json")
                (root + "/pnpm-lock.yaml")
                (root + "/pnpm-workspace.yaml")
              ];
            };
            pnpmDeps = final.fetchPnpmDeps {
              inherit (finalAttrs) pname version src;
              pnpm = bp.local.pnpm_12;
              fetcherVersion = 5;
              inherit hash;
            };
            strictDeps = true;
            nativeBuildInputs = [
              bp.makeBinaryWrapper
              bp.makeShellWrapper
              bp.local.pnpm_12
              bp.sqlite
              bp.zstd
            ]
            ++ lib.optional isLinux bp.patchelf;
            buildInputs = [ self.nodejs-slim ] ++ lib.optional isLinux final.stdenv.cc.cc.lib;
            env = env // {
              pnpm_config_pm_on_fail = "ignore";
              pnpm_config_trust_lockfile = "true";
              pnpm_config_reporter = "append-only";
              pnpm_config_package_import_method = "clone-or-copy";
              # The fixed-output hash of pnpmDeps already proves every store file
              pnpm_config_verify_store_integrity = "false";
              npm_config_arch = hostPlatform.node.arch;
              pnpm_config_arch = hostPlatform.node.arch;
              npm_config_platform = hostPlatform.node.platform;
              pnpm_config_platform = hostPlatform.node.platform;
            };
            dontConfigure = true;
            dontBuild = true;
            dontPatchShebangs = true;
            dontStrip = true;
            # pnpm links the tree through relative symlinks, so the stdenv hooks that fork per link to relativize and
            # resolve them give way to one find pass over the finished tree
            dontRewriteSymlinks = true;
            dontCheckForBrokenSymlinks = true;
            # audit-tmpdir reads ELF RPATHs through patchelf, a Linux-only check that walks every file on Darwin for nothing
            noAuditTmpdir = isDarwin;
            # Bypass pnpmConfigHook's unconditional patchShebangs across all of node_modules and autoPatchelfHook's full-tree walk
            installPhase = ''
              runHook preInstall
              store=$(mktemp -d)
              tar --zstd -xf "$pnpmDeps/pnpm-store.tar.zst" -C "$store"
              chmod -R u+w "$store"
              if [[ -f "$store/v11/index.db.sql" ]]; then
                sqlite3 "$store/v11/index.db" < "$store/v11/index.db.sql"
                rm -f "$store/v11/index.db.sql"
              fi
              export HOME=$(mktemp -d)
              pnpm install --store-dir "$store" ${lib.escapeShellArgs installFlags}
              rm -f node_modules/.modules.yaml node_modules/.pnpm-workspace-state-v1.json
              find node_modules -name '*.map' -type f -delete
              ${lib.optionalString isLinux ''
                find node_modules -name '*.node' -type f -exec sh -c '[ "$(head -c4 "$1")" = "$(printf "\177ELF")" ]' _ {} ';' \
                  -exec patchelf --add-rpath ${lib.escapeShellArg rpath} {} +
              ''}
              mkdir -p "${rootDir}" "$out/bin"
              cp package.json "${rootDir}/"
              mv node_modules "${rootDir}/"
              find "${rootDir}" -xtype l -printf 'broken symlink %p -> %l\n' -exec false {} +
              mapfile -t bin_targets < <(find "${rootDir}/node_modules/.bin" -mindepth 1 -maxdepth 1 -exec readlink -f {} + | sort -u)
              (( ''${#bin_targets[@]} )) && patchShebangs "''${bin_targets[@]}"
              ${lib.concatMapAttrsStringSep "" (
                name: tool:
                let
                  # XDG defaults expand at launch, which only a shell wrapper runs
                  wrapper =
                    {
                      true = "makeShellWrapper";
                      false = "makeBinaryWrapper";
                    }
                    .${lib.boolToString (tool ? xdg)};
                  options =
                    lib.optionals (tool ? xdg) [
                      "--run"
                      tool.xdg
                    ]
                    ++ lib.concatLists (
                      lib.mapAttrsToList (var: value: [
                        "--set-default"
                        var
                        value
                      ]) (tool.env or { })
                    )
                    ++ lib.concatMap (arg: [
                      "--add-flag"
                      arg
                    ]) (tool.args or [ ]);
                in
                lib.concatMapStrings (command: ''
                  test -x "${rootDir}/node_modules/.bin/${command}"
                  ${wrapper} ${nodeExe} "$out/bin/${command}" \
                    --add-flag "${rootDir}/node_modules/.bin/${command}" ${lib.escapeShellArgs options}
                '') (tool.commands or [ name ])
              ) tools}
              runHook postInstall
            '';
            inherit meta;
          });
        callRecipe = self.newScope {
          # Swift compiler driver for vzvm
          swiftForBuild = bp.swift.override {
            enableRepl = false;
            enableSourceKitLSP = false;
          };
          inherit
            mkCrate
            mkDotnetModule
            mkPackageOverride
            mkPnpmTools
            ;
          inherit (manifest) pins;
          inherit (flakeInputs) pyproject-nix uv2nix;
        };
      in
      binaryReleases
      // dotnetTools
      // node
      // {
        # Docker follows nixpkgs, with the local buildx release as its plugin
        docker = final.docker.override { inherit (self) docker-buildx; };
        docker-client = self.docker.override { clientOnly = true; };
        dotnet-sdk = dotnetSdk;
        # Java runtime shared by every local consumer
        jre = final."temurin-jre-bin-${newest prev "temurin-jre-bin-([0-9]+)"}";
        # Player resolving URLs through the local yt-dlp where this platform holds one, else the nixpkgs build
        mpv = final.mpv.override { yt-dlp = self.yt-dlp or final.yt-dlp; };
        # Composed view of the independently locked pnpm bundles for home-manager callers
        npm-tools = final.symlinkJoin {
          name = "npm-tools";
          paths = [
            self.npm-tools-headless
          ]
          ++ lib.optionals isDarwin [
            self.aio-cli
            self.mermaid-cli
            self.npm-tools-workstation
          ];
          meta.description = "Wrapped Node CLI tools composed from independent pnpm bundles";
        };
        inherit python;
      }
      # Darwin workstation recipes stay out of other platforms' scope, where consumers resolve the nixpkgs build
      // lib.mapAttrs (_: path: callRecipe path { }) (
        removeAttrs manifest.recipes (lib.optionals (!isDarwin) manifest.darwinOnlyPackages)
      );
  };

  # --- [PYTHON_PACKAGES] ----------------------------------------------------------------

  # nixpkgs builds and tests the package set of its default interpreter alone, so a newer CPython's set builds here from
  # source: its packages skip their upstream suites, whose test-only inputs (pandas, mypy, sphinx) would build with
  # every consumer and fail on interpreter changes the packages' next releases address
  pythonPackagesExtensions = prev.pythonPackagesExtensions ++ [
    (
      _pyFinal: pyPrev:
      let
        # Builders keep their functor arguments and their own override, which callers such as deepspeed use to swap stdenv
        skipChecks =
          build:
          build
          // {
            __functor = _: args: (build args).overridePythonAttrs { doCheck = false; };
            override = args: skipChecks (build.override args);
          };
      in
      lib.optionalAttrs (lib.versionOlder final.python3.pythonVersion pyPrev.python.pythonVersion) (
        lib.genAttrs [ "buildPythonApplication" "buildPythonPackage" ] (name: skipChecks pyPrev.${name})
      )
    )
    (_pyFinal: pyPrev: {
      expression = pyPrev.expression.overridePythonAttrs {
        inherit (manifest.pins.expression) version;
        src = final.fetchurl { inherit (manifest.pins.expression) url hash; };
        pyproject = null;
        format = "wheel";
      };
    })
  ];
}
