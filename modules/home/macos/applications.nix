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
      # --- [CATALOG] --------------------------------------------------------------------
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
        default = { };
      };

      config = {
        local.applications = {
          antigravity = {
            id = "com.google.antigravity";
            path = "/Applications/Antigravity.app";
          };
          arc = {
            id = "company.thebrowser.Browser";
            path = "/Applications/Arc.app";
          };
          chatgpt = {
            id = "com.openai.codex";
            path = "/Applications/ChatGPT.app";
          };
          drafts = {
            id = "com.agiletortoise.Drafts-OSX";
            path = "/Applications/Drafts.app";
          };
          epic = {
            id = "com.epicgames.EpicGamesLauncher";
            path = "/Applications/Epic Games Launcher.app";
          };
          messages = {
            id = "com.apple.MobileSMS";
            path = "/System/Applications/Messages.app";
          };
          onePassword = {
            id = "com.1password.1password";
            path = "/Applications/1Password.app";
          };
          rasad = {
            id = "app.rasm.rasad";
            path = "/Applications/Rasad.app";
          };
          suspiciousPackage.id = "com.mothersruin.SuspiciousPackageApp";
          tailscale = {
            id = "io.tailscale.ipn.macsys";
            path = "/Applications/Tailscale.app";
          };
        };

        # --- [COPY_APPS] ----------------------------------------------------------------
        # The App Management probe resets every app's SystemPolicyAppBundles grant when one touch fails.
        targets.darwin.copyApps.enableChecks = false;

        # --- [PACKAGES] -----------------------------------------------------------------
        # `redeploy upgrade` runs brew bundle outside activation, where Homebrew would install its own mas.
        home.packages = [
          bundledCli
          pkgs.mas
        ];
      };
    };
}
