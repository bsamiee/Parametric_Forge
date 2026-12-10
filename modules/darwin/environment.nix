{
  flake.modules.darwin.base =
    { config, lib, ... }:
    let
      inherit (config.local) env host user;
      profile = config.home-manager.users.${user.username}.home.profileDirectory;

      # --- [PATH_ENTRIES] ---------------------------------------------------------------

      pathEntries = [
        "${env.cargoHome}/bin"
        "${profile}/bin"
        # Holds the native agent installs, which the profile's launchers run
        env.xdg.binHome
        "/run/current-system/sw/bin"
        "${config.homebrew.prefix}/bin"
        "/usr/local/bin"
        "/System/Cryptexes/App/usr/bin"
        "/usr/bin"
        "/bin"
        "/usr/sbin"
        "/sbin"
      ];
    in
    {

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local.env = {
        inherit pathEntries;
        systemEnv = {

          # --- [LOCALE]

          # NixOS exports LANG from i18n.defaultLocale
          LANG = "en_US.UTF-8";

          # --- [SERVICE_CLIENTS]

          ASC_TELEMETRY_DISABLED = "1";
          PDFM_MCP_TELEMETRY_DISABLED = "true";
          PYMOBILEDEVICE3_NATIVE = "1";
        };
      };

      # --- [ENVIRONMENT] ----------------------------------------------------------------

      environment = {
        profiles = lib.mkForce [
          "/etc/profiles/per-user/$USER"
          "/run/current-system/sw"
        ];
        shells = [ host.shell ];
        systemPath = lib.mkForce env.pathEntries;
        etc.paths = {
          text = lib.concatLines env.pathEntries;
          knownSha256Hashes = [ "b69252d9ef27a2902707ee4a1217110cd2ab49d013a0a52cc9c39b81dd0298b5" ];
        };
      };

      # --- [ZSH] ------------------------------------------------------------------------

      programs.zsh.enableBashCompletion = false;

      # --- [USER_SESSION] ---------------------------------------------------------------

      system.activationScripts.postActivation.text = ''
        /bin/launchctl config user path ${lib.escapeShellArg config.environment.systemPath} >/dev/null
        [[ ''${ /usr/bin/dscl . -read /Users/${user.username} UserShell; } == "UserShell: "${lib.escapeShellArg host.shell} ]] \
          || /usr/bin/dscl . -create /Users/${user.username} UserShell ${lib.escapeShellArg host.shell}
      '';
    };
}
