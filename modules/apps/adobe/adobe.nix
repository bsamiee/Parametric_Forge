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

  config.flake.modules.homeManager.darwin =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local.applications.acrobat) id;
      retry = 75;
      jsPrefsData.DC.JSPrefs = lib.genAttrs [ "EnableDebugger" "ConsoleInput" ] (_: [
        0
        true
      ]);
      jsPrefs = pkgs.writeText "acrobat-js-prefs.plist" (
        lib.generators.toPlist { escape = true; } jsPrefsData
      );
    in
    {
      local.activationStamps.seedAcrobatJsPrefs.key = builtins.toJSON {
        inherit id retry jsPrefsData;
        script = builtins.readFile ./acrobat.js;
      };
      home.activation.seedAcrobatJsPrefs = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run /usr/bin/osascript -l JavaScript ${./acrobat.js} ${
          lib.escapeShellArgs [
            id
            (toString retry)
            "${jsPrefs}"
          ]
        } || {
          _seed_status=$?
          (( _seed_status == ${toString retry} )) || exit "$_seed_status"
          _stamp_write=0
        }
      '';
    };
}
