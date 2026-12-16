{
  jq,
  tscli,
  writeShellApplication,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

# OAuth-client keys must carry tags, so a caller passes tscli's --tags for the device's role, and any other create key flag
writeShellApplication {
  name = "tailnet-key";
  runtimeInputs = [
    jq
    tscli
  ];
  text = ''
    tscli create key --expiry 1h --preauthorized "$@" -o json | jq -jer .key
  '';
  meta.description = "Mint a preauthorized tagged Tailscale auth key with the session OAuth client";
}
