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
  v =
    builtins.mapAttrs
      (_: pin: builtins.head (builtins.match "v([^/]+)/.*" generatedPins.${pin}.version))
      {
        openstudio = "openstudio-aarch64-darwin";
        energyplus = "energyplus-aarch64-darwin";
      };
  mkPackage =
    name:
    {
      pin ? "${name}-aarch64-darwin",
      version ? generatedPins.${pin}.version,
      stripRoot ? null,
      mainProgram ? name,
      ...
    }@args:
    removeAttrs args [
      "pin"
      "stripRoot"
      "mainProgram"
    ]
    // {
      inherit version;
      assets.aarch64-darwin = pinAsset pin // (if stripRoot != null then { inherit stripRoot; } else { });
    }
    // (if mainProgram != null then { inherit mainProgram; } else { });
  mkPinnedTool =
    name:
    {
      pin ? name,
      commands ? [ name ],
      ...
    }@row:
    removeAttrs row [ "pin" ]
    // {
      inherit commands;
      asset = pinAsset pin;
      inherit (generatedPins.${pin}) version;
    };
  mkUvTool =
    name:
    {
      pin ? name,
      commands ? [ name ],
      ...
    }@row:
    row
    // {
      inherit pin commands;
      inherit (generatedPins.${pin}) version;
    };
