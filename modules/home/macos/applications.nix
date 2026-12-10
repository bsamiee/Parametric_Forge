{
  flake.modules.homeManager.darwin =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      apps = config.local.applications;

      # --- [BUNDLED_CLI] ----------------------------------------------------------------

      bundledCli =
        pkgs.runCommandLocal "bundled-cli" { nativeBuildInputs = [ pkgs.makeBinaryWrapper ]; }
          ''
            mkdir -p "$out/bin"
            # Wrapped CLIs live in app installs outside the store, absent from the build sandbox.
            assertExecutable() { :; }
            ${lib.concatMapAttrsStringSep "\n" (
              name: path: ''makeBinaryWrapper ${lib.escapeShellArg path} "$out/bin/${name}"''
            ) (lib.concatMapAttrs (_: app: app.bins) apps)}
          '';
    in
    {

      # --- [OPTIONS] --------------------------------------------------------------------

      options.local = {
        applications = lib.mkOption {
          type = lib.types.attrsOf (
            lib.types.submodule {
              options = {
                id = lib.mkOption { type = lib.types.str; };
                path = lib.mkOption {
                  type = lib.types.nullOr lib.types.str;
                  default = null;
                };
                bins = lib.mkOption {
                  type = lib.types.attrsOf lib.types.str;
                  default = { };
                };
                extensions = lib.mkOption {
                  type = lib.types.listOf lib.types.str;
                  default = [ ];
                };
                schemes = lib.mkOption {
                  type = lib.types.listOf lib.types.str;
                  default = [ ];
                };
              };
            }
          );
        };
        copyAppsRoot = lib.mkOption {
          type = lib.types.str;
          readOnly = true;
          default = "${config.home.homeDirectory}/${config.targets.darwin.copyApps.directory}";
        };
      };

      # --- [CATALOG] --------------------------------------------------------------------

      config.local.applications = {
        antigravity = {
          id = "com.google.antigravity";
          path = "/Applications/Antigravity.app";
        };
        arc = {
          id = "company.thebrowser.Browser";
          path = "/Applications/Arc.app";
        };
        bambuStudio = {
          id = "com.bambulab.bambu-studio";
          path = "/Applications/BambuStudio.app";
          bins.bambu-studio = "${apps.bambuStudio.path}/Contents/MacOS/BambuStudio";
        };
        betterzip.id = "com.macitbetter.betterzip";
        calibre.id = "net.kovidgoyal.calibre";
        chatgpt = {
          id = "com.openai.codex";
          path = "/Applications/ChatGPT.app";
        };
        chrome = {
          id = "com.google.Chrome";
          path = "/Applications/Google Chrome.app";
        };
        colorsync.id = "com.apple.ColorSyncUtility";
        drafts = {
          id = "com.agiletortoise.Drafts-OSX";
          path = "/Applications/Drafts.app";
        };
        finder.id = "com.apple.finder";
        messages = {
          id = "com.apple.MobileSMS";
          path = "/System/Applications/Messages.app";
        };
        mpv = {
          id = "io.mpv";
          path = "${config.local.copyAppsRoot}/mpv.app";
        };
        onePassword = {
          id = "com.1password.1password";
          path = "/Applications/1Password.app";
        };
        orcaSlicer = {
          id = "com.orcaslicer.OrcaSlicer";
          path = "/Applications/OrcaSlicer.app";
          bins.orca-slicer = "${apps.orcaSlicer.path}/Contents/MacOS/OrcaSlicer";
        };
        preview.id = "com.apple.Preview";
        rasad = {
          id = "app.rasm.rasad";
          path = "/Applications/Rasad.app";
          bins.rasad = "${apps.rasad.path}/Contents/Helpers/server";
        };
        rhino = {
          id = "com.mcneel.rhinoceros.9";
          bins.rhino-mcp-router = "${config.home.homeDirectory}/Library/Application Support/McNeel/Rhinoceros/ai/bin/rhino-mcp-router";
        };
        sfSymbols = {
          id = "com.apple.SFSymbols-beta";
          path = "/Applications/SF Symbols Beta.app";
        };
        spotify = {
          id = "com.spotify.client";
          path = "/Applications/Spotify.app";
          bins = {
            spotify_cli = "${apps.spotify.path}/Contents/MacOS/spotify_cli";
            save-to-spotify = "${apps.spotify.path}/Contents/MacOS/save-to-spotify";
          };
        };
        superhuman = {
          id = "com.superhuman.electron";
          path = "/Applications/Superhuman.app";
        };
        suspiciousPackage.id = "com.mothersruin.SuspiciousPackageApp";
        tailscale = {
          id = "io.tailscale.ipn.macsys";
          path = "/Applications/Tailscale.app";
          bins.tailscale = "${apps.tailscale.path}/Contents/MacOS/Tailscale";
        };
        typeface.id = "com.criminalbird.typeface.beta";
        wezterm = {
          id = "com.github.wez.wezterm";
          path = "/Applications/WezTerm.app";
        };
      };

      # --- [PACKAGES] -------------------------------------------------------------------

      config.home.packages = [ bundledCli ];

      # --- [COPY_APPS] ------------------------------------------------------------------

      # copyApps' App Management probe resets every app's SystemPolicyAppBundles grant when one touch fails
      config.targets.darwin.copyApps.enableChecks = false;
    };
}
