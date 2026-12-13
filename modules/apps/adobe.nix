{
  config,
  lib,
  ...
}:
let
  adobe = config.local.adobe;

  # --- [PATHS] --------------------------------------------------------------------------

  line = if adobe.beta then "(Beta)" else adobe.year;
  datedLine = if adobe.beta then "${adobe.year} (Beta)" else adobe.year;
  betaSuffix = lib.optionalString adobe.beta "Beta";
  adobeSupport = "Library/Application Support/Adobe";
  bundle = folder: app: "/Applications/Adobe ${folder}/Adobe ${app}.app";
  sameName = app: bundle app app;
  aePath = sameName "After Effects ${line}";
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.adobe = {
    year = lib.mkOption {
      type = lib.types.str;
      default = "2027";
    };
    beta = lib.mkOption {
      type = lib.types.bool;
      default = true;
    };
  };

  # --- [CATALOG] ------------------------------------------------------------------------

  config.local.applications = {
    afterEffects = {
      id = "com.adobe.AfterEffects${betaSuffix}.application";
      path = aePath;
      appBins.aerender = "${dirOf aePath}/aerender";
      spotlightExclude = [
        "${adobeSupport}/CEP/extensions"
        "${adobeSupport}/UXP"
      ];
    };
    indesign = {
      id = "com.adobe.InDesign";
      path = sameName "InDesign ${datedLine}";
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
      id = "com.adobe.illustrator${betaSuffix}";
      path = bundle "Illustrator ${line}" "Illustrator";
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
      path = sameName "Photoshop ${line}";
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

  # Creative Cloud's UXP Developer Tool owns its first-run Developer Mode prompt.
  config.flake.modules.homeManager.darwin =
    { config, lib, ... }:
    let
      inherit (config.local.applications.acrobat) id;
      plist = lib.escapeShellArg "${config.home.homeDirectory}/Library/Preferences/${id}.plist";
    in
    {

      # --- [ACTIVATION]

      local.activationStamps.seedAcrobatJsPrefs.key = id;
      home.activation.seedAcrobatJsPrefs = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        if [[ -f ${plist} ]]; then
          run /usr/bin/osascript -l JavaScript ${./adobe-acrobat.js} ${lib.escapeShellArg id} || case $? in
            75) _stamp_write=0 ;;
            *) exit "$?" ;;
          esac
        else
          _stamp_write=0
        fi
      '';
    };
}
