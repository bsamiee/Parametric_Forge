{
  flake.modules.darwin.base =
    { config, lib, ... }:
    let
      apps = config.home-manager.users.${config.local.user.username}.local.applications;

      # --- [ENSURE_FILE] ----------------------------------------------------------------

      ensureFile =
        {
          path,
          content,
          gate ? null,
        }:
        let
          file = lib.escapeShellArg path;
          text = lib.escapeShellArg content;
          guard = lib.optionalString (gate != null) "[[ ! -d ${lib.escapeShellArg gate} ]] || ";
        in
        ''
          ${guard}[[ -f ${file} && $(<${file}) == ${text} ]] || { /bin/mkdir -p ${lib.escapeShellArg (dirOf path)} && printf '%s\n' ${text} >${file}; }
        '';
    in
    {

      # --- [DEVELOPER_MODE] -------------------------------------------------------------

      system.activationScripts.postActivation.text =
        let
          aeDir = dirOf apps.afterEffects.path;
          aiDir = dirOf apps.illustrator.path;
        in
        lib.concatMapStrings ensureFile [
          {
            path = "/Library/Application Support/Adobe/UXP/Developer/settings.json";
            content = builtins.toJSON { developer = true; };
          }
          {
            path = "${aiDir}/AIFeatures.cfg";
            content = lib.concatStringsSep "\n" [
              ''<?xml version="1.0" encoding="utf-8"?>''
              "<Features>"
              ''<Feature name="EnableThirdPartyUXP" enabled="1" configurableInRelease="1"/>''
              ''<Feature name="UXPPluginRuntimeGroupFor3P" enabled="1" configurableInRelease="1"/>''
              "</Features>"
            ];
            gate = aiDir;
          }
          {
            # Adobe names the support folder without the "Adobe " prefix its /Applications folder carries
            path = "/Library/Application Support/Adobe/${lib.removePrefix "Adobe " (baseNameOf aeDir)}/developer-mode";
            content = "";
            gate = aeDir;
          }
        ];
    };
}
