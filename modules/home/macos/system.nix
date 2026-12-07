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
      inherit (config.local) applications theme typography;
      home = config.home.homeDirectory;
      preferences = "${home}/Library/Preferences";
      python315 = lib.getExe pkgs.python315;
      quicklookMono = typography.roles.${typography.surfaces.quicklook.family};
      quicklookMonoPostScript = "${builtins.replaceStrings [ " " ] [ "" ] quicklookMono}-Regular";

      # --- [APP_SLEEP] ------------------------------------------------------------------
      appSleepDisabled =
        lib.genAttrs
          (map (name: applications.${name}.id) [
            "wezterm"
            "chatgpt"
            "antigravity"
            "claude"
            "vscode"
          ])
          (_: {
            NSAppSleepDisabled = true;
          });

      # --- [DEFAULTS_ENGINE] ------------------------------------------------------------
      readers = {
        "com.apple.dock" = [
          "/usr/bin/killall"
          "Dock"
        ];
        "com.apple.finder" = [
          "/usr/bin/killall"
          "Finder"
        ];
        "com.apple.controlcenter" = [
          "/usr/bin/killall"
          "ControlCenter"
        ];
        "com.apple.screencapture" = [
          "/usr/bin/killall"
          "SystemUIServer"
        ];
        pbs = [
          "/System/Library/CoreServices/pbs"
          "-update"
        ];
      };
      cleanDefaults =
        settings:
        settings
        |> lib.mapAttrs (_: lib.filterAttrs (_: v: v != null))
        |> lib.filterAttrs (_: attrs: attrs != { });
      mkDefaultsEntries =
        currentHost: settings:
        cleanDefaults settings
        |> lib.mapAttrsToList (
          domain: attrs: {
            inherit domain currentHost;
            plist =
              attrs
              |> lib.generators.toPlist { escape = true; }
              |> pkgs.writeText "${domain}.plist"
              |> toString;
          }
        );
      defaultsEntries =
        mkDefaultsEntries false config.targets.darwin.defaults
        ++ mkDefaultsEntries true config.targets.darwin.currentHostDefaults;
      defaultsManifestJson = builtins.toJSON {
        entries = defaultsEntries;
        inherit readers;
      };
      defaultsManifest = pkgs.writeText "darwin-defaults-manifest.json" defaultsManifestJson;
      defaultsManifestHash = builtins.hashString "sha256" defaultsManifestJson;
      defaultsStatPaths =
        cleanDefaults config.targets.darwin.defaults
        |> lib.attrNames
        |> lib.concatMap (
          domain:
          if lib.hasPrefix "/" domain then
            [ (if lib.hasSuffix ".plist" domain then domain else "${domain}.plist") ]
          else if domain == "NSGlobalDomain" || domain == "-g" then
            [ "${preferences}/.GlobalPreferences.plist" ]
          else
            [
              "${preferences}/${domain}.plist"
              "${home}/Library/Containers/${domain}/Data/Library/Preferences/${domain}.plist"
            ]
        )
        |> lib.unique;
      currentHostStatGlobs =
        cleanDefaults config.targets.darwin.currentHostDefaults
        |> lib.attrNames
        |> lib.concatMap (
          domain:
          let
            base = if domain == "NSGlobalDomain" || domain == "-g" then ".GlobalPreferences" else domain;
          in
          [
            "${lib.escapeShellArg "${preferences}/ByHost/${base}"}.*.plist"
            "${lib.escapeShellArg "${home}/Library/Containers/${domain}/Data/Library/Preferences/ByHost/${base}"}.*.plist"
          ]
        );

      # --- [SCREEN_CAPTURE_HINTS] -------------------------------------------------------
      screenCaptureHintsScript = pkgs.writeText "screen-capture-hints.py" ''
        """Extends macOS screen-capture privacy hint dates to avoid recurring prompts."""

        import datetime
        import os
        from pathlib import Path
        import plistlib
        import sys

        _TARGET = datetime.datetime(4000, 1, 1, 0, 0, 0, tzinfo=datetime.UTC)
        _KEYS = ("kScreenCapturePrivacyHintDate", "kScreenCaptureApprovalLastAlerted")


        def main() -> int:
            """Updates stale screen-capture approval timestamps and exits 10 when modified."""
            path = Path(sys.argv[1])
            dry_run = len(sys.argv) > 2 and sys.argv[2] == "--dry-run"
            raw = path.read_bytes()
            fmt = plistlib.FMT_BINARY if raw.startswith(b"bplist") else plistlib.FMT_XML
            data: object = plistlib.loads(raw, aware_datetime=True)
            changed = False
            if isinstance(data, dict):
                for entry in data.values():
                    if isinstance(entry, dict):
                        for key in _KEYS:
                            if entry.get(key) != _TARGET:
                                entry[key] = _TARGET
                                changed = True
            if changed and not dry_run:
                tmp = path.with_name(f"{path.name}.tmp.{os.getpid()}")
                tmp.write_bytes(plistlib.dumps(data, fmt=fmt, aware_datetime=True))
                tmp.replace(path)
            return 10 if changed else 0


        if __name__ == "__main__":
            raise SystemExit(main())
      '';
    in
    {
      targets.darwin = {
        defaults = lib.mkMerge [
          {
            # --- [SCREENSHOTS_AND_CLOCK] ------------------------------------------------
            "com.apple.screencapture" = {
              location = "${home}/Downloads";
              disable-shadow = true;
              show-thumbnail = false;
            };
            "com.apple.menuextra.clock" = {
              ShowDate = 1;
              ShowDayOfWeek = true;
            };

            # --- [GLOBAL_DOMAIN] --------------------------------------------------------
            NSGlobalDomain = {
              AppleShowAllExtensions = true;
              AppleInterfaceStyle = "Dark";
              AppleInterfaceStyleSwitchesAutomatically = false;
              AppleIconAppearanceTheme = "RegularDark";
              AppleICUForce24HourTime = true;
              AppleFontSmoothing = 0;
              NSStatusItemSpacing = 12;
              NSStatusItemSelectionPadding = 6;
              NSTableViewDefaultSizeMode = 1;
              AppleWindowTabbingMode = "manual";
              NSNavPanelExpandedStateForSaveMode = true;
              NSDocumentSaveNewDocumentsToCloud = false;
              NSAutomaticWindowAnimationsEnabled = false;
              NSUseAnimatedFocusRing = false;
              "com.apple.springing.enabled" = true;
              "com.apple.springing.delay" = 0.25;
              AppleSpacesSwitchOnActivate = false;
              AppleActionOnDoubleClick = "Maximize";
              "com.apple.sound.beep.sound" = "/System/Library/Sounds/Tink.aiff";
              WebKitDebugDeveloperExtrasEnabled = true;
              WebKitDeveloperExtras = true;
            };

            # --- [SEARCH_AND_SAFARI] ----------------------------------------------------
            "com.apple.Spotlight".EnabledPreferenceRules = [ "Custom.relatedContents" ];
            "com.apple.assistant.support"."Search Queries Data Sharing Status" = 2;
            "com.apple.suggestions".SiriCanLearnFromAppBlacklist = [
              "com.apple.python3"
              "com.apple.MobileSMS"
            ];
            "com.apple.SocialLayer".SharedWithYouEnabled = false;
            "com.apple.Safari" = {
              SuppressSearchSuggestions = true;
              UniversalSearchEnabled = false;
              AllowRemoteAutomation = true;
              IncludeDevelopMenu = true;
            };

            # --- [DEVELOPER_AND_SYSTEM_APPS] --------------------------------------------
            "com.apple.dt.Xcode" = {
              DVTTextEditorTrimTrailingWhitespace = true;
              ShowBuildOperationDuration = true;
              IDEBuildingContinueBuildingAfterErrors = true;
              IDESkipMacroFingerprintValidation = true;
              IDESkipPackagePluginFingerprintValidatation = true;
            };
            "com.apple.CrashReporter" = {
              DialogType = "none";
              UseUNC = true;
            };
            "com.microsoft.Word".OfficeWebAddinDeveloperExtras = true;
            "com.microsoft.Excel".OfficeWebAddinDeveloperExtras = true;
            "${home}/Library/Group Containers/8C7439RJLG.group.codes.rambo.AirBuddy/Library/Preferences/8C7439RJLG.group.codes.rambo.AirBuddy".isMultiHostEnabled =
              false;
            ${applications.tailscale.id} = {
              TailscaleStartOnLogin = true;
              HideDockIcon = true;
              OnboardingFlow = "hide";
              SUEnableAutomaticChecks = true;
              SUAutomaticallyUpdate = true;
            };
            "com.apple.LaunchServices".LSQuarantine = false;

            # --- [ARCHIVES_AND_QUICK_LOOK] ----------------------------------------------
            ${applications.betterzip.id} = {
              SUEnableAutomaticChecks = true;
              SUAutomaticallyUpdate = true;
              MIBDirectExtractByDefault = true;
              MIBShowFinderButton = true;
              MIBShowFinderContextualMenu = true;
              MIBShowAdditionalFinderActions = true;
              MIBDontQuarantineApps = true;
              MIBPostNotifications = true;
              MIBMenubarItem = false;
            };
            ${applications.suspiciousPackage.id} = {
              NSFixedPitchFont = quicklookMonoPostScript;
              NSFixedPitchFontSize = 12;
            };
            "org.sbarex.QLMarkdown" = {
              "qlmarkdown-suppress-editor-warning" = true;
              SUEnableAutomaticChecks = true;
              SUAutomaticallyUpdate = true;
              SUSendProfileInfo = false;
            };
            "org.sbarex.SourceCodeSyntaxHighlight" = {
              SUEnableAutomaticChecks = true;
              SUAutomaticallyUpdate = true;
              SUSendProfileInfo = false;
            };
            "${preferences}/org.sbarex.SourceCodeSyntaxHighlight" = {
              format = "html";
              "theme-dark" = "base16/${theme.name}";
              "font-family" = quicklookMono;
              "font-size" = typography.surfaces.quicklook.size;
              "word-wrap" = 2;
              "line-numbers" = true;
              "indent-guides" = true;
              interactive = true;
              about = false;
            };

            # --- [VIRTUALIZATION_AND_POWER] ---------------------------------------------
            "com.parallels.Parallels Desktop" = {
              "Application preferences.Check for updates" = 2;
              "Application preferences.Download updates automatically" = 1;
              "ProductPromo.ForcePromoOff" = 1;
              "WelcomeScreenPromo.PromoOff" = 1;
            };
            "com.apphousekitchen.aldente-pro" = {
              completelyDisableSleep = 1;
              manualSleepReenableBatteryPercent = 20;
              chargeVal = 80.0;
              displayOffWhenSleepDisabled = true;
              magsafeControl = true;
              dataShareConsent = false;
            };
            pbs.NSServicesStatus."${applications.suspiciousPackage.id} - Open With Suspicious Package - openSelectedPackage" =
              {
                enabled_context_menu = true;
                enabled_services_menu = true;
                presentation_modes = {
                  ContextMenu = true;
                  ServicesMenu = true;
                };
              };
          }
          appSleepDisabled
        ];

        # --- [AIRPLAY_RECEIVER] ---------------------------------------------------------
        currentHostDefaults."com.apple.controlcenter".AirplayReceiverEnabled = false;
      };

      home.activation = {
        # --- [APPLY_DEFAULTS] -----------------------------------------------------------
        setDarwinDefaults = lib.mkIf (defaultsEntries != [ ]) (
          lib.mkForce (
            lib.hm.dag.entryAfter [ "writeBoundary" ] ''
              (
                shopt -s nullglob
                defaults_sig() {
                  local -a existing=()
                  local p s
                  for p in ${lib.escapeShellArgs defaultsStatPaths}${
                    lib.optionalString (currentHostStatGlobs != [ ]) (
                      " " + lib.concatStringsSep " " currentHostStatGlobs
                    )
                  }; do
                    if [[ -e $p ]]; then existing+=("$p"); fi
                  done
                  printf '%s' ${lib.escapeShellArg defaultsManifestHash}
                  if (( ''${#existing[@]} )); then
                    s=''${ /usr/bin/stat -f '%N:%m:%i:%z' "''${existing[@]}"; }
                    printf '|%s' "''${s//$'\n'/|}"
                  fi
                }
                ${withStamp {
                  name = "darwin-defaults";
                  sig = "defaults_sig";
                  body = ''
                    verboseEcho "Configuring macOS user defaults"
                    _args=(${lib.escapeShellArg "${defaultsManifest}"})
                    if [[ -v DRY_RUN ]]; then _args+=(--dry-run); fi
                    ${python315} ${./apply-defaults.py} "''${_args[@]}"
                  '';
                }}
              )
            ''
          )
        );

        # --- [SCREEN_CAPTURE_APPROVALS] -------------------------------------------------
        screenCaptureHints = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          approvals="$HOME/Library/Group Containers/group.com.apple.replayd/ScreenCaptureApprovals.plist"
          if [[ -f $approvals ]]; then
            ${withStamp {
              name = "screen-capture-hints";
              sig = ''/usr/bin/stat -f '%m:%i' "$approvals"'';
              body = ''
                hints_rc=0
                _hints_args=("$approvals")
                if [[ -v DRY_RUN ]]; then _hints_args+=(--dry-run); fi
                ${python315} ${screenCaptureHintsScript} "''${_hints_args[@]}" || hints_rc=$?
                case "$hints_rc" in
                  0) ;;
                  10) ! /usr/bin/pgrep -qx replayd || run /usr/bin/killall -9 replayd ;;
                  *) exit "$hints_rc" ;;
                esac
              '';
            }}
          fi
        '';
      };
    };
}
