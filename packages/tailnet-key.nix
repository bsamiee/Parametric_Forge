{
  jq,
  tscli,
  writeShellApplication,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

# OAuth-client keys must carry tags, so a caller names the device's tags
writeShellApplication {
  name = "tailnet-key";
  runtimeInputs = [
    jq
    tscli
  ];
  text = ''
    flags=()
    while [[ ''${1-} == --* ]]; do flags+=("$1"); shift; done
    (($# >= 2)) || { printf 'usage: tailnet-key [--ephemeral|--reusable|--expiry=DURATION]... DESCRIPTION TAG...\n' >&2; exit 2; }
    description=$1
    shift
    tscli create key --type authkey --description "$description" --expiry 1h --preauthorized \
      "''${@/#/--tags=}" "''${flags[@]}" -o json | jq -jer .key
  '';
  meta.description = "Mint a preauthorized tagged Tailscale auth key with the session OAuth client";
}
