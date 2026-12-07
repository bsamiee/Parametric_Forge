_final: prev:
let
  manifest = import ./_manifest.nix;
  inherit (prev) lib;
  inherit (prev.stdenv.hostPlatform) isLinux system;

  srcOf =
    a:
    let
      fetchZip = (a.fetch or "url") == "zip";
    in
    (if fetchZip then prev.fetchzip else prev.fetchurl) (
      {
        inherit (a) url hash;
      }
      // lib.optionalAttrs fetchZip { stripRoot = a.stripRoot or true; }
    );

  linkTree = src: dst: "lndir -silent ${src} ${dst}";

  runtimeEnvAt =
    row: root:
    lib.genAttrs row.runtime.env.roots (_: root)
    // lib.mapAttrs (_: sub: "${root}/${sub}") row.runtime.env.paths;

  releaseHeader =
    name: row:
    let
      asset = if row.platformIndependent or false then row.asset else row.assets.${system} or null;
    in
    {
      pname = name;
      inherit (row) version;
      src = if asset != null then srcOf asset else null;
    };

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
      // removeAttrs attrs [ "nixUpdate" ]
      // {
        passthru =
          removeAttrs (old.passthru or { }) [ "updateScript" ]
          // (attrs.passthru or { })
          // {
            nixUpdate = attrs.nixUpdate or [ ];
          };
      }
    );

  optRuntime =
    row:
    let
      root = "${placeholder "out"}/${row.runtime.root}";
      excludes = row.runtime.exclude or [ ];
      envFlags = lib.concatMapAttrsStringSep " " (
        var: value: "--set ${var} ${lib.escapeShellArg value}"
      ) (runtimeEnvAt row root);
      wrappers = lib.concatMapAttrsStringSep "\n" (
        name: target:
        ''makeBinaryWrapper ${lib.escapeShellArg "${root}/${target}"} "$out/bin/${name}" ${envFlags}''
      ) row.runtime.wrappers;
    in
    {
      nativeBuildInputs = [
        prev.bash
        prev.makeBinaryWrapper
      ]
      ++ lib.optional isLinux prev.autoPatchelfHook;
      buildInputs = lib.optionals isLinux [
        prev.stdenv.cc.cc.lib
        prev.zlib
      ];
      dontUnpack = true;
      installPhase = ''
        runHook preInstall

        mkdir -p "$out/bin" "$out/${row.runtime.root}"
        shopt -s dotglob nullglob
        entries=()
        for entry in "$src"/*; do
          ${lib.optionalString (excludes != [ ]) ''
            case "''${entry##*/}" in
              ${lib.concatStringsSep " | " (map lib.escapeShellArg excludes)}) continue ;;
            esac
          ''}
          entries+=("$entry")
        done
        ((''${#entries[@]})) && cp -a -t "$out/${row.runtime.root}" "''${entries[@]}"
        chmod -R u+w "$out/${row.runtime.root}"
        ${lib.concatMapStringsSep "\n" (
          d:
          if d == "." then
            ''
              topFiles=()
              for file in "$out/${row.runtime.root}"/*; do
                [[ -f $file && ! -L $file && -x $file ]] && topFiles+=("$file")
              done
              ((''${#topFiles[@]})) && patchShebangs -- "''${topFiles[@]}"
            ''
          else
            ''patchShebangs "$out/${row.runtime.root}/${d}"''
        ) row.runtime.shebangDirs}

        ${wrappers}
        runHook postInstall
      '';
      passthru.runtimeEnvAt = profile: runtimeEnvAt row "${profile}/${row.runtime.root}";
    }
    // lib.optionalAttrs isLinux { autoPatchelfIgnoreMissingDeps = [ "*" ]; };

  cliRelease =
    {
      binary ? null,
      completion ? null,
      completionFile ? null,
      man ? null,
      unpack ? true,
      autoPatchelf ? true,
      extraNativeBuildInputs ? [ ],
      extraBinaries ? [ ],
    }:
    row:
    let
      bin =
        if binary != null then
          binary
        else if unpack then
          row.mainProgram
        else
          ''"$src"'';
      complete =
        shell:
        lib.concatStringsSep " " (
          [
            completion
            shell
          ]
          ++ lib.optional (completionFile != null) completionFile
        );
    in
    {
      nativeBuildInputs =
        lib.optionals (completion != null) [
          prev.installShellFiles
          prev.writableTmpDirAsHomeHook
        ]
        ++ lib.optional (completion == null && man != null) prev.installShellFiles
        ++ lib.optional (isLinux && autoPatchelf) prev.autoPatchelfHook
        ++ extraNativeBuildInputs;
      buildInputs = lib.optional (isLinux && autoPatchelf) prev.stdenv.cc.cc.lib;
    }
    // (if unpack then { sourceRoot = "."; } else { dontUnpack = true; })
    // {
      installPhase = ''
        runHook preInstall
        install -Dm755 ${bin} "$out/bin/${row.mainProgram}"
        ${lib.concatMapStringsSep "\n" (extra: ''install -Dm755 -t "$out/bin" ${extra}'') extraBinaries}
        ${lib.optionalString (man != null) "installManPage ${man}"}
        runHook postInstall
      '';
    }
    //
      lib.optionalAttrs
        (completion != null && prev.stdenv.buildPlatform.canExecute prev.stdenv.hostPlatform)
        {
          postFixup = ''
            installShellCompletion --cmd ${row.mainProgram} \
              --bash <("$out/bin/${row.mainProgram}" ${complete "bash"}) \
              --fish <("$out/bin/${row.mainProgram}" ${complete "fish"}) \
              --zsh <("$out/bin/${row.mainProgram}" ${complete "zsh"})
          '';
        };

  binaryInstall =
    {
      binaries ? null,
      autoPatchelf ? true,
    }:
    row:
    let
      bins = if binaries != null then binaries else [ row.mainProgram ];
    in
    {
      nativeBuildInputs = lib.optional (isLinux && autoPatchelf) prev.autoPatchelfHook;
      buildInputs = lib.optional (isLinux && autoPatchelf) prev.stdenv.cc.cc.lib;
      dontUnpack = true;
      installPhase = ''
        runHook preInstall
        ${lib.concatMapStrings (binary: ''
          install -Dm755 "$src/${binary}" "$out/bin/${binary}"
        '') bins}
        runHook postInstall
      '';
    };

  recipes =
    lib.genAttrs [
      "bambu"
      "duckdb"
      "fontc"
      "pdfm-mcp"
      "rive-cli"
      "tscli"
      "vtracer"
    ] (_: cliRelease { })
    // lib.genAttrs [ "single-file-cli" ] (_: cliRelease { unpack = false; })
    // lib.genAttrs [ "doctl" "gemini-api" ] (_: cliRelease { completion = "completion"; })
    // lib.genAttrs [ "macmon" "otel-desktop-viewer" "vl-convert" ] (_: binaryInstall { })
    // lib.genAttrs [ "energyplus" "openstudio" ] (_: optRuntime)
    // {
      hostinger = cliRelease {
        completion = "completion";
        man = "manpages/*.1";
      };
      higgsfield = cliRelease {
        binary = "hf";
        completion = "completion";
      };
      mise = cliRelease {
        binary = "mise/bin/mise";
        man = "mise/man/man1/mise.1";
      };
      mq = cliRelease {
        completion = "completion";
        unpack = false;
      };
      rclone = cliRelease {
        binary = ''"$src/rclone"'';
        completion = "completion";
        completionFile = "-";
        man = ''"$src/rclone.1"'';
        unpack = false;
      };
      oxfmt = cliRelease {
        binary = "oxfmt-${manifest.sources.oxfmt.platforms.${system} or system}";
      };
      swift-section = cliRelease {
        autoPatchelf = false;
        extraNativeBuildInputs = [ prev.unzip ];
      };
      diffenator3 = binaryInstall {
        binaries = [
          "diffenator3"
          "diff3proof"
        ];
      };
      chrome-devtools-mcp = _: {
        nativeBuildInputs = [ prev.makeBinaryWrapper ];
        dontUnpack = true;
        installPhase = ''
          runHook preInstall
          mkdir -p "$out/bin" "$out/libexec/chrome-devtools-mcp"
          tar -xzf "$src" -C "$out/libexec/chrome-devtools-mcp" --strip-components=1
          for cmd in chrome-devtools chrome-devtools-mcp; do
            makeBinaryWrapper ${prev.nodejs_latest}/bin/node "$out/bin/$cmd" \
              --set-default CHROME_DEVTOOLS_MCP_NO_UPDATE_CHECKS 1 \
              --add-flag "$out/libexec/chrome-devtools-mcp/out/Default/gen/src/bin/$cmd.js"
          done
          runHook postInstall
        '';
      };
      awscli2 = _: {
        nativeBuildInputs = [
          prev.xar
          prev.cpio
        ];
        dontUnpack = true;
        dontFixup = true;
        installPhase = ''
          runHook preInstall
          xar -xf "$src"
          mkdir -p "$out/bin" "$out/lib"
          gzip -dc aws-cli.pkg/Payload | cpio -idm --quiet -D "$out/lib"
          ln -s "$out/lib/aws-cli/aws" "$out/bin/aws"
          ln -s "$out/lib/aws-cli/aws_completer" "$out/bin/aws_completer"
          runHook postInstall
        '';
      };
      curl-impersonate = _: {
        nativeBuildInputs = lib.optional isLinux prev.autoPatchelfHook;
        buildInputs = lib.optional isLinux prev.stdenv.cc.cc.lib;
        dontUnpack = true;
        installPhase = ''
          runHook preInstall
          install -Dm755 -t "$out/bin" "$src"/curl*
          runHook postInstall
        '';
      };
      gam =
        _:
        {
          nativeBuildInputs = lib.optional isLinux prev.autoPatchelfHook;
          buildInputs = lib.optionals isLinux [
            prev.stdenv.cc.cc.lib
            prev.zlib
          ];
          dontUnpack = true;
          dontFixup = !isLinux;
          installPhase = ''
            runHook preInstall
            mkdir -p "$out/bin" "$out/lib"
            cp -R "$src" "$out/lib/gam7"
            chmod -R u+w "$out/lib/gam7"
            ln -s "$out/lib/gam7/gam" "$out/bin/gam"
            runHook postInstall
          '';
        }
        // lib.optionalAttrs isLinux { autoPatchelfIgnoreMissingDeps = [ "*" ]; };
      utiluti = _: {
        nativeBuildInputs = [
          prev.xar
          prev.pbzx
          prev.cpio
        ];
        dontUnpack = true;
        installPhase = ''
          runHook preInstall
          xar -xf "$src"
          mkdir extracted
          pbzx -n utiluti.pkg/Payload | cpio -idm --quiet -D extracted
          install -Dm755 extracted/usr/local/bin/utiluti "$out/bin/utiluti"
          install -Dm644 extracted/usr/local/share/man/man1/utiluti.1 "$out/share/man/man1/utiluti.1"
          runHook postInstall
        '';
      };
      pandoc = _: {
        nativeBuildInputs = [ prev.lndir ] ++ lib.optional isLinux prev.autoPatchelfHook;
        buildInputs = lib.optional isLinux prev.stdenv.cc.cc.lib;
        dontUnpack = true;
        installPhase = ''
          runHook preInstall
          install -Dm755 "$src/bin/pandoc" "$out/bin/pandoc"
          ln -s pandoc "$out/bin/pandoc-lua"
          ln -s pandoc "$out/bin/pandoc-server"
          mkdir -p "$out/share"
          ${linkTree ''"$src/share"'' ''"$out/share"''}
          runHook postInstall
        '';
      };
      verapdf = _: {
        nativeBuildInputs = [ prev.makeShellWrapper ];
        dontUnpack = true;
        dontStrip = true;
        installPhase = ''
          runHook preInstall
          install -Dm644 "$src" "$out/share/verapdf/verapdf.jar"
          makeWrapper ${lib.getExe prev.temurin-jre-bin-27} "$out/bin/verapdf" \
            --run 'home=''${XDG_CONFIG_HOME:-$HOME/.config}/verapdf; mkdir -p "$home"' \
            --add-flags '-Dapp.home="$home" -jar '"$out/share/verapdf/verapdf.jar"
          runHook postInstall
        '';
      };
      powershell =
        row:
        let
          pwshLinuxLibs = [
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
          ]
          ++ lib.optional isLinux prev.autoPatchelfHook;
          buildInputs = lib.optionals isLinux pwshLinuxLibs;
          dontUnpack = true;
          dontStrip = true;
          installPhase = ''
            runHook preInstall
            mkdir -p "$out/bin" "$out/share/powershell"
            tar -xzf "$src" -C "$out/share/powershell"
            chmod +x "$out/share/powershell/pwsh"
            makeBinaryWrapper "$out/share/powershell/pwsh" "$out/bin/pwsh" \
              --set POWERSHELL_TELEMETRY_OPTOUT 1 \
              --set DOTNET_CLI_TELEMETRY_OPTOUT 1${lib.optionalString isLinux " \\\n              --prefix LD_LIBRARY_PATH : ${lib.escapeShellArg (lib.makeLibraryPath pwshLinuxLibs)}"}
            ${lib.concatMapAttrsStringSep "\n" (name: module: ''
              mkdir -p "$out/share/powershell/Modules/${name}"
              unzip -q ${srcOf module.asset} -d "$out/share/powershell/Modules/${name}/${
                module.version |> lib.splitString "-" |> lib.head
              }" -x "_rels/*" "package/*" "[[]Content_Types].xml" "*.nuspec"
            '') row.modules}
            runHook postInstall
          '';
          passthru.shellPath = "/bin/pwsh";
        }
        // lib.optionalAttrs isLinux {
          autoPatchelfIgnoreMissingDeps = [
            "liblttng-ust.so.0"
            "liblttng-ust.so.1"
          ];
        };
      scheherazade-new = _: {
        dontUnpack = true;
        installPhase = ''
          runHook preInstall
          install -Dm644 "$src"/*.ttf -t "$out/share/fonts/truetype"
          install -Dm644 "$src"/FONTLOG.txt "$src"/README.txt -t "$out/share/doc"
          cp -R "$src/documentation" "$out/share/doc/"
          runHook postInstall
        '';
      };
      sqlean = _: {
        nativeBuildInputs = lib.optional isLinux prev.autoPatchelfHook;
        buildInputs = lib.optional isLinux prev.stdenv.cc.cc.lib;
        dontUnpack = true;
        installPhase = ''
          runHook preInstall
          install -Dm644 -t "$out/lib" "$src"/*${prev.stdenv.hostPlatform.extensions.sharedLibrary}
          runHook postInstall
        '';
      };
      bottom = _: {
        nativeBuildInputs = [ prev.installShellFiles ] ++ lib.optional isLinux prev.autoPatchelfHook;
        buildInputs = lib.optional isLinux prev.stdenv.cc.cc.lib;
        sourceRoot = ".";
        installPhase = ''
          runHook preInstall
          install -Dm755 btm "$out/bin/btm"
          installShellCompletion --cmd btm \
            --bash completion/btm.bash \
            --fish completion/btm.fish \
            --zsh completion/_btm
          runHook postInstall
        '';
      };
      ifcconvert =
        row:
        {
          nativeBuildInputs = lib.optional isLinux prev.autoPatchelfHook;
          buildInputs = lib.optionals isLinux [
            prev.stdenv.cc.cc.lib
            prev.zlib
          ];
          dontUnpack = true;
          installPhase = ''
            runHook preInstall
            mkdir -p "$out/bin" "$out/libexec"
            cp -R "$src" "$out/libexec/ifcconvert"
            chmod -R u+w "$out/libexec/ifcconvert"
            ln -s "$out/libexec/ifcconvert/${row.mainProgram}" "$out/bin/${row.mainProgram}"
            runHook postInstall
          '';
        }
        // lib.optionalAttrs isLinux { autoPatchelfIgnoreMissingDeps = [ "*" ]; };
    };

  mkBinaryRelease =
    name: recipe:
    let
      row = manifest.packages.${name};
    in
    prev.stdenvNoCC.mkDerivation (
      _finalAttrs:
      releaseHeader name row
      // lib.genAttrs [ "dontConfigure" "dontBuild" "strictDeps" ] (_: true)
      // recipe row
      // {
        meta = {
          inherit (row) description homepage;
          license = lib.licenses.${row.license};
          platforms =
            if row.platformIndependent or false then lib.platforms.unix else builtins.attrNames row.assets;
        }
        // lib.optionalAttrs (row ? sourceProvenance || !(row.platformIndependent or false)) {
          sourceProvenance = map (t: lib.sourceTypes.${t}) (row.sourceProvenance or [ "binaryNativeCode" ]);
        }
        // lib.optionalAttrs (row ? mainProgram) { inherit (row) mainProgram; };
      }
    );
in
assert builtins.attrNames manifest.packages == builtins.attrNames recipes;
{
  local = lib.makeScope prev.newScope (
    self:
    lib.mapAttrs mkBinaryRelease recipes
    // lib.filesystem.packagesFromDirectoryRecursive {
      callPackage = lib.callPackageWith (prev // self // { inherit mkPackageOverride; });
      directory = ../../packages;
    }
  );
}
