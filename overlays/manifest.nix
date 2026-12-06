let
  generatedPins = builtins.fromJSON (builtins.readFile ./generated.json);
  pinAsset =
    pin:
    {
      inherit pin;
      inherit (generatedPins.${pin}.src) url;
      hash = generatedPins.${pin}.src.sha256;
    }
    // (if generatedPins.${pin}.src.type == "tarball" then { fetch = "zip"; } else { });
  designSource =
    name:
    let
      pin = "design-${name}";
    in
    {
      sourcePackage = name;
      asset = pinAsset pin;
      inherit (generatedPins.${pin}) version;
    };
  v =
    builtins.mapAttrs
      (_: pin: builtins.head (builtins.match "v([^/]+)/.*" generatedPins.${pin}.version))
      {
        openstudio = "openstudio-aarch64-darwin";
        energyplus = "energyplus-aarch64-darwin";
      };
in
{
  packages = {
    nvfetcher-current = {
      asset = pinAsset "nvfetcher";
      inherit (generatedPins.nvfetcher) version;
    };
    jdupes-current = {
      sourcePackage = "jdupes";
      asset = pinAsset "jdupes";
      inherit (generatedPins.jdupes) version;
    };
    zellij-current = {
      sourcePackage = "zellij-unwrapped";
      asset = pinAsset "zellij";
      inherit (generatedPins.zellij) version;
      patches = [
        {
          rev = "2d26ee5c630eec3f958493da466c2122d8f75584";
          hash = "sha256-S+H0wEirFrTLRUkqH2kDVzzLXm0pEmRhQNatU8Ra1X4=";
        }
        {
          rev = "c340372545d0533fee95b49e181ba75cec086565";
          hash = "sha256-aywZmbGjd+gm62h6GAuX8tngZiB52b3pNEq0jcFfGNo=";
        }
        {
          rev = "bc4a09876518590663317c0d76bf0eb92440bd9a";
          hash = "sha256-3ipG5LTUss0MgGiltlaJJyX3jQWt9FHLRqeYpqrRWh8=";
        }
        {
          rev = "b161064bb7f824c31ce5c6480b297b8b800c326c";
          hash = "sha256-wlSW7XAEXvp4EVWYlrp2GpZyWJkoXSWDjuCiTf4YXFE=";
        }
      ];
    };
    atuin-current = {
      sourcePackage = "atuin";
      asset = pinAsset "atuin";
      inherit (generatedPins.atuin) version;
    };
    bottom-current = {
      sourcePackage = "bottom";
      asset = pinAsset "bottom";
      inherit
        ((fromTOML (builtins.readFile (./. + "/${generatedPins.bottom.extract."Cargo.toml"}"))).package)
        version
        ;
    };
    mise-current = {
      sourcePackage = "mise";
      asset = pinAsset "mise";
      inherit (generatedPins.mise) version;
    };
    ffmpeg-full-current = {
      sourcePackage = "ffmpeg-full";
      sourceInputs.whisper-cpp = "whisper-cpp-current";
      asset = pinAsset "ffmpeg";
      inherit (generatedPins.ffmpeg) version;
    };
    yt-dlp-current = {
      sourcePackage = "yt-dlp";
      sourceInputs.ffmpeg-headless = "ffmpeg-full-current";
      asset = pinAsset "yt-dlp";
      inherit (generatedPins.yt-dlp) version;
    };
    gallery-dl-current = {
      sourcePackage = "gallery-dl";
      sourceInputs.yt-dlp = "yt-dlp-current";
      asset = pinAsset "gallery-dl";
      inherit (generatedPins.gallery-dl) version;
    };
    mpv-current = {
      sourcePackage = "mpv-unwrapped";
      asset = pinAsset "mpv";
      inherit (generatedPins.mpv) version;
    };
    whisper-cpp-current = {
      sourcePackage = "whisper-cpp";
      sourceOverride.coreMLSupport = false;
      asset = pinAsset "whisper-cpp";
      inherit (generatedPins.whisper-cpp) version;
    };
    openexr-current = {
      sourcePackage = "openexr";
      asset = pinAsset "openexr";
      inherit (generatedPins.openexr) version;
    };
    opencolorio-current = {
      sourcePackage = "opencolorio";
      sourceOverride.pythonBindings = false;
      sourceInputs.openexr = "openexr-current";
      asset = pinAsset "opencolorio";
      inherit (generatedPins.opencolorio) version;
    };
    openimageio-current = {
      sourcePackage = "openimageio";
      sourceOverride.enablePython = false;
      sourceInputs = {
        openexr = "openexr-current";
        opencolorio = "opencolorio-current";
      };
      asset = pinAsset "openimageio";
      inherit (generatedPins.openimageio) version;
    };
    vips-current = {
      sourcePackage = "vips";
      sourceInputs.openexr = "openexr-current";
      asset = pinAsset "vips";
      inherit (generatedPins.vips) version;
    };
    manim-current = {
      sourcePackage = "manim";
      asset = pinAsset "manim";
      inherit (generatedPins.manim) version;
    };
    assimp-current = {
      sourcePackage = "assimp";
      asset = pinAsset "assimp";
      inherit (generatedPins.assimp) version;
    };
    zsh-you-should-use-current = {
      sourcePackage = "zsh-you-should-use";
    };
    wireshark-cli-current = {
      sourcePackage = "wireshark-cli";
      asset = pinAsset "wireshark";
      inherit (generatedPins.wireshark) version;
    };
    exiftool-current = {
      asset = pinAsset "exiftool";
      inherit (generatedPins.exiftool) version;
    };
    ocrmypdf-current = {
      pythonPackages =
        builtins.mapAttrs
          (_: pin: {
            asset = pinAsset pin;
            inherit (generatedPins.${pin}) version;
          })
          {
            ocrmypdf = "ocrmypdf";
            pikepdf = "ocr-pikepdf";
            pydantic = "ocr-pydantic";
            pydantic-core = "ocr-pydantic-core";
            pypdfium2 = "ocr-pypdfium2";
          };
    };
    tesseract-current = {
      asset = pinAsset "tesseract";
      inherit (generatedPins.tesseract) version;
    };
    vl-convert = {
      version = generatedPins.vl-convert-aarch64-darwin.version;
      assets.aarch64-darwin = pinAsset "vl-convert-aarch64-darwin";
      license = "bsd3";
      description = "Vega and Vega-Lite spec export to SVG, PNG, JPEG, and PDF";
      homepage = "https://github.com/vega/vl-convert";
      mainProgram = "vl-convert";
    };
    diffenator3 = {
      version = generatedPins.diffenator3-aarch64-darwin.version;
      assets.aarch64-darwin = pinAsset "diffenator3-aarch64-darwin";
      license = "asl20";
      description = "Font version comparison over tables, kerning, glyphs, and rendered words";
      homepage = "https://github.com/googlefonts/diffenator3";
      mainProgram = "diffenator3";
    };
    fontc-current = {
      version = generatedPins.fontc-aarch64-darwin.version;
      assets.aarch64-darwin = pinAsset "fontc-aarch64-darwin";
      license = "asl20";
      description = "Font compiler from UFO, Glyphs, and designspace sources";
      homepage = "https://github.com/googlefonts/fontc";
      mainProgram = "fontc";
    };
    fontforge-current = {
      sourcePackage = "fontforge";
      patches = [
        {
          rev = "fbc4114e1af657b0889f78d24f70c4d56937d189";
          hash = "sha256-ALyD7faiy1RuOXyTTG+U+ab+9w4KA6bVZOGXrK6WqGA=";
        }
        {
          rev = "763b8fc6d05815282b83f9668d23cd2fe58e310a";
          hash = "sha256-q+HQoEldmaWfWwUbEkadQCHotGARuArIxfFfEH4k6Zc=";
        }
      ];
    };
    fontheight-cli = {
      asset = pinAsset "fontheight-cli";
      inherit (generatedPins.fontheight-cli) version;
      license = "asl20";
      description = "Vertical extents a font reaches on shaped words of each language";
      homepage = "https://github.com/googlefonts/fontheight";
      mainProgram = "fontheight";
    };
    scheherazade-new-current = designSource "scheherazade-new";
    nerd-fonts-symbols-only-current = designSource "nerd-fonts-symbols-only" // {
      sourcePackage = "nerd-fonts.symbols-only";
    };
    harfbuzz-current = designSource "harfbuzz" // {
      sourceOverride = {
        withVector = true;
        withRaster = true;
        withCairo = true;
        withIntrospection = false;
      };
    };
    mupdf-current = designSource "mupdf" // {
      sourceOverride.enableGL = false;
    };
    fonttools-current = designSource "fonttools";

    utiluti = {
      version = generatedPins.design-utiluti.version;
      assets.aarch64-darwin = pinAsset "design-utiluti";
      license = "asl20";
      description = "Native macOS file and URL application associations";
      homepage = "https://github.com/scriptingosx/utiluti";
      mainProgram = "utiluti";
    };

    pandoc-current = {
      version = generatedPins.design-pandoc-aarch64-darwin.version;
      assets.aarch64-darwin = pinAsset "design-pandoc-aarch64-darwin";
      license = "gpl2Plus";
      description = "Universal document converter";
      homepage = "https://pandoc.org/";
      mainProgram = "pandoc";
    };

    _1password-cli-current = {
      version = generatedPins."1password-cli-aarch64-darwin".version;
      assets.aarch64-darwin = pinAsset "1password-cli-aarch64-darwin";
      license = "unfree";
      description = "1Password command-line tool";
      homepage = "https://developer.1password.com/docs/cli/";
      mainProgram = "op";
    };

    verapdf-current = {
      version = generatedPins.design-verapdf-cli.version;
      assets.aarch64-darwin = pinAsset "design-verapdf-cli";
      license = "mpl20";
      description = "Current veraPDF conformance inspection on the current Temurin Java runtime";
      homepage = "https://verapdf.org/";
      mainProgram = "verapdf";
    };

    svgo-current = {
      sourcePackage = "svgo";
      patches = [
        {
          rev = "7b0c68659bcd687de2387578eebe7ad6b834ab7c";
          hash = "sha256-DjjO5OVeNXiTOhJFsa7Ymdf4NE244aWsWEqQg++J06s=";
        }
        {
          rev = "31194fb4b3b592d7a65956f8f3b343b9fd6b80a6";
          hash = "sha256-Ogue9B88TXEIAJYxNh85SXJ0wlLTmg0YFci9E7eBo8Q=";
        }
      ];
    };

    gogcli-current = {
      version = generatedPins.gogcli-aarch64-darwin.version;
      assets.aarch64-darwin = pinAsset "gogcli-aarch64-darwin";
      license = "mit";
      description = "Google Workspace command-line client for Gmail, Calendar, Drive, Docs, Sheets, and Slides";
      homepage = "https://gogcli.sh/";
      mainProgram = "gog";
    };

    hostinger = {
      version = generatedPins.hostinger-aarch64-darwin.version;
      assets.aarch64-darwin = pinAsset "hostinger-aarch64-darwin";
      license = "mit";
      description = "Hostinger API command-line client for VPS, DNS, domains, mail, and hosting";
      homepage = "https://github.com/hostinger/api-cli";
      mainProgram = "hostinger";
    };

    higgsfield = {
      version = generatedPins.higgsfield-aarch64-darwin.version;
      assets.aarch64-darwin = pinAsset "higgsfield-aarch64-darwin";
      license = "mit";
      description = "Higgsfield CLI: image, video, and marketing generation on a Higgsfield plan";
      homepage = "https://github.com/higgsfield-ai/cli";
      mainProgram = "higgsfield";
    };

    awscli2-current = {
      version = generatedPins.awscli-aarch64-darwin.version;
      assets.aarch64-darwin = pinAsset "awscli-aarch64-darwin";
      license = "asl20";
      description = "AWS Command Line Interface v2, the official bundled installer build";
      homepage = "https://aws.amazon.com/cli/";
      mainProgram = "aws";
    };

    ssm-session-manager-plugin-current = {
      version = generatedPins.session-manager-plugin-aarch64-darwin.version;
      assets.aarch64-darwin = pinAsset "session-manager-plugin-aarch64-darwin";
      license = "asl20";
      description = "AWS CLI plugin for Session Manager shells, port forwarding, and ECS Exec";
      homepage = "https://github.com/aws/session-manager-plugin";
      mainProgram = "session-manager-plugin";
    };

    doctl-current = {
      version = generatedPins.doctl-aarch64-darwin.version;
      assets.aarch64-darwin = pinAsset "doctl-aarch64-darwin";
      license = "asl20";
      description = "DigitalOcean command-line client for Droplets, DNS, Spaces keys, Kubernetes, Apps, and the account";
      homepage = "https://github.com/digitalocean/doctl";
      mainProgram = "doctl";
    };

    rclone-current = {
      version = generatedPins.rclone-aarch64-darwin.version;
      assets.aarch64-darwin = pinAsset "rclone-aarch64-darwin";
      license = "mit";
      description = "rclone beta build of each master commit: cloud, object-store, and SFTP remotes";
      homepage = "https://rclone.org/downloads/#beta";
      mainProgram = "rclone";
    };

    swift-section = {
      version = generatedPins.swift-section-aarch64-darwin.version;
      assets.aarch64-darwin = pinAsset "swift-section-aarch64-darwin";
      license = "mit";
      description = "Swift interface, type metadata, and Objective-C declarations of a Mach-O file or dyld shared cache";
      homepage = "https://github.com/MxIris-Reverse-Engineering/MachOSwiftSection";
      mainProgram = "swift-section";
    };

    ifcconvert = {
      version = generatedPins.ifcconvert-aarch64-darwin.version;
      assets.aarch64-darwin = pinAsset "ifcconvert-aarch64-darwin" // {
        stripRoot = false;
      };
      license = "lgpl3Plus";
      description = "IFC geometry to glTF, OBJ, SVG, and STEP";
      homepage = "https://ifcopenshell.org";
      mainProgram = "IfcConvert";
    };

    ipsw-current = {
      version = generatedPins.ipsw-aarch64-darwin.version;
      assets.aarch64-darwin = pinAsset "ipsw-aarch64-darwin";
      license = "mit";
      description = "Mach-O, dyld shared cache, code signature, asset catalog, plist, and crash log reader";
      homepage = "https://github.com/blacktop/ipsw";
      mainProgram = "ipsw";
    };

    macmon-current = {
      version = generatedPins.macmon-aarch64-darwin.version;
      assets.aarch64-darwin = pinAsset "macmon-aarch64-darwin" // {
        stripRoot = false;
      };
      license = "mit";
      description = "Apple Silicon CPU, GPU, ANE, power, disk, network, and battery monitor without sudo";
      homepage = "https://github.com/vladkens/macmon";
      mainProgram = "macmon";
    };

    perfetto-current = {
      version = generatedPins.perfetto-aarch64-darwin.version;
      assets.aarch64-darwin = pinAsset "perfetto-aarch64-darwin";
      license = "asl20";
      description = "SQL queries over Perfetto and Chrome traces, and trace format conversion";
      homepage = "https://perfetto.dev/";
      mainProgram = "trace_processor_shell";
    };

    mq = {
      version = generatedPins.mq-aarch64-darwin.version;
      assets.aarch64-darwin = pinAsset "mq-aarch64-darwin";
      license = "mit";
      description = "jq-style queries and edits over Markdown structure";
      homepage = "https://mqlang.org/";
      mainProgram = "mq";
    };

    single-file-cli-current = {
      version = generatedPins.single-file-aarch64-darwin.version;
      assets.aarch64-darwin = pinAsset "single-file-aarch64-darwin";
      license = "agpl3Plus";
      description = "Saves a web page with its resources as one HTML file through Chrome";
      homepage = "https://github.com/gildas-lormeau/single-file-cli";
      mainProgram = "single-file";
    };

    auto-editor-current = {
      version = generatedPins.auto-editor-aarch64-darwin.version;
      assets.aarch64-darwin = pinAsset "auto-editor-aarch64-darwin";
      license = "unlicense";
      description = "Cuts media by loudness and motion and exports timelines Premiere, Resolve, and Final Cut open";
      homepage = "https://auto-editor.com";
      mainProgram = "auto-editor";
    };

    otel-desktop-viewer-current = {
      version = generatedPins.otel-desktop-viewer-aarch64-darwin.version;
      assets.aarch64-darwin = pinAsset "otel-desktop-viewer-aarch64-darwin" // {
        stripRoot = false;
      };
      license = "asl20";
      description = "OpenTelemetry OTLP receiver with a DuckDB store, query commands, and a browser viewer";
      homepage = "https://github.com/CtrlSpice/otel-desktop-viewer";
      mainProgram = "otel-desktop-viewer";
    };

    rive-cli = {
      version = generatedPins.rive-cli-aarch64-darwin.version;
      assets.aarch64-darwin = pinAsset "rive-cli-aarch64-darwin";
      license = "unfree";
      description = "Rive scene build, verify, and capture command line";
      homepage = "https://rive.app/";
      mainProgram = "rive";
    };

    vtracer-current = {
      version = generatedPins.vtracer-aarch64-darwin.version;
      assets.aarch64-darwin = pinAsset "vtracer-aarch64-darwin";
      license = "mit";
      description = "Color raster image to SVG path tracing";
      homepage = "https://github.com/visioncortex/vtracer";
      mainProgram = "vtracer";
    };

    curl-impersonate-current = {
      version = generatedPins.curl-impersonate-aarch64-darwin.version;
      assets.aarch64-darwin = pinAsset "curl-impersonate-aarch64-darwin" // {
        stripRoot = false;
      };
      license = "mit";
      description = "curl build that sends browser TLS and HTTP/2 fingerprints";
      homepage = "https://github.com/lexiforest/curl-impersonate";
      mainProgram = "curl-impersonate";
    };

    gemini-api = {
      version = generatedPins.gemini-api-aarch64-darwin.version;
      assets.aarch64-darwin = pinAsset "gemini-api-aarch64-darwin";
      license = "asl20";
      description = "Gemini Interactions API command-line client for generation, media analysis, files, and managed agents";
      homepage = "https://github.com/google-gemini/gemini-api-cli";
      mainProgram = "gemini-api";
    };

    pdfm-mcp = {
      version = generatedPins.pdfm-mcp-aarch64-darwin.version;
      assets.aarch64-darwin = pinAsset "pdfm-mcp-aarch64-darwin";
      license = "mit";
      description = "Parallels Desktop MCP server for VM power, guest exec, input, screen capture, snapshots, and settings";
      homepage = "https://github.com/Parallels/pdfm-mcp";
      mainProgram = "pdfm-mcp";
    };

    bambu = {
      version = generatedPins.bambu-aarch64-darwin.version;
      assets.aarch64-darwin = pinAsset "bambu-aarch64-darwin";
      license = "mit";
      description = "Bambu Lab printer command-line client over LAN for slicing, preflight, print control, and monitoring";
      homepage = "https://github.com/voska/bambu";
      mainProgram = "bambu";
    };

    tscli-current = {
      version = generatedPins.tscli-aarch64-darwin.version;
      assets.aarch64-darwin = pinAsset "tscli-aarch64-darwin";
      license = "mit";
      description = "Tailscale HTTP API command-line client for devices, keys, policy, and services";
      homepage = "https://github.com/jaxxstorm/tscli";
      mainProgram = "tscli";
    };

    officecli-current = {
      version = generatedPins.officecli-aarch64-darwin.version;
      assets.aarch64-darwin = pinAsset "officecli-aarch64-darwin";
      license = "asl20";
      description = "Reads, queries, edits, and renders Word, Excel, and PowerPoint files";
      homepage = "https://github.com/iOfficeAI/OfficeCLI";
      mainProgram = "officecli";
    };

    gam-current = {
      version = builtins.head (
        builtins.match "[^/]+/gam-([^/]+)-macos[0-9.]+-arm64[.]tar[.]xz" generatedPins.gam-aarch64-darwin.version
      );
      assets.aarch64-darwin = pinAsset "gam-aarch64-darwin";
      license = "asl20";
      description = "Google Workspace administration command-line client";
      homepage = "https://github.com/GAM-team/GAM";
      mainProgram = "gam";
    };

    google-cloud-sdk-current = {
      version = generatedPins.google-cloud-sdk-aarch64-darwin.version;
      assets.aarch64-darwin = pinAsset "google-cloud-sdk-aarch64-darwin";
      license = "asl20";
      description = "Google Cloud CLI: gcloud with its alpha, beta, and preview tracks, bq, and gsutil";
      homepage = "https://cloud.google.com/sdk/";
      mainProgram = "gcloud";
    };

    yq-go-current = {
      version = generatedPins.yq-aarch64-darwin.version;
      assets.aarch64-darwin = pinAsset "yq-aarch64-darwin";
      license = "mit";
      description = "YAML, JSON, XML, CSV, TOML, and properties processor";
      homepage = "https://mikefarah.gitbook.io/yq/";
      mainProgram = "yq";
    };

    carapace-current = {
      version = generatedPins.carapace-aarch64-darwin.version;
      assets.aarch64-darwin = pinAsset "carapace-aarch64-darwin";
      license = "mit";
      description = "Multi-shell multi-command argument completer";
      homepage = "https://carapace.sh";
      mainProgram = "carapace";
    };

    uv-current = {
      version = generatedPins.uv-aarch64-darwin.version;
      assets.aarch64-darwin = pinAsset "uv-aarch64-darwin";
      license = "asl20";
      description = "Python package and project manager";
      homepage = "https://docs.astral.sh/uv/";
      mainProgram = "uv";
    };

    oxfmt-current = {
      version = generatedPins.oxfmt-aarch64-darwin.version;
      assets.aarch64-darwin = pinAsset "oxfmt-aarch64-darwin";
      license = "mit";
      description = "Oxc formatter for the JavaScript ecosystem and JSON";
      homepage = "https://oxc.rs/docs/guide/usage/formatter";
      mainProgram = "oxfmt";
    };

    coderabbit = {
      version = generatedPins.coderabbit-aarch64-darwin.version;
      assets.aarch64-darwin = pinAsset "coderabbit-aarch64-darwin";
      license = "unfree";
      description = "CodeRabbit AI review of local Git changes, with NDJSON findings in agent mode";
      homepage = "https://docs.coderabbit.ai/cli";
      mainProgram = "coderabbit";
    };

    powershell-current = {
      sourcePackage = "powershell";
      asset = pinAsset "powershell-aarch64-darwin";
      inherit (generatedPins.powershell-aarch64-darwin) version;
      modules = {
        ExchangeOnlineManagement = {
          asset = pinAsset "exchange-online-management";
          inherit (generatedPins.exchange-online-management) version;
        };
        MicrosoftTeams = {
          asset = pinAsset "microsoft-teams-module";
          inherit (generatedPins.microsoft-teams-module) version;
        };
        "PnP.PowerShell" = {
          asset = pinAsset "pnp-powershell";
          inherit (generatedPins.pnp-powershell) version;
        };
      };
    };

    duckdb-current = {
      version = generatedPins.duckdb-aarch64-darwin.version;
      assets.aarch64-darwin = pinAsset "duckdb-aarch64-darwin";
      license = "mit";
      description = "In-process analytical SQL database CLI";
      homepage = "https://duckdb.org/";
      mainProgram = "duckdb";
    };

    sqlean = {
      version = generatedPins.sqlean-aarch64-darwin.version;
      assets.aarch64-darwin = pinAsset "sqlean-aarch64-darwin" // {
        stripRoot = false;
      };
      license = "mit";
      projection.package = true;
      description = "Bundled SQLite extension libraries from SQLean";
      homepage = "https://github.com/nalgeon/sqlean";
    };

    openstudio = {
      version = v.openstudio;
      assets.aarch64-darwin = pinAsset "openstudio-aarch64-darwin";
      license = "bsd3";
      runtime = {
        root = "opt/openstudio";
        shebangDirs = [ "bin" ];
        env = {
          roots = [ ];
          paths = {
            OPENSTUDIO_RADIANCE_ROOT = "Radiance";
          };
        };
        wrappers = {
          openstudio = "bin/openstudio";
          openstudio-install-utility = "bin/install_utility";
        };
      };
      description = "OpenStudio SDK and CLI for whole-building energy modeling";
      homepage = "https://openstudio.net";
      mainProgram = "openstudio";
    };

    energyplus = {
      version = v.energyplus;
      assets.aarch64-darwin = pinAsset "energyplus-aarch64-darwin";
      license = "bsd3";
      runtime = {
        root = "opt/energyplus";
        shebangDirs = [ "." ];
        env = {
          roots = [ "ENERGYPLUS_DIR" ];
          paths = { };
        };
        wrappers = {
          energyplus = "energyplus";
          "energyplus-${v.energyplus}" = "energyplus";
          runenergyplus = "runenergyplus";
          runepmacro = "runepmacro";
          runreadvars = "runreadvars";
          EPMacro = "EPMacro";
          ExpandObjects = "ExpandObjects";
          ConvertInputFormat = "ConvertInputFormat";
          "ConvertInputFormat-${v.energyplus}" = "ConvertInputFormat";
        };
      };
      description = "Whole building energy simulation runtime";
      homepage = "https://energyplus.net";
      mainProgram = "energyplus";
    };
  };

  extensions = {
    zellij-plugins = {
      source = "fetchurl";
      rows = {
        zellij_forgot = pinAsset "zellij-forgot" // {
          license = "MIT";
          permissions = [
            "ReadApplicationState"
            "ChangeApplicationState"
          ];
        };
      };
    };
    blender-modules = {
      source = "fetchurl";
      rows.debugpy = pinAsset "debugpy" // {
        inherit (generatedPins.debugpy) version;
      };
    };
    node-modules = {
      source = "fetchurl";
      rows.jsonc-parser = pinAsset "jsonc-parser" // {
        inherit (generatedPins.jsonc-parser) version;
      };
    };
    unreal-modules = {
      source = "fetchurl";
      rows.debugpy = pinAsset "unreal-debugpy" // {
        inherit (generatedPins.unreal-debugpy) version;
      };
    };
    duckdb-extensions = {
      source = "fetchurl";
      rows = {
        spatial = pinAsset "duckdb-spatial-aarch64-darwin" // {
          load = true;
        };
        excel = pinAsset "duckdb-excel-aarch64-darwin" // {
          load = true;
        };
        httpfs = pinAsset "duckdb-httpfs-aarch64-darwin";
        sqlite_scanner = pinAsset "duckdb-sqlite-scanner-aarch64-darwin";
        fts = pinAsset "duckdb-fts-aarch64-darwin";
      };
    };
    npm-tools = {
      source = "npm";
      rows =
        builtins.mapAttrs
          (
            _: row:
            removeAttrs row [ "pin" ]
            // {
              asset = pinAsset row.pin;
              inherit (generatedPins.${row.pin}) version;
            }
          )
          {
            "@adobe/aio-cli" = {
              pin = "aio-cli";
              commands = [ "aio" ];
              license = "Apache-2.0";
              env = {
                AIO_TELEMETRY_DISABLED = "1";
                AIO_SKIP_NEW_VERSION_CHECK = "1";
              };
            };
            "@aredotna/cli" = {
              pin = "aredotna-cli";
              commands = [ "arena" ];
              license = "MIT";
            };
            "@electron/asar" = {
              pin = "electron-asar";
              commands = [ "asar" ];
              license = "MIT";
            };
            "@gltf-transform/cli" = {
              pin = "gltf-transform-cli";
              commands = [ "gltf-transform" ];
              license = "MIT";
            };
            "@modelcontextprotocol/inspector" = {
              pin = "mcp-inspector";
              commands = [
                "mcp-inspector"
                "mcpdo"
              ];
              license = "Apache-2.0 AND MIT";
            };
            "@mermaid-js/mermaid-cli" = {
              pin = "mermaid-cli";
              commands = [ "mmdc" ];
              license = "MIT";
            };
            "@nexrender/cli" = {
              pin = "nexrender-cli";
              commands = [ "nexrender-cli" ];
              license = "MIT";
            };
            "@n8n/cli" = {
              pin = "n8n-cli";
              commands = [ "n8n-cli" ];
              license = "SUL-1.0";
            };
            "@pnp/cli-microsoft365" = {
              pin = "m365-cli";
              commands = [ "m365" ];
              license = "MIT";
              env.CLIMICROSOFT365_NOUPDATE = "1";
            };
            "@tavily/cli" = {
              pin = "tavily-cli";
              commands = [ "tvly" ];
              license = "MIT";
            };
            bambu-printer-mcp = {
              pin = "bambu-printer-mcp";
              commands = [ "bambu-printer-mcp" ];
              license = "GPL-2.0";
              env.BAMBU_MODEL = "h2d";
            };
            cf = {
              pin = "cloudflare-cf";
              commands = [ "cf" ];
              license = "Apache-2.0";
            };
            chrome-devtools-mcp = {
              pin = "chrome-devtools-mcp";
              commands = [ "chrome-devtools" ];
              license = "Apache-2.0";
              env.CHROME_DEVTOOLS_MCP_NO_UPDATE_CHECKS = "1";
            };
            ctx7 = {
              pin = "ctx7";
              commands = [ "ctx7" ];
              license = "MIT";
              env.CTX7_TELEMETRY_DISABLED = "1";
            };
            defuddle = {
              pin = "defuddle";
              commands = [ "defuddle" ];
              license = "MIT";
            };
            hyperframes = {
              pin = "hyperframes";
              commands = [ "hyperframes" ];
              license = "Apache-2.0";
              env = {
                HYPERFRAMES_NO_TELEMETRY = "1";
                HYPERFRAMES_NO_UPDATE_CHECK = "1";
              };
            };
            mcp-remote = {
              pin = "mcp-remote";
              commands = [ "mcp-remote" ];
              license = "MIT";
            };
          };
    };
    dotnet-tools = {
      source = "nuget";
      rows =
        builtins.mapAttrs
          (
            _: row:
            removeAttrs row [ "pin" ]
            // {
              asset = pinAsset row.pin;
              inherit (generatedPins.${row.pin}) version;
            }
          )
          {
            "Microsoft.AITools.BinlogMcp" = {
              pin = "binlog-mcp";
              commands = [ "binlog-mcp" ];
              license = "unfree";
            };
            "RoslynCodeLens.Mcp" = {
              pin = "roslyn-codelens-mcp";
              commands = [ "roslyn-codelens-mcp" ];
              license = "MIT";
            };
          };
    };
    uv-tools = {
      source = "uvx";
      rows = {
        afdko = {
          inherit (generatedPins.afdko) version;
          commands = [
            "spot"
            "tx"
            "otfautohint"
            "makeotf"
            "ttxn"
            "sfntdiff"
          ];
          license = "Apache-2.0";
        };
        fontmake = {
          inherit (generatedPins.fontmake) version;
          extras = [ "pathops" ];
          commands = [ "fontmake" ];
          license = "Apache-2.0";
        };
        foundrytools-cli = {
          inherit (generatedPins.foundrytools-cli) version;
          commands = [ "ftcli" ];
          license = "MIT";
        };
        glyphsLib = {
          inherit (generatedPins.glyphslib) version;
          commands = [
            "glyphs2ufo"
            "ufo2glyphs"
          ];
          license = "Apache-2.0";
        };
        hyperglot = {
          inherit (generatedPins.hyperglot) version;
          commands = [
            "hyperglot"
            "hyperglot-data"
            "hyperglot-report"
          ];
          license = "Apache-2.0";
        };
        nanoemoji = {
          inherit (generatedPins.nanoemoji) version;
          commands = [ "nanoemoji" ];
          license = "Apache-2.0";
        };
        youseedee = {
          inherit (generatedPins.youseedee) version;
          commands = [ "youseedee" ];
          license = "Apache-2.0";
        };
        notebooklm-py = {
          inherit (generatedPins.notebooklm-py) version;
          extras = [
            "browser"
            "cookies"
            "headless"
          ];
          commands = [ "notebooklm" ];
          license = "MIT";
        };
        opentimelineio = {
          inherit (generatedPins.opentimelineio) version;
          withPackages = map (pin: "${pin}==${generatedPins.${pin}.version}") [
            "otio-fcp-adapter"
            "otio-fcpx-xml-adapter"
            "otio-aaf-adapter"
          ];
          commands = [
            "otiotool"
            "otioconvert"
            "otiocat"
            "otiostat"
            "otiopluginfo"
          ];
          license = "Apache-2.0";
        };
        py-aep = {
          inherit (generatedPins.py-aep) version;
          commands = [
            "aep-inspect"
            "aep-compare"
            "aep-validate"
            "aep-visualize"
          ];
          license = "MIT";
        };
        ifcquery = {
          inherit (generatedPins.ifcquery) version;
          withPackages = [ "ifctester==${generatedPins.ifctester.version}" ];
          commands = [ "ifcquery" ];
          launchers.ifctester = "python -I -m ifctester";
          license = "LGPL-3.0-or-later";
        };
        blender-asset-tracer = {
          inherit (generatedPins.blender-asset-tracer) version;
          commands = [ ];
          launchers.blender-asset-tracer = "bat";
          license = "GPL-3.0-or-later";
        };
        debugpy = {
          inherit (generatedPins.debugpy) version;
          python = "3.15";
          commands = [
            "debugpy"
            "debugpy-adapter"
          ];
          license = "MIT";
        };
        blender-mcp = {
          inherit (generatedPins.blender-mcp) version;
          git = generatedPins.blender-mcp.src.url;
          subdirectory = "mcp";
          commands = [ "blender-mcp" ];
          license = "GPL-3.0-or-later";
        };
        mcp-for-blender = {
          inherit (generatedPins.mcp-for-blender) version;
          commands = [ "mcp-for-blender" ];
          license = "MIT";
        };
        mcp-proxy-for-aws-cli = {
          inherit (generatedPins.mcp-proxy-for-aws-cli) version;
          commands = [ "mcp-proxy-for-aws-cli" ];
          license = "Apache-2.0";
        };
        psd-tools = {
          inherit (generatedPins.psd-tools) version;
          commands = [ "psd-tools" ];
          license = "MIT";
        };
        psd2svg = {
          inherit (generatedPins.psd2svg) version;
          commands = [ "psd2svg" ];
          license = "MIT";
        };
        pymobiledevice3 = {
          inherit (generatedPins.pymobiledevice3) version;
          commands = [ "pymobiledevice3" ];
          license = "GPL-3.0-or-later";
        };
        trafilatura = {
          inherit (generatedPins.trafilatura) version;
          commands = [ "trafilatura" ];
          license = "Apache-2.0";
        };
      };
    };
    models = {
      source = "fetchurl";
      rows = {
        "ggml-large-v3-turbo-q5_0.bin" = {
          base = "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1";
          hash = "sha256-OUIhcJzVrR9AxG5gMcphvOiJMebgiMGIKUxtWlX/p+I=";
          license = "MIT";
          flag = "-m";
        };
        "ggml-silero-v6.2.0.bin" = {
          base = "https://huggingface.co/ggml-org/whisper-vad/resolve/9ffd54a1e1ee413ddf265af9913beaf518d1639b";
          hash = "sha256-KqJpt4XutTqCmDogUB3ffB2cSOM6tjpBORrGyff7aYc=";
          license = "MIT";
          flag = "-vm";
        };
      };
    };
  };
}
