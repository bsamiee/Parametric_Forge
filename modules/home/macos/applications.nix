{
  flake.modules.homeManager.darwin =
    {
      config,
      lib,
      pkgs,
      withStamp,
      ...
    }:
    let
      adobeYear = "2027";
      adobeBeta = true;
      adobeLine = if adobeBeta then "(Beta)" else adobeYear;
      adobeDatedLine = if adobeBeta then "${adobeYear} (Beta)" else adobeYear;
      home = config.home.homeDirectory;
      apps = config.local.applications;

      # --- [BUNDLED_CLI] ----------------------------------------------------------------
      bundledCliBins = {
        tailscale = "${apps.tailscale.path}/Contents/MacOS/Tailscale";
        spotify_cli = "${apps.spotify.path}/Contents/MacOS/spotify_cli";
        save-to-spotify = "${apps.spotify.path}/Contents/MacOS/save-to-spotify";
        aerender = "${dirOf apps.afterEffects.path}/aerender";
        UnifiedPluginInstallerAgent = "${apps.pluginInstaller.path}/Contents/MacOS/UnifiedPluginInstallerAgent";
        bambu-studio = "${apps.bambuStudio.path}/Contents/MacOS/BambuStudio";
        orca-slicer = "${apps.orcaSlicer.path}/Contents/MacOS/OrcaSlicer";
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

      # --- [COPY_APPS] ------------------------------------------------------------------
      copiedApps = pkgs.buildEnv {
        name = "home-manager-applications";
        paths = config.home.packages;
        pathsToLink = [ "/Applications" ];
      };
      copyAppsDir = "${home}/${config.targets.darwin.copyApps.directory}";

      # --- [MAC_APP_STORE] --------------------------------------------------------------
      masApps = {
        Developer = 640199958;
        Drafts = 1435957248;
        Xcode = 497799835;
        "Microsoft Word" = 462054704;
        "Microsoft Excel" = 462058435;
      };
      masRootSetup.Xcode =
        app:
        let
          developer = lib.escapeShellArg "${app}/Contents/Developer";
        in
        "[[ \${ /usr/bin/xcode-select --print-path 2>/dev/null; } == ${developer} ]] || run --quiet /usr/bin/sudo -n /usr/bin/xcode-select --switch ${developer}";
      masTimeoutMinutes = 60;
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
              adobeLine = lib.mkOption {
                type = lib.types.nullOr lib.types.str;
                default = null;
              };
              adobeDatedLine = lib.mkOption {
                type = lib.types.nullOr lib.types.str;
                default = null;
              };
            };
          }
        );
        default = { };
      };

      config = {
        local.applications = {
          # --- [DOCK_ONLY]
          drafts = {
            id = "com.agiletortoise.Drafts-OSX";
            path = "/Applications/Drafts.app";
          };
          chatgpt = {
            id = "com.openai.codex";
            path = "/Applications/ChatGPT.app";
          };
          antigravity = {
            id = "com.google.antigravity";
            path = "/Applications/Antigravity.app";
          };
          claude = {
            id = "com.anthropic.claudefordesktop";
            path = "/Applications/Claude.app";
          };
          messages = {
            id = "com.apple.MobileSMS";
            path = "/System/Applications/Messages.app";
          };
          epic = {
            id = "com.epicgames.EpicGamesLauncher";
            path = "/Applications/Epic Games Launcher.app";
          };
          arc = {
            id = "company.thebrowser.Browser";
            path = "/Applications/Arc.app";
          };

          # --- [BUNDLED_CLI]
          tailscale = {
            id = "io.tailscale.ipn.macsys";
            path = "/Applications/Tailscale.app";
          };
          suspiciousPackage = {
            id = "com.mothersruin.SuspiciousPackageApp";
            path = "/Applications/Suspicious Package.app";
          };
          spotify = {
            id = "com.spotify.client";
            path = "/Applications/Spotify.app";
          };
          afterEffects = {
            id = "com.adobe.AfterEffects${lib.optionalString adobeBeta "Beta"}.application";
            path = "/Applications/Adobe After Effects ${adobeLine}/Adobe After Effects ${adobeLine}.app";
            inherit adobeLine adobeDatedLine;
          };
          bambuStudio = {
            id = "com.bambulab.bambu-studio";
            path = "/Applications/BambuStudio.app";
          };
          orcaSlicer = {
            id = "com.orcaslicer.OrcaSlicer";
            path = "/Applications/OrcaSlicer.app";
          };
          pluginInstaller = {
            id = "Adobe.UnifiedPluginInstallerAgent";
            path = "/Library/Application Support/Adobe/Adobe Desktop Common/RemoteComponents/UPI/UnifiedPluginInstallerAgent/UnifiedPluginInstallerAgent.app";
          };
          rasad = {
            id = "app.rasm.rasad";
            path = "/Applications/Rasad.app";
          };
          onePassword = {
            id = "com.1password.1password";
            path = "/Applications/1Password.app";
          };
          parallels = {
            id = "com.parallels.desktop.console";
            path = "/Applications/Parallels Desktop.app";
          };
        };

        targets.darwin.copyApps.enableChecks = false;

        home = {
          packages = [
            bundledCli
            pkgs.mas
          ];

          activation = {
            copyApps = lib.mkIf config.targets.darwin.copyApps.enable (
              lib.mkForce (
                lib.hm.dag.entryAfter [ "installPackages" "linkGeneration" ] ''
                  (
                    target_folder=${lib.escapeShellArg copyAppsDir}
                    ${withStamp {
                      name = "copy-apps";
                      paths = [
                        "${lib.escapeShellArg "${copiedApps}/Applications"}/*.app"
                        ''"$target_folder"''
                        ''"$target_folder"/*.app''
                        ''"$target_folder"/*.app/Contents''
                        ''"$target_folder"/*.app/Contents/Info.plist''
                      ];
                      body = ''
                        echo "setting up ~/${config.targets.darwin.copyApps.directory}..." >&2
                        run mkdir -p "$target_folder"
                        rsync_flags=(
                          --recursive
                          --checksum
                          --perms
                          --links
                          --copy-unsafe-links
                          --specials
                          --delete
                          --chmod=+w
                        )
                        run ${lib.getExe pkgs.rsync} "''${rsync_flags[@]}" ${copiedApps}/Applications/ "$target_folder"
                      '';
                    }}
                  )
                ''
              )
            );

            appStoreApps = lib.hm.dag.entryAfter [ "writeBoundary" ] (
              masApps
              |> lib.mapAttrsToList (
                name: id:
                let
                  app = "/Applications/${name}.app";
                  install = "[[ -d ${lib.escapeShellArg app} ]] || run ${lib.getExe' pkgs.coreutils "timeout"} ${
                    toString (masTimeoutMinutes * 60)
                  } ${lib.getExe pkgs.mas} install ${toString id}";
                  report = ''echo "app-store: ${name} is not installed (mas failed or passed ${toString masTimeoutMinutes} minutes), the next switch retries" >&2'';
                in
                if masRootSetup ? ${name} then
                  ''
                    if ${install}; then
                      ${masRootSetup.${name} app}
                    else
                      ${report}
                    fi
                  ''
                else
                  ''
                    ${install} || ${report}
                  ''
              )
              |> lib.concatStrings
            );
          };
        };
      };
    };
}
