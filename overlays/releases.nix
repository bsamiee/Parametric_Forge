_final: prev:
let
  manifest = import ./manifest.nix;
  generatedPins = builtins.fromJSON (builtins.readFile ./generated.json);
  inherit (prev) lib;
  system = prev.stdenv.hostPlatform.system;

  srcOf =
    a:
    let
      src = generatedPins.${a.pin}.src;
    in
    if (a.fetch or (if src.type == "tarball" then "zip" else "url")) == "zip" then
      prev.fetchzip {
        url = a.url or src.url;
        hash = a.hash or src.sha256;
        stripRoot = a.stripRoot or true;
      }
    else
      prev.fetchurl {
        url = a.url or src.url;
        hash = a.hash or src.sha256;
      };

  linkTree = src: dst: "lndir -silent ${src} ${dst}";

  runtimeEnvAt =
    row: root:
    lib.genAttrs row.runtime.env.roots (_: root)
    // lib.mapAttrs (_: sub: "${root}/${sub}") row.runtime.env.paths;

  mkBinaryRelease =
    name: recipe:
    let
      row = manifest.packages.${name};
    in
    prev.stdenvNoCC.mkDerivation (
      {
        pname = name;
        inherit (row) version;
        src = srcOf row.assets.${system};
        dontConfigure = true;
        dontBuild = true;
        meta = {
          inherit (row) description homepage;
          license = lib.licenses.${row.license};
          platforms = builtins.attrNames row.assets;
        }
        // lib.optionalAttrs (row ? mainProgram) { inherit (row) mainProgram; };
      }
      // recipe row
    );

  optRuntime =
    row:
    let
      root = "${placeholder "out"}/${row.runtime.root}";
      installWrapper = name: target: ''
        makeWrapper ${lib.escapeShellArg "${root}/${target}"} "$out/bin/${name}" ${
          lib.concatStringsSep " " (
            lib.mapAttrsToList (var: value: "--set ${var} ${lib.escapeShellArg value}") (runtimeEnvAt row root)
          )
        }
      '';
    in
    {
      nativeBuildInputs = [
        prev.bash
        prev.lndir
        prev.makeWrapper
      ];
      dontUnpack = true;
      installPhase = ''
        runHook preInstall

        mkdir -p "$out/bin" "$out/${row.runtime.root}"
        ${linkTree ''"$src"'' ''"$out/${row.runtime.root}"''}
        ${lib.concatMapStringsSep "\n" (
          d:
          if d == "." then
            ''
              find "$src" -maxdepth 1 -type f -print0 | while IFS= read -r -d "" file; do
                [ "$(head -c 2 "$file")" = '#!' ] || continue
                rm -f "$out/${row.runtime.root}/$(basename "$file")"
                cp "$file" "$out/${row.runtime.root}/"
              done
              chmod -R u+w "$out/${row.runtime.root}"
              patchShebangs "$out/${row.runtime.root}"
            ''
          else
            ''
              rm -r "$out/${row.runtime.root}/${d}"
              cp -R "$src/${d}" "$out/${row.runtime.root}/${d}"
              chmod -R u+w "$out/${row.runtime.root}/${d}"
              patchShebangs "$out/${row.runtime.root}/${d}"
            ''
        ) row.runtime.shebangDirs}

        ${lib.concatStrings (lib.mapAttrsToList installWrapper row.runtime.wrappers)}
        runHook postInstall
      '';
      passthru.runtimeEnvAt = profile: runtimeEnvAt row "${profile}/${row.runtime.root}";
    };

  cliRelease =
    {
      binary,
      completion ? null,
      completionFile ? null,
      man ? null,
      unpack ? true,
    }:
    row:
    let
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
      nativeBuildInputs = [ prev.installShellFiles ];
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
    }
    // (if unpack then { sourceRoot = "."; } else { dontUnpack = true; });

  binaryInstall = { binaries }: _row: {
    dontUnpack = true;
    installPhase = ''
      runHook preInstall
      ${lib.concatMapStrings (binary: ''
        install -Dm755 "$src/${binary}" "$out/bin/${binary}"
      '') binaries}
      runHook postInstall
    '';
  };

  recipes = {
    gogcli = cliRelease {
      binary = "gog";
      completion = "completion";
    };
    hostinger = cliRelease {
      binary = "hostinger";
      completion = "completion";
      man = "manpages/*.1";
    };
    higgsfield = cliRelease {
      binary = "hf";
      completion = "completion";
    };
    ipsw = cliRelease {
      binary = "ipsw";
      completion = "completion";
      man = "manpages/*.1.gz";
    };
    mq = cliRelease {
      binary = ''"$src"'';
      completion = "completion";
      unpack = false;
    };
    single-file-cli = cliRelease {
      binary = ''"$src"'';
      unpack = false;
    };
    auto-editor = cliRelease {
      binary = ''"$src"'';
      unpack = false;
    };
    tscli = cliRelease { binary = "tscli"; };
    doctl = cliRelease {
      binary = "doctl";
      completion = "completion";
    };
    rclone = cliRelease {
      binary = ''"$src/rclone"'';
      completion = "completion";
      completionFile = "-";
      man = ''"$src/rclone.1"'';
      unpack = false;
    };
    awscli2 = _: {
      dontUnpack = true;
      dontFixup = true;
      nativeBuildInputs = [
        prev.xar
        prev.cpio
      ];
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
      dontUnpack = true;
      dontStrip = true;
      nativeBuildInputs = [
        prev.xar
        prev.cpio
      ];
      installPhase = ''
        runHook preInstall
        xar -xf "$src"
        cpio -idm --quiet < Payload
        install -Dm755 usr/local/sessionmanagerplugin/bin/session-manager-plugin "$out/bin/session-manager-plugin"
        runHook postInstall
      '';
    };
    pdfm-mcp = cliRelease { binary = "pdfm-mcp"; };
    bambu = cliRelease {
      binary = "bambu";
    };
    gemini-api = cliRelease {
      binary = "gemini-api";
      completion = "completion";
    };
    officecli = cliRelease {
      binary = ''"$src"'';
      unpack = false;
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
        nativeBuildInputs = [ prev.makeWrapper ];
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
    yq-go = cliRelease {
      binary = "yq_darwin_arm64";
      completion = "completion";
      man = "yq.1";
    };
    carapace = cliRelease { binary = "carapace"; };
    uv =
      row:
      cliRelease {
        binary = "*/uv";
        completion = "generate-shell-completion";
      } row
      // {
        postInstall = ''install -Dm755 -t "$out/bin" */uvx'';
      };
    oxfmt = cliRelease { binary = "oxfmt-aarch64-apple-darwin"; };
    coderabbit = _: {
      # Bun's Intl.Segmenter loads macOS host ICU data during completion generation.
      __noChroot = true;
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
      dontUnpack = true;
      nativeBuildInputs = [
        prev.xar
        prev.pbzx
        prev.cpio
      ];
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
    _1password-cli = _: {
      dontUnpack = true;
      dontStrip = true;
      nativeBuildInputs = [
        prev.installShellFiles
        prev.xar
        prev.cpio
      ];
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
    };
    pandoc = _: {
      dontUnpack = true;
      nativeBuildInputs = [ prev.lndir ];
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
      dontUnpack = true;
      dontStrip = true;
      nativeBuildInputs = [ prev.makeWrapper ];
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
      dontUnpack = true;
      dontStrip = true;
      nativeBuildInputs = [
        prev.makeWrapper
        prev.unzip
      ];
      installPhase = ''
        runHook preInstall
        mkdir -p "$out/bin" "$out/share/powershell"
        tar -xzf "$src" -C "$out/share/powershell"
        chmod +x "$out/share/powershell/pwsh"
        wrapProgram "$out/share/powershell/pwsh" \
          --prefix DYLD_FALLBACK_LIBRARY_PATH : "${
            lib.makeLibraryPath [
              prev.curl
              prev.icu
              prev.libuuid
              prev.libunwind
              prev.openssl
            ]
          }" \
          --set POWERSHELL_TELEMETRY_OPTOUT 1 \
          --set DOTNET_CLI_TELEMETRY_OPTOUT 1
        cp "$out/share/powershell/pwsh" "$out/bin/pwsh"
        ${lib.concatStrings (
          lib.mapAttrsToList (name: module: ''
            mkdir -p "$out/share/powershell/Modules/${name}"
            unzip -q ${srcOf module.asset} -d "$out/share/powershell/Modules/${name}/${lib.head (lib.splitString "-" module.version)}" -x "_rels/*" "package/*" "[[]Content_Types].xml" "*.nuspec"
          '') row.modules
        )}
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
    duckdb = _: {
      sourceRoot = ".";
      installPhase = ''
        runHook preInstall
        install -Dm755 duckdb "$out/bin/duckdb"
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
    vl-convert = binaryInstall { binaries = [ "vl-convert" ]; };
    diffenator3 = binaryInstall {
      binaries = [
        "diffenator3"
        "diff3proof"
      ];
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
    macmon = binaryInstall { binaries = [ "macmon" ]; };
    otel-desktop-viewer = binaryInstall { binaries = [ "otel-desktop-viewer" ]; };
    vtracer = cliRelease { binary = "vtracer"; };
    rive-cli = cliRelease { binary = "rive"; };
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
    swift-section =
      row:
      cliRelease { binary = "swift-section"; } row
      // {
        nativeBuildInputs = [
          prev.installShellFiles
          prev.unzip
        ];
      };
    fontc = cliRelease { binary = "fontc"; };
    energyplus = optRuntime;
    openstudio = optRuntime;
  };
in
{
  local = prev.lib.makeScope prev.newScope (
    self:
    lib.mapAttrs mkBinaryRelease recipes
    // lib.filesystem.packagesFromDirectoryRecursive {
      inherit (self) callPackage;
      directory = ../packages;
    }
  );
}
