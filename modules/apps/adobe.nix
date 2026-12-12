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
  aePath = "/Applications/Adobe After Effects ${line}/Adobe After Effects ${line}.app";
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
        "Library/Application Support/Adobe/CEP/extensions"
        "Library/Application Support/Adobe/UXP"
      ];
    };
    indesign = {
      id = "com.adobe.InDesign";
      path = "/Applications/Adobe InDesign ${datedLine}/Adobe InDesign ${datedLine}.app";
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
      path = "/Applications/Adobe Illustrator ${line}/Adobe Illustrator.app";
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
      path = "/Applications/Adobe Photoshop ${line}/Adobe Photoshop ${line}.app";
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
      path = "/Applications/Adobe Acrobat DC/Adobe Acrobat.app";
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
      path = "/Library/Application Support/Adobe/Adobe Desktop Common/RemoteComponents/UPI/UnifiedPluginInstallerAgent/UnifiedPluginInstallerAgent.app";
      appBins.UnifiedPluginInstallerAgent = "Contents/MacOS/UnifiedPluginInstallerAgent";
    };
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config.flake.modules = {

    # --- [DARWIN]

    darwin.base =
      { lib, pkgs, ... }:
      let
        developer = "/Library/Application Support/Adobe/UXP/Developer";
        settings = lib.escapeShellArg "${developer}/settings.json";
        defaults = (pkgs.formats.json { }).generate "uxp-developer-settings.json" { developer = true; };
      in
      {

        # --- [DEVELOPER_MODE]

        # UXP Developer Tool documents this machine-level bootstrap file.
        system.activationScripts.postActivation.text = ''
          if [[ ! -e ${settings} && ! -L ${settings} ]]; then
            /bin/mkdir -p ${lib.escapeShellArg developer}
            ${lib.getExe' pkgs.coreutils "cp"} --update=none --no-preserve=mode -- ${defaults} ${settings}
          fi
        '';
      };

    # --- [HOME_MANAGER]

    homeManager.darwin =
      { config, lib, ... }:
      let
        inherit (config.local.applications.acrobat) id;
        plist = lib.escapeShellArg "${config.home.homeDirectory}/Library/Preferences/${id}.plist";
      in
      {

        # --- [ACTIVATION]

        local.activationStamps.seedAcrobatJsPrefs.key = id;
        home.activation.seedAcrobatJsPrefs = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          if [[ -f ${plist} ]] && ! /usr/bin/pgrep -qx AdobeAcrobat; then
            acrobat_status=0
            run /usr/bin/osascript -l JavaScript ${./adobe-acrobat.js} ${lib.escapeShellArg id} || acrobat_status=$?
            case $acrobat_status in
              0) ;;
              75) _stamp_write=0 ;;
              *) exit "$acrobat_status" ;;
            esac
          else
            _stamp_write=0
          fi
        '';
      };
  };
}
