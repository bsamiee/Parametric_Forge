{ lib, ... }:
{

  # --- [EXTERNAL_SERVERS] ---------------------------------------------------------------

  local.hosts = lib.genAttrs [ "derby" "lucky" ] (_: {
    kind = "external-linux";
    system = "x86_64-linux";
    rcloneSftp = true;
  });
}
