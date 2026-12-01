final: prev: let
  manifest = import ./manifest.nix;
  generatedSources = import ./_sources/generated.nix {
    inherit (prev) fetchurl fetchgit fetchFromGitHub dockerTools;
  };
  inherit (prev) lib;
  system = prev.stdenv.hostPlatform.system;

  srcOf = a:
    if (a.fetch or "url") == "zip"
    then
      prev.fetchzip {
        inherit (a) url hash;
        stripRoot = a.stripRoot or true;
      }
    else generatedSources.${a.pin}.src;

  linkTree = src: dst: ''lndir -silent ${src} ${dst}'';

  runtimeEnvAt = row: root:
    lib.genAttrs row.runtime.env.roots (_: root)
    // lib.mapAttrs (_: sub: "${root}/${sub}") row.runtime.env.paths;

  mkBinaryRelease = name: recipe: let
    row = manifest.packages.${name};
  in
    prev.stdenvNoCC.mkDerivation ({
        pname = name;
        inherit (row) version;
        src = srcOf row.assets.${system};
        dontConfigure = true;
        dontBuild = true;
        meta =
          {
            inherit (row) description homepage;
            license = lib.licenses.${row.license};
            platforms = builtins.attrNames row.assets;
          }
          // lib.optionalAttrs (row ? mainProgram) {inherit (row) mainProgram;};
      }
      // recipe row);

  optRuntime = row: let
    root = "${placeholder "out"}/${row.runtime.root}";
    installWrapper = name: target: ''
      makeWrapper ${lib.escapeShellArg "${root}/${target}"} "$out/bin/${name}" ${
        lib.concatStringsSep " " (lib.mapAttrsToList (var: value: "--set ${var} ${lib.escapeShellArg value}") (runtimeEnvAt row root))
      }
    '';
  in {
    nativeBuildInputs = [prev.bash prev.lndir prev.makeWrapper];
    dontUnpack = true;
    installPhase = ''
      runHook preInstall

      mkdir -p "$out/bin" "$out/${row.runtime.root}"
      ${linkTree ''"$src"'' ''"$out/${row.runtime.root}"''}
      ${lib.concatMapStringsSep "\n" (d:
        if d == "."
        then ''
          find "$src" -maxdepth 1 -type f -print0 | while IFS= read -r -d "" file; do
            [ "$(head -c 2 "$file")" = '#!' ] || continue
            rm -f "$out/${row.runtime.root}/$(basename "$file")"
            cp "$file" "$out/${row.runtime.root}/"
          done
          chmod -R u+w "$out/${row.runtime.root}"
          patchShebangs "$out/${row.runtime.root}"
        ''
        else ''
          rm -r "$out/${row.runtime.root}/${d}"
          cp -R "$src/${d}" "$out/${row.runtime.root}/${d}"
          chmod -R u+w "$out/${row.runtime.root}/${d}"
          patchShebangs "$out/${row.runtime.root}/${d}"
        '')
      row.runtime.shebangDirs}

      ${lib.concatStrings (lib.mapAttrsToList installWrapper row.runtime.wrappers)}
      runHook postInstall
    '';
    passthru.runtimeEnvAt = profile: runtimeEnvAt row "${profile}/${row.runtime.root}";
  };

  cliRelease = {
    binary,
    completion ? null,
    completionFile ? null,
    man ? null,
    versionArg ? "--version",
    unpack ? true,
  }: row: let
    complete = shell: lib.concatStringsSep " " ([completion shell] ++ lib.optional (completionFile != null) completionFile);
  in
    {
      nativeBuildInputs = [prev.installShellFiles];
      installPhase = ''
        runHook preInstall
        install -Dm755 ${binary} "$out/bin/${row.mainProgram}"
        ${lib.optionalString (man != null) "installManPage ${man}"}
        ${lib.optionalString (completion != null) ''
          export HOME="$TMPDIR"
          installShellCompletion --cmd ${row.mainProgram} \
            --bash <("$out/bin/${row.mainProgram}" ${complete "bash"}) \
            --fish <("$out/bin/${row.mainProgram}" ${complete "fish"}) \
            --zsh <("$out/bin/${row.mainProgram}" ${complete "zsh"})
        ''}
        runHook postInstall
      '';
      doInstallCheck = true;
      nativeInstallCheckInputs = [prev.versionCheckHook];
      versionCheckProgram = "${placeholder "out"}/bin/${row.mainProgram}";
      versionCheckProgramArg = versionArg;
      versionCheckKeepEnvironment = "HOME";
    }
    // (
      if unpack
      then {sourceRoot = ".";}
      else {dontUnpack = true;}
    );

  binaryInstall = {binaries}: row: {
    dontUnpack = true;
    installPhase = ''
      runHook preInstall
      ${lib.concatMapStrings (binary: ''
          install -Dm755 "$src/${binary}" "$out/bin/${binary}"
        '')
        binaries}
      runHook postInstall
    '';
    doInstallCheck = true;
    nativeInstallCheckInputs = [prev.versionCheckHook];
    versionCheckProgram = "${placeholder "out"}/bin/${row.mainProgram}";
  };

  recipes = {
    hostinger = cliRelease {
      binary = "hostinger";
      completion = "completion";
      man = "manpages/*.1";
      versionArg = "version";
    };
    higgsfield = cliRelease {
      binary = "hf";
      completion = "completion";
      versionArg = "version";
    };
    ipsw-current = cliRelease {
      binary = "ipsw";
      completion = "completion";
      man = "manpages/*.1.gz";
      versionArg = "version";
    };
    mq = cliRelease {
      binary = ''"$src"'';
      completion = "completion";
      unpack = false;
    };
    single-file-cli-current = cliRelease {
      binary = ''"$src"'';
      unpack = false;
    };
    auto-editor-current = cliRelease {
      binary = ''"$src"'';
      unpack = false;
    };
    tscli-current = cliRelease {binary = "tscli";};
    doctl-current = cliRelease {
      binary = "doctl";
      completion = "completion";
      versionArg = "version";
    };
    rclone-current = cliRelease {
      binary = ''"$src/rclone"'';
      completion = "completion";
      completionFile = "-";
      man = ''"$src/rclone.1"'';
      versionArg = "version";
      unpack = false;
    };
    awscli2-current = _: {
      dontUnpack = true;
      dontFixup = true;
      nativeBuildInputs = [prev.xar prev.cpio];
      installPhase = ''
        runHook preInstall
        xar -xf "$src"
        mkdir -p "$out/bin" "$out/lib"
        gzip -dc aws-cli.pkg/Payload | cpio -idm --quiet -D "$out/lib"
        ln -s "$out/lib/aws-cli/aws" "$out/bin/aws"
        ln -s "$out/lib/aws-cli/aws_completer" "$out/bin/aws_completer"
        runHook postInstall
      '';
      doInstallCheck = true;
      nativeInstallCheckInputs = [prev.versionCheckHook];
      versionCheckProgram = "${placeholder "out"}/bin/aws";
    };
    ssm-session-manager-plugin-current = _: {
      dontUnpack = true;
      dontStrip = true;
      nativeBuildInputs = [prev.xar prev.cpio];
      installPhase = ''
        runHook preInstall
        xar -xf "$src"
        cpio -idm --quiet < Payload
        install -Dm755 usr/local/sessionmanagerplugin/bin/session-manager-plugin "$out/bin/session-manager-plugin"
        runHook postInstall
      '';
      doInstallCheck = true;
      nativeInstallCheckInputs = [prev.versionCheckHook];
      versionCheckProgram = "${placeholder "out"}/bin/session-manager-plugin";
    };
    pdfm-mcp = cliRelease {binary = "pdfm-mcp";};
    bambu = cliRelease {
      binary = "bambu";
      versionArg = "version";
    };
    gemini-api = cliRelease {
      binary = "gemini-api";
      completion = "completion";
    };
    officecli-current = cliRelease {
      binary = ''"$src"'';
      unpack = false;
    };
    curl-impersonate-current = _: {
      dontUnpack = true;
      installPhase = ''
        runHook preInstall
        install -Dm755 -t "$out/bin" "$src"/curl*
        runHook postInstall
      '';
      doInstallCheck = true;
      nativeInstallCheckInputs = [prev.versionCheckHook];
      versionCheckProgram = "${placeholder "out"}/bin/curl-impersonate";
    };
    gam-current = _: {
      dontUnpack = true;
      dontFixup = true;
      installPhase = ''
        runHook preInstall
        mkdir -p "$out/bin" "$out/lib"
        cp -R "$src" "$out/lib/gam7"
        ln -s "$out/lib/gam7/gam" "$out/bin/gam"
        runHook postInstall
      '';
    };
    google-cloud-sdk-current = row: let
      python = prev.python314.withPackages (p: [p.cffi p.cryptography p.pyopenssl p.crcmod p.grpcio p.numpy]);
    in {
      nativeBuildInputs = [prev.makeWrapper];
      dontFixup = true;
      installPhase = ''
        runHook preInstall
        mkdir -p "$out/bin" "$out/lib"
        cp -R . "$out/lib/google-cloud-sdk"
        for program in gcloud bq gsutil docker-credential-gcloud git-credential-gcloud.sh; do
          makeWrapper "$out/lib/google-cloud-sdk/bin/$program" "$out/bin/$program" \
            --set CLOUDSDK_PYTHON ${lib.getExe python} \
            --set CLOUDSDK_COMPONENT_MANAGER_DISABLE_UPDATE_CHECK true \
            --run 'export PYTHONPYCACHEPREFIX="''${XDG_CACHE_HOME:-$HOME/.cache}/google-cloud-sdk"'
        done
        export HOME="$TMPDIR"
        runHook postInstall
      '';
      doInstallCheck = true;
      nativeInstallCheckInputs = [prev.versionCheckHook];
      versionCheckProgram = "${placeholder "out"}/bin/${row.mainProgram}";
      versionCheckKeepEnvironment = "HOME";
    };
    yq-go-current = cliRelease {
      binary = "yq_darwin_arm64";
      completion = "completion";
      man = "yq.1";
    };
    carapace-current = cliRelease {binary = "carapace";};
    uv-current = row:
      cliRelease {
        binary = "*/uv";
        completion = "generate-shell-completion";
      }
      row
      // {postInstall = ''install -Dm755 -t "$out/bin" */uvx'';};
    oxfmt-current = cliRelease {binary = "oxfmt-aarch64-apple-darwin";};
    coderabbit = _: {
      nativeBuildInputs = [prev.installShellFiles prev.unzip];
      sourceRoot = ".";
      dontStrip = true;
      installPhase = ''
        runHook preInstall
        install -Dm755 coderabbit "$out/bin/coderabbit"
        ln -s coderabbit "$out/bin/cr"
        export HOME="$TMPDIR"
        installShellCompletion --cmd coderabbit \
          --bash <("$out/bin/coderabbit" completion bash) \
          --fish <("$out/bin/coderabbit" completion fish) \
          --zsh <("$out/bin/coderabbit" completion zsh | sed "1s/\$/ cr/; s/^compdef _coderabbit coderabbit\$/compdef _coderabbit coderabbit cr/")
        runHook postInstall
      '';
      doInstallCheck = true;
      nativeInstallCheckInputs = [prev.versionCheckHook];
      versionCheckProgram = "${placeholder "out"}/bin/coderabbit";
      versionCheckKeepEnvironment = "HOME";
    };
    utiluti = _: {
      dontUnpack = true;
      nativeBuildInputs = [prev.xar prev.pbzx prev.cpio];
      installPhase = ''
        runHook preInstall
        xar -xf "$src"
        mkdir extracted
        pbzx -n utiluti.pkg/Payload | (cd extracted && cpio -idm)
        install -Dm755 extracted/usr/local/bin/utiluti "$out/bin/utiluti"
        install -Dm644 extracted/usr/local/share/man/man1/utiluti.1 "$out/share/man/man1/utiluti.1"
        runHook postInstall
      '';
    };
    _1password-cli-current = _: {
      dontUnpack = true;
      dontStrip = true;
      nativeBuildInputs = [prev.installShellFiles prev.xar prev.cpio];
      installPhase = ''
        runHook preInstall
        xar -xf "$src"
        gzip -dc op.pkg/Payload | cpio -i
        install -Dm755 op "$out/bin/op"
        export HOME="$TMPDIR"
        installShellCompletion --cmd op \
          --bash <("$out/bin/op" completion bash) \
          --fish <("$out/bin/op" completion fish) \
          --zsh <("$out/bin/op" completion zsh)
        runHook postInstall
      '';
      doInstallCheck = true;
      nativeInstallCheckInputs = [prev.versionCheckHook];
      versionCheckProgram = "${placeholder "out"}/bin/op";
    };
    pandoc-current = _: {
      dontUnpack = true;
      nativeBuildInputs = [prev.lndir];
      installPhase = ''
        runHook preInstall
        mkdir -p "$out/bin" "$out/share"
        ${linkTree ''"$src/bin"'' ''"$out/bin"''}
        ${linkTree ''"$src/share"'' ''"$out/share"''}
        ln -sfn "$src/bin/pandoc" "$out/bin/pandoc-lua"
        ln -sfn "$src/bin/pandoc" "$out/bin/pandoc-server"
        runHook postInstall
      '';
    };
    verapdf-current = _: {
      dontUnpack = true;
      dontStrip = true;
      nativeBuildInputs = [prev.makeWrapper];
      installPhase = ''
        runHook preInstall
        install -Dm644 "$src" "$out/share/verapdf/verapdf.jar"
        makeWrapper ${lib.getExe prev.temurin-jre-bin-27} "$out/bin/verapdf" --add-flags "-Dapp.home=$out/share/verapdf -jar $out/share/verapdf/verapdf.jar"
        runHook postInstall
      '';
      doInstallCheck = true;
      nativeInstallCheckInputs = [prev.versionCheckHook];
      versionCheckProgram = "${placeholder "out"}/bin/verapdf";
    };
    duckdb-current = _: {
      sourceRoot = ".";
      installPhase = ''
        runHook preInstall
        install -Dm755 duckdb "$out/bin/duckdb"
        runHook postInstall
      '';
      doInstallCheck = true;
      nativeInstallCheckInputs = [prev.versionCheckHook];
      versionCheckProgram = "${placeholder "out"}/bin/duckdb";
    };
    sqlean = _: {
      dontUnpack = true;
      installPhase = ''
        runHook preInstall
        install -Dm644 -t "$out/lib" "$src"/*${prev.stdenv.hostPlatform.extensions.sharedLibrary}
        runHook postInstall
      '';
    };
    vl-convert = binaryInstall {binaries = ["vl-convert"];};
    diffenator3 = binaryInstall {binaries = ["diffenator3" "diff3proof"];};
    macmon-current = binaryInstall {binaries = ["macmon"];};
    otel-desktop-viewer-current = binaryInstall {binaries = ["otel-desktop-viewer"];};
    vtracer-current = cliRelease {binary = "vtracer";};
    rive-cli = cliRelease {binary = "rive";};
    ifcconvert = row: {
      dontUnpack = true;
      installPhase = ''
        runHook preInstall
        mkdir -p "$out/bin" "$out/libexec"
        cp -R "$src" "$out/libexec/ifcconvert"
        ln -s "$out/libexec/ifcconvert/${row.mainProgram}" "$out/bin/${row.mainProgram}"
        runHook postInstall
      '';
      doInstallCheck = true;
      nativeInstallCheckInputs = [prev.versionCheckHook];
      versionCheckProgram = "${placeholder "out"}/bin/${row.mainProgram}";
    };
    swift-section = row: cliRelease {binary = "swift-section";} row // {nativeBuildInputs = [prev.installShellFiles prev.unzip];};
    fontc-current = cliRelease {binary = "fontc";};
    energyplus = optRuntime;
    openstudio = optRuntime;
  };

  sourceRecipes = {
    mupdf-current = old: {
      patches = [./mupdf-darwin-system-deps.patch (prev.path + "/pkgs/by-name/mu/mupdf/fix-cpp-build.patch")];
      postInstall = lib.replaceStrings [old.version] [manifest.packages.mupdf-current.version] old.postInstall;
    };
    fonttools-current = old: let
      extras = prev.python3Packages.fonttools.optional-dependencies;
    in {
      propagatedBuildInputs = old.propagatedBuildInputs ++ extras.woff ++ extras.unicode;
    };
    powershell-current = old: {
      nativeBuildInputs = old.nativeBuildInputs ++ [prev.unzip];
      postInstall = lib.concatStrings (lib.mapAttrsToList (name: module: ''
          mkdir -p "$out/share/powershell/Modules/${name}"
          unzip -q ${srcOf module.asset} -d "$out/share/powershell/Modules/${name}/${lib.head (lib.splitString "-" module.version)}" -x "_rels/*" "package/*" "[[]Content_Types].xml" "*.nuspec"
        '')
        manifest.packages.powershell-current.modules);
    };
    jdupes-current = _: {
      patches = [];
    };
    manim-current = old: {
      nativeInstallCheckInputs = (old.nativeInstallCheckInputs or []) ++ [prev.python3Packages.ipython];
      disabledTests =
        old.disabledTests
        ++ [
          "test_capture_does_not_query_monitors"
          "test_default_size_uses_captured_monitor_and_geometry"
          "test_supplied_settings_do_not_reread_size"
          "test_initial_position_uses_captured_setting"
          "test_cold_snapshot_never_opens_preview_and_restores_previous_host"
          "test_scene_construction_and_cold_close_open_nothing"
          "test_failed_window_constructor_closes_native_window"
          "test_first_preview_after_offscreen_retirement"
          "test_windows_activation_binds_native_context_before_updating_pyglet"
          "test_windows_activation_fails_loudly_without_the_native_context"
          "test_mp4_section_chapters"
        ];
    };
    ffmpeg-full-current = old: {
      patches = lib.filter (patch: (patch.name or "") != "openapv-1.1-compat.patch") old.patches;
    };
    opencolorio-current = _: {
      postPatch = "";
    };
    zellij-current = old: {
      cargoDeps = prev.rustPlatform.importCargoLock generatedSources.zellij.cargoLock."Cargo.lock";
      buildInputs = old.buildInputs ++ [prev.aws-lc];
      cargoBuildNoDefaultFeatures = true;
      cargoBuildFeatures = ["plugins_from_target" "isahc/static-curl"];
      dontCargoUseSystemLibs = true;
      env =
        old.env
        // {
          AWS_LC_SYS_USE_SYSTEM = 1;
          NIX_LDFLAGS = "-dead_strip_dylibs";
        };
      patches =
        map (patch:
          prev.fetchpatch {
            url = "https://github.com/zellij-org/zellij/commit/${patch.rev}.patch";
            excludes = ["CHANGELOG.md"];
            inherit (patch) hash;
          })
        manifest.packages.zellij-current.patches
        ++ [./zellij-synchronized-update-idle-cap.patch ./zellij-cli-config-on-demand.patch ./zellij-layout-metadata-contents-on-disk.patch];
    };
    atuin-current = _: {
      cargoDeps = prev.rustPlatform.importCargoLock generatedSources.atuin.cargoLock."Cargo.lock";
      patches = [./atuin-threads-batch.patch ./atuin-sync-body-limit.patch ./atuin-pty-proxy-hangup.patch];
    };
    bottom-current = _: {
      cargoDeps = prev.rustPlatform.importCargoLock generatedSources.bottom.cargoLock."Cargo.lock";
    };
    mise-current = _: {
      cargoDeps = prev.rustPlatform.importCargoLock generatedSources.mise.cargoLock."Cargo.lock";
      cargoBuildType = "serious";
      cargoBuildNoDefaultFeatures = true;
      cargoBuildFeatures = ["rustls-native-roots" "self_update" "vfox/vendored-lua"];
      postPatch = "";
      patches = [./mise-activate-data-touch.patch ./mise-trusted-path-no-record.patch];
    };
    yt-dlp-current = old: {
      postPatch = old.postPatch + "rm -r README.txt yt-dlp.1 completions\n";
      makeWrapperArgs = map (arg: lib.removePrefix "\"" (lib.removeSuffix "\"" arg)) old.makeWrapperArgs;
    };
    mpv-current = old: {
      postPatch = old.postPatch + "\necho ${manifest.packages.mpv-current.version} > MPV_VERSION\n";
    };
    zsh-you-should-use-current = old: {
      patches = (old.patches or []) ++ [./zsh-you-should-use-terminfo.patch];
      postPatch = "";
    };
    whisper-cpp-current = _: let
      row = manifest.packages.whisper-cpp-current;
    in {
      src = srcOf row.asset // {tag = "v${row.version}";};
      patches = [(prev.path + "/pkgs/by-name/wh/whisper-cpp/download-models.patch")];
    };
  };
  mkSourceRelease = name: row: let
    src = srcOf row.asset;
    package = lib.getAttrFromPath (lib.splitString "." row.sourcePackage) prev;
  in
    (
      if row ? sourceOverride || row ? sourceInputs
      then package.override ((row.sourceOverride or {}) // lib.mapAttrs (_: attr: final.${attr}) (row.sourceInputs or {}))
      else package
    ).overrideAttrs (old:
      lib.optionalAttrs (row ? asset) (
        {
          inherit (row) version;
          passthru = removeAttrs (old.passthru or {}) ["updateScript"];
        }
        // (
          if old ? srcs
          then {srcs = [src];}
          else {inherit src;}
        )
      )
      // lib.optionalAttrs (row ? patches) {
        patches =
          (old.patches or [])
          ++ map (patch:
            prev.fetchpatch ({url = "https://github.com/${old.src.owner}/${old.src.repo}/commit/${patch.rev}.patch";} // removeAttrs patch ["rev"]))
          row.patches;
      }
      // (sourceRecipes.${name} or (_: {})) old);
in
  lib.mapAttrs mkBinaryRelease recipes
  // lib.mapAttrs mkSourceRelease (lib.filterAttrs (_: row: row ? sourcePackage) manifest.packages)
  // {
    nvfetcher-current = prev.haskell.lib.overrideCabal prev.nvfetcher (old: {
      inherit (manifest.packages.nvfetcher-current) version;
      src = srcOf manifest.packages.nvfetcher-current.asset;
      patches = (old.patches or []) ++ [./nvfetcher-extract-untracked-copy.patch];
    });
    ocrmypdf-current = let
      python = prev.python3.override {
        packageOverrides = pythonFinal: pythonPrev: let
          overrides = {
            ocrmypdf = _: {build-system = [pythonFinal.hatchling];};
            pydantic = old: {
              patches = [];
              disabledTestPaths = old.disabledTestPaths ++ ["pydantic-core/tests/test_docstrings.py"];
            };
            pydantic-core = _: {cargoDeps = prev.rustPlatform.importCargoLock generatedSources.ocr-pydantic-core.cargoLock."pydantic-core/Cargo.lock";};
          };
          calls.ocrmypdf.tesseract = final.tesseract-current;
        in
          lib.mapAttrs (name: source:
            (pythonPrev.${name}.override (calls.${name} or {})).overridePythonAttrs (old:
              {
                inherit (source) version;
                src =
                  (srcOf source.asset)
                  // {
                    tag =
                      if source.asset ? fetch
                      then lib.removeSuffix ".tar.gz" (baseNameOf source.asset.url)
                      else old.src.tag;
                  };
                meta =
                  old.meta
                  // lib.optionalAttrs (old.meta ? changelog) {
                    changelog = lib.replaceStrings [old.version] [source.version] old.meta.changelog;
                  };
              }
              // (overrides.${name} or (_: {})) old))
          manifest.packages.ocrmypdf-current.pythonPackages;
      };
    in
      python.pkgs.toPythonApplication python.pkgs.ocrmypdf;
    exiftool-current = let
      row = manifest.packages.exiftool-current;
    in
      prev.exiftool.override {
        buildPerlPackage = args:
          prev.perlPackages.buildPerlPackage (args
            // {
              inherit (row) version;
              src = srcOf row.asset;
            });
      };
    tesseract-current = prev.tesseract.override {
      tesseractBase = prev.tesseract.tesseractBase.overrideAttrs {
        inherit (manifest.packages.tesseract-current) version;
        src = srcOf manifest.packages.tesseract-current.asset;
      };
    };
    fontheight-cli = let
      row = manifest.packages.fontheight-cli;
    in
      prev.rustPlatform.buildRustPackage {
        pname = "fontheight-cli";
        inherit (row) version;
        src = srcOf row.asset;
        cargoLock = generatedSources.fontheight-cli.cargoLock."Cargo.lock";
        cargoBuildFlags = ["--package" "fontheight-cli"];
        cargoTestFlags = ["--package" "fontheight-cli"];
        env.STATIC_LANG_WORD_LISTS_LOCAL = "1";
        doInstallCheck = true;
        nativeInstallCheckInputs = [prev.versionCheckHook];
        meta = {
          inherit (row) description homepage mainProgram;
          license = lib.licenses.${row.license};
          platforms = ["aarch64-darwin"];
        };
      };
    sqlite-extended = let
      row = manifest.packages.sqlite-extended;
      ext = prev.stdenv.hostPlatform.extensions.sharedLibrary;
      profiles =
        row.shell.profiles
        // {all = lib.unique (lib.concatLists (lib.attrValues row.shell.profiles));};
      arm = name: mods: "  ${name}) ${lib.optionalString (mods != []) "modules+=(${toString mods}) "};;";
    in
      final.writeShellApplication {
        name = "sqlite-extended";
        text = ''
          profile="''${SQLITE_EXTENDED_PROFILE:-safe}"
          modules=(${toString row.shell.baseModules})
          case "$profile" in
          ${lib.concatLines (lib.mapAttrsToList arm profiles)}  *)
              printf 'sqlite-extended: unknown SQLITE_EXTENDED_PROFILE=%s; expected one of: ${toString (lib.attrNames profiles)}\n' "$profile" >&2
              exit 2
              ;;
          esac

          exec ${lib.getExe' final.sqlite-interactive "sqlite3"} -init <(
            printf '.load ${final.sqlean}/lib/%s${ext}\n' "''${modules[@]}"
            printf '.load %s\n' '${final.sqlite-vec}/lib/vec0${ext}' '${final.libspatialite}/lib/mod_spatialite${ext}'
          ) "$@"
        '';
      };
  }
