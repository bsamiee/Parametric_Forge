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

      bundledCliBins = {
        tailscale = "${apps.tailscale.path}/Contents/MacOS/Tailscale";
        spotify_cli = "/Applications/Spotify.app/Contents/MacOS/spotify_cli";
        save-to-spotify = "/Applications/Spotify.app/Contents/MacOS/save-to-spotify";
        aerender = "${dirOf apps.afterEffects.path}/aerender";
        UnifiedPluginInstallerAgent = "${apps.pluginInstaller.path}/Contents/MacOS/UnifiedPluginInstallerAgent";
        bambu-studio = "/Applications/BambuStudio.app/Contents/MacOS/BambuStudio";
        orca-slicer = "/Applications/OrcaSlicer.app/Contents/MacOS/OrcaSlicer";
        rasad = "${apps.rasad.path}/Contents/Helpers/server";
        rhino-mcp-router = "${config.home.homeDirectory}/Library/Application Support/McNeel/Rhinoceros/ai/bin/rhino-mcp-router";
      };
      bundledCli =
        pkgs.runCommandLocal "bundled-cli" { nativeBuildInputs = [ pkgs.makeBinaryWrapper ]; }
          ''
            mkdir -p "$out/bin"
            # Wrapped CLIs live inside out-of-store macOS app bundles.
            assertExecutable() { :; }
            ${lib.concatMapAttrsStringSep "\n" (
              name: path: ''makeBinaryWrapper ${lib.escapeShellArg path} "$out/bin/${name}"''
            ) bundledCliBins}
          '';
    in
    {

      # --- [OPTIONS] --------------------------------------------------------------------

      options.local.applications = lib.mkOption {
        type = lib.types.attrsOf (
          lib.types.submodule {
            options = {
              id = lib.mkOption { type = lib.types.str; };
              path = lib.mkOption {
                type = lib.types.nullOr lib.types.str;
                default = null;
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

      # --- [CATALOG] --------------------------------------------------------------------

      config.local.applications =
        let
          copyRoot = "${config.home.homeDirectory}/${config.targets.darwin.copyApps.directory}";
        in
        {
          antigravity = {
            id = "com.google.antigravity";
            path = "/Applications/Antigravity.app";
          };
          arc = {
            id = "company.thebrowser.Browser";
            path = "/Applications/Arc.app";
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
          epic = {
            id = "com.epicgames.EpicGamesLauncher";
            path = "/Applications/Epic Games Launcher.app";
          };
          finder.id = "com.apple.finder";
          messages = {
            id = "com.apple.MobileSMS";
            path = "/System/Applications/Messages.app";
          };
          mpv = {
            id = "io.mpv";
            path = "${copyRoot}/mpv.app";
          };
          onePassword = {
            id = "com.1password.1password";
            path = "/Applications/1Password.app";
          };
          preview.id = "com.apple.Preview";
          rasad = {
            id = "app.rasm.rasad";
            path = "/Applications/Rasad.app";
          };
          rhino.id = "com.mcneel.rhinoceros.9";
          superhuman = {
            id = "com.superhuman.electron";
            path = "/Applications/Superhuman.app";
          };
          suspiciousPackage.id = "com.mothersruin.SuspiciousPackageApp";
          tailscale = {
            id = "io.tailscale.ipn.macsys";
            path = "/Applications/Tailscale.app";
          };
          typeface.id = "com.criminalbird.typeface.beta";
          wezterm = {
            id = "com.github.wez.wezterm";
            path = "/Applications/WezTerm.app";
          };
        };

      # --- [PACKAGES] -------------------------------------------------------------------

      config.home.packages = [
        bundledCli
        # `redeploy upgrade` runs brew bundle outside activation, where Homebrew otherwise installs its own mas
        pkgs.mas
      ];

      # --- [COPY_APPS] ------------------------------------------------------------------

      # copyApps' App Management probe resets every app's SystemPolicyAppBundles grant when one touch fails
      config.targets.darwin.copyApps.enableChecks = false;
    };
}
