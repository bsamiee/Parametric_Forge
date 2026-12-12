{ pythonFor, ... }:
{

  # --- [CATALOG] ------------------------------------------------------------------------

  local.applications.libreoffice = {
    id = "org.libreoffice.script";
    path = "/Applications/LibreOffice.app";
    cask = "libreoffice";
  };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.darwin =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      xcu = "${config.home.homeDirectory}/Library/Application Support/LibreOffice/4/user/registrymodifications.xcu";
      rows = {
        "Security/Scripting".MacroSecurityLevel = "0";
        Misc = {
          CrashReport = "false";
          MacroRecorderMode = "true";
          ExperimentalMode = "true";
          ScreenshotMode = "true";
        };
      };
    in
    {

      # --- [ACTIVATION] -----------------------------------------------------------------

      local.activationStamps.setLibreOfficePrefs.paths = [ (lib.escapeShellArg xcu) ];
      home.activation.setLibreOfficePrefs = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        dry_args=()
        [[ ! -v DRY_RUN ]] || dry_args=(--dry)
        rc=0
        ${lib.getExe (pythonFor pkgs)} -I ${./libreoffice.py} \
          ${lib.escapeShellArg xcu} \
          ${lib.escapeShellArg (builtins.toJSON rows)} \
          "''${dry_args[@]}" || rc=$?
        case $rc in
          0) ;;
          75) _stamp_write=0 ;;
          *) exit "$rc" ;;
        esac
      '';
    };
}
