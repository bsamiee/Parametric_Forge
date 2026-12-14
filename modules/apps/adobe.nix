_:
let

  # --- [PATHS] --------------------------------------------------------------------------

  adobeSupport = "Library/Application Support/Adobe";
  bundle = folder: app: "/Applications/Adobe ${folder}/Adobe ${app}.app";
  sameName = app: bundle app app;
  aePath = sameName "After Effects (Beta)";
in
{

  # --- [CATALOG] ------------------------------------------------------------------------

  config.local.applications = {
    afterEffects = {
      id = "com.adobe.AfterEffectsBeta.application";
      path = aePath;
      appBins.aerender = "${dirOf aePath}/aerender";
      spotlightExclude = [
        "${adobeSupport}/CEP/extensions"
        "${adobeSupport}/UXP"
      ];
    };
    indesign = {
      id = "com.adobe.InDesign";
      path = sameName "InDesign 2027 (Beta)";
      extensions = [
        "indd"
        "indt"
        "indb"
        "idml"
        "idms"
        "indl"
        "icml"
        "icma"
        "idap"
      ];
    };
    illustrator = {
      id = "com.adobe.illustratorBeta";
      path = bundle "Illustrator (Beta)" "Illustrator";
      extensions = [
        "ai"
        "ait"
        "aia"
        "svg"
        "svgz"
        "eps"
        "ase"
      ];
    };
    photoshop = {
      id = "com.adobe.Photoshop";
      path = sameName "Photoshop (Beta)";
      extensions = [
        "psd"
        "psb"
        "psdt"
        "psdc"
        "tif"
        "tiff"
        "exr"
        "hdr"
        "3fr"
        "arw"
        "cr2"
        "cr3"
        "crw"
        "dcr"
        "dng"
        "erf"
        "fff"
        "gpr"
        "iiq"
        "kdc"
        "mef"
        "mfw"
        "mos"
        "mrw"
        "nef"
        "nefx"
        "nrw"
        "orf"
        "ori"
        "pef"
        "raf"
        "rw2"
        "rwl"
        "srf"
        "srw"
        "x3f"
      ];
    };
    acrobat = {
      id = "com.adobe.Acrobat.Pro";
      path = bundle "Acrobat DC" "Acrobat";
      extensions = [
        "pdf"
        "fdf"
        "xfdf"
        "pdx"
        "sequ"
      ];
    };
    distiller = {
      id = "com.adobe.distiller";
      extensions = [ "joboptions" ];
    };
    pluginInstaller = {
      id = "Adobe.UnifiedPluginInstallerAgent";
      path = "/${adobeSupport}/Adobe Desktop Common/RemoteComponents/UPI/UnifiedPluginInstallerAgent/UnifiedPluginInstallerAgent.app";
      appBins.UnifiedPluginInstallerAgent = "Contents/MacOS/UnifiedPluginInstallerAgent";
    };
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  # UXP Developer Tool of Creative Cloud owns its first-run Developer Mode prompt
  config.flake.modules.homeManager.darwin =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local.applications.acrobat) id;
      acrobatPlist = "${config.home.homeDirectory}/Library/Preferences/${id}.plist";
      # EX_TEMPFAIL, as sysexits states it
      retry = 75;
      # JSPrefs rows hold [type, value], and entries Acrobat already holds stay
      jsPrefsData = {
        EnableDebugger = [
          0
          true
        ];
        ConsoleInput = [
          0
          true
        ];
      };
      jsPrefs = pkgs.writeText "acrobat-js-prefs.plist" (
        lib.generators.toPlist { escape = true; } jsPrefsData
      );
    in
    {

      # --- [ACTIVATION]

      # Stamp hashes the declarative seed plist and script; skips spawning JXA while Acrobat prefs are absent or Acrobat is open
      local.activationStamps.seedAcrobatJsPrefs.key = builtins.toJSON {
        inherit id retry jsPrefsData;
        script = builtins.readFile ./adobe-acrobat.js;
      };
      home.activation.seedAcrobatJsPrefs = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        if [[ ! -f ${lib.escapeShellArg acrobatPlist} ]] || /usr/bin/pgrep -x AdobeAcrobat >/dev/null; then
          _stamp_write=0
        else
          run /usr/bin/osascript -l JavaScript ${./adobe-acrobat.js} ${
            lib.escapeShellArgs [
              id
              (toString retry)
              "${jsPrefs}"
            ]
          } || case $? in
            ${toString retry}) _stamp_write=0 ;;
            *) exit "$?" ;;
          esac
        fi
      '';
    };
}
