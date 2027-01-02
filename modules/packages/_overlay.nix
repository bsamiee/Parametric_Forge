flakeInputs@{ manifest, nixFor, ... }:
final: prev:
let
  inherit (prev) lib;
  inherit (final.stdenv) buildPlatform hostPlatform;
  inherit (hostPlatform) isDarwin isLinux system;
  bp = final.buildPackages;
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
  craneBase = flakeInputs.crane.mkLib final;
  mkCrate =
    {
      root,
      toolchain ? null,
      cargo ? { },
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
        CARGO_BUILD_RUSTFLAGS = "--remap-path-prefix=${cargoVendorDir}=/vendor";
      };
    in
    crane.buildPackage (
      build
      // package
      // {
        cargoArtifacts = crane.buildDepsOnly (build // { doCheck = false; });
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
        passthru =
          removeAttrs (prevAttrs.passthru or { }) [ "updateScript" ]
          // lib.optionalAttrs (attrs ? src) { updateScript = final.nix-update-script { }; }
          // attrs.passthru or { };
      }
    );

  # --- [DOTNET] -------------------------------------------------------------------------

  inherit (final.dotnetCorePackages) sdk_10_0-bin;
  aspnetcore_10_0-bin =
    let
      base = final.dotnetCorePackages.aspnetcore_10_0-bin;
      version = "10.0.16";
      rid = final.dotnetCorePackages.systemToDotnetRid system;
      hashes = {
        linux-arm64 = "sha512-j3ttM1Dpxzh/pV3I3rGcinl0YnFNODQ/AW72w4jMeMOLyfxd+l4xfyCY3NlopD3ReS39zfJdKb0Vh+ax+9PQ9g==";
        linux-x64 = "sha512-g7P7XHMNEY49/COz7DvFKzNAv3k6c+0WweTRX8i6+F6+S01S9cotxULdpnpVwGC8iREgS6LzIX1LZEuWbPGqcg==";
        osx-arm64 = "sha512-TkGHeocVjLKGfeQ4InRxoa/Nyz5+wELYnUWLXgs1GR9pQ0a+f/hdysMcvQ3GRnq6I4HBi4b5uH6ZyVbbQO+E6g==";
      };
      unwrapped = base.unwrapped.overrideAttrs {
        inherit version;
        src = final.fetchurl {
          url = "https://builds.dotnet.microsoft.com/dotnet/aspnetcore/Runtime/${version}/aspnetcore-runtime-${version}-${rid}.tar.gz";
          hash = hashes.${rid};
        };
      };
    in
    lib.findFirst (pkg: lib.versionAtLeast pkg.version version) (
      base.overrideAttrs (prevAttrs: {
        inherit version;
        src = unwrapped;
        passthru = prevAttrs.passthru // {
          inherit unwrapped;
        };
      })
    ) [ base ];
  dotnetSdk =
    let
      pin = manifest.pins.dotnet-sdk;
      inherit (pin) version;
      major = lib.versions.major version;
      release =
        final.dotnetCorePackages."sdk_${newest prev.dotnetCorePackages "sdk_([0-9]+)_0-bin"}_0-bin";
      featureBand = "${lib.versions.majorMinor version}.${
        toString (builtins.div (lib.toInt (lib.versions.patch version)) 100 * 100)
      }";
      buildHostPipeRemoval =
        final.runCommandLocal "build-host-pipe-removal.dll" { nativeBuildInputs = [ sdk_10_0-bin ]; }
          ''
            export DOTNET_CLI_HOME="$TMPDIR"
            corelibs=(${sdk_10_0-bin}/share/dotnet/shared/Microsoft.NETCore.App/*/System.Private.CoreLib.dll)
            dotnet ${sdk_10_0-bin}/share/dotnet/sdk/${sdk_10_0-bin.version}/Roslyn/bincore/csc.dll -nologo -nostdlib -target:library -out:"$out" \
              -r:"''${corelibs[0]}" \
              ${final.writeText "StartupHook.cs" ''
                internal static class StartupHook
                {
                    public static void Initialize()
                    {
                        var args = System.Environment.GetCommandLineArgs();
                        var pipe = (System.Reflection.Assembly.GetEntryAssembly()?.GetName().Name, args) switch
                        {
                            ("Microsoft.CodeAnalysis.Workspaces.MSBuild.BuildHost", [_, var id, ..]) when System.Guid.TryParse(id, out _) => id,
                            ("MSBuild", _) when System.Array.Exists(args, static arg => arg == "/nodemode:1") => $"MSBuild{System.Environment.ProcessId}",
                            _ => null,
                        };
                        if (pipe is not null)
                            System.AppDomain.CurrentDomain.ProcessExit += (_, _) =>
                                System.IO.File.Delete(System.IO.Path.Combine("/tmp", pipe));
                    }
                }
              ''}
          '';
      unwrapped = release.unwrapped.overrideAttrs (prevAttrs: {
        inherit version;
        src = final.fetchurl pin.assets.${system};
        nativeBuildInputs = prevAttrs.nativeBuildInputs or [ ] ++ [
          bp.jq
          bp.moreutils
        ];
        postInstall = prevAttrs.postInstall or "" + ''
          for config in "$out"/share/dotnet/sdk/*/{DotnetTools/dotnet-format/BuildHost-netcore/*,MSBuild}.runtimeconfig.json; do
            jq '.runtimeOptions.configProperties.STARTUP_HOOKS = ([.runtimeOptions.configProperties.STARTUP_HOOKS, "${buildHostPipeRemoval}"] | map(select(. != null and . != "")) | join(":"))' "$config" | sponge "$config"
          done
          install -D -m 444 /dev/null "$out/share/dotnet/metadata/workloads/${featureBand}/userlocal"
        '';
        preFixup =
          prevAttrs.preFixup or ""
          + lib.optionalString isLinux ''
            addFontconfig() {
              patchelf --force-rpath --add-rpath ${
                lib.makeLibraryPath [ final.fontconfig ]
              } "$out/share/dotnet/dotnet"
            }
            postFixupHooks+=(addFontconfig)
          '';
        postFixup = prevAttrs.postFixup or "" + ''
          for framework in ${aspnetcore_10_0-bin}/share/dotnet/shared/*; do
            ln -s "$framework"/* "$out/share/dotnet/shared/''${framework##*/}/"
          done
        '';
      });
    in
    release.overrideAttrs (prevAttrs: {
      inherit version;
      src = unwrapped;
      passthru = prevAttrs.passthru // {
        inherit buildHostPipeRemoval unwrapped;
        feed = "https://pkgs.dev.azure.com/dnceng/public/_packaging/dotnet${major}/nuget/v3/index.json";
        hostRuntime = aspnetcore_10_0-bin;
      };
    });
  dotnetModule = final.buildDotnetModule.override { makeWrapper = bp.makeBinaryWrapper; };
  mkDotnetModule =
    args:
    (dotnetModule args).overrideAttrs (old: {
      dotnetFlags = [ "--disable-build-servers" ] ++ old.dotnetFlags;
      env = old.env or { } // {
        DOTNET_EnableDiagnostics = "0";
      };
    });
  mkDotnetGlobalTool = final.buildDotnetGlobalTool.override { buildDotnetModule = dotnetModule; };
  mkDotnetTool =
    pname: row:
    (mkDotnetGlobalTool {
      inherit pname;
      inherit (row) nugetName version;
      nugetHash = row.hash;
      dotnet-sdk = sdk_10_0-bin;
      dotnet-runtime = aspnetcore_10_0-bin;
    }).overrideAttrs
      (old: {
        useDotnetFromEnv = false;
        passthru = removeAttrs (old.passthru or { }) [ "updateScript" ];
      });
  dotnetTools = lib.mapAttrs mkDotnetTool manifest.tools.dotnet;
  patchedRelease =
    version: patches:
    "${version}${if lib.hasInfix "-" version then "." else "-"}p${
      builtins.substring 0 8 (
        builtins.hashString "sha256" (lib.concatMapStrings builtins.readFile patches)
      )
    }";

  # --- [POWERSHELL] ---------------------------------------------------------------------

  withModules =
    select:
    mkPackageOverride (final.powershell.override { makeWrapper = bp.makeBinaryWrapper; }) (old: {
      nativeBuildInputs = old.nativeBuildInputs ++ [ bp.unzip ];
      postInstall =
        lib.concatMapStrings (
          module:
          let
            dir = "$out/share/powershell/Modules/${module.name}/${lib.head (lib.splitString "-" module.version)}";
          in
          ''
            mkdir -p "${dir}"
            unzip -q ${final.fetchurl { inherit (module) url hash; }} \
              -d "${dir}" -x "_rels/*" "package/*" "[[]Content_Types].xml" "*.nuspec"
          ''
        ) (select manifest.tools.powershell)
        + lib.optionalString isLinux ''find "$out/share/powershell/Modules" -name libmsalruntime.so -delete'';
      passthru = { inherit withModules; };
    });

  # --- [BUILDERS] -----------------------------------------------------------------------

  binsOf = row: row.bin or { ${row.mainProgram} = row.mainProgram; };
  directories = {
    archive = ".";
    unpack = ''"$src"'';
  };

  cli =
    row:
    let
      canComplete = row ? completion && buildPlatform.canExecute hostPlatform;
      dir = directories.${row.layout} or null;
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
      postPhases = [ "completionPhase" ];
      completionPhase = "installShellCompletion --cmd ${row.mainProgram} ${complete "bash"} ${complete "fish"} ${complete "zsh"}";
    }
    // lib.optionalAttrs (row.layout == "archive") { sourceRoot = "."; };

  linked = libs: row: cli row // { buildInputs = lib.optionals isLinux libs; };

  bundle =
    {
      libs ? [ ],
      wrap ? [ ],
    }:
    row:
    let
      root = "$out/opt/${row.pname}";
      env = row.bundle.env or [ ];
    in
    {
      nativeBuildInputs = [ bp.makeBinaryWrapper ];
      buildInputs = lib.optionals isLinux ([ final.zlib ] ++ libs);
      install = ''
        shopt -s extglob
        mkdir -p "${root}"
        cp -a -t "${root}" ${directories.${row.layout}}/!(${
          lib.concatStringsSep "|" row.bundle.exclude or [ ]
        })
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

  library.install = ''install -Dm644 -t "$out/lib" "$src"/*${hostPlatform.extensions.sharedLibrary}'';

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
    boat =
      row:
      let
        base = cli row;
      in
      base
      // {
        nativeBuildInputs = base.nativeBuildInputs ++ [ bp.makeBinaryWrapper ];
        dontStrip = true;
        postInstall = ''wrapProgram "$out/bin/boat" --set BOAT_NO_UPDATE 1'';
      };
    bottom = {
      nativeBuildInputs = [ bp.installShellFiles ];
      sourceRoot = ".";
      install = ''
        install -Dm755 -t "$out/bin" btm
        installShellCompletion --cmd btm --bash completion/btm.bash --fish completion/btm.fish --zsh completion/_btm
      '';
    };
    cargo-dylint = linked [ final.zlib ];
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
    fontspector = linked [
      final.openssl
      final.zlib
    ];
    pandoc.install = ''
      cp -a "$src/." "$out"
      chmod -R u+w "$out"
    '';
    pkl = linked [ final.zlib ];
    rive-cli = linked [
      final.libglvnd
      final.libx11
      final.libxkbcommon
      final.wayland
      final.zlib
    ];
    vl-convert = linked [ final.zlib ];
    pnpm_12 =
      row:
      bundle { } row
      // {
        passthru.nodejs-slim = bp.nodejs-slim;
      };
    single-file-cli =
      row:
      cli row
      // {
        dontStrip = true;
        dontPatchELF = true;
      };
    sqlean = library;
    t3code =
      row:
      bundle { libs = [ final.vulkan-loader ]; } row
      // {
        dontStrip = true;
        postInstall = lib.optionalString isLinux ''rm -rf "$out"/opt/t3code/node_modules/@koromix/*/musl_*'';
      };
    swift-toolchain =
      row:
      {
        dontFixup = true;
      }
      // {
        darwin =
          let
            sources = manifest.pins.swift-host-sources;
            rebuilt = {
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
            install = ''
              bundle="$out/swift-${row.version}.xctoolchain"
              xar -xf "$src"
              mkdir -p "$bundle"
              gzip -dc ./*.pkg/Payload | cpio -idm --quiet -D "$bundle"
              printf '%s\n' '#!/bin/sh' \
                'ld=$(/usr/bin/xcrun --toolchain com.apple.dt.toolchain.XcodeDefault --find ld) || exit' \
                'for arg; do case $arg in -lto_library|-lto_library=*) exec "$ld" "$@" ;; esac; done' \
                'exec "$ld" -lto_library "''${ld%/*/*}/lib/libLTO.dylib" "$@"' > "$bundle/usr/bin/ld"
              chmod 555 "$bundle/usr/bin/ld"
              mv "$bundle/usr/bin/dsymutil" "$bundle/usr/bin/llvm-dsymutil"
              printf '%s\n' '#!/bin/sh' 'exec "''${0%/*}/llvm-dsymutil" --verify-dwarf=none "$@"' > "$bundle/usr/bin/dsymutil"
              chmod 555 "$bundle/usr/bin/dsymutil"
              host="$bundle/usr/lib/swift/host"
              ${lib.concatMapAttrsStringSep "\n" (
                file: asset: ''install -D -m 644 ${final.fetchurl asset} "$TMPDIR/host-sources/${file}"''
              ) sources.assets}
              patch -d "$TMPDIR/host-sources" -p1 -i ${./swift-toolchain-host.patch}
              ${lib.concatMapAttrsStringSep "\n" (module: library: ''
                "$bundle/usr/bin/swiftc" -sdk ${
                  bp."apple-sdk_${newest bp "apple-sdk_([0-9]+)"}".sdkroot
                } -target arm64-apple-macos15.0 -swift-version 5 -O \
                  -module-cache-path "$TMPDIR/module-cache" -ld-path=${bp.ld64}/bin/ld \
                  -parse-as-library -emit-library -module-name ${module} -I "$host" -L "$host" \
                  ${lib.concatMapStringsSep " " (link: "-l${link}") library.links} \
                  ${lib.concatMapStringsSep " " (rpath: "-Xlinker -rpath -Xlinker ${rpath}") library.rpaths} \
                  -Xlinker -install_name -Xlinker @rpath/lib${module}.dylib \
                  "$TMPDIR/host-sources/${module}"/*.swift -o "$host/${library.folder}/lib${module}.dylib"
              '') rebuilt}
              plutil -extract CFBundleIdentifier json -o - "$bundle/Info.plist" | jq -jr . > "$out/bundle-id"
            '';
          };
        linux = {
          passthru.libraries = [
            final.curl
            final.libuuid
            final.libxml2_13
            (final.ncurses.override {
              unicodeSupport = false;
              withTermlib = true;
            })
            final.python312
            final.sqlite
            final.stdenv.cc.cc
            final.zlib
            (final.linkFarm "libedit-debian-soname" {
              "lib/libedit.so.2" = "${lib.getLib final.libedit}/lib/libedit.so";
            })
          ];
          install = ''
            mkdir "$out"
            tar -xzf "$src" -C "$out" --strip-components=2
          '';
        };
      }
      .${hostPlatform.parsed.kernel.name};
    ty =
      row:
      cli row
      // {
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
      dontStrip = true;
      install = ''
        install -Dm755 yak "$out/libexec/yak"
        makeBinaryWrapper "$out/libexec/yak" "$out/bin/yak" \
          --set DOTNET_ROOT "${aspnetcore_10_0-bin}/share/dotnet"
      '';
    };
    blender-daily =
      row:
      bundle {
        wrap = [
          "--suffix"
          "VK_ADD_DRIVER_FILES"
          ":"
          "${final.mesa}/share/vulkan/icd.d/lvp_icd.${hostPlatform.uname.processor}.json"
          "--set-default"
          "__EGL_VENDOR_LIBRARY_DIRS"
          "${final.libglvnd.driverLink}/share/glvnd/egl_vendor.d:${final.mesa}/share/glvnd/egl_vendor.d"
        ];
        libs = with final; [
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
      } row
      // {
        runtimeDependencies = [
          final.libglvnd
          final.wayland
        ];
        autoPatchelfIgnoreMissingDeps = [
          "libGLES_CM.so.1"
          "libamdhip64.so.7"
          "libcuda.so.1"
          "libsteam_api.so"
        ];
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
      buildInputs = lib.optional isLinux final.zlib;
    };
    energyplus = bundle {
      libs = with final; [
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
    };
    ifcconvert = bundle {
      libs = [
        final.libglvnd
        final.sqlite
      ];
    };
    llvm-mingw = {
      buildInputs = [
        final.zlib
        final.zstd
      ];
      dontStrip = true;
      dontAutoPatchelf = true;
      postFixup = ''autoPatchelf "$out"/bin "$out"/lib/*.so.*'';
      install = ''
        mkdir -p "$TMPDIR/unpacked" "$out"
        tar -xf "$src" -C "$TMPDIR/unpacked" --strip-components=1
        cp -a "$TMPDIR/unpacked"/{bin,lib,include,{generic,x86_64,aarch64}-w64-mingw32} "$out/"
        rm -r "$out"/bin/{i686-*,armv7-*,arm64ec-*,aarch64-*-widl,x86_64-*-widl,lldb*,clangd} "$out"/lib/liblldb*
      '';
    };
    rhino-linux = {
      nativeBuildInputs = [ bp.dpkg ];
      buildInputs = [
        final.libglvnd
        final.openblas
        final.tbb
        final.zlib
      ];
      autoPatchelfIgnoreMissingDeps = [ "rdk.rhp" ];
      install = ''
        dpkg-deb --extract "$src" .
        mkdir -p "$out/lib"
        mv usr/lib/rhino3d "$out/lib/rhino3d"
        find "$out/lib/rhino3d/runtimes" -mindepth 1 -maxdepth 1 ! -name ${final.dotnetCorePackages.systemToDotnetRid system} -exec rm -r {} +
      '';
    };
    rhino-sdk-cpp =
      let
        inherit (manifest.pins) rhino-daily rhino-xcode;
        dmg = bp.fetchurl { inherit (rhino-daily) url hash; };
        project = bp.fetchzip { inherit (rhino-xcode) url hash; };
        major = lib.versions.major rhino-daily.version;
        frameworks = [
          "RhCore"
          "OpenNURBS"
          "RhMaterialEditor"
          "RhCommon"
        ];
        binaries = map (
          name: "*/Rhino ${major}.app/Contents/Frameworks/${name}.framework/Versions/A/${name}"
        ) frameworks;
        stub = name: ''
          tapi stubify ${name} -o "$out/lib/${name}.tbd"
        '';
      in
      {
        nativeBuildInputs = [
          bp.libtapi
          bp.msitools
          bp._7zz
        ];
        install = ''
          msiextract "$src" > /dev/null
          sdk="PFiles64/Rhino ${major} SDK"
          mkdir -p "$out/lib"
          cp -R "$sdk"/. ${project}/{XCConfig,samples,script,README.md} "$out/"
          7zz e -bso0 ${dmg} ${lib.escapeShellArgs binaries}
          ${lib.concatMapStrings stub frameworks}
        '';
      };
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
              key=''${|local dir=''${file%/*}; REPLY=''${dir##*/}/''${file##*/};}
              cp "''${installed[''${key,,}]:?no Rhino install folder holds $file}" "$file"
            done
            find ${id} -type f -exec chmod 644 {} + -exec touch -d "@$SOURCE_DATE_EPOCH" {} +
            (cd ${id} && find . -type f | sort | TZ=UTC zip -q -X -nw -@ "../feed/${id}.${version}-daily.nupkg")
          '';
      in
      {
        nativeBuildInputs = [
          bp.cabextract
          bp.msitools
          bp.nuget
          bp.unzip
          bp.zip
        ];
        install = ''
          shopt -s nullglob
          cabextract -q -F a0 "$src"
          msiextract a0 > /dev/null
          app="PFiles64/Rhino ${lib.versions.major version}"
          declare -A runtimes=([net48]="" [net8.0]=netcore) installed=()
          index() { local key=$framework/''${2##*/}; : "''${installed[''${key,,}]=$2}"; }
          for framework in "''${!runtimes[@]}"; do
            mapfile -t -C index -c 1 _ < <(printf '%s\n' "$app"/Plug-ins/Grasshopper{,2/"$framework"}/* "$app"/System{/"''${runtimes[$framework]}",}/*)
          done
          mkdir feed
          ${lib.concatMapStrings package [
            "grasshopper"
            "grasshopper2"
            "rhinocommon"
          ]}
          HOME="$TMPDIR" nuget init feed "$out" -Expand
        '';
        passthru.macAssemblies =
          let
            inherit (manifest.pins) rhino-daily;
          in
          final.runCommand "rhino-mac-assemblies-${rhino-daily.version}" { nativeBuildInputs = [ bp._7zz ]; }
            ''
              7zz e -bso0 -o"$out" ${bp.fetchurl { inherit (rhino-daily) url hash; }} \
                '*/Rhino ${lib.versions.major rhino-daily.version}.app/Contents/Frameworks/RhCore.framework/Versions/A/Resources/System.Drawing.Common.dll'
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
      builders = {
        inherit cli jar;
        bundle = bundle { };
      };
      recipe = lib.toFunction (recipes.${pname} or builders.${
        lib.findFirst (key: row ? ${key}) "cli" [
          "jar"
          "bundle"
        ]
      }
      ) (row // { inherit layout pname; });
      unpack = recipe ? sourceRoot || row ? bundle && layout == "archive";
      fetch =
        {
          unpack = args: final.fetchzip (args // { stripRoot = row.source.stripRoot or true; });
        }
        .${layout} or final.fetchurl;
    in
    final.stdenvNoCC.mkDerivation (
      removeAttrs recipe [ "install" ]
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
              fileset = lib.fileset.difference root (root + "/package.nix");
            };
            pnpmDeps =
              let
                pnpm = bp.local.pnpm_12;
              in
              final.fetchPnpmDeps {
                pname = "${finalAttrs.pname}-${
                  builtins.substring 0 8 (
                    builtins.hashString "sha256" "${pnpm.version} ${builtins.readFile (root + "/pnpm-lock.yaml")}"
                  )
                }";
                inherit (finalAttrs) version src;
                inherit pnpm hash;
                fetcherVersion = 5;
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
            dontRewriteSymlinks = true;
            dontCheckForBrokenSymlinks = true;
            noAuditTmpdir = isDarwin;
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
              mapfile -t bin_targets < <(find "${rootDir}/node_modules/.bin" -mindepth 1 -maxdepth 1 -exec readlink -f {} + | sort -u)
              (( ''${#bin_targets[@]} )) && patchShebangs "''${bin_targets[@]}"
              ${lib.concatMapAttrsStringSep "" (
                name: tool:
                let
                  wrapper = if tool ? xdg then "makeShellWrapper" else "makeBinaryWrapper";
                  options =
                    lib.optionals (tool ? xdg) [
                      "--run"
                      tool.xdg
                    ]
                    ++ lib.concatMap (row: [
                      "--set-default"
                      row.name
                      row.value
                    ]) (lib.attrsToList (tool.env or { }))
                    ++ lib.concatMap (arg: [
                      "--add-flag"
                      arg
                    ]) (tool.args or [ ]);
                in
                lib.concatMapStrings (command: ''
                  ${wrapper} ${nodeExe} "$out/bin/${command}" \
                    --add-flag "${rootDir}/node_modules/.bin/${command}" ${lib.escapeShellArgs options}
                '') (tool.commands or [ name ])
              ) tools}
              runHook postInstall
            '';
            inherit meta;
          });
        callRecipe = self.newScope {
          chromeHeadlessShell =
            let
              platform = {
                aarch64-darwin = "mac-arm64";
                aarch64-linux = "linux-arm64";
                x86_64-linux = "linux64";
              }.${hostPlatform.system};
            in
            "${final.playwright-driver.components.chromium-headless-shell}/chrome-headless-shell-${platform}/chrome-headless-shell";
          inherit
            mkBuildToolchain
            mkCrate
            mkDotnetModule
            mkPackageOverride
            mkPnpmTools
            patchedRelease
            ;
          inherit (manifest) pins;
          inherit (flakeInputs) pyproject-nix uv2nix;
          nix = nixFor final;
        };
      in
      binaryReleases
      // dotnetTools
      // node
      // {
        docker = final.docker.override { inherit (self) docker-buildx; };
        docker-client = self.docker.override { clientOnly = true; };
        dotnet-sdk = dotnetSdk;
        powershell = withModules lib.attrValues;
        jre = final."temurin-jre-bin-${newest prev "temurin-jre-bin-([0-9]+)"}";
        mpv = final.mpv.override {
          yt-dlp = lib.findFirst (lib.meta.availableOn hostPlatform) final.yt-dlp [ self.yt-dlp ];
        };
        ocrmypdf = mkPackageOverride (final.ocrmypdf.override { inherit (self) tesseract; }) { };
        tesseract = final.tesseract.override {
          enableLanguages = [
            "ara"
            "eng"
            "fas"
            "osd"
          ];
        };
        inherit python;
      }
      // lib.genAttrs [ "victorialogs" "victoriametrics" "victoriatraces" ] (
        name:
        mkPackageOverride final.${name} (old: {
          ldflags = old.ldflags ++ [
            "-X github.com/VictoriaMetrics/VictoriaMetrics/lib/buildinfo.Version=${old.meta.mainProgram}-tags-${old.src.tag}"
          ];
        })
      )
      // lib.mapAttrs (_: path: callRecipe path { }) manifest.recipes;
  };

  # --- [GRAFANA_PLUGINS] ----------------------------------------------------------------

  grafanaPlugins =
    prev.grafanaPlugins
    // lib.mapAttrs (
      pname: pin:
      prev.grafanaPlugins.grafanaPlugin {
        inherit pname;
        inherit (pin) version;
        packages =
          if pin ? assets then
            lib.mapAttrs' (
              system: asset:
              let
                inherit ((lib.systems.elaborate system).go) GOOS GOARCH;
              in
              lib.nameValuePair "${GOOS}-${GOARCH}" asset
            ) pin.assets
          else
            { any = { inherit (pin) url hash; }; };
        meta = (prev.grafanaPlugins.${pname}.meta or { }) // {
          hydraPlatforms = [ ];
        };
      }
    ) manifest.grafanaPlugins;

  # --- [PYTHON_PACKAGES] ----------------------------------------------------------------

  pythonPackagesExtensions = prev.pythonPackagesExtensions ++ [
    (
      _pyFinal: pyPrev:
      let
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
