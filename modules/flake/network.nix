{ lib, ... }:
let
  inherit (lib) mkOption types;

  # --- [CACHE_SCHEMA] -------------------------------------------------------------------

  cacheType = types.submodule (
    { config, ... }:
    {
      options = {
        host = mkOption { type = types.str; };
        publicKey = mkOption { type = types.str; };
        priority = mkOption { type = types.int; };
        login = mkOption {
          type = types.nullOr types.str;
          default = null;
        };
        url = mkOption {
          type = types.str;
          readOnly = true;
          default = "https://${config.host}?priority=${toString config.priority}";
        };
      };
    }
  );
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.network = mkOption {
    readOnly = true;
    type = types.submodule {
      options = {
        reverseDns = mkOption { type = types.str; };
        tailnet = {
          magicDnsSuffix = mkOption { type = types.str; };
          cidrs = mkOption { type = types.listOf types.str; };
          # The tailnet policy grants root Tailscale SSH on these tags
          serverTags = mkOption { type = types.listOf types.str; };
        };
        caches = mkOption { type = types.attrsOf cacheType; };
        atuin.url = mkOption { type = types.str; };
      };
    };
  };

  # --- [DEFINITIONS] --------------------------------------------------------------------

  config.local.network =
    let
      domain = "parametric-arsenal.cloud";
      privateCache = "nix-cache.${domain}";
    in
    {

      # --- [REVERSE_DNS]

      reverseDns = "dev.bsamiee";

      # --- [TAILNET]

      tailnet = {
        magicDnsSuffix = "tailec0014.ts.net";
        cidrs = [
          "100.64.0.0/10"
          "fd7a:115c:a1e0::/48"
        ];
        serverTags = [ "tag:server" ];
      };

      # --- [CACHES]

      caches = {
        numtide = {
          host = "cache.numtide.com";
          publicKey = "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g=";
          priority = 45;
        };
        private = {
          host = privateCache;
          publicKey = "${privateCache}-1:OWOPlkNBYbIC758cynh/l3U8wR2ZlTZaNj9dqZFpkqo=";
          login = "niks3";
          priority = 50;
        };
      };

      # --- [ATUIN]

      atuin.url = "https://atuin.${domain}";
    };
}
