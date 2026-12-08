{
  flake.modules.homeManager.media =
    { config, pkgs, ... }:
    let

      # --- [PATHS] ----------------------------------------------------------------------

      configDir = "${config.xdg.configHome}/exiftool";
    in
    {

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [ pkgs.exiftool ];

      # --- [EXIFTOOL] -------------------------------------------------------------------

      home.sessionVariables.EXIFTOOL_HOME = configDir;

      # --- [CONFIG_FILES] ---------------------------------------------------------------

      home.file."${configDir}/.ExifTool_config".text = ''
        %Image::ExifTool::UserDefined::Shortcuts = (
            Provenance => [qw(XMP-dc:Creator XMP-dc:Source XMP-dc:Rights XMP-xmpRights:WebStatement XMP-xmpRights:UsageTerms
                              XMP-iptcExt:ArtworkTitle XMP-iptcExt:ArtworkCreator XMP-iptcExt:ArtworkDateCreated XMP-iptcExt:ArtworkSource
                              XMP-iptcExt:ArtworkSourceInventoryNo XMP-iptcExt:ArtworkSourceInvURL)],
            Inventory  => [qw(File:FileType File:MIMEType Composite:ImageSize EXIF:Orientation ICC_Profile:ProfileDescription
                              File:BitsPerSample IFD0:BitsPerSample PNG:BitDepth File:YCbCrSubSampling IFD0:YCbCrSubSampling
                              XMP-dc:Creator XMP-dc:Source XMP-dc:Rights)],
        );
        1;
      '';
    };
}
