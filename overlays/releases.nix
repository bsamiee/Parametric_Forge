_final: prev:
let
  manifest = import ./manifest.nix;
  inherit (manifest) generatedPins;
  inherit (prev) lib;
  system = prev.stdenv.hostPlatform.system;

  srcOf =
    a:
    let
      src = generatedPins.${a.pin}.src;
      fetchZip = (a.fetch or (if src.type == "tarball" then "zip" else "url")) == "zip";
    in
    (if fetchZip then prev.fetchzip else prev.fetchurl) (
      {
        url = a.url or src.url;
        hash = a.hash or src.sha256;
      }
      // lib.optionalAttrs fetchZip { stripRoot = a.stripRoot or true; }
    );

  linkTree = src: dst: "lndir -silent ${src} ${dst}";

  runtimeEnvAt =
    row: root:
    lib.genAttrs row.runtime.env.roots (_: root)
    // lib.mapAttrs (_: sub: "${root}/${sub}") row.runtime.env.paths;

  releaseHeader = name: row: {
    pname = name;
    inherit (row) version;
    src = srcOf row.assets.${system};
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
    };

  cliRelease =
    {
      binary ? null,
      completion ? null,
      completionFile ? null,
      man ? null,
      unpack ? true,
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
        lib.optional (completion != null || man != null) prev.installShellFiles ++ extraNativeBuildInputs;
    }
    // (if unpack then { sourceRoot = "."; } else { dontUnpack = true; })
    // {
      installPhase = ''
        runHook preInstall
        install -Dm755 ${bin} "$out/bin/${row.mainProgram}"
        ${lib.concatMapStringsSep "\n" (extra: ''install -Dm755 -t "$out/bin" ${extra}'') extraBinaries}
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
    };

  binaryInstall =
    {
      binaries ? null,
    }:
    row:
    let
      bins = if binaries != null then binaries else [ row.mainProgram ];
    in
    {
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
      "carapace"
      "duckdb"
      "fontc"
      "pdfm-mcp"
      "rive-cli"
      "tscli"
      "vtracer"
    ] (_: cliRelease { })
    // lib.genAttrs [ "auto-editor" "officecli" "single-file-cli" ] (_: cliRelease { unpack = false; })
    // lib.genAttrs [ "doctl" "gemini-api" "gogcli" ] (_: cliRelease { completion = "completion"; })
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
      ipsw = cliRelease {
        completion = "completion";
        man = "manpages/*.1.gz";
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
      yq-go = cliRelease {
        binary = "yq_darwin_arm64";
        completion = "completion";
        man = "yq.1";
      };
      uv = cliRelease {
        binary = "*/uv";
        completion = "generate-shell-completion";
        extraBinaries = [ "*/uvx" ];
      };
      oxfmt = cliRelease { binary = "oxfmt-aarch64-apple-darwin"; };
      swift-section = cliRelease { extraNativeBuildInputs = [ prev.unzip ]; };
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
      ssm-session-manager-plugin = _: {
        nativeBuildInputs = [
          prev.xar
          prev.cpio
        ];
        dontUnpack = true;
        dontStrip = true;
        installPhase = ''
          runHook preInstall
          xar -xf "$src"
          cpio -idm --quiet < Payload
          install -Dm755 usr/local/sessionmanagerplugin/bin/session-manager-plugin "$out/bin/session-manager-plugin"
          runHook postInstall
        '';
      };
      curl-impersonate = _: {
        dontUnpack = true;
        installPhase = ''
          runHook preInstall
          install -Dm755 -t "$out/bin" "$src"/curl*
          runHook postInstall
        '';
      };
      gam = _: {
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
      google-cloud-sdk =
        _row:
        let
          python = prev.python314.withPackages (p: [
            p.cffi
            p.cryptography
            p.pyopenssl
            p.crcmod
            p.grpcio
            p.numpy
          ]);
        in
        {
          nativeBuildInputs = [ prev.makeShellWrapper ];
          dontFixup = true;
          installPhase = ''
            runHook preInstall
            mkdir -p "$out/bin" "$out/lib"
            cp -R . "$out/lib/google-cloud-sdk"
            ${lib.concatMapStrings
              (track: ''
                tar -xzf ${srcOf { pin = "google-cloud-sdk-${track}"; }} -C "$out/lib/google-cloud-sdk"
              '')
              [
                "alpha"
                "beta"
                "preview"
              ]
            }
            for program in gcloud bq gsutil docker-credential-gcloud git-credential-gcloud.sh; do
              makeWrapper "$out/lib/google-cloud-sdk/bin/$program" "$out/bin/$program" \
                --set CLOUDSDK_PYTHON ${lib.getExe python} \
                --set CLOUDSDK_COMPONENT_MANAGER_DISABLE_UPDATE_CHECK true \
                --run 'export PYTHONPYCACHEPREFIX="''${XDG_CACHE_HOME:-$HOME/.cache}/google-cloud-sdk"'
            done
            runHook postInstall
          '';
        };
      coderabbit = _: {
        # Bun's Intl.Segmenter loads macOS host ICU data during completion generation.
        sandboxProfile = ''
          (allow file-read* (subpath "/usr/share/icu"))
        '';
        nativeBuildInputs = [
          prev.installShellFiles
          prev.unzip
        ];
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
      };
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
      _1password-cli = _: {
        nativeBuildInputs = [
          prev.installShellFiles
          prev.xar
          prev.cpio
        ];
        dontUnpack = true;
        dontStrip = true;
        installPhase = ''
          runHook preInstall
          xar -xf "$src"
          gzip -dc op.pkg/Payload | cpio -i --quiet
          install -Dm755 op "$out/bin/op"
          export HOME="$TMPDIR"
          installShellCompletion --cmd op \
            --bash <("$out/bin/op" completion bash) \
            --fish <("$out/bin/op" completion fish) \
            --zsh <("$out/bin/op" completion zsh)
          runHook postInstall
        '';
      };
      pandoc = _: {
        nativeBuildInputs = [ prev.lndir ];
        dontUnpack = true;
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
      powershell = row: {
        nativeBuildInputs = [
          prev.makeBinaryWrapper
          prev.unzip
        ];
        dontUnpack = true;
        dontStrip = true;
        installPhase = ''
          runHook preInstall
          mkdir -p "$out/bin" "$out/share/powershell"
          tar -xzf "$src" -C "$out/share/powershell"
          chmod +x "$out/share/powershell/pwsh"
          makeBinaryWrapper "$out/share/powershell/pwsh" "$out/bin/pwsh" \
            --set POWERSHELL_TELEMETRY_OPTOUT 1 \
            --set DOTNET_CLI_TELEMETRY_OPTOUT 1
          ${lib.concatMapAttrsStringSep "\n" (name: module: ''
            mkdir -p "$out/share/powershell/Modules/${name}"
            unzip -q ${srcOf module.asset} -d "$out/share/powershell/Modules/${name}/${
              module.version |> lib.splitString "-" |> lib.head
            }" -x "_rels/*" "package/*" "[[]Content_Types].xml" "*.nuspec"
          '') row.modules}
          runHook postInstall
        '';
        passthru.shellPath = "/bin/pwsh";
      };
      nerd-fonts-symbols-only = _: {
        sourceRoot = ".";
        installPhase = ''
          runHook preInstall
          install -Dm644 *.ttf -t "$out/share/fonts/truetype/NerdFonts/Symbols"
          runHook postInstall
        '';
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
        dontUnpack = true;
        installPhase = ''
          runHook preInstall
          install -Dm644 -t "$out/lib" "$src"/*${prev.stdenv.hostPlatform.extensions.sharedLibrary}
          runHook postInstall
        '';
      };
      bottom = _: {
        nativeBuildInputs = [ prev.installShellFiles ];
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
      ifcconvert = row: {
        dontUnpack = true;
        installPhase = ''
          runHook preInstall
          mkdir -p "$out/bin" "$out/libexec"
          cp -R "$src" "$out/libexec/ifcconvert"
          ln -s "$out/libexec/ifcconvert/${row.mainProgram}" "$out/bin/${row.mainProgram}"
          runHook postInstall
        '';
      };
    };

  mkBinaryRelease =
    name: recipe:
    let
      row = manifest.packages.${name};
    in
    prev.stdenvNoCC.mkDerivation (
      _finalAttrs:
      releaseHeader name row
      // lib.genAttrs [ "dontConfigure" "dontBuild" ] (_: true)
      // recipe row
      // {
        meta = {
          inherit (row) description homepage;
          license = lib.licenses.${row.license};
          platforms = builtins.attrNames row.assets;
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
      directory = ../packages;
    }
  );
}
