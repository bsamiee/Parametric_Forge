{
  flake.modules.homeManager.darwin =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    {

      # --- [PREFERENCES] ----------------------------------------------------------------

      home.activation.setLibreOfficePrefs =
        let
          xml = lib.getExe pkgs.xmlstarlet;
          namespace = "http://openoffice.org/2001/registry";
          root = "/oor:items";
          rows = {
            "Security/Scripting".MacroSecurityLevel = "0";
            Misc = {
              CrashReport = "false";
              MacroRecorderMode = "true";
              ExperimentalMode = "true";
              ScreenshotMode = "true";
            };
          };
          items = lib.mapAttrs' (
            path: properties: lib.nameValuePair "/org.openoffice.Office.Common/${path}" properties
          ) rows;
          itemPath = path: "${root}/item[@oor:path='${path}']";
          ready = lib.concatStringsSep " and " (
            lib.concatLists (
              lib.mapAttrsToList (
                path:
                lib.mapAttrsToList (
                  name: value:
                  let
                    target = "${itemPath path}/prop[@oor:name='${name}']";
                  in
                  "count(${target}) = 1 and ${target}/@oor:op = 'fuse' and count(${target}/value) = 1 and ${target}/value = '${value}'"
                )
              ) items
            )
          );
          stylesheet = pkgs.writeText "libreoffice-registry.xsl" ''
            <xsl:stylesheet version="1.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform" xmlns:oor="${namespace}">
              <xsl:output method="xml" encoding="UTF-8"/>
              <xsl:template match="@*|node()">
                <xsl:copy><xsl:apply-templates select="@*|node()"/></xsl:copy>
              </xsl:template>
              <xsl:template match="${root}">
                <xsl:copy>
                  <xsl:apply-templates select="@*|node()"/>
                  ${lib.concatMapAttrsStringSep "\n" (
                    path: properties:
                    lib.concatMapAttrsStringSep "\n" (
                      name: value:
                      ''<item oor:path="${path}"><prop oor:name="${name}" oor:op="fuse"><value>${value}</value></prop></item>''
                    ) properties
                  ) items}
                </xsl:copy>
              </xsl:template>
              ${lib.concatMapAttrsStringSep "\n" (
                path: properties:
                let
                  item = itemPath path;
                  prop = "prop[${
                    lib.concatMapStringsSep " or " (name: "@oor:name='${name}'") (lib.attrNames properties)
                  }]";
                in
                ''
                  <xsl:template match="${item}/${prop}"/>
                  <xsl:template match="${item}[count(@*) = 1 and ${prop} and not(*[not(self::${prop})] | comment() | processing-instruction() | text()[normalize-space(.)])]"/>
                ''
              ) items}
            </xsl:stylesheet>
          '';
        in
        lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          (
            xcu=${lib.escapeShellArg "${config.home.homeDirectory}/Library/Application Support/LibreOffice/4/user/registrymodifications.xcu"}
            [[ -f $xcu ]] || exit 0
            /usr/bin/pgrep -qx soffice && exit 0
            ready() {
              ${xml} sel -N ${lib.escapeShellArg "oor=${namespace}"} -t -v ${lib.escapeShellArg "boolean(${ready})"} "$1"
            }
            current=$(ready "$xcu")
            [[ $current != true ]] || exit 0
            if [[ -v DRY_RUN ]]; then
              echo "update $xcu"
            else
              work=$(mktemp -d "$xcu.XXXXXX")
              trap 'rm -rf "$work"' EXIT
              cp -p "$xcu" "$work/source"
              cp -p "$work/source" "$work/updated"
              ${xml} tr ${stylesheet} "$work/source" >"$work/updated"
              if [[ $(ready "$work/updated") != true ]]; then
                printf '%s\n' "LibreOffice preferences: invalid edited registry" >&2
                exit 1
              fi
              if ! cmp -s "$xcu" "$work/source" || /usr/bin/pgrep -qx soffice; then
                printf '%s\n' "LibreOffice preferences: registry changed or LibreOffice started; skipping" >&2
                exit 0
              fi
              mv -f "$work/updated" "$xcu"
            fi
          )
        '';
    };
}