in
{
  inherit generatedPins pinAsset;

  packages = builtins.mapAttrs mkPackage {
    vl-convert = {
      license = "bsd3";
      description = "Vega and Vega-Lite spec export to SVG, PNG, JPEG, and PDF";
      homepage = "https://github.com/vega/vl-convert";
    };
    diffenator3 = {
      license = "asl20";
      description = "Font version comparison over tables, kerning, glyphs, and rendered words";
      homepage = "https://github.com/googlefonts/diffenator3";
    };
    fontc = {
      license = "asl20";
      description = "Font compiler from UFO, Glyphs, and designspace sources";
      homepage = "https://github.com/googlefonts/fontc";
    };
    scheherazade-new = {
      pin = "design-scheherazade-new";
      mainProgram = null;
      license = "ofl";
      description = "Font designed in a similar style to traditional Naskh typefaces";
      homepage = "https://software.sil.org/scheherazade/";
    };
    nerd-fonts-symbols-only = {
      pin = "design-nerd-fonts-symbols-only";
      mainProgram = null;
      license = "mit";
      description = "Nerd Fonts Symbols Only icon glyph font";
      homepage = "https://nerdfonts.com/";
    };
    utiluti = {
      pin = "design-utiluti";
      license = "asl20";
      description = "Native macOS file and URL application associations";
      homepage = "https://github.com/scriptingosx/utiluti";
    };
    pandoc = {
      pin = "design-pandoc-aarch64-darwin";
      license = "gpl2Plus";
      description = "Universal document converter";
      homepage = "https://pandoc.org/";
    };
    _1password-cli = {
      pin = "1password-cli-aarch64-darwin";
      mainProgram = "op";
      license = "unfree";
      description = "1Password command-line tool";
      homepage = "https://developer.1password.com/docs/cli/";
    };
    verapdf = {
      pin = "design-verapdf-cli";
      license = "mpl20";
      description = "Current veraPDF conformance inspection on the current Temurin Java runtime";
      homepage = "https://verapdf.org/";
    };
    gogcli = {
      mainProgram = "gog";
      license = "mit";
      description = "Google Workspace command-line client for Gmail, Calendar, Drive, Docs, Sheets, and Slides";
      homepage = "https://gogcli.sh/";
    };
    hostinger = {
      license = "mit";
      description = "Hostinger API command-line client for VPS, DNS, domains, mail, and hosting";
      homepage = "https://github.com/hostinger/api-cli";
    };
    higgsfield = {
      license = "mit";
      description = "Higgsfield CLI: image, video, and marketing generation on a Higgsfield plan";
      homepage = "https://github.com/higgsfield-ai/cli";
    };
    awscli2 = {
      pin = "awscli-aarch64-darwin";
      mainProgram = "aws";
      license = "asl20";
      description = "AWS Command Line Interface v2, the official bundled installer build";
      homepage = "https://aws.amazon.com/cli/";
    };
    ssm-session-manager-plugin = {
      pin = "session-manager-plugin-aarch64-darwin";
      mainProgram = "session-manager-plugin";
      license = "asl20";
      description = "AWS CLI plugin for Session Manager shells, port forwarding, and ECS Exec";
      homepage = "https://github.com/aws/session-manager-plugin";
    };
    doctl = {
      license = "asl20";
      description = "DigitalOcean command-line client for Droplets, DNS, Spaces keys, Kubernetes, Apps, and the account";
      homepage = "https://github.com/digitalocean/doctl";
    };
    rclone = {
      license = "mit";
      description = "rclone beta build of each master commit: cloud, object-store, and SFTP remotes";
      homepage = "https://rclone.org/downloads/#beta";
    };
    swift-section = {
      license = "mit";
      description = "Swift interface, type metadata, and Objective-C declarations of a Mach-O file or dyld shared cache";
      homepage = "https://github.com/MxIris-Reverse-Engineering/MachOSwiftSection";
    };
    ifcconvert = {
      stripRoot = false;
      mainProgram = "IfcConvert";
      license = "lgpl3Plus";
      description = "IFC geometry to glTF, OBJ, SVG, and STEP";
      homepage = "https://ifcopenshell.org";
    };
    ipsw = {
      license = "mit";
      description = "Mach-O, dyld shared cache, code signature, asset catalog, plist, and crash log reader";
      homepage = "https://github.com/blacktop/ipsw";
    };
    bottom = {
      version = "0.15.0-nightly-${generatedPins.bottom-aarch64-darwin.version}";
      mainProgram = "btm";
      license = "mit";
      description = "Cross-platform graphical process and system monitor with Apple Silicon GPU support";
      homepage = "https://github.com/ClementTsang/bottom";
    };
    macmon = {
      stripRoot = false;
      license = "mit";
      description = "Apple Silicon CPU, GPU, ANE, power, disk, network, and battery monitor without sudo";
      homepage = "https://github.com/vladkens/macmon";
    };
    mq = {
      license = "mit";
      description = "jq-style queries and edits over Markdown structure";
      homepage = "https://mqlang.org/";
    };
    single-file-cli = {
      pin = "single-file-aarch64-darwin";
      mainProgram = "single-file";
      license = "agpl3Plus";
      description = "Saves a web page with its resources as one HTML file through Chrome";
      homepage = "https://github.com/gildas-lormeau/single-file-cli";
    };
    auto-editor = {
      license = "unlicense";
      description = "Cuts media by loudness and motion and exports timelines Premiere, Resolve, and Final Cut open";
      homepage = "https://auto-editor.com";
    };
    otel-desktop-viewer = {
      stripRoot = false;
      license = "asl20";
      description = "OpenTelemetry OTLP receiver with a DuckDB store, query commands, and a browser viewer";
      homepage = "https://github.com/CtrlSpice/otel-desktop-viewer";
    };
    rive-cli = {
      mainProgram = "rive";
      license = "unfree";
      description = "Rive scene build, verify, and capture command line";
      homepage = "https://rive.app/";
    };
    vtracer = {
      license = "mit";
      description = "Color raster image to SVG path tracing";
      homepage = "https://github.com/visioncortex/vtracer";
    };
    curl-impersonate = {
      stripRoot = false;
      license = "mit";
      description = "curl build that sends browser TLS and HTTP/2 fingerprints";
      homepage = "https://github.com/lexiforest/curl-impersonate";
    };
    gemini-api = {
      license = "asl20";
      description = "Gemini Interactions API command-line client for generation, media analysis, files, and managed agents";
      homepage = "https://github.com/google-gemini/gemini-api-cli";
    };
    pdfm-mcp = {
      license = "mit";
      description = "Parallels Desktop MCP server for VM power, guest exec, input, screen capture, snapshots, and settings";
      homepage = "https://github.com/Parallels/pdfm-mcp";
    };
    bambu = {
      license = "mit";
      description = "Bambu Lab printer command-line client over LAN for slicing, preflight, print control, and monitoring";
      homepage = "https://github.com/voska/bambu";
    };
    tscli = {
      license = "mit";
      description = "Tailscale HTTP API command-line client for devices, keys, policy, and services";
      homepage = "https://github.com/jaxxstorm/tscli";
    };
    officecli = {
      license = "asl20";
      description = "Reads, queries, edits, and renders Word, Excel, and PowerPoint files";
      homepage = "https://github.com/iOfficeAI/OfficeCLI";
    };
    gam = {
      version = builtins.head (
        builtins.match "[^/]+/gam-([^/]+)-macos[0-9.]+-arm64[.]tar[.]xz" generatedPins.gam-aarch64-darwin.version
      );
      license = "asl20";
      description = "Google Workspace administration command-line client";
      homepage = "https://github.com/GAM-team/GAM";
    };
    google-cloud-sdk = {
      mainProgram = "gcloud";
      license = "asl20";
      description = "Google Cloud CLI: gcloud with its alpha, beta, and preview tracks, bq, and gsutil";
      homepage = "https://cloud.google.com/sdk/";
    };
    yq-go = {
      pin = "yq-aarch64-darwin";
      mainProgram = "yq";
      license = "mit";
      description = "YAML, JSON, XML, CSV, TOML, and properties processor";
      homepage = "https://mikefarah.gitbook.io/yq/";
    };
    carapace = {
      license = "mit";
      description = "Multi-shell multi-command argument completer";
      homepage = "https://carapace.sh";
    };
    uv = {
      license = "asl20";
      description = "Python package and project manager";
      homepage = "https://docs.astral.sh/uv/";
    };
    oxfmt = {
      license = "mit";
      description = "Oxc formatter for the JavaScript ecosystem and JSON";
      homepage = "https://oxc.rs/docs/guide/usage/formatter";
    };
    chrome-devtools-mcp = {
      pin = "chrome-devtools-mcp";
      mainProgram = "chrome-devtools";
      license = "asl20";
      description = "MCP server and CLI for Chrome DevTools";
      homepage = "https://github.com/ChromeDevTools/chrome-devtools-mcp";
    };
    coderabbit = {
      license = "unfree";
      description = "CodeRabbit AI review of local Git changes, with NDJSON findings in agent mode";
      homepage = "https://docs.coderabbit.ai/cli";
    };
    powershell = {
      mainProgram = "pwsh";
      license = "mit";
      description = "Cross-platform shell and scripting language based on .NET, bundled with M365 modules";
      homepage = "https://microsoft.com/PowerShell";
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
    duckdb = {
      license = "mit";
      description = "In-process analytical SQL database CLI";
      homepage = "https://duckdb.org/";
    };
    sqlean = {
      stripRoot = false;
      mainProgram = null;
      license = "mit";
      description = "Bundled SQLite extension libraries from SQLean";
      homepage = "https://github.com/nalgeon/sqlean";
    };
    openstudio = {
      version = v.openstudio;
      license = "bsd3";
      runtime = {
        root = "opt/openstudio";
        exclude = [
          "Examples"
          "include"
        ];
        shebangDirs = [ "bin" ];
        env = {
          roots = [ ];
          paths.OPENSTUDIO_RADIANCE_ROOT = "Radiance";
        };
        wrappers = {
          openstudio = "bin/openstudio";
          openstudio-install-utility = "bin/install_utility";
        };
      };
      description = "OpenStudio SDK and CLI for whole-building energy modeling";
      homepage = "https://openstudio.net";
    };
    energyplus = {
      version = v.energyplus;
      license = "bsd3";
      runtime = {
        root = "opt/energyplus";
        exclude = [
          "ExampleFiles"
          "Documentation"
        ];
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
    };
  };

  extensions = {
    zellij-plugins.rows.zellij_forgot = pinAsset "zellij-forgot" // {
      permissions = [
        "ReadApplicationState"
        "ChangeApplicationState"
      ];
    };
    blender-modules.rows.debugpy = pinAsset "debugpy" // {
      inherit (generatedPins.debugpy) version;
    };
    unreal-modules.rows.debugpy = pinAsset "unreal-debugpy" // {
      inherit (generatedPins.unreal-debugpy) version;
    };
    duckdb-extensions.rows = {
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
    npm-tools.rows = builtins.mapAttrs mkPinnedTool {
      "@adobe/aio-cli" = {
        pin = "aio-cli";
        commands = [ "aio" ];
        env = {
          AIO_TELEMETRY_DISABLED = "1";
          AIO_SKIP_NEW_VERSION_CHECK = "1";
        };
      };
      "@aredotna/cli" = {
        pin = "aredotna-cli";
        commands = [ "arena" ];
      };
      "@electron/asar" = {
        pin = "electron-asar";
        commands = [ "asar" ];
      };
      "@gltf-transform/cli" = {
        pin = "gltf-transform-cli";
        commands = [ "gltf-transform" ];
      };
      "@modelcontextprotocol/inspector" = {
        pin = "mcp-inspector";
        commands = [
          "mcp-inspector"
          "mcpdo"
        ];
      };
      "@mermaid-js/mermaid-cli" = {
        pin = "mermaid-cli";
        commands = [ "mmdc" ];
      };
      "@nexrender/cli" = {
        pin = "nexrender-cli";
        commands = [ "nexrender-cli" ];
      };
      "@n8n/cli" = {
        pin = "n8n-cli";
        commands = [ "n8n-cli" ];
      };
      "@pnp/cli-microsoft365" = {
        pin = "m365-cli";
        commands = [ "m365" ];
        env.CLIMICROSOFT365_NOUPDATE = "1";
      };
      "@tavily/cli" = {
        pin = "tavily-cli";
        commands = [ "tvly" ];
      };
      bambu-printer-mcp.env.BAMBU_MODEL = "h2d";
      cf.pin = "cloudflare-cf";
      ctx7.env.CTX7_TELEMETRY_DISABLED = "1";
      defuddle = { };
      hyperframes.env = {
        HYPERFRAMES_NO_TELEMETRY = "1";
        HYPERFRAMES_NO_UPDATE_CHECK = "1";
      };
      mcp-remote = { };
      oxfmt = { };
    };
    dotnet-tools.rows = builtins.mapAttrs mkPinnedTool {
      "Microsoft.AITools.BinlogMcp" = {
        pin = "binlog-mcp";
        commands = [ "binlog-mcp" ];
        tfm = "net10.0";
        entryPoint = "Microsoft.AITools.BinlogMcp.dll";
      };
      "RoslynCodeLens.Mcp" = {
        pin = "roslyn-codelens-mcp";
        commands = [ "roslyn-codelens-mcp" ];
        tfm = "net11.0";
        entryPoint = "RoslynCodeLens.dll";
      };
    };
    uv-tools.rows = builtins.mapAttrs mkUvTool {
      afdko.commands = [
        "spot"
        "tx"
        "otfautohint"
        "makeotf"
        "ttxn"
        "sfntdiff"
      ];
      fontmake.extras = [ "pathops" ];
      foundrytools-cli.commands = [ "ftcli" ];
      glyphsLib = {
        pin = "glyphslib";
        commands = [
          "glyphs2ufo"
          "ufo2glyphs"
        ];
      };
      hyperglot.commands = [
        "hyperglot"
        "hyperglot-data"
        "hyperglot-report"
      ];
      nanoemoji = { };
      youseedee = { };
      notebooklm-py = {
        extras = [
          "browser"
          "cookies"
          "headless"
        ];
        commands = [ "notebooklm" ];
      };
      opentimelineio = {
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
      };
      py-aep.commands = [
        "aep-inspect"
        "aep-compare"
        "aep-validate"
        "aep-visualize"
      ];
      ifcquery = {
        withPackages = [ "ifctester==${generatedPins.ifctester.version}" ];
        launchers.ifctester = "python -I -m ifctester";
      };
      blender-asset-tracer = {
        commands = [ ];
        launchers.blender-asset-tracer = "bat";
      };
      debugpy = {
        python = "3.15";
        commands = [
          "debugpy"
          "debugpy-adapter"
        ];
      };
      blender-mcp = {
        git = generatedPins.blender-mcp.src.url;
        subdirectory = "mcp";
      };
      mcp-for-blender = { };
      mcp-proxy-for-aws-cli = { };
      psd-tools = { };
      psd2svg = { };
      pymobiledevice3 = { };
      trafilatura = { };
    };
  };
}
